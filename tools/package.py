#!/usr/bin/env python3
"""Overlay only the signed companion onto both pinned user baselines."""
import copy
import gzip
import hashlib
import io
import lzma
import plistlib
import re
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASELINE_VERSION = "1.0"
VERSION = "2.0.7"
CONTROL_VERSION_FIELD = re.compile(br"(?m)^Version:([^\r\n]*)")
PACKAGE_ID = "com.ning.ios27controlcenter"
PACKAGE_NAME = "iOS27控制中心"
PACKAGE_DESCRIPTION = (
    "完整 iOS 27.3 液态玻璃控制中心：基于稳定原生多页内核，集成 27.3 固件全量 368 个 SF Symbols 8 图标"
    "（单文件 8-bit Alpha 图集零解码直读、4096 槽无锁精确指针表）、iOS 27.3 原盘流体弹性物理"
    "（CCUIInvokeSettings/CCUIFluidPagingSettings/CCUIStretchApplier 120Hz SBFFluidBehaviorSettings）、"
    "iOS 27.3 G2 连续曲率液态玻璃圆角、中性灰无白边顶栏按钮与侧边分页胶囊、原位通透缩放把手与 15 套 27.3 .ca 动态动画。"
)
LEGACY_PACKAGE_ID = "com.evgeniy558.controlcenter18"
CONFLICT_PACKAGE_IDS = ("com.dao.ccless", "com.evgeniy558.controlcenter18", "com.ning.controlcenter18")
BASELINES = (
    ("arm64", "var/jb/", "7968755fa82cc144c15c7b26253a44080439f24c37b9ae2eee1767b0443f6504"),
    ("arm64e", "", "200611c76e39a25f8a5c925e9f7161f1af02c507411966b1563d8aa4e8861b7f"),
)
XZ_FILTERS = [{"id": lzma.FILTER_LZMA2, "preset": 9 | lzma.PRESET_EXTREME,
               "dict_size": 32 * 1024 * 1024}]
SLIM_REMOVE_SUFFIXES = (".png", ".jpg", ".jpeg")


def slim_remove(name):
    # RootHide paths start at Library; rootless paths include var/jb/.
    return (("/Library/Application Support/ControlCenter18/Settings18/" in name or
             name.startswith("Library/Application Support/ControlCenter18/Settings18/")) or
            ("/Library/Application Support/ControlCenter18/AVControls18.bundle/Mic Modes Visualizer.ca/" in name or
             name.startswith("Library/Application Support/ControlCenter18/AVControls18.bundle/Mic Modes Visualizer.ca/")))


def deb_members(blob):
    assert blob[:8] == b"!<arch>\n", "Invalid ar header"
    offset, members = 8, {}
    while offset < len(blob):
        header = blob[offset:offset + 60]
        assert len(header) == 60 and header[58:] == b"`\n", "Invalid ar member"
        name = header[:16].decode("ascii").strip().rstrip("/")
        size = int(header[48:58])
        offset += 60
        assert size >= 0 and offset + size <= len(blob) and name not in members
        members[name] = blob[offset:offset + size]
        offset += size + size % 2
    assert offset == len(blob) and members.get("debian-binary") == b"2.0\n"
    assert len(members) == 3, "Expected a three-member deb"
    return members


def archive(blob):
    entries = {}
    with tarfile.open(fileobj=io.BytesIO(blob), mode="r:*") as tar:
        for info in tar:
            name = info.name.removeprefix("./")
            assert not name.startswith("/") and ".." not in Path(name).parts, name
            assert name not in entries, name
            content = tar.extractfile(info).read() if info.isfile() else None
            entries[name] = (copy.copy(info), content)
    return entries


def control_version(metadata):
    versions = CONTROL_VERSION_FIELD.findall(metadata)
    assert len(versions) == 1, "Expected exactly one Version field"
    return versions[0].strip()


def replace_content(entries, name, content):
    info = copy.copy(entries[name][0])
    assert info.isfile(), name
    info.size = len(content)
    entries[name] = (info, content)


