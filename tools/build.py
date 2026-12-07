#!/usr/bin/env python3
"""Native macOS Xcode build, precompiled metallib embedding, Apple strict signing, and dual-arch USTAR .deb packaging."""
from pathlib import Path
import argparse
import gzip
import hashlib
import io
import json
import shutil
import struct
import subprocess
import sys
import tarfile

P = Path(__file__).resolve().parents[1]


def run(args):
    print("+", " ".join(map(str, args)), flush=True)
    subprocess.run(list(map(str, args)), check=True, cwd=P)


def sdkpath():
    return subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()


def compile_metallib(out_dir: Path) -> Path:
    air = out_dir / "CC27GlassShader.air"
    mlib = out_dir / "CC27GlassShader.metallib"
    run([
        "xcrun", "-sdk", "iphoneos", "metal",
        "-mios-version-min=15.0",
        "-O2",
        "-c", str(P / "backboard/CC27GlassShader.metal"),
        "-o", str(air),
    ])
    run(["xcrun", "-sdk", "iphoneos", "metallib", str(air), "-o", str(mlib)])
    raw = mlib.read_bytes()
    inc = out_dir / "CC27GlassMetallib.inc"
    lines = [
        "#pragma once",
        "#include <stddef.h>",
        f"static const size_t kCC27MetallibSize = {len(raw)};",
        "static const unsigned char kCC27MetallibBytes[] = {",
    ]
    for i in range(0, len(raw), 16):
        chunk = raw[i:i + 16]
        lines.append("    " + ", ".join(f"0x{b:02x}" for b in chunk) + ",")
    lines.append("};")
    inc.write_text("\n".join(lines) + "\n")
    print(f"Precompiled CC27GlassShader.metallib: {len(raw)} bytes", flush=True)
    return out_dir


def verify_macho(f: Path, arch: str):
    data = f.read_bytes()
    assert struct.unpack_from("<I", data)[0] == 0xfeedfacf, (str(f), "not thin Mach-O")
    cpu, sub = struct.unpack_from("<II", data, 4)
    assert cpu == 0x100000c and sub == (0x80000002 if arch == "arm64e" else 0), (str(f), hex(cpu), hex(sub))
    run(["codesign", "--verify", "--strict", "--all-architectures", str(f)])


def packed_tar(entries):
    entries = list(entries)
    directories = {"."}
    for name, _, _ in entries:
        path = Path(name)
        assert not path.is_absolute() and ".." not in path.parts, name
        directories.update(str(x) for x in path.parents)
    b = io.BytesIO()
    with tarfile.open(fileobj=b, mode="w", format=tarfile.USTAR_FORMAT) as t:
        for name in sorted(directories, key=lambda x: (len(Path(x).parts), x)):
            x = tarfile.TarInfo("./" if name == "." else "./" + name + "/")
            x.type = tarfile.DIRTYPE
            x.uid = x.gid = 0
            x.mtime = 0
            x.uname = x.gname = "root"
            x.mode = 0o755
            t.addfile(x)
        for name, data, mode in entries:
            x = tarfile.TarInfo("./" + name)
            x.uid = x.gid = 0
            x.mtime = 0
            x.uname = x.gname = "root"
            x.mode = mode
            x.size = len(data)
            t.addfile(x, io.BytesIO(data))
    return gzip.compress(b.getvalue(), mtime=0)


