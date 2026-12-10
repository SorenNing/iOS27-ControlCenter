#!/usr/bin/env python3
"""Scope guards for the native-clock path, not UIKit/device execution."""
from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parent))
from test_slider_transition import definition
R=Path(__file__).resolve().parents[1]
h=(R/'C27GlassHost.m').read_text();s=(R/'C27GlassSlider.inc').read_text();c=(R/'C27SliderClock.inc').read_text();v=(R/'C27GlassNativeClock.inc').read_text();m=(R/'C27SliderAnimation.h').read_text()
sync=definition(c,'C27SliderNativeClockSync')
assert 'presentationLayer' not in sync
assert 'source.bounds' in sync and 'source.position' in sync and 'source.transform' in sync
assert 'glass.layer.speed=binding.inside ? 1 : source.speed' in sync
assert 'glass.layer.timeOffset=binding.inside ? 0 : source.timeOffset' in sync
assert 'glass.layer.beginTime=binding.inside ? 0 : source.beginTime' in sync
assert 'binding.geometrySynchronized=NO;' in sync
assert 'source.superlayer==anchor.superview.layer' in sync
assert 'C27SliderRehomeGlass(binding,anchor)' in sync
assert 'clock.modelBaselines[key]' in sync and 'clock.blockedKeys.count' in sync
assert 'C27SliderAnimationContainsPath(animation,@"sublayerTransform")' in c
assert 'c27SliderNativeClockAvailable' in sync
assert 'if (!installed[i] || !*hooks[i].original)' in c
assert c.count('static BOOL installed[12];')==1
install=definition(c,'C27SliderInstallNativeClock')
assert install.index('installed[i]=YES;')<install.index('MSHookMessageEx(')
for field in ('setBounds:','setPosition:','setAnchorPoint:','setTransform:','setSublayerTransform:','setCornerRadius:','setSpeed:','setTimeOffset:','setBeginTime:','addAnimation:forKey:','removeAnimationForKey:','removeAllAnimations'):
 assert '"'+field+'"' in install
add=definition(c,'C27SliderClockAddHook')
assert add.index('[CATransaction begin]')<add.index('c27ClockAddOriginal)(self')<add.index('C27SliderClockAdded(self')<add.index('[CATransaction commit]')
release=definition(c,'C27SliderReleaseNativeClock')
assert 'removeAllNativeClockAnimations' in release
assert '[clock.source removeAllAnimations]' not in release
assert 'C27SliderReleaseNativeClock(b);' in definition(h,'C27GlassDetach')
assert '[layers[i] addAnimation:animations[i] forKey:keys[i]]' in v
assert v.index('NSMutableArray<CALayer *>')<v.index('[self prepareNativeClockBounds:self.bounds')<v.index('[layers[i] addAnimation:')
for layer in ('_material.layer','_neutralTintLayer','_warmTintLayer','_outerRimLayer','_highlightGroupLayer','_innerGlowLayer','_topHighlightLayer','_highlightMask'):assert layer in v
assert 'inside ? C27SliderAnimationZeroCenter' in v
assert 'copy.delegate=nil' in m and 'copy.additive=YES' in m
assert 'frames.path || !frames.values.count' in m
assert 'CAAnimationCubicPaced' in m
assert 'C27SliderAdoptNativeClock(slider,selection);' in definition(s,'C27SliderSyncGeometry')
assert '#include "C27SliderClock.inc"' in s and '#include "C27GlassNativeClock.inc"' in (R/'C27GlassView.m').read_text()
assert 'C27SliderInstallNativeClock();' in definition(s,'C27GlassInstallSliders')
assert 'C27SliderNativeClockSync(slider,selection)' in s
assert 'colorWithWhite:0.40 alpha:0.28' in (R/'C27GlassView.m').read_text()
assert 'colorWithRed:0.46 green:0.44 blue:0.41 alpha:0.09' in (R/'C27GlassView.m').read_text()
assert 'C27SliderSpringRadiusSafe' in m and 'C27SliderValuesNearEqual' in m
assert 'if (a.additive) return NO;' in m
assert '[UIView performWithoutAnimation:' in c and '[UIView performWithoutAnimation:' in v and '[UIView performWithoutAnimation:' in s
assert 'clock.pendingKey=key; clock.deferVisibility=YES;' in c
assert 'C27NativeClockFullSublayer' in v and '_nativeClockSublayers' in v
print('SLIDER_NATIVE_CLOCK_SOURCE_GUARDS_OK (scope/transaction/ABI/install/restore; not device)')
