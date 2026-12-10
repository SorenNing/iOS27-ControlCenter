#!/usr/bin/env python3
"""Verify iOS 27.3 (24C5058a) assets, decoded XML SVG glyph pack, and C27Symbols27 runtime guards."""
import hashlib
import json
import plistlib
import re
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PKG27 = ROOT / "Resources/Packages27"
MAT27 = ROOT / "Resources/Materials27"
GLY27 = ROOT / "Resources/Glyphs27"


def check_packages27():
    manifest = json.loads((PKG27 / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["source_firmware"] == "iPhone16,2_27.3_24C5058a"
    pkgs = manifest["packages"]
    assert len(pkgs) == 15, f"Expected 15 27.3 .ca packages, got {len(pkgs)}"
    for name, meta in pkgs.items():
        pkg_dir = PKG27 / name
        assert pkg_dir.is_dir(), name
        for rel, expected_sha in meta["files"].items():
            fp = pkg_dir / rel
            assert fp.is_file(), fp
            raw = fp.read_bytes()
            assert hashlib.sha256(raw).hexdigest() == expected_sha, fp
            if rel.endswith(".caml"):
                txt = raw.decode("utf-8")
                assert "inputBackdropAware" not in txt, fp
                assert "vibrantColorMatrix" not in txt, fp
    return len(pkgs)


def check_materials27():
    checked = 0
    for fn in ("moduleFill.visualstyleset", "moduleStroke.visualstyleset"):
        fp = MAT27 / fn
        assert fp.is_file(), fp
        raw = fp.read_bytes()
        assert raw.startswith(b"bplist00"), fp
        obj = plistlib.loads(raw)
        assert isinstance(obj, dict) and obj.get("styles")
        assert "inputBackdropAware" not in json.dumps(obj)
        checked += 1
    return checked


def check_glyphs27():
    manifest = json.loads((GLY27 / "symbols_manifest.json").read_text(encoding="utf-8"))
    assert manifest["source_firmware"] == "iPhone16,2_27.3_24C5058a"
    assert manifest.get("format") == "xml-svg-v1"
    assert manifest["missing"] == [], f"Unexpected missing symbols: {manifest['missing']}"
    assert manifest["total_symbols"] >= 360
    pack_path = GLY27 / manifest["pack_file"]
    pack = pack_path.read_bytes()
    assert len(pack) == manifest["pack_size"]
    assert hashlib.sha256(pack).hexdigest() == manifest["pack_sha256"]

    symbols = manifest["symbols"]
    assert len(symbols) == manifest["total_symbols"]
    svg_count = 0
    for sym, entry in symbols.items():
        assert "regular" in entry, f"{sym} missing regular weight"
        for wt_name, wt_meta in entry.items():
            assert "all" in wt_meta, (sym, wt_name)
            for layer_name, rec in wt_meta.items():
                off, length = rec["off"], rec["len"]
                assert length > 0 and off + length <= len(pack), (sym, wt_name, layer_name)
                xml_bytes = pack[off:off + length]
                assert xml_bytes.startswith(b"<?xml") and b"<svg " in xml_bytes, (sym, wt_name, layer_name)
                ET.fromstring(xml_bytes)
                svg_count += 1
    assert svg_count == manifest["total_svg_docs"]

    specs = json.loads((GLY27 / "baseline_symbols_spec.json").read_text(encoding="utf-8"))
    assert len(specs) == 65, f"Expected 65 baseline symbol specs, got {len(specs)}"
    for item in specs:
        sym = item["symbol"]
        assert sym in symbols, f"Spec symbol missing from pack: {sym}"
        wt_key = "black" if item["weight"] >= 6 and "black" in symbols[sym] else "regular"
        layer_key = {0: "all", 1: "primary", 2: "secondary"}[item["layer_mode"]]
        assert layer_key in symbols[sym][wt_key], f"Missing {layer_key} SVG for {item['rel_path']}"
    for alias, target in manifest["aliases"].items():
        assert target in symbols, f"Alias {alias} -> {target} missing from pack"
    return len(symbols), len(specs)


def check_runtime_hooks():
    src = (ROOT / "C27Symbols27.m").read_text(encoding="utf-8")
    exp = (ROOT / "C27IOS27Experience.m").read_text(encoding="utf-8")
    tweak = (ROOT / "Tweak.m").read_text(encoding="utf-8")
    assert "static BOOL gSymbols27Installed = NO;" in src
    assert "if (gSymbols27Installed) return;" in src
    assert "static _Thread_local BOOL gInSymbols27 = NO;" in src
    assert "UIImageRenderingModeAlwaysOriginal" in src
    assert "imageByApplyingSymbolConfiguration:" in src
    assert "imageWithRenderingMode:" in src
    assert "imageWithTintColor:" in src
    assert "imageWithTintColor:renderingMode:" in src
    assert "setPreferredSymbolConfiguration:" in src
    assert "setConfiguration:" in src
    assert "isSymbolImage" in src
    assert "C27Symbols27OnImageAdd" in src
    assert "_dyld_register_func_for_add_image" in src
    assert "C27Symbols27AddrInCC27" in src
    assert "gSym27PtrTable" in src
    assert "C27Symbols27MaybeTagged" in src
    assert "C27Symbols27ParseConfig" in src
    assert "usedDefaultUnconfiguredMetrics" in src
    assert "C27HookBtnModSetGlyphImage" in src
    assert "C27Symbols27InstallButtonGlyphGuard" in src
    assert "UIGraphicsImageRendererFormatRangeStandard" in src
    assert "HearingAidsModule27.bundle" in src
    assert "gSym27AlphaPack" in src
    assert "NSDataReadingMappedIfSafe" in src
    assert "C27Symbols27Install();" in tweak
    assert "C27IOS27ExperienceInstall();" in tweak
    assert "C27Symbols27InstallButtonGlyphGuard();" in exp
    exp_code = re.sub(r"//[^\n]*", "", exp)
    for forbidden in (
        "C27ExpStyleSelectedBackground",
        "C27ExpStyleGalleryCard",
        "C27ExpEnsureGlassBacking",
        "UIVisualEffectView",
        "UIBlurEffect",
        "CATransform3DScale",
        "CGAffineTransformMakeScale",
        "CASpringAnimation",
        "SBFFluidBehaviorSettings",
        "C27Exp27StretchState",
        "C27ExpEvalStretch27",
        "C27ExpApplyScrollWave",
        "C27ExpSettleScrollWave",
        "C27ExpTriggerPresentBounce",
        "C27ExpAnimateSpringPress",
        "C27ExpApplySliderOverdrag",
        "scrollViewDidScroll:",
        "scrollViewDidEndDecelerating:",
        "addAnimationsToBatch:forState:",
        "cc27.fluidSettle",
        "cc27.press",
    ):
        assert forbidden not in exp_code, f"Removed elasticity/spring/white-border/blur helper must stay absent: {forbidden}"
    for token in (
        'sel_registerName("highlighted")',
        "kCC27EditPulseWidth = 3.0",
        "C27ExpFastIvar",
        "gIvShellPlus",
        "gIvShellPower",
        "C27ExpStyleTopHeaderButton",
        "C27ExpSyncTopHeaderButtons",
        "C27ExpUpdatePageControlPill",
        "borderWidth = 0.0",
        "C27PageControl",
        "C27PageIndicatorView",
        "CCUIButtonModuleView",
        "C27ProminentButton",
        "C27EditBorderView",
        "C27ResizeHandle",
        "C27ExpStyleResizeHandle",
    ):
        assert token in exp, f"Missing 27.3 visual styling token: {token}"
    rsrc = (ROOT / "tools/render_27_glyphs.m").read_text(encoding="utf-8")
    for rtok in ("glyphs27.a4", "EncodeOptimalLosslessPNG", "VerifyPNGExactMatch", "--opt-png"):
        assert rtok in rsrc, f"Missing compact packing token in render_27_glyphs.m: {rtok}"
    # Check C99 forward declarations in C27Symbols27.m, C27IOS27Experience.m, and render_27_glyphs.m
    decls = set(re.findall(r"^static\s+[^=;{}\n]*?\b(C27[A-Za-z0-9_]+)\s*\([^)]*\)\s*;", src, re.M))
    defs = re.findall(r"^static\s+[^=;{}\n]*?\b(C27[A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", src, re.M)
    missing_fwd = [fn for fn in defs if fn not in decls]
    assert not missing_fwd, f"Missing C99 forward declarations in C27Symbols27.m: {missing_fwd}"

    edecls = set(re.findall(r"^static\s+[^=;{}\n]*?\b((?:C27|H_)[A-Za-z0-9_]+)\s*\([^)]*\)\s*;", exp, re.M))
    edefs = re.findall(r"^static\s+[^=;{}\n]*?\b((?:C27|H_)[A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", exp, re.M)
    emissing = [fn for fn in edefs if fn not in edecls]
    assert not emissing, f"Missing C99 forward declarations in C27IOS27Experience.m: {emissing}"

    rdecls = set(re.findall(r"^static\s+[^=;{}\n]*?\b([A-Z][A-Za-z0-9_]+)\s*\([^)]*\)\s*;", rsrc, re.M))
    rdefs = re.findall(r"^static\s+[^=;{}\n]*?\b([A-Z][A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", rsrc, re.M)
    rmissing = [fn for fn in rdefs if fn not in rdecls]
    assert not rmissing, f"Missing C99 forward declarations in render_27_glyphs.m: {rmissing}"
    return len(defs) + len(edefs)


def check_continuous_corners27():
    """Compile and run real C99 continuous-corner SDF checks + Route A live GPU layer guards."""
    import os
    import subprocess
    import tempfile

    view_src = (ROOT / "C27GlassView.m").read_text(encoding="utf-8")
    host_src = (ROOT / "C27GlassHost.m").read_text(encoding="utf-8")
    for token in (
        "C27GlassShouldUseContinuous",
        "kCACornerCurveContinuous",
        "kCACornerCurveCircular",
        "_outerRimLayer",
        "_highlightGroupLayer",
        "_innerGlowLayer",
        "_topHighlightLayer",
        "_highlightMask",
    ):
        assert token in view_src, f"Missing Route A continuous corner token in C27GlassView.m: {token}"
    assert "C27GlassShouldUseContinuous(anchor.bounds.size.width,anchor.bounds.size.height,nativeRadius)" in host_src

    harness = r'''
#include "C27GlassMath.h"
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>

int main(void) {
    /* 1. iOS 27.3 shape classification: circles/capsules -> circular; 2x2/4x2/expanded -> continuous */
    assert(!C27GlassShouldUseContinuous(70.0, 70.0, 35.0));    /* 1x1 circle */
    assert(!C27GlassShouldUseContinuous(158.0, 70.0, 35.0));   /* 2x1 pill */
    assert(!C27GlassShouldUseContinuous(70.0, 158.0, 35.0));   /* 1x2 slider */
    assert(!C27GlassShouldUseContinuous(334.0, 70.0, 35.0));   /* 4x1 strip */
    assert(!C27GlassShouldUseContinuous(146.0, 370.0, 73.0));  /* expanded slider */
    assert(C27GlassShouldUseContinuous(158.0, 158.0, 31.6));   /* 2x2 card (0.2*158) */
    assert(C27GlassShouldUseContinuous(334.0, 158.0, 31.6));   /* 4x2 media card */
    assert(C27GlassShouldUseContinuous(147.0, 147.0, 29.4));   /* 2x2 on 393pt Pro */
    assert(C27GlassShouldUseContinuous(320.0, 420.0, 34.0));   /* expanded compact */
    assert(C27GlassShouldUseContinuous(320.0, 420.0, 38.0));   /* expanded standard */
    assert(C27GlassShouldUseContinuous(320.0, 420.0, 40.0));   /* expanded Pro */
    assert(C27GlassShouldUseContinuous(320.0, 420.0, 42.0));   /* expanded Pro Max */

    /* 2. Exact boundary zero-distance & unit normal checks on Apple G2 key points */
    const double hw = 79.0, hh = 79.0, r = 31.6;
    const double pts[][2] = {
        { hw - 0.0,              hh - 1.52866483 * r },
        { hw - 0.06549600 * r,   hh - 0.66993427 * r },
        { hw - 0.29589088 * r,   hh - 0.29589088 * r },
        { hw - 0.66993427 * r,   hh - 0.06549600 * r },
        { hw - 1.52866483 * r,   hh - 0.0 },
    };
    for (size_t i = 0; i < sizeof(pts) / sizeof(pts[0]); ++i) {
        C27GlassSDF g = C27GlassContinuousRectSDF(pts[i][0], pts[i][1], hw, hh, r);
        assert(isfinite(g.distance) && fabs(g.distance) < 1e-4);
        assert(fabs(hypot(g.normalX, g.normalY) - 1.0) < 1e-7);
        /* 8-way square symmetry check */
        C27GlassSDF gm = C27GlassContinuousRectSDF(-pts[i][1], pts[i][0], hw, hh, r);
        assert(fabs(g.distance - gm.distance) < 1e-7);
    }
    printf("CONTINUOUS_27_CORNERS_OK routeA=live_gpu_curves checks=17\n");
    return 0;
}
'''
    with tempfile.TemporaryDirectory(prefix="cc27-continuous-") as td:
        cpath = Path(td) / "test_cont.c"
        exe = Path(td) / "test_cont"
        cpath.write_text(harness, encoding="utf-8")
        subprocess.run(
            [os.environ.get("CC", "cc"), "-O2", "-std=c99", "-Wall", "-Wextra", "-Werror",
             "-I", str(ROOT), str(cpath), "-lm", "-o", str(exe)],
            check=True,
        )
        subprocess.run([str(exe)], check=True)


def main():
    n_pkg = check_packages27()
    n_mat = check_materials27()
    n_sym, n_spec = check_glyphs27()
    n_fn = check_runtime_hooks()
    check_continuous_corners27()
    print(f"IOS27_ASSETS_OK packages={n_pkg} materials={n_mat} symbols={n_sym} baseline_specs={n_spec} runtime_fns={n_fn}")


if __name__ == "__main__":
    main()
