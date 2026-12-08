#!/usr/bin/env python3
"""Verify universal strip-capsule, slider (compact+expanded+fill) and backdrop recipe guards (not device)."""
from pathlib import Path
import math, plistlib

ROOT = Path(__file__).resolve().parents[1]
inc = (ROOT / 'C18GlassPillRadius.inc').read_text()
host = (ROOT / 'C18GlassHost.m').read_text()
slider_inc = (ROOT / 'C18GlassSlider.inc').read_text()

# Python mirror of C18PillIsStripRatio / C18PillRadiusForStrip / C18PillRadiusForSlider
def is_strip_ratio(radius, w, h):
    if not (math.isfinite(radius) and math.isfinite(w) and math.isfinite(h)) or radius <= 0:
        return False
    short_s, long_s = min(w, h), max(w, h)
    if short_s < 2 or short_s > 110 or long_s < short_s * 1.25:
        return False
    ratio = radius / short_s
    return 0.28 < ratio < 0.44

def pill_radius(orig, w, h, confirmed):
    if not math.isfinite(orig) or orig <= 0:
        return orig
    if w >= 2 and h >= 2:
        short_s = min(w, h)
        if confirmed or is_strip_ratio(orig, w, h):
            return short_s * 0.5
        return orig
    return orig * (0.5 / 0.35) if confirmed else orig

def slider_pill_radius(radius, w, h):
    if not math.isfinite(radius) or radius <= 0:
        return radius
    if math.isfinite(w) and math.isfinite(h) and w >= 2 and h >= 2:
        short_s, long_s = min(w, h), max(w, h)
        if long_s < short_s * 1.15:
            return radius
        half = short_s * 0.5
        ratio = radius / short_s
        if 0.46 < ratio <= 0.52:
            return half
        if 0.24 <= ratio <= 0.46:
            return half
        return radius * (0.5 / 0.35)
    return radius * (0.5 / 0.35)

cases = 0
for cell in (64.0, 68.0, 72.0, 76.0, 80.0):
    gap = 14.0
    r_strip = cell * 0.35
    r_circle = cell * 0.50
    two = 2 * cell + gap
    r_2x2 = two * 0.20
    # 1x1 circle stays unchanged
    assert abs(pill_radius(r_circle, cell, cell, False) - r_circle) < 1e-9; cases += 1
    # All 1xN / Nx1 strips upgrade to exact shortSide / 2
    for w, h in ((two, cell), (3*cell+2*gap, cell), (4*cell+3*gap, cell), (cell, two), (cell, 3*cell+2*gap)):
        got = pill_radius(r_strip, w, h, True)
        assert abs(got - cell * 0.5) < 1e-9; cases += 1
        got2 = pill_radius(r_strip, w, h, False)
        assert abs(got2 - cell * 0.5) < 1e-9; cases += 1
        assert abs(pill_radius(got, w, h, False) - got) < 1e-9; cases += 1
    assert abs(pill_radius(r_strip, 0.0, 0.0, True) - cell * 0.5) < 1e-9; cases += 1
    # >=2x2 blocks (2x2 Connectivity, 4x2 NowPlaying) stay untouched
    for w, h, r in ((two, two, r_2x2), (4*cell+3*gap, two, r_2x2)):
        assert abs(pill_radius(r, w, h, False) - r) < 1e-9; cases += 1
    # Compact & expanded sliders + cross-state expand/collapse transitions
    exp_w, exp_h = 140.0, 360.0
    r_exp_native = exp_w * 0.35
    r_exp_pill = exp_w * 0.50
    # Compact steady + idempotent
    assert abs(slider_pill_radius(r_strip, cell, two) - cell * 0.5) < 1e-9; cases += 1
    assert abs(slider_pill_radius(cell * 0.5, cell, two) - cell * 0.5) < 1e-9; cases += 1
    # Expanding while bounds still compact
    assert abs(slider_pill_radius(r_exp_native, cell, two) - r_exp_pill) < 1e-9; cases += 1
    # Expanded steady + idempotent
    assert abs(slider_pill_radius(r_exp_native, exp_w, exp_h) - r_exp_pill) < 1e-9; cases += 1
    assert abs(slider_pill_radius(r_exp_pill, exp_w, exp_h) - r_exp_pill) < 1e-9; cases += 1
    # Collapsing while bounds still expanded
    assert abs(slider_pill_radius(r_strip, exp_w, exp_h) - cell * 0.5) < 1e-9; cases += 1
    # Auxiliary expanded slider (narrower)
    assert abs(slider_pill_radius(90.0 * 0.35, 90.0, 240.0) - 45.0) < 1e-9; cases += 1

# Source/ABI/once-install guards
assert '#include "C18GlassPillRadius.inc"' in host
assert 'C18GlassInstallPillRadius();' in host
assert 'C18PillApplyConnectivityRadius(view);' in host
assert 'C18PillApplyNowPlayingRadius(view);' in host
assert 'C18PillApplyNowPlayingRadius(media);' in host
assert 'C18PillPrepareTile(view);' in host
assert 'C18PillApplyFocusRadius(view);' in host
assert 'C18PillSyncSliders(view);' in host
assert 'C18PillSyncSliderView(slider);' in slider_inc
assert 'static BOOL installed[7];' in inc
for sel in ('_cornerRadius', 'compactRadius', '_updateBackgroundRadius', 'setContinuousSliderCornerRadius:'):
    assert f'"{sel}"' in inc
