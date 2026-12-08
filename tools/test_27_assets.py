#!/usr/bin/env python3
"""Verify iOS 27.3 (24C5058a) assets, BOMStore glyph slices, and C18Symbols27 runtime guards."""
import hashlib
import json
import plistlib
import re
from pathlib import Path
from slice_27_glyphs import BOMReader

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
    assert manifest["missing"] == [], f"Unexpected missing symbols: {manifest['missing']}"
    assert manifest["total_symbols"] >= 145
    all_syms = set()
    for section in ("public", "private"):
        info = manifest[section]
        car = GLY27 / info["file"]
        blob = car.read_bytes()
        assert hashlib.sha256(blob).hexdigest() == info["sha256"], car
        r = BOMReader(blob)
        assert len(r.walk_tree("FACETKEYS")["items"]) == info["facets"]
        assert len(r.walk_tree("RENDITIONS")["items"]) == info["renditions"]
        all_syms.update(info["symbols"].keys())
    specs = json.loads((GLY27 / "baseline_symbols_spec.json").read_text(encoding="utf-8"))
    assert len(specs) == 65, f"Expected 65 baseline symbol specs, got {len(specs)}"
    for item in specs:
        assert item["symbol"] in all_syms, f"Spec symbol missing from slice: {item['symbol']}"
    for alias, target in manifest["aliases"].items():
        assert target in all_syms, f"Alias {alias} -> {target} missing from slice"
    return len(all_syms), len(specs)


def check_runtime_hooks():
    src = (ROOT / "C18Symbols27.m").read_text(encoding="utf-8")
    tweak = (ROOT / "Tweak.m").read_text(encoding="utf-8")
    assert "static BOOL gSymbols27Installed = NO;" in src
    assert "if (gSymbols27Installed) return;" in src
    assert "static _Thread_local BOOL gInSymbols27 = NO;" in src
    assert "UIImageRenderingModeAlwaysOriginal" in src
    assert "C18Symbols27Install();" in tweak
    # Verify C99 forward declarations for every static function in C18Symbols27.m
    decls = set(re.findall(r"^static\s+[^=;{}\n]*?\b(C18[A-Za-z0-9_]+)\s*\([^)]*\)\s*;", src, re.M))
    defs = re.findall(r"^static\s+[^=;{}\n]*?\b(C18[A-Za-z0-9_]+)\s*\([^)]*\)\s*\{", src, re.M)
    missing_fwd = [fn for fn in defs if fn not in decls]
    assert not missing_fwd, f"Missing C99 forward declarations in C18Symbols27.m: {missing_fwd}"
    return len(defs)


def main():
    n_pkg = check_packages27()
    n_mat = check_materials27()
    n_sym, n_spec = check_glyphs27()
    n_fn = check_runtime_hooks()
    print(f"IOS27_ASSETS_OK packages={n_pkg} materials={n_mat} symbols={n_sym} baseline_specs={n_spec} runtime_fns={n_fn}")


if __name__ == "__main__":
    main()
