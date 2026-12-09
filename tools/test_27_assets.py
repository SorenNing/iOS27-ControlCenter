#!/usr/bin/env python3
"""Verify iOS 27.3 (24C5058a) assets, decoded XML SVG glyph pack, and C18Symbols27 runtime guards."""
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
    src = (ROOT / "C18Symbols27.m").read_text(encoding="utf-8")
    exp = (ROOT / "C18IOS27Experience.m").read_text(encoding="utf-8")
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
    assert "C18Symbols27OnImageAdd" in src
    assert "_dyld_register_func_for_add_image" in src
    assert "C18Symbols27AddrInCC18" in src
    assert "gSym27PtrTable" in src
    assert "C18Symbols27MaybeTagged" in src
    assert "C18Symbols27ParseConfig" in src
    assert "usedDefaultUnconfiguredMetrics" in src
    assert "C18HookBtnModSetGlyphImage" in src
    assert "C18Symbols27InstallButtonGlyphGuard" in src
    assert "UIGraphicsImageRendererFormatRangeStandard" in src
    assert "HearingAidsModule18.bundle" in src
    assert "gSym27AlphaPack" in src
    assert "NSDataReadingMappedIfSafe" in src
    assert "C18Symbols27Install();" in tweak
    assert "C18IOS27ExperienceInstall();" in tweak
    assert "C18Symbols27InstallButtonGlyphGuard();" in exp
    exp_code = re.sub(r"//[^\n]*", "", exp)
    for forbidden in (
        "C18ExpStyleSelectedBackground",
        "C18ExpStyleGalleryCard",
        "C18ExpEnsureGlassBacking",
        "UIVisualEffectView",
        "UIBlurEffect",
        "CATransform3DScale",
        "CASpringAnimation",
        "C18ExpApplyScrollWave",
        "C18ExpSettleScrollWave",
        "C18ExpTriggerPresentBounce",
        "C18ExpAnimateSpringPress",
        "C18ExpApplySliderOverdrag",
        "cc27.fluidSettle",
        "cc27.press",
    ):
        assert forbidden not in exp_code, f"Removed fake-elasticity/white-border/blur helper must stay absent: {forbidden}"
    for token in (
        "kCC27ScrollDamping = 0.70",
        "kCC27ScrollResponse = 0.40",
        "kCC27ScrollTrackDamping = 1.00",
        "kCC27ScrollTrackResponse = 0.10",
        "kCC27SettlingDamping = 0.80",
        "kCC27SettlingResponse = 0.50",
        "kCC27SettlingRetargetImpulse = 0.04",
        "kCC27StretchDamping = 0.75",
        "kCC27StretchResponse = 0.35",
        "kCC27SpreadDamping = 0.80",
        "kCC27SpreadResponse = 0.35",
        "kCC27OverscrollRubberDamping = 0.50",
        "kCC27OverscrollRubberResponse = 0.44",
        "kCC27OverscrollSettleDamping = 0.80",
        "kCC27OverscrollSettleResponse = 0.55",
        "kCC27OverscrollRubberDistPortrait = 184.0",
        "kCC27OverscrollRubberDistLandscape = 24.0",
        "kCC27VelocityForMaxStretch = 1000.0",
        "kCC27MaxOverscrollScaleModules = 0.05",
        "kCC27MaxVelScaleScalarModules = 0.05",
        "kCC27VelocityQuantum = 0.01",
        "kCC27MaxVelSpreadDist = 5.0",
        "kCC27MaxOverscrollSpreadDist = 15.0",
        "kCC27HighFrameRateReason = 0x1f0001u",
        "SBFFluidBehaviorSettings",
        "_animateUsingSpringBehavior:tracking:animations:completion:",
        "addAnimationsToBatch:forState:",
        "C18Exp27StretchState",
        "C18ExpEvalStretch27",
        'sel_registerName("highlighted")',
        "kCC27EditPulseWidth = 3.0",
        "C18ExpFastIvar",
        "gIvShellPlus",
        "gIvShellPower",
        "C18ExpStyleTopHeaderButton",
        "C18ExpSyncTopHeaderButtons",
        "C18ExpUpdatePageControlPill",
        "borderWidth = 0.0",
        "C18PageControl",
        "C18PageIndicatorView",
        "CCUIButtonModuleView",
        "C18ProminentButton",
        "C18EditBorderView",
        "C18ResizeHandle",
        "C18ExpStyleResizeHandle",
    ):
        assert token in exp, f"Missing 27.3 experience/physics token: {token}"
    rsrc = (ROOT / "tools/render_27_glyphs.m").read_text(encoding="utf-8")
    for rtok in ("glyphs27.a8", "EncodeOptimalLosslessPNG", "VerifyPNGExactMatch", "--opt-png"):
        assert rtok in rsrc, f"Missing lossless packing token in render_27_glyphs.m: {rtok}"
    # Check C99 forward declarations in C18Symbols27.m, C18IOS27Experience.m, and render_27_glyphs.m
    decls = set(re.findall(r"^static\s+[^=;{}\n]*?\b(C18[A-Za-z0-9_]+)\s*\([^)]*\)\s*;", src, re.M))
    defs = re.findall(r"^static\s+[^=;{}\n]*?\b(C18[A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", src, re.M)
    missing_fwd = [fn for fn in defs if fn not in decls]
    assert not missing_fwd, f"Missing C99 forward declarations in C18Symbols27.m: {missing_fwd}"

    edecls = set(re.findall(r"^static\s+[^=;{}\n]*?\b((?:C18|H_)[A-Za-z0-9_]+)\s*\([^)]*\)\s*;", exp, re.M))
    edefs = re.findall(r"^static\s+[^=;{}\n]*?\b((?:C18|H_)[A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", exp, re.M)
    emissing = [fn for fn in edefs if fn not in edecls]
    assert not emissing, f"Missing C99 forward declarations in C18IOS27Experience.m: {emissing}"

    rdecls = set(re.findall(r"^static\s+[^=;{}\n]*?\b([A-Z][A-Za-z0-9_]+)\s*\([^)]*\)\s*;", rsrc, re.M))
    rdefs = re.findall(r"^static\s+[^=;{}\n]*?\b([A-Z][A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", rsrc, re.M)
    rmissing = [fn for fn in rdefs if fn not in rdecls]
    assert not rmissing, f"Missing C99 forward declarations in render_27_glyphs.m: {rmissing}"
    return len(defs) + len(edefs)