def make_deb(stage: Path, out: Path, arch: str, check_macho: bool = True):
    files = sorted(x for x in stage.rglob("*") if x.is_file())
    ctl_lines = []
    for line in (P / "control").read_text().splitlines():
        if line.startswith("Architecture: "):
            ctl_lines.append("Architecture: iphoneos-" + arch)
        else:
            ctl_lines.append(line)
    ctl = "\n".join(ctl_lines) + "\n"
    ctl += "Installed-Size: " + str((sum(x.stat().st_size for x in files) + 1023) // 1024) + "\n"
    parts = [
        ("debian-binary", b"2.0\n"),
        ("control.tar.gz", packed_tar([("control", ctl.encode("utf-8"), 0o644)])),
        (
            "data.tar.gz",
            packed_tar(
                [
                    (
                        str(f.relative_to(stage)),
                        f.read_bytes(),
                        0o755 if (f.suffix == ".dylib" or f.name == "CC27Prefs") else 0o644,
                    )
                    for f in files
                ]
            ),
        ),
    ]
    b = bytearray(b"!<arch>\n")
    for name, data in parts:
        b += f'{name + "/":<16}{0:<12}{0:<6}{0:<6}{"100644":<8}{len(data):<10}`\n'.encode("ascii") + data
        if len(data) % 2:
            b += b"\n"
    out.write_bytes(b)
    sys.path.insert(0, str(P / "tools"))
    from verify import verify_deb
    verify_deb(out, arch, check_macho=check_macho)


def stage_tree(stage: Path, arch: str, products: dict):
    if stage.exists():
        shutil.rmtree(stage)
    root = stage / ("var/jb" if arch == "arm64" else "")
    dyn = root / "Library/MobileSubstrate/DynamicLibraries"
    prefs = root / "Library/PreferenceBundles/CC27Prefs.bundle"
    entry = root / "Library/PreferenceLoader/Preferences"
    assets = root / "Library/Application Support/iOS27ControlCenter/CC27Assets.bundle"
    docs = root / "usr/share/doc/com.ning.ios27controlcenter"
    for d in [dyn, prefs, entry, assets, docs]:
        d.mkdir(parents=True, exist_ok=True)

    shutil.copyfile(products["CC27Backboard"], dyn / "CC27Backboard.dylib")
    shutil.copyfile(P / "packaging/CC27Backboard.plist", dyn / "CC27Backboard.plist")
    shutil.copyfile(products["CC27SpringBoard"], dyn / "CC27SpringBoard.dylib")
    shutil.copyfile(P / "packaging/CC27SpringBoard.plist", dyn / "CC27SpringBoard.plist")
    shutil.copyfile(products["CC27Prefs"], prefs / "CC27Prefs")
    shutil.copyfile(P / "prefs/Info.plist", prefs / "Info.plist")
    shutil.copyfile(P / "prefs/Root.plist", prefs / "Root.plist")
    shutil.copyfile(P / "packaging/CC27PrefsEntry.plist", entry / "CC27PrefsEntry.plist")
    shutil.copyfile(P / "README.md", docs / "README.md")

    src_assets = P / "resources/CC27Assets.bundle"
    for f in sorted(src_assets.rglob("*")):
        if f.is_file():
            dst = assets / f.relative_to(src_assets)
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(f, dst)


def build(arch: str, sdk: str, metal_inc_dir: Path):
    out = P / "build" / arch
    out.mkdir(parents=True, exist_ok=True)
    common = [
        "xcrun", "--sdk", "iphoneos", "clang++",
        "-target", arch + "-apple-ios15.0",
        "-isysroot", sdk,
        "-std=c++17", "-fobjc-arc", "-fblocks", "-fvisibility=hidden",
        "-O2", "-Werror", "-Wall", "-Wextra", "-Wno-deprecated-declarations",
    ]
    targets = [
        (
            "CC27Backboard",
            sorted(P.glob("backboard/*.mm")),
            ["Foundation", "CoreFoundation", "QuartzCore", "Metal"],
            "-dynamiclib",
            "@rpath/CC27Backboard.dylib",
            ["-DCC27_HAS_PRECOMPILED_METALLIB=1", "-I" + str(metal_inc_dir)],
        ),
        (
            "CC27SpringBoard",
            sorted(P.glob("frontend/*.mm")),
            ["Foundation", "UIKit", "CoreFoundation", "CoreGraphics", "QuartzCore"],
            "-dynamiclib",
            "@rpath/CC27SpringBoard.dylib",
            [],
        ),
        (
            "CC27Prefs",
            [P / "prefs/CC27PrefsController.mm"],
            ["Foundation", "UIKit", "CoreFoundation"],
            "-bundle",
            None,
            [],
        ),
    ]
    products = {}
    for name, sources, frameworks, kind, install_name, extra in targets:
        f = out / (name + (".dylib" if kind == "-dynamiclib" else ""))
        cmd = common + extra + [kind, *sources]
        for fw in frameworks:
            cmd += ["-framework", fw]
        if kind == "-dynamiclib":
            cmd += ["-Wl,-install_name," + install_name]
        else:
            cmd += ["-Wl,-undefined,dynamic_lookup"]
        run(cmd + ["-o", f])
        run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(f)])
        verify_macho(f, arch)
        products[name] = f

    stage = out / "stage"
    stage_tree(stage, arch, products)

    dist = P / "dist"
    dist.mkdir(exist_ok=True)
    version = next(
        line.split(": ", 1)[1]
        for line in (P / "control").read_text().splitlines()
        if line.startswith("Version: ")
    )
    deb = dist / f"com.ning.ios27controlcenter_{version}_iphoneos-{arch}.deb"
    make_deb(stage, deb, arch, check_macho=True)
    return {
        "file": deb.name,
        "size": deb.stat().st_size,
        "sha256": hashlib.sha256(deb.read_bytes()).hexdigest(),
        "arch": arch,
    }


if __name__ == "__main__":
    a = argparse.ArgumentParser()
    a.add_argument("--arch", choices=["both", "arm64", "arm64e"], default="both")
    args = a.parse_args()
    if sys.platform != "darwin":
        raise SystemExit("Requires macOS + Xcode; never substitute Linux arm64e binaries.")
    metal_dir = P / "build/metal"
    metal_dir.mkdir(parents=True, exist_ok=True)
    compile_metallib(metal_dir)
    sdk = sdkpath()
    archs = ["arm64", "arm64e"] if args.arch == "both" else [args.arch]
    result = [build(arch, sdk, metal_dir) for arch in archs]
    (P / "dist/build-receipt.json").write_text(json.dumps(result, indent=2) + "\n")
    (P / "dist/SHA256SUMS").write_text("".join(x["sha256"] + "  " + x["file"] + "\n" for x in result))
    print(json.dumps(result, indent=2))
