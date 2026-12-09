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
    assert "setPreferredSymbolConfiguration:" in src
    assert "setConfiguration:" in src
    assert "isSymbolImage" in src
    assert "C18Symbols27AddrInCC18" in src
    assert "gSym27PtrBloom" in src
    assert "C18Symbols27MaybeTagged" in src
    assert "C18Symbols27ParseConfig" in src
    assert "UIGraphicsImageRendererFormatRangeStandard" in src
    assert "HearingAidsModule18.bundle" in src
    assert "C18Symbols27Install();" in tweak
    assert "C18IOS27ExperienceInstall();" in tweak
    for forbidden in (
        "C18ExpStyleSelectedBackground",
        "C18ExpStyleGalleryCard",
        "C18ExpEnsureGlassBacking",
    ):
        assert forbidden not in exp, f"Regressive white-border/opaque-pill helper must stay removed: {forbidden}"
    for token in (
        "kCC27ScrollDamping = 0.70",
        "kCC27ScrollResponse = 0.40",
        "kCC27SettlingDamping = 0.80",
        "kCC27StretchDamping = 0.75",
        "kCC27MaxPageStretchScale = 0.035",
        "kCC27MaxModuleSpreadDistance = 5.0",
        "kCC27VelocityStretchQuantum = 0.01",
        "kCC27EditPulseWidth = 3.0",
        "C18GlassChrome.L0",
        "CAFrameRateRangeMake(80.0f, 120.0f, 120.0f)",
        "C18ExpMakeFluidSpring",
        "C18ExpFastIvar",
        "gIvShellPlus",
        "gIvShellPower",
        "C18ExpStyleTopHeaderButton",
        "C18ExpSyncTopHeaderButtons",
        "C18PageControl",
        "C18PageIndicatorView",
        "C18ModuleView",
        "CCUIButtonModuleView",
        "C18AccessoryButton",
        "C18ProminentButton",
        "C18EditBorderView",
        "C18ResizeHandle",
        "C18GalleryTileView",
        "C18MediaRouteButton",
        "C18ExpApplySliderOverdrag",
        "C18ExpStyleResizeHandle",
    ):
        assert token in exp, f"Missing 27.3 experience feature token: {token}"
    # Check C99 forward declarations in C18Symbols27.m, C18IOS27Experience.m, and render_27_glyphs.m
    decls = set(re.findall(r"^static\s+[^=;{}\n]*?\b(C18[A-Za-z0-9_]+)\s*\([^)]*\)\s*;", src, re.M))
    defs = re.findall(r"^static\s+[^=;{}\n]*?\b(C18[A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", src, re.M)
    missing_fwd = [fn for fn in defs if fn not in decls]
    assert not missing_fwd, f"Missing C99 forward declarations in C18Symbols27.m: {missing_fwd}"

    edecls = set(re.findall(r"^static\s+[^=;{}\n]*?\b((?:C18|H_)[A-Za-z0-9_]+)\s*\([^)]*\)\s*;", exp, re.M))
    edefs = re.findall(r"^static\s+[^=;{}\n]*?\b((?:C18|H_)[A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", exp, re.M)
    emissing = [fn for fn in edefs if fn not in edecls]
    assert not emissing, f"Missing C99 forward declarations in C18IOS27Experience.m: {emissing}"

    rsrc = (ROOT / "tools/render_27_glyphs.m").read_text(encoding="utf-8")
    rdecls = set(re.findall(r"^static\s+[^=;{}\n]*?\b([A-Z][A-Za-z0-9_]+)\s*\([^)]*\)\s*;", rsrc, re.M))
    rdefs = re.findall(r"^static\s+[^=;{}\n]*?\b([A-Z][A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", rsrc, re.M)
    rmissing = [fn for fn in rdefs if fn not in rdecls]
    assert not rmissing, f"Missing C99 forward declarations in render_27_glyphs.m: {rmissing}"
    return len(defs) + len(edefs)


def main():
    n_pkg = check_packages27()
    n_mat = check_materials27()
    n_sym, n_spec = check_glyphs27()
    n_fn = check_runtime_hooks()
    print(f"IOS27_ASSETS_OK packages={n_pkg} materials={n_mat} symbols={n_sym} baseline_specs={n_spec} runtime_fns={n_fn}")


if __name__ == "__main__":
    main()
