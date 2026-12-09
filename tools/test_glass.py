#!/usr/bin/env python3
"""Exercise the actual raster geometry helpers; UIKit integration needs a device."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
code = r'''
#include "C18GlassMath.h"
#include <assert.h>
#include <stdio.h>
static int near(double x,double y){return fabs(x-y)<1e-8;}
int main(void){
 assert(near(C18GlassRoundedRectSDF(30,40,50,50,50).distance,0));
 assert(near(C18GlassRoundedRectSDF(0,50,30,50,30).distance,0));
 assert(near(C18GlassRoundedRectSDF(90,0,90,24,24).distance,0));
 assert(near(C18GlassRoundedRectSDF(50,0,50,50,12).distance,0));
 assert(near(C18GlassRoundedRectSDF(50,0,50,50,0).distance,0));
 assert(isinf(C18GlassRoundedRectSDF(0,0,0,10,1).distance));
 assert(C18GlassRasterScale(NAN,10,2,3,2048,1048576)==0);
 unsigned cases=0;
 for(int i=0;i<=128;i++){
  const double t=i/128.0;
  const double sizes[][2]={{60+330*t,60+800*t},{60+800*t,60+330*t},
     {60+120*t,60},{60,60+180*t},{60+1960*t,60+1960*t},{2,2+130*t}};
  for(unsigned j=0;j<sizeof(sizes)/sizeof(*sizes);j++){
   double w=sizes[j][0], h=sizes[j][1], r=fmin(w,h)/2;
   assert(near(C18GlassRoundedRectSDF(w/2,0,w/2,h/2,r).distance,0));
   assert(near(C18GlassRoundedRectSDF(0,h/2,w/2,h/2,r).distance,0));
   double d=C18GlassRoundedRectSDF(w/3,h/3,w/2,h/2,r).distance;
   assert(near(d,C18GlassRoundedRectSDF(h/3,w/3,h/2,w/2,r).distance));
   for(int p=2;p<=4;p++)for(int k=0;k<2;k++){
    double margin=k?17:2, preferred=k?2:p;
    double sc=C18GlassRasterScale(w,h,margin,preferred,2048,1048576);
    double ew=ceil((w+2*margin)*sc), eh=ceil((h+2*margin)*sc);
    assert(sc>0 && sc<=preferred && ew>0 && eh>0);
    assert(ew<=2048 && eh<=2048 && ew*eh<=1048576);
    cases++;
   }
  }
 }
 for(int theta=0;theta<360;theta++)for(int x=-10;x<=10;x++){
  double angle=theta*acos(-1.0)/180, nx=cos(angle), ny=sin(angle), d=x/10.;
  double a=C18GlassRimCoverage(d,nx,ny);
  assert(a>=0 && a<=1 && near(a+C18GlassRimCoverage(-d,nx,ny),1));
  cases++;
 }
 // A 1.5-second spring must not finish at the old 0.6-second deadline.
 unsigned settled=0;
 for(int frame=0;frame<180;frame++){
  settled=C18GlassSettledFrames(settled,1,1); assert(settled==0);
 }
 settled=C18GlassSettledFrames(settled,1,0); assert(settled==1);
 settled=C18GlassSettledFrames(settled,1,1); assert(settled==0);
 settled=C18GlassSettledFrames(0,0,0); assert(settled==0);
 settled=C18GlassSettledFrames(settled,1,0); assert(settled==1);
 settled=C18GlassSettledFrames(settled,1,0); assert(settled==2);
 assert(C18GlassSettledFrames(2,1,0)==2);
 for(int size=2;size<=1024;size+=7)for(int sc=1;sc<=3;sc++){
  for(int margin=2;margin<=17;margin+=15){
   double cap=C18GlassStretchInset(size,size/2.0,margin,sc);
   assert(isfinite(cap) && cap>=0 && cap<0.5);
   double total=size+2*margin;
   assert((1-2*cap)*total*sc>=1-1e-8);
   cases++;
  }
 }
 assert(C18GlassStretchInset(NAN,10,2,3)==0);
 assert(C18GlassStretchInset(60,30,2,0)==0);
 // Capsule stretch keeps each end cap and rim at its source thickness.
 double cap=C18GlassStretchInset(200,30,2,3);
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
renderer = (root/'C18GlassView.m').read_text()
assert 'effectWithStyle:UIBlurEffectStyleLight' in renderer
assert 'SystemChromeMaterial' not in renderer
assert '[self c18Preview:spec]' in renderer and '_resizeShadow.shadowPath' in renderer
assert '[view c18Revoke]' in renderer
host = (root/'C18GlassHost.m').read_text()
assert '_expandedModule' in host and 'ControlCenterModuleBackground' in host
assert 'anchor.layer.mask==b.blank' in host
assert 'MSHookMessageEx(materialClass' not in host
print('GLASS_INTEGRATION_SOURCE_OK (not UIKit runtime verification)')

# Lock the three ported raster effects separately from the configurable tint.
import hashlib
assert 'static C18EdgePixel C18EvaluateEdge' in renderer and 'C18GlassRoundedRectAxis' in (root/'C18GlassMath.h').read_text()
assert 'C18RenderShadow' in renderer and 'BYTE_EXACT_PRODUCTION_OK' in (root/'tools/test_glass_performance.py').read_text()
assert '_tintLayer' not in renderer and 'colorWithRed:0.38 green:0.43 blue:0.52' not in renderer
assert 'tint.backgroundColor=[UIColor colorWithWhite:0.40 alpha:' not in host
for name,call in [('Slider','C18GlassVisitSlider(view,scope,seen)'),('Connectivity','C18GlassVisitConnectivity(view,scope,seen)'),('Panels','C18GlassVisitPanels(shell,shellRoot,seen)')]:
    assert '#include "C18Glass'+name+'.inc"' in host and call in host
assert 'finishingCollapse=YES' in host
print('SIX_FIX_INTEGRATION_AND_ORIGINAL_RASTERS_OK')

panels=(root/'C18GlassPanels.inc').read_text()
assert 'C18PanelRetainWhileAttached' in panels and 'C18PanelRetainWhileAttached(b,shellRoot)' in host
assert 'card.superview==host' in panels and 'C18PanelLast' not in panels
connectivity=(root/'C18GlassConnectivity.inc').read_text()
assert 'previewForDismissingMenuWithConfiguration:' in connectivity
assert 'C18GlassBind(surface,scope,YES,NO,radius,seen)' in connectivity
assert 'C18GlassVisitUptime(wrapper,content,seen)' in host
assert 'binding.anchor.layer.presentationLayer' in host and 'followTransitionBounds:' in renderer
print('TRANSITION_SCOPES_AND_TINT_OK')

# Targeted 1.0.4 paths: use the regular round-button plate after state updates
# and one stable media anchor rather than visiting its wrappers and artwork.
assert 'updateForStateChangeAnimated:' in connectivity and 'C18GlassRoundState' in connectivity
assert 'C18GlassBindRound(button,scope,[NSMutableSet set]);' in connectivity
assert 'if (C18MediaAlign(b)) { C18GlassApplyVisibility(b); return; }' in host
assert host.index('if (C18MediaAlign(b))') < host.index('// Match the real affine geometry')
assert 'if ([content isDescendantOfView:shellRoot]) C18GlassBindMedia(content,seen);' in host
assert 'C18GlassBindRound(node,view,seen);' in connectivity
assert host.index('C18GlassIs(b.module,"C18ConnectivityView")') < host.index('CAAnimation *animation=[a.layer')
follow=renderer.split('- (void)followTransitionBounds:',1)[1].split('- (void)endTransitionGeometry',1)[0]
assert follow.index('!C18MakeSpec(') < follow.index('[super setBounds:bounds]')
assert '[self c18Install:cached spec:spec key:key]' in follow and '_installedRaster' in follow
print('ROUND_STATE_AND_MEDIA_HANDOFF_OK (source guards)')

slider = (root/'C18GlassSlider.inc').read_text()
assert 'C18GlassInstallSliders' in host and 'C18GlassInstallSliders' in slider
assert 'C18SliderSyncGeometry' in slider and 'C18SliderStopObserving' in host
assert '_handleFluidSliderInteractionUpdate:' in slider and 'layoutElasticContentViews' in slider
assert 'primarySlider' in slider and 'b.sliderTrack' in host
assert 'C18GlassRefreshRound(view)' in host and 'C18MediaClosing==content && C18MediaLink' in host
assert 'C18GlassShouldUseContinuous(spec.width,spec.height,spec.radius)' in renderer
assert 'kCACornerCurveContinuous' in renderer and 'C18GlassContinuousRectSDF' in renderer
print('SLIDER_AND_FOUR_FIX_GUARDS_OK')

# Native expansion can reparent the track backdrop independently of the
# slider host. The Glass sibling must follow in the same live window/root.
assert 'static BOOL C18SliderCanFollowAnchor(UIView *slider, UIView *anchor)' in slider
assert '[slider isDescendantOfView:root] && [anchor isDescendantOfView:root]' in slider
assert 'static BOOL C18SliderRehomeGlass(C18GlassBinding *binding, UIView *anchor)' in slider
assert 'UIView *host=binding.inside ? anchor : anchor.superview;' in slider
align=slider.split('static BOOL C18SliderAlignLayer(UIView *slider, C18SliderSelection *selection, BOOL livePresentation) {',1)[1].split('@interface C18SliderSpringObserver',1)[0]
assert 'C18SliderCanFollowAnchor(slider,anchor)' in align
assert 'C18SliderRehomeGlass(binding,anchor)' in align
assert 'C18GlassVisibleInModule(anchor,slider)' not in align
assert align.index('C18SliderSampleGeometry(') < align.index('C18SliderRehomeGlass(')
assert align.index('binding.geometrySynchronized=NO;') < align.index('C18SliderSampleGeometry(')
assert align.index('binding.geometrySynchronized=YES;') < align.index('C18GlassApplyVisibility(binding);')
assert 'binding.module &&' in align
assert 'CATransform3DEqualToTransform(sample.sublayerTransform,CATransform3DIdentity)' in align
visibility=host.split('static void C18GlassApplyVisibility(C18GlassBinding *b) {',1)[1].split('@implementation C18GlassBinding',1)[0]
assert visibility.index('!b.module') < visibility.index('C18GlassRestoreMask(b);') < visibility.index('return;')
assert 'C18SliderUpdateColorLease(b);' in visibility
assert 'if (b && b.sliderOwner)' in host
assert 'if (b && b.sliderTrack && b.sliderOwner)' not in host
assert 'binding.restoreOwnedAppearance=^{ [lease restore]; };' in slider
assert '!binding.geometrySynchronized) { [self restore]; return; }' in slider
hook=slider.split('static void C18SliderSyncHook(',1)[1].split('#define C18_SLIDER_CLASS_HOOKS',1)[0]
assert hook.index('C18SliderBackgroundChanged') < hook.index('C18SliderRefreshOwner(')
assert 'C18SliderBackgroundChanged(slider,binding)' in slider
track=slider.split('static void C18SliderTrack(',1)[1].split('static BOOL C18GlassVisitSlider',1)[0]
assert track.index('!C18SliderWithin(old.anchor,slider)') < track.index('C18GlassDetach(old)')
assert '[seen addObject:old.anchor];' in track and 'C18GlassApplyVisibility(old);' in track
assert '!finishingCollapse && C18SliderRetainReparentedBinding(b,shellRoot)' in host
retain=slider.split('static BOOL C18SliderRetainReparentedBinding(',1)[1].split('static void C18SliderBeginShellTransition',1)[0]
assert 'C18SliderOwnsReparentedBinding(binding,root)' in retain
assert 'C18SliderSyncGeometry(binding.sliderOwner)' in retain
assert 'c18SliderDeadline' not in retain and 'c18SliderAnimating' not in retain
ownership=slider.split('static BOOL C18SliderOwnsReparentedBinding(',1)[1].split('// During expand/collapse',1)[0]
assert 'selection.binding!=binding' in ownership and 'C18GlassDedicatedMaterial(anchor)' in ownership
assert 'objc_getAssociatedObject(anchor,&bindingKey)!=binding' in ownership
adopt=slider.split('static void C18SliderAdoptBinding(',1)[1].split('static void C18SliderTrack(',1)[0]
assert 'binding.sliderOwner=slider;' in adopt and '@property(nonatomic, weak) UIView *sliderOwner;' in host
assert 'if (oldSelection.binding==binding) oldSelection.binding=nil;' in adopt
assert '[c18SliderAnimating removeObject:previous];' in adopt
assert 'C18SliderAdoptBinding(slider,selection,binding);' in track
stale=track.split('if (old && old.sliderOwner!=slider)',1)[1].split('// A live, already-owned material',1)[0]
assert 'selection.binding=nil;' in stale and 'old=nil;' in stale and 'C18GlassDetach' not in stale
assert track.index('old.sliderOwner!=slider') < track.index('C18GlassDetach(old)')
assert 'c18SliderDeadline' not in ownership and 'c18SliderAnimating' not in ownership
external=track.split('// A live, already-owned material',1)[1].split('UIView *anchor=nil;',1)[0]
assert 'C18SliderOwnsReparentedBinding' in external and 'c18SliderAnimating' not in external
assert 'CACurrentMediaTime()' not in external
print('SLIDER_REPARENT_HANDOFF_GUARDS_OK (source scope; native animation not simulated)')

assert 'colorWithWhite:0.40 alpha:0.30' in renderer and '_neutralTintLayer' in renderer
assert 'kCACornerCurveCircular' in renderer and '_material.layer.cornerCurve=continuous' not in renderer
assert 'C18LookupCachedRaster' in renderer and 'C18CacheEntries = 32' in renderer
assert 'C18GlassSuppressSurface' in host and 'p.clipsToBounds=NO' in host
print('ALL_MODULES_EDGE_FLASH_AND_TINT_OK')

assert 'C18GlowProfile(depth / 1.35, dark) * (1.30 * 1.40 * 1.50)' in renderer
assert 'colorWithRed:0.46 green:0.44 blue:0.41 alpha:0.10' in renderer
assert 'CALayer *tints[2]={_neutralTintLayer,_warmTintLayer};' in renderer
assert '_warmTintLayer.hidden=YES' in renderer
refresh=renderer.split('- (void)c18RefreshGeometry {',1)[1].split('- (void)c18LayoutTints:',1)[0]
assert 'if (_installedRaster) [self c18RetargetRaster:spec]' in refresh
assert 'if (!sameGeometry) [self c18Preview:spec]' not in refresh
retarget=renderer.split('- (void)c18RetargetRaster:(C18GlassSpec)s {',1)[1].split('- (void)c18Preview:',1)[0]
assert 'C18GlassStretchInset' in retarget and 'contentsCenter' in retarget
assert '_shadowLayer.hidden=_shadeLayer.hidden=_glowLayer.hidden=NO' in retarget
end=renderer.split('- (void)endTransitionGeometry {',1)[1].split('- (void)setBounds:',1)[0]
assert '[self c18ScheduleImmediate:YES]' in end
assert renderer.count('[self c18LayoutTints:body radius:')==3
print('TRANSITION_FINAL_HANDOFF_NINESLICE_WARM_TINT_OK (source + geometry, not device)')
finish=host.split('static void C18GlassFinish(',1)[1].split('static void C18GlassEditing',1)[0]
assert 'C18MediaStop();' not in finish and 'C18MediaFinishing=YES' in finish
assert 'C18MediaSettledFrames>=2' in host
assert 'C18GlassSettledFrames' in host and 'C18GlassSettledFrames' in slider
assert 'CACurrentMediaTime()+0.6' not in slider
assert 'C18GlassChainInFlight(anchor)' in slider
stop=slider.split('static void C18SliderStopObserving(void) {',1)[1].split('static BOOL C18SliderCanFollowAnchor(',1)[0]
assert stop.index('C18SliderAlignLayer(slider,selection,NO)') < stop.index('if (selection.followingGeometry)')
print('MEDIA_SLIDER_SETTLED_HANDOFF_OK (production helper execution + source guards)')

compact=renderer.split('- (BOOL)c18InstallCompact:(C18GlassSpec)target',1)[1].split('- (void)c18LayoutTints:',1)[0]
assert 'source=target' in compact and 'C18GlassCompactExtent' in compact
assert 'source.radius=' not in compact and 'source.scale=' not in compact
assert '[self c18InstallCompact:spec key:key]' in follow
assert '_installedCompact' in renderer
assert 'C18SliderBeginShellTransition(shell,module);' in host
expand=host.split('static void C18GlassExpand(',1)[1].split('// The native animator',1)[0]
assert expand.index('C18SliderBeginShellTransition')<expand.index('if (expandOriginal)')
assert 'C18GlassGeometryAnimation' in host and 'v=v.superview' in host
assert 'C18SliderObservedAnchor(anchor)' in host
assert '(CGRect){CGPointZero,bounds.size}' in slider
assert 'glass.layer.position=CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds))' in slider
assert 'glass.layer.transform=CATransform3DIdentity' in slider
print('PRECOMMIT_PARENT_CHAIN_CURRENT_RADIUS_OK (not device)')

# Edit-mode outlines are NOT the optical rim or either accessory control.
edit=host.split('static void C18GlassUpdateEditBorder(',1)[1].split('static void C18GlassBind(',1)[0]
assert 'C18GlassIs(view,"C18EditBorderView")' in edit
assert 'C18GlassSuppressSurface(C18GlassIvar(view,"_border"),active)' in edit
assert '[view isDescendantOfView:root]' in edit
assert 'C18GlassUpdateEditBorder(C18GlassIvar(wrapper,"_editBorder"))' in host
assert 'C18GlassInstallEditBorders();' in host
assert 'updateModuleBounds:cornerRadius:' in edit
assert '@[@"{CGRect={CGPoint=dd}{CGSize=dd}}",@"d"]' in edit
assert 'static BOOL installed[2];' in edit
assert edit.index('installed[i]=YES;') < edit.index('MSHookMessageEx(')
for forbidden in ('_closeBox','_resizeHandle','removeFromSuperview','setHidden:',
                  'userInteractionEnabled','gestureRecognizers','borderWidth=','_glowLayer','_shadeLayer'):
    assert forbidden not in edit,forbidden
assert edit.index('editBorderWindowOriginal)(view,cmd)') < edit.index('C18GlassUpdateEditBorder(view);')
cleanup=host.split('void C18GlassEndPresentation(void) {',1)[1].split('static void C18GlassQueueRefresh',1)[0]
assert 'if (C18FiveIsPresented()) return;' in cleanup
assert 'for (C18GlassSuppression *s in suppressions.allObjects) [s restore];' in cleanup
print('EDIT_OUTLINE_ONLY_SCOPE_ABI_AND_RESTORE_GUARDS_OK (source guards, not device)')