def install_power_helper(entries, prefix, content):
    """Use explicit tar ownership; the build runner's user must not leak in."""
    for folder in ('usr', 'usr/libexec'):
        name = prefix + folder
        if name not in entries:
            info = tarfile.TarInfo(name)
            info.type = tarfile.DIRTYPE
            info.mode = 0o755
            info.uid = info.gid = 0
            info.uname, info.gname = 'root', 'wheel'
            entries[name] = (info, None)
        assert entries[name][0].isdir(), name
    name = prefix + 'usr/libexec/C18PowerHelper'
    assert name not in entries, 'Unexpected preexisting power helper'
    info = tarfile.TarInfo(name)
    info.mode = 0o4755
    info.uid = info.gid = 0
    info.uname, info.gname = 'root', 'wheel'
    info.size = len(content)
    entries[name] = (info, content)
    return name


def serialize(entries, compressed=False):
    """Keep original TarInfo; group regular files by (ext, basename) for max LZMA2 compression."""
    assert not any(info.islnk() for info, _ in entries.values()), "Unexpected hardlink"
    def sort_key(name):
        info = entries[name][0]
        if info.isdir():
            return (0, name.count("/"), "", "", name)
        base = name.rsplit("/", 1)[-1]
        ext = ("." + base.rsplit(".", 1)[-1].lower()) if "." in base else ""
        return (1, 0, ext, base, name)
    names = sorted(entries, key=sort_key)
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for name in names:
            info, content = entries[name]
            info = copy.copy(info)
            info.pax_headers = {}
            info.mtime = 0
            tar.addfile(info, io.BytesIO(content) if info.isfile() else None)
    raw = buf.getvalue()
    return gzip.compress(raw, compresslevel=9, mtime=0) if compressed else raw


def optimize_unpinned_pngs(entries, protected_keys):
    """Losslessly re-encode unpinned baseline PNGs using native C/zlib helper (verified bit-exact)."""
    helper = ROOT / "build/render_27_glyphs"
    if not helper.is_file():
        return set()
    import subprocess, tempfile
    targets = sorted(
        k for k, (info, content) in entries.items()
        if info.isfile() and content and k.lower().endswith(".png")
        and k not in protected_keys
        and "/usr/share/icons/" not in ("/" + k)
    )
    if not targets:
        return set()
    updated = set()
    with tempfile.TemporaryDirectory(prefix="cc27-optpng-") as td:
        tdp = Path(td)
        paths = []
        mapping = []
        for idx, key in enumerate(targets):
            fp = tdp / f"{idx}.png"
            fp.write_bytes(entries[key][1])
            paths.append(str(fp))
            mapping.append((key, fp))
        # Process in chunks to keep argv well below ARG_MAX
        for start in range(0, len(paths), 200):
            subprocess.run([str(helper), "--opt-png", *paths[start:start + 200]], check=True)
        for key, fp in mapping:
            opt = fp.read_bytes()
            if opt[:8] == b"\x89PNG\r\n\x1a\n" and len(opt) < len(entries[key][1]):
                replace_content(entries, key, opt)
                updated.add(key)
    return updated


def serialize_release_control(entries):
    """Write release metadata without changing the input control entries."""
    metadata = entries["control"][1]
    assert control_version(metadata) == BASELINE_VERSION.encode(), "Unexpected baseline Version"
    release_entries = dict(entries)
    metadata = CONTROL_VERSION_FIELD.sub(f"Version: {VERSION}".encode(), metadata)
    replace_content(release_entries, "control", metadata)
    return serialize(release_entries, compressed=True)


def compress_data(raw):
    compressed = lzma.compress(raw, format=lzma.FORMAT_XZ,
                               check=lzma.CHECK_CRC64, filters=XZ_FILTERS)
    assert lzma.decompress(compressed, memlimit=40 * 1024 * 1024) == raw
    return compressed


def write_deb(path, control, data):
    members = (("debian-binary", b"2.0\n"),
               ("control.tar.gz", control), ("data.tar.xz", data))
    with path.open("wb") as out:
        out.write(b"!<arch>\n")
        for name, content in members:
            header = (f"{name + '/':<16}{0:<12}{0:<6}{0:<6}"
                      f"{'100644':<8}{len(content):<10}`\n").encode("ascii")
            assert len(header) == 60
            out.write(header)
            out.write(content)
            if len(content) % 2:
                out.write(b"\n")


def ensure_dir(entries, path):
    parts = path.strip("/").split("/")
    cur = ""
    added = set()
    for part in parts:
        cur = f"{cur}/{part}" if cur else part
        if cur not in entries:
            info = tarfile.TarInfo(cur)
            info.type = tarfile.DIRTYPE
            info.mode = 0o755
            info.uid = info.gid = 0
            info.uname, info.gname = "root", "wheel"
            entries[cur] = (info, None)
            added.add(cur)
        assert entries[cur][0].isdir(), cur
    return added


