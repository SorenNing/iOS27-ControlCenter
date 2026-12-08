#!/usr/bin/env python3
"""Static audit, forward-declaration gate, plist validation, C++17 grid fuzz test, and mock dual-arch packaging check."""
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

P = Path(__file__).resolve().parents[1]


def check_no_glass_or_backboard():
    assert not (P / "backboard").exists(), "backboard/ must be removed (zero glass, zero backboardd)"
    for f in P.rglob("*"):
        if ".git" in f.parts:
            continue
        assert "Backboard" not in f.name and "GlassShader" not in f.name and "GlassSurface" not in f.name, f"Legacy glass file left behind: {f}"
    print("OK zero-glass & zero-backboardd architecture verified")


def check_metadata_and_plists():
    ctl = (P / "control").read_text()
    assert "Version: 1.0.2" in ctl
    assert "Author: Ning" in ctl and "Maintainer: Ning" in ctl
    assert "CC27_VERSION_STRING        \"1.0.2\"" in (P / "common/CC27Metrics.h").read_text()

    info = plistlib.loads((P / "prefs/Info.plist").read_bytes())
    assert info["CFBundleShortVersionString"] == "1.0.2" and info["CFBundleVersion"] == "1.0.2"

    root = plistlib.loads((P / "prefs/Root.plist").read_bytes())
    assert any("1.0.2" in str(it.get("footerText", "")) for it in root["items"])

    for pl in sorted(P.glob("packaging/*.plist")) + [P / "prefs/Info.plist", P / "prefs/Root.plist"]:
        plistlib.loads(pl.read_bytes())

    sb_filter = plistlib.loads((P / "packaging/CC27SpringBoard.plist").read_bytes())
    assert sb_filter["Filter"]["Bundles"] == ["com.apple.springboard"]

    # Guard against PSListController._specifiers shadowing / specifierForID: recursion
    prefs_src = (P / "prefs/CC27PrefsController.mm").read_text()
    assert not re.search(r"NSArray\s*\*?\s*_specifiers\s*;", prefs_src), "Do not shadow PSListController._specifiers"
    assert "specifierForID:" not in prefs_src, "Avoid specifierForID: inside specifiers"

    # Guard against UIViewControllerHierarchyInconsistency Safe Mode crash during native module adoption
    host_src = (P / "frontend/CC27ModuleHost.mm").read_text()
    for token in (
        "CC27CollectRootViewControllersInSubtree",
        "CC27TransferVCsAndAttachView",
        "willMoveToParentViewController:nil",
        "removeFromParentViewController",
        "addChildViewController:",
        "didMoveToParentViewController:",
        "originalSuperviewByModuleId",
        "returnAllAdoptedModulesToCollection",
        "syncAllAdoptedModuleFrames",
        "attachCollectionController:",
    ):
        assert token in host_src, f"Missing UIKit containment guard {token} in CC27ModuleHost.mm"

    hook_src = (P / "frontend/CC27HookEntry.mm").read_text()
    assert "returnAllAdoptedModulesToCollection" in hook_src
    assert "CC27HookCollectionViewDidLayout" in hook_src
    assert "CC27HookOverlayBeginPresentation" in hook_src
    assert "![shell.view isDescendantOfView:nativeScroll]" in hook_src
    assert "UIView *hostRoot = overlayVC.view;" in hook_src
    assert 'valueForKey:@"_containerView"' not in hook_src, "Never mount shell inside _containerView (child of hidden _scrollView)"

    shell_src = (P / "frontend/CC27ShellViewController.mm").read_text()
    assert "shouldAutomaticallyForwardAppearanceMethods" in shell_src

    print("OK metadata, version consistency (1.0.2), plists, prefs, UIKit containment & overlay-mount gates")


def check_static_forward_declarations():
    # Hard rule: every static function defined after its first call must have an earlier forward declaration
    fn_def_re = re.compile(r"^\s*static\s+(?!const\b|constexpr\b|BOOL\s+g|void\s*\(\*|CGRect\s*\(\*|id\s+s|dispatch_once_t|NSDictionary|NSBundle|NSArray)[^\n;=]*?\b([A-Za-z_][A-Za-z0-9_]*)\s*\([^;]*\)\s*\{", re.MULTILINE)
    checked = 0
    for src in sorted(P.glob("frontend/*.mm")) + sorted(P.glob("prefs/*.mm")):
        text = src.read_text()
        lines = text.splitlines()
        for m in fn_def_re.finditer(text):
            name = m.group(1)
            if name in ("if", "for", "while", "switch", "catch"):
                continue
            def_line = text[:m.start()].count("\n") + 1
            def_pos = m.start()
            prefix = text[:def_pos]
            proto_re = re.compile(rf"(?m)^\s*static\b[^;{{}}]*\b{re.escape(name)}\s*\([^;{{}}]*\)\s*;", re.DOTALL)
            if proto_re.search(prefix):
                checked += 1
                continue
            call_re = re.compile(rf"\b{re.escape(name)}\s*\(")
            first_call = None
            for idx, line in enumerate(lines[:def_line - 1], 1):
                if call_re.search(line) and not line.lstrip().startswith("//"):
                    first_call = idx
                    break
            if first_call is not None:
                raise SystemExit(f"Missing forward declaration for static function {name} in {src.name} (called line {first_call}, defined line {def_line})")
            checked += 1
    print(f"OK static forward declarations verified ({checked} functions)")


def run_cpp_grid_tests():
    cxx = shutil.which("clang++") or shutil.which("g++")
    assert cxx, "Need clang++ or g++ for C++ grid engine unit tests"
    with tempfile.TemporaryDirectory() as td:
        bin_path = Path(td) / "test_grid_engine"
        subprocess.run(
            [cxx, "-std=c++17", "-O2", "-Wall", "-Wextra", "-Werror",
             str(P / "common/CC27GridModel.cpp"), str(P / "tests/test_grid_engine.cpp"),
             "-o", str(bin_path)],
            check=True, cwd=P,
        )
        out = subprocess.check_output([str(bin_path)], text=True, cwd=P)
        print(out.strip())
        assert "ALL_CC27_GRID_TESTS_PASSED" in out


def run_mock_packaging_roundtrip():
    sys.path.insert(0, str(P / "tools"))
    from build import stage_tree, make_deb
    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        dummy_sb = td_path / "CC27SpringBoard.dylib"
        dummy_pr = td_path / "CC27Prefs"
        dummy_sb.write_bytes(b"MOCK_SB")
        dummy_pr.write_bytes(b"MOCK_PR")
        products = {"CC27SpringBoard": dummy_sb, "CC27Prefs": dummy_pr}
        for arch in ["arm64", "arm64e"]:
            stage = td_path / f"stage_{arch}"
            deb = td_path / f"test_{arch}.deb"
            stage_tree(stage, arch, products)
            make_deb(stage, deb, arch, check_macho=False)
    print("OK dual-arch USTAR packaging roundtrip verified")


def main():
    check_no_glass_or_backboard()
    check_metadata_and_plists()
    check_static_forward_declarations()
    run_cpp_grid_tests()
    run_mock_packaging_roundtrip()
    print("ALL_CC27_CHECKS_PASSED")


if __name__ == "__main__":
    main()