assert 'CCUIContinuousSliderView' in inc
assert 'CCUISteppedSliderView' in inc
assert 'MediaControlsVolumeSliderView' in inc
assert 'C18PillUpdateSteppedSliderMasks' in inc and '_stepBackgroundViews' in inc
assert 'C18PillSliderCapsuleRadius' in inc
assert 'C18SliderAnimationCapsuleRadius' in (ROOT / 'C18SliderAnimation.h').read_text()
assert 'MRUContinuousSliderView' in inc
assert 'MRUVolumeSlider' in host
assert '!background.hidden' in slider_inc
assert 'C18ClockLayerMaybeWatched' in (ROOT / 'C18SliderClock.inc').read_text()
assert 'C18GlassSetBackdropPaused' in host and 'C18GlassBackdropGroupFor' in host
assert 'C18GlassQueueCoalescedRefresh' in host
assert 'glassBackdropGroupName' in (ROOT / 'C18GlassView.m').read_text()
assert 'C18SetGaussianBackdropEnabled' in (ROOT / 'C18GaussianBackdrop.h').read_text()
assert '@0.25' in (ROOT / 'C18GaussianBackdrop.h').read_text()
assert 'valueIndicatorClippingView' in inc
assert 'kCACornerCurveCircular' in inc
assert 'C18PillUpdateSliderFillMask' in inc
assert 'C18FillMaskBodyInset = 2.0 / 3.0' in (ROOT / 'C18FillMaskAnimation.h').read_text()
assert 'C18BodyInset = 2.0 / 3.0' in (ROOT / 'C18GlassView.m').read_text()
assert 'C18PillSliderReferenceView' in inc
assert 'C18PillSliderFillView' in inc
assert 'C18FillMaskState' in inc
assert 'C18FillMaskLayerAdded' in inc
assert 'state.fillLayer.cornerRadius = 0' in inc
assert 'mask.cornerCurve = kCACornerCurveCircular' in inc
assert 'CAShapeLayer' not in inc
assert 'bezierPathWithRoundedRect:' not in inc
assert 'fill.layer.cornerRadius = fillR' not in inc
assert 'C18PillUpdateSliderFillMask(clock.slider' in (ROOT / 'C18SliderClock.inc').read_text()
assert 'C18PillUpdateSliderFillMask(slider,YES)' in slider_inc
assert 'C18PillUpdateSliderFillMask(slider,NO)' in slider_inc
assert inc.count('C18HookCanInstall(') >= 12
assert 'C18PillModuleIsHorizontalMinStrip' in inc

# Unique Light & Dark CoreMaterial fullscreen backdrop recipes + live switching guards
backdrop_inc = (ROOT / 'C18GlassBackdrop.inc').read_text()
assert '#include "C18GlassBackdrop.inc"' in host
assert 'C18GlassInstallBackdropRecipe();' in host
assert 'C18GlassEnsureShellBackdrop(shell);' in host
assert 'C18BackdropRecipeName' in backdrop_inc
assert 'c18LightBackdrop' in backdrop_inc and 'c18DarkBackdrop' in backdrop_inc
assert 'UIUserInterfaceStyleDark' in backdrop_inc
assert 'materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:' in backdrop_inc
assert 'object_setIvarWithStrongDefault' in backdrop_inc
for fname, expected_scale, expected_bias in (('c18LightBackdrop.materialrecipe', 0.44, 0.0), ('c18DarkBackdrop.materialrecipe', 0.26, 0.14)):
    recipe = plistlib.loads((ROOT / 'Resources' / fname).read_bytes())
    assert recipe['materialSettingsVersion'] == 2
    base = recipe['baseMaterial']
    assert 'tinting' not in base
    mf = base['materialFiltering']
    assert abs(mf['blurRadius'] - 10.0) < 1e-9
    assert abs(mf['zoom'] - 0.01) < 1e-9
    assert 'brightness' not in mf and 'luminanceValues' not in mf
    cm = mf['colorMatrix']
    for k in ('m11', 'm22', 'm33'):
        assert abs(cm[k] - expected_scale) < 1e-9
    for k in ('m15', 'm25', 'm35'):
        assert abs(cm[k] - expected_bias) < 1e-9
    assert abs(cm['m44'] - 1.0) < 1e-9
    for r in range(1, 5):
        for c in range(1, 6):
            k = f'm{r}{c}'
            assert k in cm
            if k not in ('m11', 'm22', 'm33', 'm15', 'm25', 'm35', 'm44'):
                assert abs(cm[k]) < 1e-9
print(f'PILL_STRIP_RADIUS_OK cases={cases} (strip+slider+fill-mask+dual-backdrop guards; not device)')
