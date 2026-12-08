#!/usr/bin/env python3
"""Run extracted production ownership/retention on Foundation view stand-ins, not UIKit."""
import argparse, platform, subprocess, tempfile
from pathlib import Path
root=Path(__file__).resolve().parents[1]
slider=(root/'C18GlassSlider.inc').read_text()
def function(name):
    signature=('static UIView *' if name=='C18SliderCurrentBackground' else
               'static void ' if name in ('C18SliderAdoptBinding','C18SliderSyncHook') else 'static BOOL ')
    start=slider.index(signature+name+'(')
    brace=slider.index('{',start);depth=1;i=brace+1
    while depth:
        if slider[i]=='{':depth+=1
        if slider[i]=='}':depth-=1
        i+=1
    return slider[start:i]
prefix=r'''
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <assert.h>
#include <string.h>
@interface UIView : NSObject
@property(nonatomic,weak) UIView *parent;
@property(nonatomic,strong) UIView *window;
@property(nonatomic,strong) UIView *backgroundView;
@property(nonatomic,strong) UIView *materialView;
@property(nonatomic,strong) UIView *valueIndicatorClippingView;
@property(nonatomic,strong) UIView *glyphContainerView;
@property(nonatomic,strong) NSArray *interactions;
@property(nonatomic) BOOL hidden;
@property(nonatomic) BOOL material;
@property(nonatomic) BOOL dedicated;
- (BOOL)isDescendantOfView:(UIView *)view;
- (UIView *)superview;
@end
@implementation UIView
- (UIView *)superview { return _parent; }
- (BOOL)isDescendantOfView:(UIView *)view {
    for (UIView *p=self;p;p=p.parent) if(p==view) return YES;
    return NO;
}
@end
@interface UIControl : UIView @end
@implementation UIControl @end
@interface UIImageView : UIView @end
@implementation UIImageView @end
@interface UILabel : UIView @end
@implementation UILabel @end
@interface C18GlassView : UIView @end
@implementation C18GlassView @end
@interface C18GlassBinding : NSObject
@property(nonatomic,weak) UIView *sliderOwner;
@property(nonatomic,weak) UIView *anchor;
@property(nonatomic,weak) UIView *shellRoot;
@property(nonatomic,weak) UIView *module;
@property(nonatomic) BOOL inside;
@end
@implementation C18GlassBinding
@end
@interface C18SliderSelection : NSObject
@property(nonatomic,weak) C18GlassBinding *binding;
@end
@implementation C18SliderSelection
@end
static char bindingKey,c18SliderSelectionKey;
static UIView *liveRoot;
static NSHashTable<UIView *> *c18SliderAnimating;
static int syncCalls,visibilityCalls,refreshCalls;
static UIView *lastRefresh;
static id C18FiveLiveShell(void){ return liveRoot; }
static UIView *C18GlassIvar(id shell,const char *ivar){
 if (!strcmp(ivar,"_backgroundView")) return ((UIView *)shell).backgroundView;
 if (!strcmp(ivar,"_materialView")) return ((UIView *)shell).materialView;
 return shell;
}
static BOOL C18GlassIs(id view,const char *name){ (void)view;(void)name;return NO; }
static void C18SliderRefreshOwner(UIView *v){assert(v);refreshCalls++;lastRefresh=v;}
static id C18FiveObject(id v,SEL s){ return [v respondsToSelector:s] ? ((id(*)(id,SEL))objc_msgSend)(v,s) : nil; }
static BOOL C18GlassSliderMaterial(UIView *v){return v.material;}
static BOOL C18GlassDedicatedMaterial(UIView *v){return v.dedicated;}
static void C18SliderSyncGeometry(UIView *v){assert(v);syncCalls++;}
static void C18GlassApplyVisibility(C18GlassBinding *b){assert(b);visibilityCalls++;}
static void C18PillSyncSliderView(UIView *v){(void)v;}
'''
body=r'''
static unsigned checks;
#define CHECK(x) do { assert(x);checks++; } while(0)
int main(void){@autoreleasepool {
 UIView *root=[UIView new],*win=[UIView new],*other=[UIView new];liveRoot=root;
 UIView *slider=[UIView new],*anchor=[UIView new],*module=[UIView new];
 module.parent=root;slider.parent=module;anchor.parent=root;
 slider.window=win;anchor.window=win;anchor.material=YES;anchor.dedicated=YES;
 C18GlassBinding *b=[C18GlassBinding new];b.sliderOwner=slider;b.anchor=anchor;b.shellRoot=root;b.module=module;
 C18SliderSelection *selection=[C18SliderSelection new];selection.binding=b;
 objc_setAssociatedObject(slider,&c18SliderSelectionKey,selection,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 objc_setAssociatedObject(anchor,&bindingKey,b,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 CHECK(!C18SliderWithin(anchor,slider));
 // No animator/deadline state exists: already settled external track stays owned.
 for(int i=0;i<120;i++) CHECK(C18SliderRetainReparentedBinding(b,root));
 CHECK(syncCalls==120 && visibilityCalls==120);
 // A remains alive under the root while the getter changes to unrelated B.
 UIView *backgroundB=[UIView new];backgroundB.parent=slider;backgroundB.window=win;
 slider.backgroundView=backgroundB;
 CHECK(C18SliderBackgroundChanged(slider,b));
 CHECK(!C18SliderRetainReparentedBinding(b,root));
 int oldRefresh=refreshCalls,oldSync=syncCalls;
 C18SliderSyncHook(slider);
 CHECK(refreshCalls==oldRefresh+1 && lastRefresh==slider && syncCalls==oldSync);
 slider.backgroundView=nil;
 CHECK(!C18SliderBackgroundChanged(slider,b));
 CHECK(C18SliderRetainReparentedBinding(b,root));
 // iOS 16 legacy restyle hides native _materialView and inserts CC18's own
 // visible background: hidden _materialView must NOT trigger background change.
 UIView *hiddenMat=[UIView new];hiddenMat.parent=slider;hiddenMat.window=win;
 hiddenMat.hidden=YES;slider.materialView=hiddenMat;
 CHECK(C18SliderCurrentBackground(slider)==nil);
 CHECK(!C18SliderBackgroundChanged(slider,b));
 CHECK(C18SliderRetainReparentedBinding(b,root));
 // Visible _materialView (iOS 17) is still recognized as a background change.
 hiddenMat.hidden=NO;
 CHECK(C18SliderCurrentBackground(slider)==hiddenMat);
 CHECK(C18SliderBackgroundChanged(slider,b));
 slider.materialView=nil;
 // A wrapper getter around the same material is not a new background.
 UIView *wrapper=[UIView new];wrapper.parent=slider;wrapper.window=win;
 anchor.parent=wrapper;slider.backgroundView=wrapper;
 CHECK(!C18SliderBackgroundChanged(slider,b));
 oldSync=syncCalls;oldRefresh=refreshCalls;C18SliderSyncHook(slider);
 CHECK(syncCalls==oldSync+1 && refreshCalls==oldRefresh);
 anchor.parent=root;slider.backgroundView=nil;
 CHECK(!C18SliderRetainReparentedBinding(nil,root));
 CHECK(!C18SliderRetainReparentedBinding(b,nil));
 CHECK(!C18SliderRetainReparentedBinding(b,other));
 b.inside=YES;CHECK(!C18SliderRetainReparentedBinding(b,root));b.inside=NO;
 b.module=nil;CHECK(!C18SliderRetainReparentedBinding(b,root));b.module=module;
 b.shellRoot=other;CHECK(!C18SliderRetainReparentedBinding(b,root));b.shellRoot=root;
 anchor.window=nil;CHECK(!C18SliderRetainReparentedBinding(b,root));anchor.window=other;
 CHECK(!C18SliderRetainReparentedBinding(b,root));anchor.window=win;
 slider.window=nil;CHECK(!C18SliderRetainReparentedBinding(b,root));slider.window=win;
 anchor.parent=other;CHECK(!C18SliderRetainReparentedBinding(b,root));anchor.parent=root;
 slider.parent=other;CHECK(!C18SliderRetainReparentedBinding(b,root));slider.parent=module;
 selection.binding=nil;CHECK(!C18SliderRetainReparentedBinding(b,root));selection.binding=b;
 C18GlassBinding *foreign=[C18GlassBinding new];
 objc_setAssociatedObject(anchor,&bindingKey,foreign,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 CHECK(!C18SliderRetainReparentedBinding(b,root));
 objc_setAssociatedObject(anchor,&bindingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 CHECK(!C18SliderRetainReparentedBinding(b,root));
 objc_setAssociatedObject(anchor,&bindingKey,b,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 anchor.material=NO;CHECK(!C18SliderRetainReparentedBinding(b,root));anchor.material=YES;
 anchor.dedicated=NO;CHECK(!C18SliderRetainReparentedBinding(b,root));anchor.dedicated=YES;
 anchor.interactions=@[@1];CHECK(!C18SliderRetainReparentedBinding(b,root));anchor.interactions=@[];
 slider.valueIndicatorClippingView=anchor;CHECK(!C18SliderRetainReparentedBinding(b,root));slider.valueIndicatorClippingView=nil;
 slider.glyphContainerView=anchor;CHECK(!C18SliderRetainReparentedBinding(b,root));slider.glyphContainerView=nil;
 UIView *child=[UIView new];child.parent=anchor;slider.valueIndicatorClippingView=child;
 CHECK(!C18SliderRetainReparentedBinding(b,root));slider.valueIndicatorClippingView=nil;
 CHECK(C18SliderRetainReparentedBinding(b,root));
 // Native reuse A -> B must invalidate A, without detaching B's material.
 c18SliderAnimating=[NSHashTable weakObjectsHashTable];[c18SliderAnimating addObject:slider];
 UIView *sliderB=[UIView new];sliderB.parent=module;sliderB.window=win;
 C18SliderSelection *selectionB=[C18SliderSelection new];
 objc_setAssociatedObject(sliderB,&c18SliderSelectionKey,selectionB,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 C18SliderAdoptBinding(sliderB,selectionB,b);
 CHECK(!selection.binding && selectionB.binding==b && b.sliderOwner==sliderB);
 CHECK(![c18SliderAnimating containsObject:slider]);
 CHECK(test_track_old(slider)==nil);CHECK(C18SliderRetainReparentedBinding(b,root));
 // Inject an old alias: execute the actual Track guard, not a model of it.
 selection.binding=b;[c18SliderAnimating addObject:slider];
 CHECK(test_track_old(slider)==nil && !selection.binding);
 CHECK(![c18SliderAnimating containsObject:slider]);
 CHECK(selectionB.binding==b && objc_getAssociatedObject(anchor,&bindingKey)==b);
 C18SliderAdoptBinding(slider,selection,b);
 CHECK(!selectionB.binding && selection.binding==b && b.sliderOwner==slider);
 // A previous owner now points elsewhere: do not clear that foreign choice.
 selectionB.binding=foreign;b.sliderOwner=sliderB;
 C18SliderAdoptBinding(slider,selection,b);
 CHECK(selectionB.binding==foreign && selection.binding==b);
 CHECK(C18SliderRetainReparentedBinding(b,root));
 // Weak owner must not prolong a detached native slider's lifetime.
 __weak UIView *weakOwner;
 @autoreleasepool {
  UIView *temporary=[UIView new];weakOwner=temporary;b.sliderOwner=temporary;
 }
 CHECK(!weakOwner && !b.sliderOwner);CHECK(!C18SliderRetainReparentedBinding(b,root));
 b.sliderOwner=slider;CHECK(C18SliderRetainReparentedBinding(b,root));
 b.anchor=nil;CHECK(!C18SliderRetainReparentedBinding(b,root));b.anchor=anchor;
 // Presentation exit: native ownership association removed, no retained lease.
 objc_setAssociatedObject(anchor,&bindingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 CHECK(!C18SliderRetainReparentedBinding(b,root));
 printf("SLIDER_OWNERSHIP_FOUNDATION_OK %u checks (production predicates; no UIKit animation)\n",checks);
}return 0;}
'''
start=slider.index('    if (old && old.sliderOwner!=slider)')
end=slider.index('    // A live, already-owned material',start)
track_guard='static C18GlassBinding *test_track_old(UIView *slider) {\nC18SliderSelection *selection=objc_getAssociatedObject(slider,&c18SliderSelectionKey);\nC18GlassBinding *old=selection.binding;\n'+slider[start:end]+'return old;\n}\n'
source=prefix+'\n'.join(function(n) for n in ('C18SliderWithin','C18SliderRelated','C18SliderOnTrack','C18SliderCurrentBackground','C18SliderBackgroundChanged','C18SliderCanFollowAnchor','C18SliderOwnsReparentedBinding','C18SliderRetainReparentedBinding','C18SliderAdoptBinding','C18SliderSyncHook'))+'\n'+track_guard+body
parser=argparse.ArgumentParser();parser.add_argument('--syntax-only',action='store_true');a=parser.parse_args()
with tempfile.TemporaryDirectory() as d:
 p=Path(d);f=p/'ownership.m';f.write_text(source)
 if a.syntax_only:
  for arch in ('arm64','arm64e'):
   subprocess.run(['clang','-fsyntax-only','-fobjc-arc','-fblocks','-Wall','-Wextra','-Werror','-isysroot','/opt/theos/sdks/iPhoneOS16.5.sdk','-target',arch+'-apple-ios15.0',str(f)],check=True)
  print('SLIDER_OWNERSHIP_DUAL_SYNTAX_OK (not execution)')
 else:
  if platform.system()!='Darwin':raise SystemExit('Foundation execution requires macOS; use --syntax-only on Alpine')
  subprocess.run(['xcrun','--sdk','macosx','clang','-fobjc-arc','-fblocks','-O2','-Wall','-Wextra','-Werror','-framework','Foundation',str(f),'-o',str(p/'ownership')],check=True)
  subprocess.run([str(p/'ownership')],check=True)