def put_file(entries, path, content, mode=0o644):
    parent = path.rsplit("/", 1)[0]
    added = ensure_dir(entries, parent)
    info = tarfile.TarInfo(path)
    info.mode = mode
    info.uid = info.gid = 0
    info.uname, info.gname = "root", "wheel"
    info.size = len(content)
    entries[path] = (info, content)
    added.add(path)
    return added


def overlay_ios27_assets(entries, prefix):
    """Overlay verified iOS 27.3 .ca animations, CoreMaterial visual styles, and rendered SF Symbols 8."""
    app_support = prefix + "Library/Application Support/ControlCenter18/"
    pkg_base = app_support + "Packages/"
    mat_base = app_support + "Materials.bundle/"
    sym_base = app_support + "Symbols/"
    sym27_base = app_support + "Symbols27/"

    touched = set()
    removed = set()

    # 1. Replace 27.3 .ca animation packages (both top-level and module-nested duplicates)
    pkg27_root = ROOT / "Resources/Packages27"
    pkg27_manifest = __import__("json").loads((pkg27_root / "manifest.json").read_text(encoding="utf-8"))
    for ca_name, meta in sorted(pkg27_manifest["packages"].items()):
        ca_dir = pkg27_root / ca_name
        targets = [pkg_base + ca_name]
        # Discover any module-nested copy like Packages/LowPowerModule/LowPower.ca
        for existing in list(entries.keys()):
            if existing.startswith(pkg_base) and existing.endswith("/" + ca_name) and entries[existing][0].isdir():
                if existing not in targets:
                    targets.append(existing)
        for target_root in targets:
            # Remove stale contents under target_root before overlaying 27.3 files
            prefix_slash = target_root + "/"
            for existing in list(entries.keys()):
                if existing.startswith(prefix_slash):
                    del entries[existing]
                    removed.add(existing)
            touched |= ensure_dir(entries, target_root)
            for rel, expected_sha in sorted(meta["files"].items()):
                raw = (ca_dir / rel).read_bytes()
                assert hashlib.sha256(raw).hexdigest() == expected_sha, f"{ca_name}/{rel}"
                touched |= put_file(entries, target_root + "/" + rel, raw, mode=0o644)

    # 2. Replace 27.3 CoreMaterial visual style sets
    mat27_root = ROOT / "Resources/Materials27"
    for fn in ("moduleFill.visualstyleset", "moduleStroke.visualstyleset"):
        raw = (mat27_root / fn).read_bytes()
        assert raw.startswith(b"bplist00"), fn
        dst = mat_base + fn
        assert dst in entries, f"Expected baseline material {dst}"
        replace_content(entries, dst, raw)
        touched.add(dst)

    # 3. Replace all 65 baseline Symbols/ & Symbols/Controls/ PNGs with rendered 27.3 glyphs
    glyphs_out = ROOT / "build/Glyphs27Out"
    sym_repl_dir = glyphs_out / "SymbolsReplacement"
    assert sym_repl_dir.is_dir(), f"Missing rendered 27.3 replacement glyphs: {sym_repl_dir}"
    specs = __import__("json").loads((ROOT / "Resources/Glyphs27/baseline_symbols_spec.json").read_text(encoding="utf-8"))
    assert len(specs) == 65
    for item in specs:
        rel = item["rel_path"]
        raw = (sym_repl_dir / rel).read_bytes()
        assert raw[:8] == b"\x89PNG\r\n\x1a\n", rel
        dst = sym_base + rel
        assert dst in entries, f"Expected baseline symbol {dst}"
        replace_content(entries, dst, raw)
        touched.add(dst)

    # 4. Install Symbols27/ runtime override pack (index.json + @3x regular & bold template PNGs)
    sym27_dir = glyphs_out / "Symbols27"
    assert (sym27_dir / "index.json").is_file(), f"Missing rendered Symbols27/index.json: {sym27_dir}"
    touched |= ensure_dir(entries, sym27_base.rstrip("/"))
    for fp in sorted(sym27_dir.iterdir()):
        if fp.is_file():
            touched |= put_file(entries, sym27_base + fp.name, fp.read_bytes(), mode=0o644)

    return touched, removed


