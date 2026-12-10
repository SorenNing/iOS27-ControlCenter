#!/usr/bin/env python3
"""Package single-arch thinned, 100% C27-renamed, Chinese-only, icon-free iOS27-ControlCenter debs."""
import copy
import gzip
import hashlib
import io
import json
import lzma
import plistlib
import re
import struct
import subprocess
import tarfile
import tempfile
from pathlib import Path

from patch_macho_c27 import (
    FORBIDDEN_C18_RE,
    is_macho,
    patch_plist_obj,
    patch_text,
)

ROOT = Path(__file__).resolve().parents[1]
BASELINE_VERSION = "1.0"
VERSION = "2.0.16"
CONTROL_VERSION_FIELD = re.compile(br"(?m)^Version:([^\r\n]*)")
PACKAGE_ID = "com.ning.ios27controlcenter"
PACKAGE_NAME = "iOS27控制中心"
PACKAGE_DESCRIPTION = (
    "极简流畅版 iOS 27.3 液态玻璃控制中心（路线 A 纯 GPU 实时圆角重构）：彻底放弃静态九宫格位图与过渡硬切，"
    "采用全原生 120Hz CoreAnimation 实时圆角单遮罩顶底柔光与暗边彻底消除音乐/音量/亮度展开收起边缘闪烁与方角虚影；"
    "移除每卡冗余第二层独立模糊并暂停滑动期全树扫描实现 120Hz 顺滑降温；"
    "优化所有模块长按展开响应至 ~0.22s 并仅局部刷新展开模块；停止给专注模式月亮按钮叠双层玻璃根治收起闪烁。"
)
POSTINST_SCRIPT = (
    b"#!/bin/sh\n"
    b"PREF_DIR=\"/var/mobile/Library/Preferences\"\n"
    b"PREF_FILE=\"$PREF_DIR/com.ning.ios27.controlcenter27.plist\"\n"
    b"if [ ! -f \"$PREF_FILE\" ]; then\n"
    b"    mkdir -p \"$PREF_DIR\" 2>/dev/null || true\n"
    b"    cat > \"$PREF_FILE\" << 'EOF'\n"
    b"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    b"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    b"<plist version=\"1.0\">\n"
    b"<dict>\n"
    b"\t<key>Enabled</key>\n"
    b"\t<true/>\n"
    b"</dict>\n"
    b"</plist>\n"
    b"EOF\n"
    b"    chown mobile:mobile \"$PREF_FILE\" 2>/dev/null || true\n"
    b"    chmod 600 \"$PREF_FILE\" 2>/dev/null || true\n"
    b"    killall cfprefsd 2>/dev/null || true\n"
    b"fi\n"
    b"exit 0\n"
)
CONFLICT_PACKAGE_IDS = ("com.dao.ccless", "com.evgeniy558.controlcenter18", "com.ning.controlcenter18")
BASELINES = (
    ("arm64", "var/jb/", "7968755fa82cc144c15c7b26253a44080439f24c37b9ae2eee1767b0443f6504"),
    ("arm64e", "", "200611c76e39a25f8a5c925e9f7161f1af02c507411966b1563d8aa4e8861b7f"),
)
XZ_FILTERS = [{"id": lzma.FILTER_LZMA2, "preset": 9 | lzma.PRESET_EXTREME,
               "dict_size": 32 * 1024 * 1024}]


def is_non_chinese_lproj(name: str) -> bool:
    for part in name.strip("/").split("/"):
        if part.lower().endswith(".lproj") and not part.lower().startswith("zh"):
            return True
    return False


def slim_remove(name: str) -> bool:
    return (
        ("/Library/Application Support/ControlCenter18/Settings18/" in name or
         name.startswith("Library/Application Support/ControlCenter18/Settings18/") or
         name.rstrip("/").endswith("Library/Application Support/ControlCenter18/Settings18")) or
        ("/Library/Application Support/ControlCenter18/AVControls18.bundle/Mic Modes Visualizer.ca/" in name or
         name.startswith("Library/Application Support/ControlCenter18/AVControls18.bundle/Mic Modes Visualizer.ca/") or
         name.rstrip("/").endswith("AVControls18.bundle/Mic Modes Visualizer.ca"))
    )


