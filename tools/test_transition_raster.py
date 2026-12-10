#!/usr/bin/env python3
"""Verify Route A unified zero-swap transition geometry (same live GPU layers static & in-flight)."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    view = (ROOT / "C27GlassView.m").read_text(encoding="utf-8")
    clock = (ROOT / "C27GlassNativeClock.inc").read_text(encoding="utf-8")

    # Both steady-state refresh and transition updates drive the exact same c27LayoutBody:.
    follow = view.split("- (void)followTransitionBounds:", 1)[1].split("- (void)endTransitionGeometry", 1)[0]
    refresh = view.split("- (void)c27RefreshGeometry", 1)[1].split('#include "C27GlassNativeClock.inc"', 1)[0]
    assert "[self c27LayoutBody:body radius:clampedRadius continuous:continuous dark:dark];" in follow
    assert "[self c27LayoutBody:body radius:clampedRadius continuous:continuous dark:dark];" in refresh

    # Zero layer-swap / transition-rim / compact-raster code paths.
    for forbidden in ("_transitionRimLayer", "c27SetTransitionRimActive", "c27InstallCompact", "_installedRaster", "_shadeLayer", "_glowLayer", "_shadowLayer"):
        assert forbidden not in view, f"Forbidden legacy transition symbol in C27GlassView.m: {forbidden}"
        assert forbidden not in clock, f"Forbidden legacy transition symbol in C27GlassNativeClock.inc: {forbidden}"

    # Native CA clock mirrors geometry and cornerRadius on all live GPU layers + highlight rims + mask.
    for required in (
        "_material.layer",
        "_neutralTintLayer",
        "_warmTintLayer",
        "_outerRimLayer",
        "_highlightGroupLayer",
        "_innerGlowLayer",
        "_topHighlightLayer",
        "_highlightMask",
    ):
        assert required in clock, f"Missing live layer in C27GlassNativeClock.inc: {required}"

    print("ROUTE_A_UNIFIED_ZERO_SWAP_TRANSITION_OK (live GPU cornerRadius interpolation; 0 swaps)")


if __name__ == "__main__":
    main()