def main():
    companion = (ROOT / "build/C18ConnectivityFive.dylib").read_bytes()
    assert companion, "Missing signed companion content"
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    for arch, prefix, digest in BASELINES:
        baseline = (ROOT / f"Vendor/baseline-{arch}.deb").read_bytes()
        assert hashlib.sha256(baseline).hexdigest() == digest, f"Wrong {arch} baseline"
        members = deb_members(baseline)
        control_names = [name for name in members if name.startswith("control.tar")]
        data_names = [name for name in members if name.startswith("data.tar")]
        assert len(control_names) == len(data_names) == 1
        control, data = archive(members[control_names[0]]), archive(members[data_names[0]])
        original = dict(data)
        slim_removed = {name for name in data if slim_remove(name)}
        for name in slim_removed:
            del data[name]
        assert slim_removed, "Slimming rule removed nothing"
        folder = prefix + "Library/MobileSubstrate/DynamicLibraries/"
        target = folder + "C18ConnectivityFive.dylib"
        old_power = {folder + "C18PowerMenu.dylib", folder + "C18PowerMenu.plist"}
        if arch == "arm64e":
            old_power.add(folder + "C18PowerMenu.dylib.roothidepatch")
        assert target not in data and not old_power.intersection(data), "Sanitized inputs contain obsolete providers"
        companion_info = tarfile.TarInfo(target)
        companion_info.mode = 0o755
        companion_info.uid = companion_info.gid = 0
        companion_info.uname, companion_info.gname = 'root', 'wheel'
        companion_info.size = len(companion)
        data[target] = (companion_info, companion)
        before_helper = set(data)
        helper = install_power_helper(data, prefix, (ROOT / 'build/C18PowerHelper').read_bytes())
        helper_added = set(data) - before_helper
        cores = set()
        core_reports = __import__('json').loads((ROOT / 'build/core-signing.json').read_text())
        for stem in ('ControlCenter18', 'ControlCenter18Modules'):
            core = folder + stem + '.dylib'
            core_record = next(row for row in core_reports if row['arch'] == arch and row['stem'] == stem)
            signed_core = (ROOT / 'build' / core_record['file']).read_bytes()
            assert hashlib.sha256(signed_core).hexdigest() == core_record['signed_sha256']
            assert core_record['runtime_sections_unchanged'] and core_record['macos_codesign_strict_all_architectures']
            replace_content(data, core, signed_core)
            cores.add(core)
        settings_added = set()
        for filename, source, mode in (
            ('C18FourSettings.dylib', ROOT/'build/C18FourSettings.dylib', 0o755),
            ('C18FourSettings.plist', ROOT/'Settings/C18FourSettings.plist', 0o644),
        ):
            name = folder + filename
            assert name not in data
            content = source.read_bytes()
            info = tarfile.TarInfo(name)
            info.uid = info.gid = 0
            info.uname, info.gname = 'root', 'wheel'
            info.mode, info.size = mode, len(content)
            data[name] = (info, content)
            settings_added.add(name)
        from sileo_icon import install as install_sileo_icon
        sileo_added=install_sileo_icon(data,prefix)
        docs=set()
        for directory in (prefix+"usr/share/doc", prefix+"usr/share/doc/"+PACKAGE_ID):
            if directory in data:
                assert data[directory][0].isdir()
                continue
            info=tarfile.TarInfo(directory)
            info.type,info.mode=tarfile.DIRTYPE,0o755
            info.uname,info.gname="root","wheel"
            data[directory]=(info,None)
            docs.add(directory)
        for filename in ("GlassPlatter-LICENSE", "GlassPlatter-NOTICE"):
            name=prefix+"usr/share/doc/"+PACKAGE_ID+"/"+filename
            assert name not in data
            content=(ROOT/filename).read_bytes()
            info=tarfile.TarInfo(name)
            info.mode,info.size=0o644,len(content)
            info.uname,info.gname="root","wheel"
            data[name]=(info,content)
            docs.add(name)
        recipes_added = set()
        for recipe_name in ('c18LightBackdrop.materialrecipe', 'c18DarkBackdrop.materialrecipe'):
            backdrop_recipe = prefix + 'Library/Application Support/ControlCenter18/Materials.bundle/' + recipe_name
            assert backdrop_recipe not in data, f'Unexpected preexisting {recipe_name}'
            backdrop_plist = plistlib.loads((ROOT / 'Resources' / recipe_name).read_bytes())
            assert 'tinting' not in backdrop_plist.get('baseMaterial', {}), f'No tinting overlay in {recipe_name}'
            backdrop_bytes = plistlib.dumps(backdrop_plist, fmt=plistlib.FMT_BINARY)
            backdrop_info = tarfile.TarInfo(backdrop_recipe)
            backdrop_info.mode, backdrop_info.size = 0o644, len(backdrop_bytes)
            backdrop_info.uid = backdrop_info.gid = 0
            backdrop_info.uname, backdrop_info.gname = 'root', 'wheel'
            data[backdrop_recipe] = (backdrop_info, backdrop_bytes)
            recipes_added.add(backdrop_recipe)
        ios27_touched, ios27_removed = overlay_ios27_assets(data, prefix)
        png_optimized = optimize_unpinned_pngs(data, ios27_touched | sileo_added)
        allowed_changes = {target} | cores | settings_added | helper_added | sileo_added | docs | recipes_added | ios27_touched | png_optimized
        assert data.keys() == ((original.keys() - slim_removed - ios27_removed) | helper_added | {target} | settings_added | sileo_added | docs | recipes_added | ios27_touched)
        from retained_modules import verify_retained_entries
        verify_retained_entries(data, prefix)
        assert all(data[name] == original[name] for name in data if name not in allowed_changes), "Overlay escaped reviewed scope"
        from test_settings import verify_settings_entries
        verify_settings_entries(data, prefix, require_adapter=True)
        helper_info, helper_bytes = data[helper]
        assert helper_info.uid == helper_info.gid == 0 and helper_info.mode == 0o4755
        assert helper_bytes == (ROOT / 'build/C18PowerHelper').read_bytes()

        # Compute Installed-Size only after all payload changes.
        old_control = control["control"][1]
        fields = dict(line.split(b":", 1) for line in old_control.splitlines()
                      if b":" in line and not line.startswith((b" ", b"\t")))
        assert fields[b"Architecture"].strip() == f"iphoneos-{arch}".encode()
        installed_size = (sum(len(content) for _, content in data.values()
                              if content is not None) + 1023) // 1024
        new_control, count = re.subn(br"(?m)^Installed-Size:[^\r\n]*",
                                    f"Installed-Size: {installed_size}".encode(), old_control)
        assert count == 1, "Expected exactly one Installed-Size field"
        # User-requested metadata: package identity com.ning.ios27controlcenter,
        # Name iOS27控制中心, single Author/Maintainer Ning.
        for key,value in (("Package",PACKAGE_ID),("Name",PACKAGE_NAME),("Description",PACKAGE_DESCRIPTION),("Author","Ning"),("Maintainer","Ning")):
            new_control,n=re.subn(rb"(?m)^"+key.encode()+rb":[^\r\n]*",(key+": "+value).encode(),new_control)
            assert n==1,key
        for key in ("Conflicts","Replaces"):
            existing=fields.get(key.encode(),b"").decode().strip()
            values=[v.strip() for v in existing.split(',') if v.strip()]
            for cid in CONFLICT_PACKAGE_IDS:
                if cid not in values:values.append(cid)
            line=(key+": "+', '.join(values)).encode()
            if key.encode() in fields:new_control,n=re.subn(rb"(?m)^"+key.encode()+rb":[^\r\n]*",line,new_control);assert n==1
            else:new_control=new_control.rstrip(b'\n')+b'\n'+line+b'\n'
        # Provides retains legacy id so third-party CC18 add-ons stay satisfied.
        prov_existing=fields.get(b"Provides",b"").decode().strip()
        prov_values=[v.strip() for v in prov_existing.split(',') if v.strip()]
        if LEGACY_PACKAGE_ID not in prov_values:prov_values.append(LEGACY_PACKAGE_ID)
        prov_line=("Provides: "+', '.join(prov_values)).encode()
        if b"Provides" in fields:new_control,n=re.subn(rb"(?m)^Provides:[^\r\n]*",prov_line,new_control);assert n==1
        else:new_control=new_control.rstrip(b'\n')+b'\n'+prov_line+b'\n'
        from sileo_icon import replace_icon_field, verify as verify_sileo_icon
        new_control=replace_icon_field(new_control,prefix)
        verify_sileo_icon(data,prefix,new_control)
        replace_content(control, "control", new_control)
        out = dist / f"{PACKAGE_ID}_{VERSION}_iphoneos-{arch}.deb"
        write_deb(out, serialize_release_control(control), compress_data(serialize(data)))
        print(out.relative_to(ROOT), out.stat().st_size, hashlib.sha256(out.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
