#!/usr/bin/env python3
"""Comprehensive static contract, C99 forward-declaration, XML plist, C++ unit, and packaging checks."""
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def check_plists():
    plists = sorted(ROOT.rglob("*.plist"))
    assert len(plists) >= 5, f"Too few plists: {len(plists)}"
    for p in plists:
        if any(part in ("build", "dist", "evidence") for part in p.parts):
            continue
        data = plistlib.loads(p.read_bytes())
        assert isinstance(data, dict), f"Expected dict plist: {p}"
    # Verify every PSSliderCell in prefs/Root.plist has an immediately preceding PSStaticTextCell
    root_plist = plistlib.loads((ROOT / "prefs/Root.plist").read_bytes())
    items = root_plist["items"]
    slider_count = 0
    for idx, item in enumerate(items):
        if item.get("cell") == "PSSliderCell":
            slider_count += 1
            assert idx > 0 and items[idx - 1].get("cell") == "PSStaticTextCell", (
                f"PSSliderCell '{item.get('key')}' missing preceding PSStaticTextCell title"
            )
            assert items[idx - 1].get("label"), f"Empty slider title before '{item.get('key')}'"
    assert slider_count == 5, f"Expected 5 sliders, found {slider_count}"
    print(f"OK: {len(plists)} XML plists valid; all {slider_count} sliders have preceding PSStaticTextCell titles")


def check_shader_sync():
    subprocess.run([sys.executable, str(ROOT / "tools/gen_shader_inc.py"), "--check"], check=True)


def check_static_contracts():
    src_files = sorted(ROOT.glob("backboard/*.mm")) + sorted(ROOT.glob("frontend/*.mm")) + sorted(ROOT.glob("prefs/*.mm"))
    assert len(src_files) >= 9
    forbidden = [
        ("NSOperationQueue.mainQueue", "Synchronous mainQueue notification observer risks 0x8badf00d deadlock"),
        ("CADisplayLink", "No CADisplayLink polling allowed; use event-driven CoreAnimation"),
        ("C18Glass", "Cross-project leak from CC18"),
        ("LGEGlass", "Cross-project leak from LiquidGlassEngine"),
        ("GFFolder", "Cross-project leak from LiquidFolder"),
    ]
    for f in src_files:
        txt = f.read_text()
        for tok, reason in forbidden:
            assert tok not in txt, f"Forbidden token '{tok}' in {f.relative_to(ROOT)}: {reason}"

        # C99 forward-declaration audit for static C/C++ functions
        lines = txt.splitlines()
        decl_lines = {}
        def_lines = {}
        sig_re = re.compile(r'^\s*static\s+(?:inline\s+)?[A-Za-z_][\w\s\*<>:]*?\b([A-Za-z_]\w*)\s*\([^;]*\)\s*(?:const\s*)?(;|\{)')
        for idx, line in enumerate(lines, 1):
            m = sig_re.match(line)
            if not m:
                continue
            name, endch = m.group(1), m.group(2)
            if name in ("if", "for", "while", "switch", "return"):
                continue
            if endch == ";":
                decl_lines.setdefault(name, idx)
            elif endch == "{":
                def_lines.setdefault(name, idx)
        for name, def_ln in def_lines.items():
            # Check earliest call outside comments/decl
            call_re = re.compile(r'\b' + re.escape(name) + r'\s*\(')
            first_use = None
            for idx, line in enumerate(lines, 1):
                if idx >= def_ln:
                    break
                if idx == decl_lines.get(name):
                    continue
                stripped = line.strip()
                if stripped.startswith("//") or stripped.startswith("static "):
                    continue
                if call_re.search(line):
                    first_use = idx
                    break
            if first_use is not None and (name not in decl_lines or decl_lines[name] > first_use):
                raise AssertionError(
                    f"Missing forward declaration in {f.relative_to(ROOT)}: '{name}' called at line {first_use} before definition at line {def_ln}"
                )

    # Check author/maintainer/package/depends and version parity
    ctl = (ROOT / "control").read_text()
    assert "Author: Ning\n" in ctl
    assert "Maintainer: Ning\n" in ctl
    assert "Name: iOS27控制中心\n" in ctl
    assert "Depends: mobilesubstrate, preferenceloader\n" in ctl
    ver_m = re.search(r'^Version:\s*(\S+)', ctl, re.M)
    assert ver_m, "Missing Version in control"
    version = ver_m.group(1)
    assert f'#define CC27_VERSION_STRING        "{version}"' in (ROOT / "common/CC27Protocol.h").read_text()
    prefs_info = plistlib.loads((ROOT / "prefs/Info.plist").read_bytes())
    assert prefs_info.get("CFBundleShortVersionString") == version
    assert prefs_info.get("CFBundleVersion") == version

    # Regression guards for v0.1.0 device bugs:
    # 1. Preferences crash (ivar shadow + specifierForID recursion)
    prefs_src = (ROOT / "prefs/CC27PrefsController.mm").read_text()
    assert "NSArray *_specifiers;" not in prefs_src, "Do not shadow PSListController._specifiers ivar"
    assert "specifierForID:" not in prefs_src, "Do not call specifierForID: inside specifiers (infinite recursion)"
    # 2. Cross-size shared backdrop groupName (caused src=[229,504]/dst=[171,171] flicker)
    for f in sorted(ROOT.glob("frontend/*.mm")) + sorted(ROOT.glob("frontend/*.h")):
        ftxt = f.read_text()
        assert "CC27Grid.L0" not in ftxt and "kCC27GridSharedBackdropGroupName" not in ftxt, (
            f"Shared cross-size backdrop groupName forbidden in {f.relative_to(ROOT)}"
        )
    print(f"OK: {len(src_files)} translation units passed C99 forward-decl, version ({version}) & anti-regression audits")


def check_cpp_unit_tests():
    with tempfile.TemporaryDirectory(prefix="cc27-unit-") as tmp:
        exe = Path(tmp) / "test_protocol_and_layout"
        subprocess.run([
            "clang++", "-std=c++17", "-O2", "-Wall", "-Wextra", "-Werror", "-pthread",
            str(ROOT / "tests/test_protocol_and_layout.cpp"),
            "-o", str(exe),
        ], check=True)
        subprocess.run([str(exe)], check=True)


def check_packaging_roundtrip():
    sys.path.insert(0, str(ROOT / "tools"))
    import build as build_mod
    with tempfile.TemporaryDirectory(prefix="cc27-pkg-") as tmp:
        tmp_p = Path(tmp)
        dummy_products = {}
        for name in ("CC27Backboard", "CC27SpringBoard", "CC27Prefs"):
            fp = tmp_p / name
            fp.write_bytes(b"\xcf\xfa\xed\xfe" + b"\x00" * 60)
            dummy_products[name] = fp
        for arch in ("arm64", "arm64e"):
            stage = tmp_p / f"stage-{arch}"
            deb = tmp_p / f"test-{arch}.deb"
            build_mod.stage_tree(stage, arch, dummy_products)
            build_mod.make_deb(stage, deb, arch, check_macho=False)
    print("OK: Dual-arch USTAR .deb packaging roundtrip passed (arm64 rootless & arm64e RootHide)")


def main() -> int:
    check_plists()
    check_shader_sync()
    check_static_contracts()
    check_cpp_unit_tests()
    check_packaging_roundtrip()
    print("ALL_CC27_CHECKS_PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