def should_drop_baseline_entry(name: str) -> bool:
    if slim_remove(name):
        return True
    if is_non_chinese_lproj(name):
        return True
    low = name.lower()
    if "/library/controlcenter/bundles/cpumagicccbundle.bundle" in ("/" + low):
        return True
    if "/packages/" in ("/" + low) and (
        low.endswith(".eps") or low.endswith(".ai") or
        low.endswith("/spokennotifications_fill.pdf") or
        low.endswith("/spokennotifications_fill 1.pdf") or
        low.endswith("/spokennotifications_fill 2.pdf")
    ):
        return True
    return False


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
    for folder in ("usr", "usr/libexec"):
        name = prefix + folder
        if name not in entries:
            info = tarfile.TarInfo(name)
            info.type = tarfile.DIRTYPE
            info.mode = 0o755
            info.uid = info.gid = 0
            info.uname, info.gname = "root", "wheel"
            entries[name] = (info, None)
        assert entries[name][0].isdir(), name
    name = prefix + "usr/libexec/C27PowerHelper"
    assert name not in entries, "Unexpected preexisting power helper"
    info = tarfile.TarInfo(name)
    info.mode = 0o4755
    info.uid = info.gid = 0
    info.uname, info.gname = "root", "wheel"
    info.size = len(content)
    entries[name] = (info, content)
    return name


def serialize(entries, compressed=False):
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
            info.name = name
            info.pax_headers = {}
            info.mtime = 0
            tar.addfile(info, io.BytesIO(content) if info.isfile() else None)
    raw = buf.getvalue()
    return gzip.compress(raw, compresslevel=9, mtime=0) if compressed else raw