def check_continuous_corners27():
    """Compile and run real C99 continuous-corner SDF, raster cache parity, and shadow checks."""
    import os
    import subprocess
    import tempfile

    view_src = (ROOT / "C18GlassView.m").read_text(encoding="utf-8")
    host_src = (ROOT / "C18GlassHost.m").read_text(encoding="utf-8")
    for token in (
        "C18GlassShouldUseContinuous",
        "C18GlassContinuousRectSDF",
        "C18GlassContinuousCornerInset",
        "C18GlassContinuousCapRadius",
        "kCACornerCurveContinuous",
        "bezierPathWithRoundedRect:contour cornerRadius:outerR",
    ):
        assert token in view_src, f"Missing continuous corner token in C18GlassView.m: {token}"
    assert "C18GlassShouldUseContinuous(anchor.bounds.size.width,anchor.bounds.size.height,nativeRadius)" in host_src

    prod_slice = view_src[
        view_src.index("static double C18GlowProfile"):
        view_src.index("static dispatch_queue_t C18RasterQueue")
    ].replace("request.spec", "request->spec")

    harness = r'''
#include "C18GlassMath.h"
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef int BOOL;
#define YES 1
#define NO 0
static const double C18BodyInset = 2.0 / 3.0, C18EdgeMargin = 2.0, C18ShadowMargin = 17.0;
typedef struct {
    double width, height, radius, scale, shadowScale;
    size_t edgeWidth, edgeHeight, shadowWidth, shadowHeight;
    BOOL dark, continuous;
} C18GlassSpec;
typedef struct { C18GlassSpec spec; } C18GlassRequest;
typedef struct { uint8_t *shade, *glow, *shadow; } C18GlassRaster;
static BOOL C18Cancelled(C18GlassRequest *r) { (void)r; return NO; }
static uint8_t *C18CreateRGBA(uint8_t *b, size_t w, size_t h) { (void)w; (void)h; return b; }
''' + prod_slice + r'''
static C18GlassSpec makeSpec(double w, double h, double r, double sc, BOOL dark, BOOL cont) {
    C18GlassSpec s = {0};
    s.width = w; s.height = h; s.radius = fmin(fmax(r, 0.0), fmin(w, h) * 0.5);
    s.dark = dark; s.continuous = cont;
    s.scale = C18GlassRasterScale(w, h, C18EdgeMargin, sc, 2048, 1024 * 1024);
    s.shadowScale = C18GlassRasterScale(w, h, C18ShadowMargin, 2.0, 2048, 1024 * 1024);
    s.edgeWidth = (size_t)ceil((w + 2.0 * C18EdgeMargin) * s.scale);
    s.edgeHeight = (size_t)ceil((h + 2.0 * C18EdgeMargin) * s.scale);
    s.shadowWidth = (size_t)ceil((w + 2.0 * C18ShadowMargin) * s.shadowScale);
    s.shadowHeight = (size_t)ceil((h + 2.0 * C18ShadowMargin) * s.shadowScale);
    return s;
}

int main(void) {
    /* 1. iOS 27.3 shape classification: circles/capsules -> circular; 2x2/4x2/expanded -> continuous */
    assert(!C18GlassShouldUseContinuous(70.0, 70.0, 35.0));    /* 1x1 circle */
    assert(!C18GlassShouldUseContinuous(158.0, 70.0, 35.0));   /* 2x1 pill */
    assert(!C18GlassShouldUseContinuous(70.0, 158.0, 35.0));   /* 1x2 slider */
    assert(!C18GlassShouldUseContinuous(334.0, 70.0, 35.0));   /* 4x1 strip */
    assert(!C18GlassShouldUseContinuous(146.0, 370.0, 73.0));  /* expanded slider */
    assert(C18GlassShouldUseContinuous(158.0, 158.0, 31.6));   /* 2x2 card (0.2*158) */
    assert(C18GlassShouldUseContinuous(334.0, 158.0, 31.6));   /* 4x2 media card */
    assert(C18GlassShouldUseContinuous(147.0, 147.0, 29.4));   /* 2x2 on 393pt Pro */
    assert(C18GlassShouldUseContinuous(320.0, 420.0, 34.0));   /* expanded compact */
    assert(C18GlassShouldUseContinuous(320.0, 420.0, 38.0));   /* expanded standard */
    assert(C18GlassShouldUseContinuous(320.0, 420.0, 40.0));   /* expanded Pro */
    assert(C18GlassShouldUseContinuous(320.0, 420.0, 42.0));   /* expanded Pro Max */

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
        C18GlassSDF g = C18GlassContinuousRectSDF(pts[i][0], pts[i][1], hw, hh, r);
        assert(isfinite(g.distance) && fabs(g.distance) < 1e-4);
        assert(fabs(hypot(g.normalX, g.normalY) - 1.0) < 1e-7);
        /* 8-way square symmetry check */
        C18GlassSDF gm = C18GlassContinuousRectSDF(-pts[i][1], pts[i][0], hw, hh, r);
        assert(fabs(g.distance - gm.distance) < 1e-7);
    }

    /* 3. Production C18RenderEdges cached vs uncached byte-exact parity + circular diff */
    const double cases[][3] = {
        {158.0, 158.0, 31.6},
        {334.0, 158.0, 31.6},
        {320.0, 420.0, 42.0},
    };
    size_t totalChecked = 0;
    for (size_t c = 0; c < 3; ++c) {
        for (int dark = 0; dark < 2; ++dark) {
            C18GlassSpec s = makeSpec(cases[c][0], cases[c][1], cases[c][2], 3.0, dark, YES);
            C18GlassRequest req = {s};
            C18GlassRaster rast = {0};
            assert(C18RenderEdges(&req, &rast));
            assert(C18RenderShadow(&req, &rast));

            /* Brute-force uncached reference over every pixel */
            const double phw = (s.width - 2.0 * C18BodyInset) * s.scale * 0.5;
            const double phh = (s.height - 2.0 * C18BodyInset) * s.scale * 0.5;
            const double pr = fmax(s.radius - C18BodyInset, 0.0) * s.scale;
            const double cx = (C18EdgeMargin + s.width * 0.5) * s.scale;
            const double cy = (C18EdgeMargin + s.height * 0.5) * s.scale;
            for (size_t y = 0; y < s.edgeHeight; ++y) {
                for (size_t x = 0; x < s.edgeWidth; ++x) {
                    C18GlassSDF g = C18GlassContinuousRectSDF(x + 0.5 - cx, y + 0.5 - cy, phw, phh, pr);
                    assert(isfinite(g.distance) && isfinite(g.normalX) && isfinite(g.normalY));
                    C18EdgePixel px = C18EvaluateEdge(g, s.dark);
                    const size_t idx = (y * s.edgeWidth + x) * 4;
                    assert(rast.shade[idx + 3] == px.shade);
                    assert(rast.glow[idx + 3] == px.glow);
                }
            }
            totalChecked += s.edgeWidth * s.edgeHeight;

            /* Negative control: continuous must genuinely differ from circular at corners */
            C18GlassSpec sc = makeSpec(cases[c][0], cases[c][1], cases[c][2], 3.0, dark, NO);
            C18GlassRequest reqc = {sc};
            C18GlassRaster rastc = {0};
            assert(C18RenderEdges(&reqc, &rastc));
            assert(C18RenderShadow(&reqc, &rastc));
            size_t diffGlow = 0, diffShadow = 0;
            for (size_t i = 0; i < s.edgeWidth * s.edgeHeight; ++i)
                if (rast.glow[i * 4 + 3] != rastc.glow[i * 4 + 3]) ++diffGlow;
            for (size_t i = 0; i < s.shadowWidth * s.shadowHeight; ++i)
                if (rast.shadow[i * 4 + 3] != rastc.shadow[i * 4 + 3]) ++diffShadow;
            assert(diffGlow > 200 && diffShadow > 100);

            free(rast.shade); free(rast.glow); free(rast.shadow);
            free(rastc.shade); free(rastc.glow); free(rastc.shadow);
        }
    }
    printf("CONTINUOUS_27_CORNERS_OK pixels=%zu\n", totalChecked);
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


def check_elasticity27_math():
    """Compile and run real C99 unit tests on production 27.3 CCUIStretchApplier math."""
    import os
    import subprocess
    import tempfile

    exp = (ROOT / "C18IOS27Experience.m").read_text(encoding="utf-8")
    const_slice = exp[
        exp.index("static const CGFloat kCC27OverscrollRubberDistPortrait"):
        exp.index("static const uint32_t kCC27HighFrameRateReason")
    ]
    struct_slice = exp[
        exp.index("typedef struct {\n    CGFloat scaleX;"):
        exp.index("@interface C18ExpHeaderState")
    ]
    math_slice = exp[
        exp.index("static CGFloat C18ExpClamp(CGFloat v, CGFloat lo, CGFloat hi) {"):
        exp.index("#pragma mark - Real Apple SBFFluidBehaviorSettings")
    ]
    harness = r'''
