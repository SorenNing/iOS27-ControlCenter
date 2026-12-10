#!/usr/bin/env python3
"""Exercise the actual raster geometry helpers; UIKit integration needs a device."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
code = r'''
#include "C27GlassMath.h"
#include <assert.h>
#include <stdio.h>
static int near(double x,double y){return fabs(x-y)<1e-8;}
int main(void){
 assert(near(C27GlassRoundedRectSDF(30,40,50,50,50).distance,0));
 assert(near(C27GlassRoundedRectSDF(0,50,30,50,30).distance,0));
 assert(near(C27GlassRoundedRectSDF(90,0,90,24,24).distance,0));
 assert(near(C27GlassRoundedRectSDF(50,0,50,50,12).distance,0));
 assert(near(C27GlassRoundedRectSDF(50,0,50,50,0).distance,0));
 assert(isinf(C27GlassRoundedRectSDF(0,0,0,10,1).distance));
 assert(C27GlassRasterScale(NAN,10,2,3,2048,1048576)==0);
 unsigned cases=0;
 for(int i=0;i<=128;i++){
  const double t=i/128.0;
  const double sizes[][2]={{60+330*t,60+800*t},{60+800*t,60+330*t},
     {60+120*t,60},{60,60+180*t},{60+1960*t,60+1960*t},{2,2+130*t}};
  for(unsigned j=0;j<sizeof(sizes)/sizeof(*sizes);j++){
   double w=sizes[j][0], h=sizes[j][1], r=fmin(w,h)/2;
   assert(near(C27GlassRoundedRectSDF(w/2,0,w/2,h/2,r).distance,0));
   assert(near(C27GlassRoundedRectSDF(0,h/2,w/2,h/2,r).distance,0));
   double d=C27GlassRoundedRectSDF(w/3,h/3,w/2,h/2,r).distance;
   assert(near(d,C27GlassRoundedRectSDF(h/3,w/3,h/2,w/2,r).distance));
   for(int p=2;p<=4;p++)for(int k=0;k<2;k++){
    double margin=k?17:2, preferred=k?2:p;
    double sc=C27GlassRasterScale(w,h,margin,preferred,2048,1048576);
    double ew=ceil((w+2*margin)*sc), eh=ceil((h+2*margin)*sc);
    assert(sc>0 && sc<=preferred && ew>0 && eh>0);
    assert(ew<=2048 && eh<=2048 && ew*eh<=1048576);
    cases++;
   }
  }
 }
 for(int theta=0;theta<360;theta++)for(int x=-10;x<=10;x++){
  double angle=theta*acos(-1.0)/180, nx=cos(angle), ny=sin(angle), d=x/10.;
  double a=C27GlassRimCoverage(d,nx,ny);
  assert(a>=0 && a<=1 && near(a+C27GlassRimCoverage(-d,nx,ny),1));
  cases++;
 }
 // A 1.5-second spring must not finish at the old 0.6-second deadline.
 unsigned settled=0;
 for(int frame=0;frame<180;frame++){
  settled=C27GlassSettledFrames(settled,1,1); assert(settled==0);
 }
 settled=C27GlassSettledFrames(settled,1,0); assert(settled==1);
 settled=C27GlassSettledFrames(settled,1,1); assert(settled==0);
 settled=C27GlassSettledFrames(0,0,0); assert(settled==0);
 settled=C27GlassSettledFrames(settled,1,0); assert(settled==1);
 settled=C27GlassSettledFrames(settled,1,0); assert(settled==2);
 assert(C27GlassSettledFrames(2,1,0)==2);
 for(int size=2;size<=1024;size+=7)for(int sc=1;sc<=3;sc++){
  for(int margin=2;margin<=17;margin+=15){
   double cap=C27GlassStretchInset(size,size/2.0,margin,sc);
   assert(isfinite(cap) && cap>=0 && cap<0.5);
   double total=size+2*margin;
   assert((1-2*cap)*total*sc>=1-1e-8);
   cases++;
  }
 }
 assert(C27GlassStretchInset(NAN,10,2,3)==0);
 assert(C27GlassStretchInset(60,30,2,0)==0);
 // Capsule stretch keeps each end cap and rim at its source thickness.
 double cap=C27GlassStretchInset(200,30,2,3);
 assert(near(cap*204,152/3.0+2));
 printf("GLASS_GEOMETRY_OK %u cases\n",cases);
}
'''
with tempfile.TemporaryDirectory() as tmp:
    p = Path(tmp)
    source = p / 'geometry.c'
    source.write_text(code)
    subprocess.run([os.environ.get('CC', 'cc'), '-std=c99', '-Wall', '-Wextra', '-Werror',
                    '-I', str(root), str(source), '-lm', '-o', str(p/'geometry')], check=True)
    subprocess.run([str(p/'geometry')], check=True)
renderer = (root/'C27GlassView.m').read_text()
assert 'effectWithStyle:UIBlurEffectStyleLight' in renderer
assert 'SystemChromeMaterial' not in renderer
assert '[self c27Preview:spec]' in renderer and '_resizeShadow.shadowPath' in renderer
assert '[view c27Revoke]' in renderer
host = (root/'C27GlassHost.m').read_text()
assert '_expandedModule' in host and 'ControlCenterModuleBackground' in host
assert 'anchor.layer.mask==b.blank' in host
assert 'MSHookMessageEx(materialClass' not in host
print('GLASS_INTEGRATION_SOURCE_OK (not UIKit runtime verification)')

# Lock the three ported raster effects separately from the configurable tint.
import hashlib
assert 'static C27EdgePixel C27EvaluateEdge' in renderer and 'C27GlassRoundedRectAxis' in (root/'C27GlassMath.h').read_text()
assert 'C27RenderShadow' in renderer and 'BYTE_EXACT_PRODUCTION_OK' in (root/'tools/test_glass_performance.py').read_text()
assert '_tintLayer' not in renderer and 'colorWithRed:0.38 green:0.43 blue:0.52' not in renderer
assert 'tint.backgroundColor=[UIColor colorWithWhite:0.40 alpha:' not in host
for name,call in [('Slider','C27GlassVisitSlider(view,scope,seen)'),('Connectivity','C27GlassVisitConnectivity(view,scope,seen)'),('Panels','C27GlassVisitPanels(shell,shellRoot,seen)')]:
    assert '#include "C27Glass'+name+'.inc"' in host and call in host
assert 'finishingCollapse=YES' in host
print('SIX_FIX_INTEGRATION_AND_ORIGINAL_RASTERS_OK')

panels=(root/'C27GlassPanels.inc').read_text()
assert 'C27PanelRetainWhileAttached' in panels and 'C27PanelRetainWhileAttached(b,shellRoot)' in host
assert 'card.superview==host' in panels and 'C27PanelLast' not in panels
connectivity=(root/'C27GlassConnectivity.inc').read_text()
assert 'previewForDismissingMenuWithConfiguration:' in connectivity
assert 'C27GlassBind(surface,scope,YES,NO,radius,seen)' in connectivity
assert 'C27GlassVisitUptime(wrapper,content,seen)' in host
assert 'binding.anchor.layer.presentationLayer' in host and 'followTransitionBounds:' in renderer
print('TRANSITION_SCOPES_AND_TINT_OK')

# Targeted 1.0.4 paths: use the regular round-button plate after state updates
# and one stable media anchor rather than visiting its wrappers and artwork.
assert 'updateForStateChangeAnimated:' in connectivity and 'C27GlassRoundState' in connectivity
assert 'C27GlassBindRound(button,scope,[NSMutableSet set]);' in connectivity
assert 'if (C27MediaAlign(b)) { C27GlassApplyVisibility(b); return; }' in host
assert host.index('if (C27MediaAlign(b))') < host.index('// Match the real affine geometry')
assert 'if ([content isDescendantOfView:shellRoot]) C27GlassBindMedia(content,seen);' in host
assert 'C27GlassBindRound(node,view,seen);' in connectivity
assert host.index('C27GlassIs(b.module,"C27ConnectivityView")') < host.index('CAAnimation *animation=[a.layer')
follow=renderer.split('- (void)followTransitionBounds:',1)[1].split('- (void)endTransitionGeometry',1)[0]
assert follow.index('!C27MakeSpec(') < follow.index('[super setBounds:bounds]')
assert '[self c27Install:cached spec:spec key:key]' in follow and '_installedRaster' in follow
print('ROUND_STATE_AND_MEDIA_HANDOFF_OK (source guards)')

slider = (root/'C27GlassSlider.inc').read_text()
assert 'C27GlassInstallSliders' in host and 'C27GlassInstallSliders' in slider
assert 'C27SliderSyncGeometry' in slider and 'C27SliderStopObserving' in host
assert '_handleFluidSliderInteractionUpdate:' in slider and 'layoutElasticContentViews' in slider
assert 'primarySlider' in slider and 'b.sliderTrack' in host
assert 'C27GlassRefreshRound(view)' in host and 'C27MediaClosing==content && C27MediaLink' in host
assert 'C27GlassShouldUseContinuous(spec.width,spec.height,spec.radius)' in renderer
assert 'kCACornerCurveContinuous' in renderer and 'C27GlassContinuousRectSDF' in renderer
print('SLIDER_AND_FOUR_FIX_GUARDS_OK')

# Native expansion can reparent the track backdrop independently of the
# slider host. The Glass sibling must follow in the same live window/root.
assert 'static BOOL C27SliderCanFollowAnchor(UIView *slider, UIView *anchor)' in slider
assert '[slider isDescendantOfView:root] && [anchor isDescendantOfView:root]' in slider
assert 'static BOOL C27SliderRehomeGlass(C27GlassBinding *binding, UIView *anchor)' in slider
assert 'UIView *host=binding.inside ? anchor : anchor.superview;' in slider
align=slider.split('static BOOL C27SliderAlignLayer(UIView *slider, C27SliderSelection *selection, BOOL livePresentation) {',1)[1].split('@interface C27SliderSpringObserver',1)[0]
assert 'C27SliderCanFollowAnchor(slider,anchor)' in align
assert 'C27SliderRehomeGlass(binding,anchor)' in align
assert 'C27GlassVisibleInModule(anchor,slider)' not in align
assert align.index('C27SliderSampleGeometry(') < align.index('C27SliderRehomeGlass(')
assert align.index('binding.geometrySynchronized=NO;') < align.index('C27SliderSampleGeometry(')
assert align.index('binding.geometrySynchronized=YES;') < align.index('C27GlassApplyVisibility(binding);')
assert 'binding.module &&' in align
assert 'CATransform3DEqualToTransform(sample.sublayerTransform,CATransform3DIdentity)' in align
visibility=host.split('static void C27GlassApplyVisibility(C27GlassBinding *b) {',1)[1].split('@implementation C27GlassBinding',1)[0]
assert visibility.index('!b.module') < visibility.index('C27GlassRestoreMask(b);') < visibility.index('return;')
assert 'C27SliderUpdateColorLease(b);' in visibility
assert 'if (b && b.sliderOwner)' in host
assert 'if (b && b.sliderTrack && b.sliderOwner)' not in host
assert 'binding.restoreOwnedAppearance=^{ [lease restore]; };' in slider
assert '!binding.geometrySynchronized) { [self restore]; return; }' in slider
hook=slider.split('static void C27SliderSyncHook(',1)[1].split('#define C27_SLIDER_CLASS_HOOKS',1)[0]
assert hook.index('C27SliderBackgroundChanged') < hook.index('C27SliderRefreshOwner(')
assert 'C27SliderBackgroundChanged(slider,binding)' in slider
track=slider.split('static void C27SliderTrack(',1)[1].split('static BOOL C27GlassVisitSlider',1)[0]
assert track.index('!C27SliderWithin(old.anchor,slider)') < track.index('C27GlassDetach(old)')
assert '[seen addObject:old.anchor];' in track and 'C27GlassApplyVisibility(old);' in track
assert '!finishingCollapse && C27SliderRetainReparentedBinding(b,shellRoot)' in host
retain=slider.split('static BOOL C27SliderRetainReparentedBinding(',1)[1].split('static void C27SliderBeginShellTransition',1)[0]
assert 'C27SliderOwnsReparentedBinding(binding,root)' in retain
assert 'C27SliderSyncGeometry(binding.sliderOwner)' in retain
assert 'c27SliderDeadline' not in retain and 'c27SliderAnimating' not in retain
ownership=slider.split('static BOOL C27SliderOwnsReparentedBinding(',1)[1].split('// During expand/collapse',1)[0]
assert 'selection.binding!=binding' in ownership and 'C27GlassDedicatedMaterial(anchor)' in ownership
assert 'objc_getAssociatedObject(anchor,&bindingKey)!=binding' in ownership
adopt=slider.split('static void C27SliderAdoptBinding(',1)[1].split('static void C27SliderTrack(',1)[0]
assert 'binding.sliderOwner=slider;' in adopt and '@property(nonatomic, weak) UIView *sliderOwner;' in host
assert 'if (oldSelection.binding==binding) oldSelection.binding=nil;' in adopt
assert '[c27SliderAnimating removeObject:previous];' in adopt
assert 'C27SliderAdoptBinding(slider,selection,binding);' in track
stale=track.split('if (old && old.sliderOwner!=slider)',1)[1].split('// A live, already-owned material',1)[0]
assert 'selection.binding=nil;' in stale and 'old=nil;' in stale and 'C27GlassDetach' not in stale
assert track.index('old.sliderOwner!=slider') < track.index('C27GlassDetach(old)')
assert 'c27SliderDeadline' not in ownership and 'c27SliderAnimating' not in ownership
external=track.split('// A live, already-owned material',1)[1].split('UIView *anchor=nil;',1)[0]
assert 'C27SliderOwnsReparentedBinding' in external and 'c27SliderAnimating' not in external
assert 'CACurrentMediaTime()' not in external
print('SLIDER_REPARENT_HANDOFF_GUARDS_OK (source scope; native animation not simulated)')

assert 'colorWithWhite:0.40 alpha:0.30' in renderer and '_neutralTintLayer' in renderer
assert 'kCACornerCurveCircular' in renderer and '_material.layer.cornerCurve=continuous' not in renderer
assert 'C27LookupCachedRaster' in renderer and 'C27CacheEntries = 64' in renderer
assert '_transitionRimLayer' in renderer and '_transitionRimMask' in renderer and 'c27SetTransitionRimActive:' in renderer
assert '_transitionShadowLayer' in renderer and '_transitionShadeLayer' in renderer and '_transitionShadeMask' in renderer
assert '_transitionRimGroup' in renderer and '_transitionInnerGlowLayer' in renderer
assert 'C27SetGaussianBackdropGroupName' in renderer and 'c27SyncBackdropActive' in renderer
assert 'C27MediaClockAttach' in host and 'C27GlassMuteHearingCardSurfaces' in host
assert 'C27GlassShellIsScrolling' in host and 'C27GlassRefreshSingleModule' in host
assert '{"C27FocusButton", "_normal"' not in host and 'if (C27GlassIs(view,"C27FocusButton")) return;' in host
assert 'C27FastExpandDelegate' in (root/'C27IOS27Experience.m').read_text()
assert 'C27PillFiniteLineRect' in (root/'C27GlassPillRadius.inc').read_text()
assert 'setValue:@YES forKey:@"reducesCaptureBitDepth"' not in (root/'C27GaussianBackdrop.h').read_text()
assert 'trimMemoryCaches' in renderer and 'trimMemoryCaches' in host
assert 'C27GlassSuppressSurface' in host and 'p.clipsToBounds=NO' in host
print('ALL_MODULES_EDGE_FLASH_AND_TINT_OK')

assert 'C27GlowProfile(depth / 1.35, dark) * (1.30 * 1.40 * 1.50)' in renderer
assert 'colorWithRed:0.46 green:0.44 blue:0.41 alpha:0.10' in renderer
assert 'CALayer *tints[2]={_neutralTintLayer,_warmTintLayer};' in renderer
assert '_warmTintLayer.hidden=YES' in renderer
refresh=renderer.split('- (void)c27RefreshGeometry {',1)[1].split('- (void)c27LayoutTints:',1)[0]
assert 'if (_installedRaster) [self c27RetargetRaster:spec]' in refresh
assert 'if (!sameGeometry) [self c27Preview:spec]' not in refresh
retarget=renderer.split('- (void)c27RetargetRaster:(C27GlassSpec)s {',1)[1].split('- (void)c27Preview:',1)[0]
assert 'C27GlassStretchInset' in retarget and 'contentsCenter' in retarget
assert '_shadowLayer.hidden=_shadeLayer.hidden=_glowLayer.hidden=NO' in retarget
end=renderer.split('- (void)endTransitionGeometry {',1)[1].split('- (void)setBounds:',1)[0]
assert '[self c27ScheduleImmediate:YES]' in end
assert renderer.count('[self c27LayoutTints:body radius:')==3
print('TRANSITION_FINAL_HANDOFF_NINESLICE_WARM_TINT_OK (source + geometry, not device)')
finish=host.split('static void C27GlassFinish(',1)[1].split('static void C27GlassEditing',1)[0]
assert 'C27MediaStop();' not in finish and 'C27MediaFinishing=YES' in finish
assert 'C27MediaSettledFrames>=2' in host
assert 'C27GlassSettledFrames' in host and 'C27GlassSettledFrames' in slider
assert 'CACurrentMediaTime()+0.6' not in slider
assert 'C27GlassChainInFlight(anchor)' in slider
stop=slider.split('static void C27SliderStopObserving(void) {',1)[1].split('static BOOL C27SliderCanFollowAnchor(',1)[0]
assert stop.index('C27SliderAlignLayer(slider,selection,NO)') < stop.index('if (selection.followingGeometry)')
print('MEDIA_SLIDER_SETTLED_HANDOFF_OK (production helper execution + source guards)')

compact=renderer.split('- (BOOL)c27InstallCompact:(C27GlassSpec)target',1)[1].split('- (void)c27LayoutTints:',1)[0]
assert 'source=target' in compact and 'C27GlassCompactExtent' in compact
assert 'source.radius=' not in compact and 'source.scale=' not in compact
assert '[self c27InstallCompact:spec key:key]' in follow
assert '_installedCompact' in renderer
assert 'C27SliderBeginShellTransition(shell,module);' in host
expand=host.split('static void C27GlassExpand(',1)[1].split('// The native animator',1)[0]
assert expand.index('C27SliderBeginShellTransition')<expand.index('if (expandOriginal)')
assert 'C27GlassGeometryAnimation' in host and 'v=v.superview' in host
assert 'C27SliderObservedAnchor(anchor)' in host
assert '(CGRect){CGPointZero,bounds.size}' in slider
assert 'glass.layer.position=CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds))' in slider
assert 'glass.layer.transform=CATransform3DIdentity' in slider
print('PRECOMMIT_PARENT_CHAIN_CURRENT_RADIUS_OK (not device)')

# Edit-mode outlines are NOT the optical rim or either accessory control.
edit=host.split('static void C27GlassUpdateEditBorder(',1)[1].split('static void C27GlassBind(',1)[0]
assert 'C27GlassIs(view,"C27EditBorderView")' in edit
assert 'C27GlassSuppressSurface(C27GlassIvar(view,"_border"),active)' in edit
assert '[view isDescendantOfView:root]' in edit
assert 'C27GlassUpdateEditBorder(C27GlassIvar(wrapper,"_editBorder"))' in host
assert 'C27GlassInstallEditBorders();' in host
assert 'updateModuleBounds:cornerRadius:' in edit
assert '@[@"{CGRect={CGPoint=dd}{CGSize=dd}}",@"d"]' in edit
assert 'static BOOL installed[2];' in edit
assert edit.index('installed[i]=YES;') < edit.index('MSHookMessageEx(')
for forbidden in ('_closeBox','_resizeHandle','removeFromSuperview','setHidden:',
                  'userInteractionEnabled','gestureRecognizers','borderWidth=','_glowLayer','_shadeLayer'):
    assert forbidden not in edit,forbidden
assert edit.index('editBorderWindowOriginal)(view,cmd)') < edit.index('C27GlassUpdateEditBorder(view);')
cleanup=host.split('void C27GlassEndPresentation(void) {',1)[1].split('static void C27GlassQueueRefresh',1)[0]
assert 'if (C27FiveIsPresented()) return;' in cleanup
assert 'for (C27GlassSuppression *s in suppressions.allObjects) [s restore];' in cleanup
print('EDIT_OUTLINE_ONLY_SCOPE_ABI_AND_RESTORE_GUARDS_OK (source guards, not device)')
