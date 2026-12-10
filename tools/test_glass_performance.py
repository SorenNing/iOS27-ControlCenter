#!/usr/bin/env python3
"""Verify Route A zero-CPU-raster / single-shared-backdrop / single-mask GPU architecture contract."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    view = (ROOT / "C27GlassView.m").read_text(encoding="utf-8")
    gaussian = (ROOT / "C27GaussianBackdrop.h").read_text(encoding="utf-8")
    host = (ROOT / "C27GlassHost.m").read_text(encoding="utf-8")

    # 1. Zero CPU SDF rasterizer, zero background raster queue, zero bitmap cache.
    for forbidden in (
        "C27RenderEdges",
        "C27RenderShadow",
        "C27EvaluateEdge",
        "C27GlowProfile",
        "C27RasterQueue",
        "C27CachedRaster",
        "C27LookupCachedRaster",
        "CGImageCreate",
        "C27CreateGaussianBackdrop",
        "_gaussianLayer",
        "_transitionRimLayer",
        "c27InstallCompact",
    ):
        assert forbidden not in view, f"Obsolete CPU-raster / dual-backdrop symbol in C27GlassView.m: {forbidden}"

    # 2. Single shared UIBlurEffectStyleLight + single offscreen mask per plate + steady-state fast path.
    assert view.count(".mask =") == 1, f"Expected exactly 1 offscreen mask per C27GlassView, got {view.count('.mask =')}"
    assert "_highlightGroupLayer.mask = _highlightMask;" in view
    assert "_highlightGroupLayer.compositingFilter = @\"plusL\";" in view
    assert "C27ConfigureMaterialBackdrop(_material.layer, 3)" in view
    assert "_layoutValid && _ready && _materialConfigured" in view
    assert "C27CreateGaussianBackdrop" not in gaussian
    assert "setValue:@NO forKey:@\"reducesCaptureBitDepth\"" in gaussian

    # 3. Scroll-pause & targeted expand & Focus moon de-stacking in host.
    assert "C27GlassShellIsScrolling(shell)" in host
    assert "C27GlassRefreshSingleModule(shell, module)" in host
    assert '{"C27FocusButton", "_normal", NO}' not in host
    assert 'C27GlassIs(view, "C27FocusButton")' in host

    print("ROUTE_A_ZERO_CPU_RASTER_SINGLE_MASK_PERFORMANCE_OK (0 CPU rasters, 0 dual-backdrops, 1 mask/plate)")


if __name__ == "__main__":
    main()