#include <assert.h>
#include <math.h>
#include <stdio.h>
typedef double CGFloat;
''' + const_slice + "\n" + struct_slice + "\n" + math_slice + r'''
int main(void) {
    (void)kCC27OverscrollRubberDistLandscape;
    (void)kCC27VelocityForMaxStretch;
    (void)kCC27VelocityForMaxSpread;
    /* 1. Quantization */
    assert(fabs(C18ExpQuantize(0.014, kCC27VelocityQuantum) - 0.01) < 1e-12);
    assert(fabs(C18ExpQuantize(-0.256, kCC27VelocityQuantum) - (-0.26)) < 1e-12);
    assert(fabs(C18ExpQuantize(0.0, kCC27VelocityQuantum)) < 1e-12);

    /* 2. Apple rubberband normalization */
    assert(fabs(C18ExpRubberbandNorm(0.0, kCC27OverscrollRubberDistPortrait)) < 1e-12);
    double r50 = C18ExpRubberbandNorm(50.0, kCC27OverscrollRubberDistPortrait);
    double r184 = C18ExpRubberbandNorm(184.0, kCC27OverscrollRubberDistPortrait);
    double rNeg = C18ExpRubberbandNorm(-184.0, kCC27OverscrollRubberDistPortrait);
    assert(r50 > 0.0 && r184 > r50 && r184 < 1.0);
    assert(fabs(r184 + rNeg) < 1e-12);
    assert(fabs(r184 - (1.0 - 1.0 / 1.55)) < 1e-12);

    /* 3. CCUIStretchApplier exact area-preserving scale + clamped spread */
    C18Exp27StretchResult id0 = C18ExpEvalStretch27(0.0, 0.0, 0.0, 0.0, 0.5);
    assert(fabs(id0.scaleX - 1.0) < 1e-12 && fabs(id0.scaleY - 1.0) < 1e-12 && fabs(id0.transY) < 1e-12);

    /* Pure max velocity stretch (velStretch=1.0, velSpread=1.0) */
    C18Exp27StretchResult velMax = C18ExpEvalStretch27(1.0, 1.0, 0.0, 0.0, 1.0);
    assert(fabs(velMax.scaleX - 0.95) < 1e-12);
    assert(fabs(velMax.scaleY - 1.05) < 1e-12);
    assert(fabs(velMax.transY - 5.0) < 1e-12);

    /* Combined max overscroll + velocity stretch clamped to exact 27.3 limits */
    C18Exp27StretchResult bothMax = C18ExpEvalStretch27(5.0, 5.0, 5.0, 5.0, 1.0);
    assert(fabs(bothMax.scaleX - (0.95 * 0.95)) < 1e-12);
    assert(fabs(bothMax.scaleY - (1.05 * 1.05)) < 1e-12);
    assert(fabs(bothMax.transY - 15.0) < 1e-12);

    /* Negative compression symmetry */
    C18Exp27StretchResult negMax = C18ExpEvalStretch27(-5.0, -5.0, -5.0, -5.0, 1.0);
    assert(fabs(negMax.scaleX - (1.05 * 1.05)) < 1e-12);
    assert(fabs(negMax.scaleY - (0.95 * 0.95)) < 1e-12);
    assert(fabs(negMax.transY - (-15.0)) < 1e-12);

    /* Module relative position scaling */
    C18Exp27StretchResult mid = C18ExpEvalStretch27(0.5, 0.5, 0.4, 0.4, -0.5);
    double expectedSpread = 0.5 * 5.0 + 0.4 * 15.0; /* 8.5 */
    assert(fabs(mid.transY - (expectedSpread * -0.5)) < 1e-12);
    printf("ELASTICITY_27_MATH_OK max_sy=%.4f max_sx=%.4f max_spread=%.1f\n",
           bothMax.scaleY, bothMax.scaleX, bothMax.transY);
    return 0;
}
'''
    with tempfile.TemporaryDirectory(prefix="cc27-elastic-") as td:
        cpath = Path(td) / "test_elastic.c"
        exe = Path(td) / "test_elastic"
        cpath.write_text(harness, encoding="utf-8")
        subprocess.run(
            [os.environ.get("CC", "cc"), "-O2", "-std=c99", "-Wall", "-Wextra", "-Werror",
             str(cpath), "-lm", "-o", str(exe)],
            check=True,
        )
        subprocess.run([str(exe)], check=True)


def main():
    n_pkg = check_packages27()
    n_mat = check_materials27()
    n_sym, n_spec = check_glyphs27()
    n_fn = check_runtime_hooks()
    check_continuous_corners27()
    check_elasticity27_math()
    print(f"IOS27_ASSETS_OK packages={n_pkg} materials={n_mat} symbols={n_sym} baseline_specs={n_spec} runtime_fns={n_fn}")


if __name__ == "__main__":
    main()