def optimize_unpinned_pngs(entries, protected_keys):
    helper = ROOT / "build/render_27_glyphs"
    if not helper.is_file():
        return set()
    targets = sorted(
        k for k, (info, content) in entries.items()
        if info.isfile() and content and k.lower().endswith(".png")
        and k not in protected_keys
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
        for start in range(0, len(paths), 200):
            subprocess.run([str(helper), "--opt-png", *paths[start:start + 200]], check=True)
        for key, fp in mapping:
            opt = fp.read_bytes()
            if opt[:8] == b"\x89PNG\r\n\x1a\n" and len(opt) < len(entries[key][1]):
                replace_content(entries, key, opt)
                updated.add(key)
    return updated


def serialize_release_control(entries):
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


def transform_baseline_to_c27_zh(raw_data, prepared_by_new_name):
    """Drop non-Chinese lproj & unused eps/ai, rename all paths & non-MachO files to C27, inject signed thin Mach-Os."""
    out = {}
    for orig_name, (info, content) in raw_data.items():
        if should_drop_baseline_entry(orig_name):
            continue
        new_name = patch_text(orig_name)
        new_info = copy.copy(info)
        new_info.name = new_name
        if new_info.issym() and new_info.linkname:
            new_info.linkname = patch_text(new_info.linkname)
        new_content = content
        if new_info.isfile() and content is not None:
            if new_name in prepared_by_new_name:
                new_content = prepared_by_new_name[new_name]
            elif new_name.endswith("AVControls27.bundle/Strings.plist"):
                obj = plistlib.loads(content)
                assert isinstance(obj, dict)
                zh_only = {k: patch_plist_obj(v) for k, v in obj.items() if str(k).lower().startswith("zh")}
                assert zh_only, "No Chinese entries found in Strings.plist"
                new_content = plistlib.dumps(zh_only, fmt=plistlib.FMT_BINARY)
            elif content.startswith(b"bplist00"):
                if FORBIDDEN_C18_RE.search(content):
                    obj = plistlib.loads(content)
                    new_content = plistlib.dumps(patch_plist_obj(obj), fmt=plistlib.FMT_BINARY)
            elif new_name.lower().endswith((".plist", ".json", ".strings", ".xml", ".caml")):
                if FORBIDDEN_C18_RE.search(content):
                    try:
                        txt = content.decode("utf-8")
                        new_content = patch_text(txt).encode("utf-8")
                    except UnicodeDecodeError:
                        pass
            new_info.size = len(new_content)
        assert new_name not in out, f"Path collision after C27 rename: {new_name}"
        out[new_name] = (new_info, new_content)
    return out


def overlay_ios27_assets(entries, prefix):
    """Overlay verified iOS 27.3 .ca animations, CoreMaterial visual styles, and 4-bit SF Symbols 8 atlas."""
    app_support = prefix + "Library/Application Support/ControlCenter27/"
    pkg_base = app_support + "Packages/"
    mat_base = app_support + "Materials.bundle/"
    sym_base = app_support + "Symbols/"
    sym27_base = app_support + "Symbols27/"

    touched = set()
    removed = set()

    # 1. Replace 27.3 .ca animation packages (both top-level and module-nested duplicates)
    pkg27_root = ROOT / "Resources/Packages27"
    pkg27_manifest = json.loads((pkg27_root / "manifest.json").read_text(encoding="utf-8"))
    for ca_name, meta in sorted(pkg27_manifest["packages"].items()):
        ca_dir = pkg27_root / ca_name
        targets = [pkg_base + ca_name]
        for existing in list(entries.keys()):
            if existing.startswith(pkg_base) and existing.endswith("/" + ca_name) and entries[existing][0].isdir():
                if existing not in targets:
                    targets.append(existing)
        for target_root in targets:
            prefix_slash = target_root + "/"
            for existing in list(entries.keys()):
                if existing.startswith(prefix_slash):
                    del entries[existing]
                    removed.add(existing)
            touched |= ensure_dir(entries, target_root)
            for rel, expected_sha in sorted(meta["files"].items()):
                if rel.lower().endswith((".eps", ".ai")):
                    continue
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
    specs = json.loads((ROOT / "Resources/Glyphs27/baseline_symbols_spec.json").read_text(encoding="utf-8"))
    assert len(specs) == 65
    for item in specs:
        rel = item["rel_path"]
        raw = (sym_repl_dir / rel).read_bytes()
        assert raw[:8] == b"\x89PNG\r\n\x1a\n", rel
        dst = sym_base + rel
        assert dst in entries, f"Expected baseline symbol {dst}"
        replace_content(entries, dst, raw)
        touched.add(dst)

    # 4. Install Symbols27/ compact 4-bit alpha atlas (index.json + glyphs27.a4)
    sym27_dir = glyphs_out / "Symbols27"
    assert (sym27_dir / "index.json").is_file(), f"Missing rendered Symbols27/index.json: {sym27_dir}"
    touched |= ensure_dir(entries, sym27_base.rstrip("/"))
    for fp in sorted(sym27_dir.iterdir()):
        if fp.is_file():
            touched |= put_file(entries, sym27_base + fp.name, fp.read_bytes(), mode=0o644)

    return touched, removed


def main():
    core_reports = json.loads((ROOT / "build/core-signing.json").read_text(encoding="utf-8"))
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)

    for arch, prefix, digest in BASELINES:
        baseline = (ROOT / f"Vendor/baseline-{arch}.deb").read_bytes()
        assert hashlib.sha256(baseline).hexdigest() == digest, f"Wrong {arch} baseline"
        members = deb_members(baseline)
        control_names = [name for name in members if name.startswith("control.tar")]
        data_names = [name for name in members if name.startswith("data.tar")]
        assert len(control_names) == len(data_names) == 1
        control, raw_data = archive(members[control_names[0]]), archive(members[data_names[0]])

        prepared_by_new_name = {}
        for row in core_reports:
            if row["arch"] != arch:
                continue
            blob = (ROOT / "build" / row["file"]).read_bytes()
            assert hashlib.sha256(blob).hexdigest() == row["signed_sha256"], row["file"]
            assert row["macos_codesign_strict"] is True
            prepared_by_new_name[row["new_name"]] = blob

        data = transform_baseline_to_c27_zh(raw_data, prepared_by_new_name)

        folder = prefix + "Library/MobileSubstrate/DynamicLibraries/"
        companion_bytes = (ROOT / f"build/C27ConnectivityFive-{arch}.dylib").read_bytes()
        assert companion_bytes, f"Missing signed C27ConnectivityFive-{arch}.dylib"
        target = folder + "C27ConnectivityFive.dylib"
        old_power = {folder + "C27PowerMenu.dylib", folder + "C27PowerMenu.plist"}
        if arch == "arm64e":
            old_power.add(folder + "C27PowerMenu.dylib.roothidepatch")
        assert target not in data and not old_power.intersection(data), "Sanitized inputs contain obsolete providers"
        cinfo = tarfile.TarInfo(target)
        cinfo.mode = 0o755
        cinfo.uid = cinfo.gid = 0
        cinfo.uname, cinfo.gname = "root", "wheel"
        cinfo.size = len(companion_bytes)
        data[target] = (cinfo, companion_bytes)

        install_power_helper(data, prefix, (ROOT / f"build/C27PowerHelper-{arch}").read_bytes())

        for filename, source, mode in (
            ("C27FourSettings.dylib", ROOT / f"build/C27FourSettings-{arch}.dylib", 0o755),
            ("C27FourSettings.plist", ROOT / "Settings/C27FourSettings.plist", 0o644),
        ):
            name = folder + filename
            assert name not in data
            content = source.read_bytes()
            info = tarfile.TarInfo(name)
            info.uid = info.gid = 0
            info.uname, info.gname = "root", "wheel"
            info.mode, info.size = mode, len(content)
            data[name] = (info, content)

        for directory in (prefix + "usr/share/doc", prefix + "usr/share/doc/" + PACKAGE_ID):
            if directory in data:
                assert data[directory][0].isdir()
                continue
            info = tarfile.TarInfo(directory)
            info.type, info.mode = tarfile.DIRTYPE, 0o755
            info.uname, info.gname = "root", "wheel"
            data[directory] = (info, None)
        for filename in ("GlassPlatter-LICENSE", "GlassPlatter-NOTICE"):
            name = prefix + "usr/share/doc/" + PACKAGE_ID + "/" + filename
            assert name not in data
            content = (ROOT / filename).read_bytes()
            info = tarfile.TarInfo(name)
            info.mode, info.size = 0o644, len(content)
            info.uname, info.gname = "root", "wheel"
            data[name] = (info, content)

        for recipe_name in ("c27LightBackdrop.materialrecipe", "c27DarkBackdrop.materialrecipe"):
            backdrop_recipe = prefix + "Library/Application Support/ControlCenter27/Materials.bundle/" + recipe_name
            assert backdrop_recipe not in data, f"Unexpected preexisting {recipe_name}"
            backdrop_plist = plistlib.loads((ROOT / "Resources" / recipe_name).read_bytes())
            assert "tinting" not in backdrop_plist.get("baseMaterial", {}), f"No tinting overlay in {recipe_name}"
            backdrop_bytes = plistlib.dumps(backdrop_plist, fmt=plistlib.FMT_BINARY)
            backdrop_info = tarfile.TarInfo(backdrop_recipe)
            backdrop_info.mode, backdrop_info.size = 0o644, len(backdrop_bytes)
            backdrop_info.uid = backdrop_info.gid = 0
            backdrop_info.uname, backdrop_info.gname = "root", "wheel"
            data[backdrop_recipe] = (backdrop_info, backdrop_bytes)

        ios27_touched, _ = overlay_ios27_assets(data, prefix)
        optimize_unpinned_pngs(data, ios27_touched)

        # Final payload audits: zero C18 anywhere, Chinese-only locales, zero eps/ai, zero Sileo icons.
        for name, (info, content) in data.items():
            assert not FORBIDDEN_C18_RE.search(name.encode("utf-8")), f"Forbidden C18 path: {name}"
            assert not is_non_chinese_lproj(name), f"Non-Chinese lproj leaked: {name}"
            if info.isfile() and content:
                if is_macho(content):
                    head = content[:4]
                    if head == b"\xcf\xfa\xed\xfe":
                        slices = [content]
                    else:
                        endian = ">" if head == b"\xca\xfe\xba\xbe" else "<"
                        nfat = struct.unpack_from(endian + "I", content, 4)[0]
                        slices = []
                        for si in range(nfat):
                            _, _, off, sz, _ = struct.unpack_from(endian + "IIIII", content, 8 + si * 20)
                            slices.append(content[off:off + sz])
                    for sl in slices:
                        ncmds = struct.unpack_from("<I", sl, 16)[0]
                        pos, cs_off = 32, len(sl)
                        for _ in range(ncmds):
                            cmd, cmdsize = struct.unpack_from("<II", sl, pos)
                            if cmd == 0x1D:
                                cs_off = struct.unpack_from("<I", sl, pos + 8)[0]
                            pos += cmdsize
                        assert not FORBIDDEN_C18_RE.findall(sl[:cs_off]), f"Forbidden C18 in Mach-O {name}"
                else:
                    assert not FORBIDDEN_C18_RE.findall(content), f"Forbidden C18 in file {name}"

        from retained_modules import verify_retained_entries
        verify_retained_entries(data, prefix)
        from test_settings import verify_settings_entries
        verify_settings_entries(data, prefix, require_adapter=True)

        old_control = control["control"][1]
        fields = dict(line.split(b":", 1) for line in old_control.splitlines()
                      if b":" in line and not line.startswith((b" ", b"\t")))
        assert fields[b"Architecture"].strip() == f"iphoneos-{arch}".encode()
        installed_size = (sum(len(content) for _, content in data.values()
                              if content is not None) + 1023) // 1024
        new_control, count = re.subn(br"(?m)^Installed-Size:[^\r\n]*",
                                     f"Installed-Size: {installed_size}".encode(), old_control)
        assert count == 1, "Expected exactly one Installed-Size field"
        for key, value in (
            ("Package", PACKAGE_ID),
            ("Name", PACKAGE_NAME),
            ("Description", PACKAGE_DESCRIPTION),
            ("Author", "Ning"),
            ("Maintainer", "Ning"),
        ):
            new_control, n = re.subn(rb"(?m)^" + key.encode() + rb":[^\r\n]*",
                                     (key + ": " + value).encode(), new_control)
            assert n == 1, key
        for key in ("Conflicts", "Replaces"):
            existing = fields.get(key.encode(), b"").decode().strip()
            values = [v.strip() for v in existing.split(",") if v.strip()]
            for cid in CONFLICT_PACKAGE_IDS:
                if cid not in values:
                    values.append(cid)
            line = (key + ": " + ", ".join(values)).encode()
            if key.encode() in fields:
                new_control, n = re.subn(rb"(?m)^" + key.encode() + rb":[^\r\n]*", line, new_control)
                assert n == 1
            else:
                new_control = new_control.rstrip(b"\n") + b"\n" + line + b"\n"
        # Drop any Provides field referencing legacy package IDs
        new_control = re.sub(rb"(?m)^Provides:[^\r\n]*\r?\n?", b"", new_control)
        from sileo_icon import remove_icon_field, verify as verify_sileo_icon
        new_control = remove_icon_field(new_control)
        verify_sileo_icon(data, prefix, new_control)
        replace_content(control, "control", new_control)
        postinst_info = tarfile.TarInfo("postinst")
        postinst_info.mode = 0o755
        postinst_info.uid = postinst_info.gid = 0
        postinst_info.uname, postinst_info.gname = "root", "wheel"
        postinst_info.size = len(POSTINST_SCRIPT)
        control["postinst"] = (postinst_info, POSTINST_SCRIPT)
        out = dist / f"{PACKAGE_ID}_{VERSION}_iphoneos-{arch}.deb"
        write_deb(out, serialize_release_control(control), compress_data(serialize(data)))
        print(out.relative_to(ROOT), out.stat().st_size, hashlib.sha256(out.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
