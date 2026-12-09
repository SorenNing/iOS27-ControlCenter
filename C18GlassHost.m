#import "C18GlassHost.h"
#import "C18GlassView.h"
#import "C18GlassMath.h"
#import "C18SliderGeometry.h"
#import "C18SliderAnimation.h"
#import "C18FillMaskAnimation.h"
#import "C18HookRuntime.h"
#import "C18Five.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

typedef struct { const char *name; const char *ivar; BOOL material; } C18GlassTarget;
static const C18GlassTarget targets[] = {
    {"C18ModuleView", "_platter", YES},
    {"C18ConnectivityView", "_backgroundMaterial", YES},
    {"C18NowPlayingView", "_material", YES},
    {"C18ButtonModuleView", "_platter", YES},
    {"C18FocusView", "_background", YES},
    {"C18FocusButton", "_normal", NO},
    {"C18RoundButton", "_normalBackground", NO},
    {"C18Tile", "_material", YES},
    {"C18HomeView", "_platter", YES},
    {"C18HomeTile", "_platter", YES},
    {"C18EffectControl", "_backgroundView", YES},
    {"C18BrightnessView", NULL, NO},
    {"C18VolumeView", NULL, NO},
    {"C18FocusTile", NULL, NO}
};
static Class targetClasses[sizeof(targets)/sizeof(*targets)];
static NSHashTable *bindings;
static char bindingKey;
static Class materialClass;

@interface C18GlassBinding : NSObject
@property(nonatomic, weak) UIView *anchor;
@property(nonatomic, weak) UIView *module;
@property(nonatomic, strong) C18GlassView *glass;
@property(nonatomic, strong) CALayer *blank;
@property(nonatomic, strong) CALayer *originalMask;
@property(nonatomic, strong) CAAnimation *nativeOpacityAnimation;
@property(nonatomic, strong) id sliderClock;
@property(nonatomic, copy) void (^restoreOwnedAppearance)(void);
@property(nonatomic, weak) UIView *shellRoot;
@property(nonatomic, weak) UIView *sliderOwner;
@property(nonatomic, weak) UIView *panelHost;
@property(nonatomic) BOOL ownsMask;
@property(nonatomic) BOOL replace;
@property(nonatomic) BOOL sliderTrack;
@property(nonatomic) BOOL geometrySynchronized;
@property(nonatomic) BOOL inside;
@property(nonatomic) BOOL pausedBackdrop;
@property(nonatomic) BOOL originalBackdropEnabled;
@end

static BOOL C18GlassFiniteRect(CGRect r) {
    return isfinite(r.origin.x) && isfinite(r.origin.y) && isfinite(r.size.width) &&
           isfinite(r.size.height) && r.size.width >= 2 && r.size.height >= 2;
}
// A removed animation key is not sufficient: the compositor may still
// expose its final presentation sample. Wait for geometry to reach the model.
static BOOL C18GlassLayerInFlight(CALayer *layer) {
    CALayer *p=layer.presentationLayer;
    if (!p) return NO;
    return !CGRectEqualToRect(p.bounds,layer.bounds) ||
        !CGPointEqualToPoint(p.position,layer.position) ||
        !CGPointEqualToPoint(p.anchorPoint,layer.anchorPoint) ||
        !CATransform3DEqualToTransform(p.transform,layer.transform) ||
        !CATransform3DEqualToTransform(p.sublayerTransform,layer.sublayerTransform) ||
        fabs(p.cornerRadius-layer.cornerRadius)>0.01;
}
static BOOL C18GlassIs(id view, const char *name) {
    if (!view || !name) return NO;
    // Cache hot class pointers once resolved non-Nil to avoid thousands of
    // global ObjC runtime hash lookups per second during layout/120Hz drags.
    static struct { const char *name; Class cls; } cache[] = {
        {"C18ModuleView", Nil}, {"C18ConnectivityView", Nil}, {"C18NowPlayingView", Nil},
        {"C18ButtonModuleView", Nil}, {"C18FocusView", Nil}, {"C18RoundButton", Nil},
        {"C18Tile", Nil}, {"C18BrightnessView", Nil}, {"C18VolumeView", Nil},
        {"CCUIBaseSliderView", Nil}, {"CCUIContinuousSliderView", Nil}, {"CCUISteppedSliderView", Nil},
        {"MediaControlsVolumeSliderView", Nil}, {"MRUContinuousSliderView", Nil}, {"MRUVolumeSlider", Nil},
        {"C18EditBorderView", Nil}, {"C18BackgroundHolder", Nil}, {"C18ScaledHostView", Nil},
        {"C18ResizeHandle", Nil}
    };
    Class c = Nil;
    for (NSUInteger i = 0; i < sizeof(cache)/sizeof(*cache); i++) {
        if (cache[i].name == name || !strcmp(cache[i].name, name)) {
            c = cache[i].cls;
            if (!c) { c = objc_getClass(name); if (c) cache[i].cls = c; }
            return c && [view isKindOfClass:c];
        }
    }
    c = objc_getClass(name);
    return c && [view isKindOfClass:c];
}
static id C18GlassIvar(id object, const char *name) {
    if (!object || !name) return nil;
    Class cls=object_getClass(object);
    if (NSThread.isMainThread) {
        enum { C18IvarCacheSize = 64 };
        static struct { Class cls; const char *name; Ivar ivar; uint8_t kind; } cache[C18IvarCacheSize];
        uintptr_t h=((uintptr_t)(__bridge void *)cls >> 4) ^ ((uintptr_t)name >> 2);
        NSUInteger slot=(NSUInteger)(h & (C18IvarCacheSize - 1));
        if (cache[slot].cls==cls &&
            (cache[slot].name==name || (cache[slot].name && !strcmp(cache[slot].name,name)))) {
            return cache[slot].kind==1 ? object_getIvar(object,cache[slot].ivar) : nil;
        }
        Ivar ivar=class_getInstanceVariable(cls,name);
        const char *type=ivar ? ivar_getTypeEncoding(ivar) : NULL;
        uint8_t kind=(type && type[0]=='@' && type[1]!='?') ? 1 : 2;
        cache[slot].cls=cls; cache[slot].name=name; cache[slot].ivar=ivar; cache[slot].kind=kind;
        return kind==1 ? object_getIvar(object,ivar) : nil;
    }
    Ivar ivar=class_getInstanceVariable(cls,name);
    const char *type=ivar ? ivar_getTypeEncoding(ivar) : NULL;
    return type && type[0]=='@' && type[1]!='?' ? object_getIvar(object,ivar) : nil;
}
// Only geometry animations should extend the contour observer. An unrelated
// opacity or decorative looping animation must not keep it alive forever.
static BOOL C18GlassGeometryAnimation(CAAnimation *animation) {
    if ([animation isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation *child in ((CAAnimationGroup *)animation).animations)
            if (C18GlassGeometryAnimation(child)) return YES;
        return NO;
    }
    if (![animation isKindOfClass:CAPropertyAnimation.class]) return NO;
    NSString *key=((CAPropertyAnimation *)animation).keyPath;
    if (!key.length) return NO;
    return [key isEqualToString:@"bounds"] || [key hasPrefix:@"bounds."] ||
           [key isEqualToString:@"position"] || [key hasPrefix:@"position."] ||
           [key isEqualToString:@"anchorPoint"] || [key hasPrefix:@"anchorPoint."] ||
           [key isEqualToString:@"transform"] || [key hasPrefix:@"transform."] ||
           [key isEqualToString:@"sublayerTransform"] || [key hasPrefix:@"sublayerTransform."] ||
           [key isEqualToString:@"cornerRadius"] || [key hasPrefix:@"cornerRadius."];
}
// Native expansion animates the rotor/content/ScaledHost, not necessarily
// the material itself. A leaf-only test can stop before an ancestor starts.
static BOOL C18GlassChainInFlight(UIView *anchor) {
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    for (UIView *v=anchor; v; v=v.superview) {
        if (C18GlassLayerInFlight(v.layer)) return YES;
        for (NSString *key in v.layer.animationKeys)
            if (C18GlassGeometryAnimation([v.layer animationForKey:key])) return YES;
        if (v==root) break;
    }
    return NO;
}
static BOOL C18GlassVisibleInModule(UIView *view, UIView *module) {
    if (!view.window || !module.window || view.window!=module.window) return NO;
    for (UIView *v=view; v; v=v.superview) {
        if (v==module) return YES;
        if (v==view.window) return NO;
    }
    return NO;
}
static BOOL C18GlassIsMaterial(id view) {
    return materialClass && [view isKindOfClass:materialClass];
}
static CGFloat C18GlassNativeRadius(UIView *view);
static BOOL C18GlassSliderView(id view);
static BOOL C18GlassSliderMaterial(UIView *view);
static __weak UIView *C18MediaClosing;
static CADisplayLink *C18MediaLink;
static NSUInteger C18MediaGeneration;
static CFTimeInterval C18MediaDeadline;
static BOOL C18MediaFinishing;
static NSUInteger C18MediaSettledFrames;
static void C18MediaStop(void);
static void C18GlassQueueRefresh(void);
static void C18GlassQueueCoalescedRefresh(void);
static NSString *C18GlassBackdropGroupFor(UIView *anchor, UIView *module, BOOL inside, C18GlassBinding *binding);
static BOOL C18SliderClockIsAnimating(C18GlassBinding *binding);
static __weak UIView *c18RefreshExpanded, *c18RefreshDrag, *c18RefreshResize, *c18RefreshResizeFinish;
static BOOL c18RefreshSnapshotActive;
static void C18SliderStopObserving(void);
static void C18SliderReleaseNativeClock(C18GlassBinding *binding);
static void C18SliderSyncGeometry(UIView *slider);
static void C18SliderUpdateColorLease(C18GlassBinding *binding);
static void C18SliderRefreshOwner(UIView *owner);
static void C18SliderBeginShellTransition(id shell, id module);
static BOOL C18SliderObservedAnchor(UIView *anchor);
static BOOL C18MediaAlign(C18GlassBinding *binding);
static void C18PillApplyConnectivityRadius(UIView *view);
static void C18PillApplyNowPlayingRadius(UIView *view);
static BOOL C18PillViewIsExpanded(id view);
static BOOL C18PillSliderShouldBeCapsule(UIView *slider);
static CGFloat C18PillSliderCapsuleRadius(UIView *slider, CGRect bounds, CGFloat nativeRadius);
static void C18PillSyncSliderView(UIView *slider);
static void C18PillSyncSliders(UIView *owner);
static void C18PillUpdateSliderFillMask(UIView *slider, BOOL usePresentation);
static void C18ClockWatchAdd(CALayer *layer);
static void C18ClockWatchRemove(CALayer *layer);
static void C18ClockWatchRemovePtr(uintptr_t ptr);
static BOOL C18FillMaskHasLayerHook(CALayer *layer);
static void C18FillMaskLayerChanged(CALayer *layer);
static void C18FillMaskLayerAdded(CALayer *layer, CAAnimation *animation, NSString *key);
static void C18FillMaskLayerRemoved(CALayer *layer, NSString *key, BOOL all);
static BOOL C18FillMaskNeedsPresentation(UIView *slider);
// Pause/resume underlying CABackdropLayer on masked-out native MTMaterialView /
// UIVisualEffectView surfaces so backboardd skips ~22+ dead blur passes/frame
// while the layer is already hidden behind a zero-bounds mask. Strictly reversible.
static void C18GlassSetBackdropPaused(UIView *view, BOOL paused, BOOL *savedFlag, BOOL *savedEnabled) {
    if (!view || !savedFlag || !savedEnabled) return;
    static Class backdropClass, effectClass;
    static BOOL resolved;
    static SEL getSel, setSel;
    if (!resolved) {
        resolved=YES;
        backdropClass=objc_getClass("CABackdropLayer");
        effectClass=objc_getClass("UIVisualEffectView");
        getSel=sel_registerName("isEnabled");
        setSel=sel_registerName("setEnabled:");
    }
    if (!backdropClass) return;
    CALayer *target=nil;
    if ([view.layer isKindOfClass:backdropClass]) {
        target=view.layer;
    } else if (effectClass && [view isKindOfClass:effectClass]) {
        for (UIView *sub in view.subviews) {
            if ([sub.layer isKindOfClass:backdropClass]) { target=sub.layer; break; }
        }
    }
    if (!target) return;
    Class cls=object_getClass(target);
    if (!C18HookCanInstall(cls,getSel,"B",@[]) || !C18HookCanInstall(cls,setSel,"v",@[@"B"])) return;
    if (paused) {
        BOOL cur=((BOOL(*)(id,SEL))objc_msgSend)(target,getSel);
        if (!*savedFlag) { *savedEnabled=cur; *savedFlag=YES; }
        if (cur) ((void(*)(id,SEL,BOOL))objc_msgSend)(target,setSel,NO);
    } else if (*savedFlag) {
        BOOL cur=((BOOL(*)(id,SEL))objc_msgSend)(target,getSel);
        if (cur!=*savedEnabled) ((void(*)(id,SEL,BOOL))objc_msgSend)(target,setSel,*savedEnabled);
        *savedFlag=NO;
    }
}
static void C18GlassRestoreMask(C18GlassBinding *b) {
    BOOL savedFlag=b.pausedBackdrop, savedEnabled=b.originalBackdropEnabled;
    C18GlassSetBackdropPaused(b.anchor,NO,&savedFlag,&savedEnabled);
    b.pausedBackdrop=savedFlag;
    if (b.ownsMask && b.blank && b.anchor.layer.mask==b.blank)
        b.anchor.layer.mask=b.originalMask;
    b.ownsMask=NO;
    b.originalMask=nil;
}
static void C18GlassDetach(C18GlassBinding *b) {
    if (!b) return;
    C18SliderReleaseNativeClock(b);
    C18GlassRestoreMask(b);
    if (b.restoreOwnedAppearance) b.restoreOwnedAppearance();
    b.restoreOwnedAppearance=nil;
    b.glass.readinessChanged=nil;
    [b.glass removeFromSuperview];
    if (b.anchor) objc_setAssociatedObject(b.anchor,&bindingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [bindings removeObject:b];
}
static void C18GlassApplyVisibility(C18GlassBinding *b) {
    UIView *a=b.anchor;
    if (!a || !b.module || !b.glass.superview || !b.glass.ready ||
        (b.sliderOwner && !b.geometrySynchronized)) {
        C18GlassRestoreMask(b);
        C18SliderUpdateColorLease(b);
        if (!b.glass.hidden) b.glass.hidden=YES;
        return;
    }
    C18SliderUpdateColorLease(b);
    // Do not hand a material back during transient native alpha/hidden values.
    // Reapply only our own mask and never overwrite a native replacement mask.
    if (b.replace && b.glass.ready && (!b.blank || a.layer.mask!=b.blank)) {
        if (a.layer.mask && a.layer.mask!=b.blank) {
            if (!b.glass.hidden) b.glass.hidden=YES;
            return;
        }
        b.originalMask=a.layer.mask;
        if (!b.blank) b.blank=[CALayer layer];
        b.blank.bounds=CGRectZero;
        b.blank.contents=nil;
        a.layer.mask=b.blank;
        b.ownsMask=(a.layer.mask==b.blank);
    }
    if (b.ownsMask && b.blank && a.layer.mask==b.blank) {
        BOOL savedFlag=b.pausedBackdrop, savedEnabled=b.originalBackdropEnabled;
        C18GlassSetBackdropPaused(a,YES,&savedFlag,&savedEnabled);
        b.pausedBackdrop=savedFlag; b.originalBackdropEnabled=savedEnabled;
    }
    if (b.inside) {
        if (b.glass.hidden) b.glass.hidden=NO;
        if (b.glass.layer.opacity!=1) b.glass.layer.opacity=1;
        if (b.nativeOpacityAnimation) {
            [b.glass.layer removeAnimationForKey:@"c18.native.opacity"];
            b.nativeOpacityAnimation=nil;
        }
        return;
    }
    UIView *roundButton=a.superview;
    if (C18GlassIs(b.module,"C18ConnectivityView") && C18GlassIs(roundButton,"C18RoundButton") &&
        [roundButton isKindOfClass:UIControl.class] && a==C18GlassIvar(roundButton,"_normalBackground")) {
        UIControl *control=(UIControl *)roundButton;
        BOOL desiredHidden=roundButton.hidden || control.selected || !b.glass.ready;
        if (b.glass.hidden!=desiredHidden) b.glass.hidden=desiredHidden;
        CALayer *controlLayer=roundButton.layer.presentationLayer ?: roundButton.layer;
        if (b.glass.layer.opacity!=controlLayer.opacity) b.glass.layer.opacity=controlLayer.opacity;
        if (b.nativeOpacityAnimation) {
            [b.glass.layer removeAnimationForKey:@"c18.native.opacity"];
            b.nativeOpacityAnimation=nil;
        }
        return;
    }
    if (b.sliderTrack) {
        UIView *owner=a.superview;
        while (owner && owner!=b.module && !C18GlassSliderView(owner) &&
               !C18GlassIs(owner,"MRUContinuousSliderView")) owner=owner.superview;
        BOOL desiredHidden=!b.geometrySynchronized || (owner && owner.hidden) || !b.glass.ready;
        if (b.glass.hidden!=desiredHidden) b.glass.hidden=desiredHidden;
        if (b.glass.layer.opacity!=1.0f) b.glass.layer.opacity=1.0f;
        if (b.nativeOpacityAnimation) {
            [b.glass.layer removeAnimationForKey:@"c18.native.opacity"];
            b.nativeOpacityAnimation=nil;
        }
        return;
    }
    BOOL desiredHidden=a.hidden || !b.glass.ready;
    if (b.glass.hidden!=desiredHidden) b.glass.hidden=desiredHidden;
    if (b.glass.layer.opacity!=a.layer.opacity) b.glass.layer.opacity=a.layer.opacity;
    CAAnimation *animation=[a.layer animationForKey:@"opacity"];
    if (animation && animation!=b.nativeOpacityAnimation) {
        CAAnimation *copy=[animation copy];
        copy.delegate=nil;
        [b.glass.layer addAnimation:copy forKey:@"c18.native.opacity"];
        b.nativeOpacityAnimation=animation;
    } else if (!animation && b.nativeOpacityAnimation) {
        [b.glass.layer removeAnimationForKey:@"c18.native.opacity"];
        b.nativeOpacityAnimation=nil;
    }
}
@implementation C18GlassBinding
- (void)dealloc {
    [self.glass removeFromSuperview];
}
@end

static char suppressionKey;
@interface C18GlassSuppression : NSObject
@property(nonatomic, weak) UIView *surface;
@property(nonatomic, strong) CALayer *blank;
@property(nonatomic, strong) CALayer *originalMask;
@property(nonatomic) BOOL ownsMask;
@property(nonatomic) BOOL pausedBackdrop;
@property(nonatomic) BOOL originalBackdropEnabled;
@end
@implementation C18GlassSuppression
- (void)restore {
    C18GlassSetBackdropPaused(_surface,NO,&_pausedBackdrop,&_originalBackdropEnabled);
    if (_ownsMask && _blank && _surface.layer.mask==_blank) _surface.layer.mask=_originalMask;
    _ownsMask=NO; _originalMask=nil;
}
- (void)dealloc { [self restore]; }
@end
static NSHashTable *suppressions;
static void C18GlassSuppressSurface(UIView *surface, BOOL suppress) {
    if (![surface isKindOfClass:UIView.class]) return;
    C18GlassSuppression *s=objc_getAssociatedObject(surface,&suppressionKey);
    if (!suppress) {
        if (s) { [s restore]; objc_setAssociatedObject(surface,&suppressionKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); [suppressions removeObject:s]; }
        return;
    }
    if (!s) {
        s=[C18GlassSuppression new]; s.surface=surface;
        objc_setAssociatedObject(surface,&suppressionKey,s,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!suppressions) suppressions=[NSHashTable weakObjectsHashTable];
        [suppressions addObject:s];
    }
    if (!s.blank || surface.layer.mask!=s.blank) {
        if (surface.layer.mask && surface.layer.mask!=s.blank) return;
        s.originalMask=surface.layer.mask;
        if (!s.blank) s.blank=[CALayer layer];
        s.blank.bounds=CGRectZero; s.blank.contents=nil;
        surface.layer.mask=s.blank;
        s.ownsMask=(surface.layer.mask==s.blank);
    }
    if (s.ownsMask && s.blank && surface.layer.mask==s.blank) {
        BOOL savedFlag=s.pausedBackdrop, savedEnabled=s.originalBackdropEnabled;
        C18GlassSetBackdropPaused(surface,YES,&savedFlag,&savedEnabled);
        s.pausedBackdrop=savedFlag; s.originalBackdropEnabled=savedEnabled;
    }
}

#include "C18GlassArtwork.inc"

// The edit outline is a dedicated, noninteractive drawing view. Its inner
// _border is NOT the sibling close box or resize handle. Mask only that paint
// surface; leave native layout, pulse state, accessory visibility and gestures
// untouched. The shared suppression lifecycle restores our mask on dismissal.
static void C18GlassUpdateEditBorder(UIView *view) {
    if (!NSThread.isMainThread || !C18GlassIs(view,"C18EditBorderView")) return;
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    BOOL active=root && [view isDescendantOfView:root];
    C18GlassSuppressSurface(C18GlassIvar(view,"_border"),active);
}
static IMP editBorderWindowOriginal, editBorderBoundsOriginal;
static void C18GlassEditBorderWindow(UIView *view,SEL cmd) {
    if (editBorderWindowOriginal) ((void(*)(id,SEL))editBorderWindowOriginal)(view,cmd);
    C18GlassUpdateEditBorder(view);
}
static void C18GlassEditBorderBounds(UIView *view,SEL cmd,CGRect bounds,CGFloat radius) {
    if (editBorderBoundsOriginal)
        ((void(*)(id,SEL,CGRect,CGFloat))editBorderBoundsOriginal)(view,cmd,bounds,radius);
    C18GlassUpdateEditBorder(view);
}
static void C18GlassInstallEditBorders(void) {
    Class cls=objc_getClass("C18EditBorderView");
    static BOOL installed[2];
    const struct {const char *name; IMP hook; IMP *original; NSArray *types;} hooks[]={
        {"didMoveToWindow",(IMP)C18GlassEditBorderWindow,&editBorderWindowOriginal,@[]},
        {"updateModuleBounds:cornerRadius:",(IMP)C18GlassEditBorderBounds,&editBorderBoundsOriginal,
            @[@"{CGRect={CGPoint=dd}{CGSize=dd}}",@"d"]}
    };
    for (NSUInteger i=0;i<2;i++) {
        SEL sel=sel_registerName(hooks[i].name);
        if (installed[i] || !C18HookCanInstall(cls,sel,"v",hooks[i].types)) continue;
        installed[i]=YES;
        MSHookMessageEx(cls,sel,hooks[i].hook,hooks[i].original);
    }
}

static void C18GlassBind(UIView *anchor, UIView *module, BOOL replace, BOOL inside,
                         CGFloat corner, NSMutableSet<UIView *> *seen) {
    if ([seen containsObject:anchor] || ![anchor isKindOfClass:UIView.class] || !C18GlassVisibleInModule(anchor,module) ||
        !C18GlassFiniteRect(anchor.bounds) || !isfinite(corner)) return;
    UIView *parent=inside ? anchor : anchor.superview;
    if (!parent || (!inside && !CATransform3DIsAffine(anchor.layer.transform))) return;
    C18GlassSuppressSurface(anchor,NO);
    if (!inside) {
        for (UIView *p=parent; p; p=p.superview) {
            if (p.clipsToBounds && ![p isKindOfClass:UIScrollView.class] &&
                !C18GlassIsMaterial(p) && ![p isKindOfClass:UIVisualEffectView.class] &&
                !C18GlassIs(p,"C18ConnectivityView")) {
                CGRect ab=[p convertRect:anchor.bounds fromView:anchor];
                if (C18GlassFiniteRect(ab) && CGRectContainsRect(CGRectInset(ab,-2,-2),p.bounds)) p.clipsToBounds=NO;
            }
            if (p==module) break;
        }
    }
    BOOL sliderTrack=NO;
    if (!inside) {
        for (UIView *p=anchor.superview; p; p=p.superview) {
            if (C18GlassSliderView(p) || C18GlassIs(p,"MRUContinuousSliderView")) { sliderTrack=YES; break; }
            if (p==module) break;
        }
    }
    C18GlassBinding *b=objc_getAssociatedObject(anchor,&bindingKey);
    // Slider-owned geometry has exactly one writer. The generic sweep can run
    // between native reparent and display-link sampling; never move this plate
    // from model geometry or overwrite it with an unrelated presentation tree.
    if (b && b.sliderOwner) {
        b.module=module;
        b.shellRoot=C18GlassIvar(C18FiveLiveShell(),"_root");
        [seen addObject:anchor];
        C18SliderSyncGeometry(b.sliderOwner);
        C18GlassApplyVisibility(b);
        return;
    }
    if (b) {
        if (b.replace!=replace || b.inside!=inside) C18GlassRestoreMask(b);
        b.replace=replace; b.module=module; b.inside=inside; b.sliderTrack=sliderTrack;
    }
    [seen addObject:anchor];
    if (!b) {
        b=[C18GlassBinding new];
        b.anchor=anchor; b.module=module; b.replace=replace; b.inside=inside; b.sliderTrack=sliderTrack;
        b.glass=[[C18GlassView alloc] initWithFrame:CGRectZero];
        b.glass.hidden=YES;
        b.glass.accessibilityElementsHidden=YES;
        b.glass.isAccessibilityElement=NO;
        __weak C18GlassBinding *weakBinding=b;
        b.glass.readinessChanged=^(C18GlassView *view) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            C18GlassApplyVisibility(weakBinding);
            [CATransaction commit];
            if (view.ready) C18GlassQueueCoalescedRefresh();
        };
        objc_setAssociatedObject(anchor,&bindingKey,b,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!bindings) bindings=[NSHashTable weakObjectsHashTable];
        [bindings addObject:b];
        if (inside) [parent insertSubview:b.glass atIndex:0];
        else [parent insertSubview:b.glass aboveSubview:anchor];
    } else if (b.glass.superview!=parent) {
        // Reparent the existing view, don't tear down its raster/cache/binding.
        if (inside) [parent insertSubview:b.glass atIndex:0];
        else [parent insertSubview:b.glass aboveSubview:anchor];
    } else if (!inside) {
        NSArray *order=parent.subviews;
        NSUInteger i=[order indexOfObjectIdenticalTo:anchor];
        if (i!=NSNotFound && (i+1>=order.count || order[i+1]!=b.glass))
            [parent insertSubview:b.glass aboveSubview:anchor];
    }
    b.shellRoot=C18GlassIvar(C18FiveLiveShell(),"_root");
    if (!C18SliderClockIsAnimating(b)) {
        b.glass.glassBackdropGroupName=C18GlassBackdropGroupFor(anchor,module,inside,b);
    }
    // Never commit final model position/bounds on top of a live presentation sample.
    if (C18MediaAlign(b)) { C18GlassApplyVisibility(b); return; }
    if (b.sliderTrack && !CGRectIsEmpty(b.glass.bounds) && (C18SliderObservedAnchor(anchor) || C18GlassChainInFlight(anchor))) { C18GlassApplyVisibility(b); return; }
    // Match the real affine geometry, not the bounding box after rotation;
    // a vertical slider may be hosted inside a rotated native rotor.
    if (inside) {
        if (!CGRectEqualToRect(b.glass.frame,anchor.bounds)) b.glass.frame=anchor.bounds;
    } else {
        if (!CGAffineTransformEqualToTransform(b.glass.transform,anchor.transform)) b.glass.transform=anchor.transform;
        if (!CGPointEqualToPoint(b.glass.layer.anchorPoint,anchor.layer.anchorPoint)) b.glass.layer.anchorPoint=anchor.layer.anchorPoint;
        if (!CGRectEqualToRect(b.glass.bounds,anchor.bounds)) b.glass.bounds=anchor.bounds;
        if (!CGPointEqualToPoint(b.glass.layer.position,anchor.layer.position)) b.glass.layer.position=anchor.layer.position;
        if (b.glass.layer.zPosition!=anchor.layer.zPosition) b.glass.layer.zPosition=anchor.layer.zPosition;
    }
    CGFloat nativeRadius=corner;
    if (nativeRadius<=0) nativeRadius=C18GlassNativeRadius(anchor);
    BOOL isCapsule=NO;
    if (b.sliderOwner || b.sliderTrack) {
        UIView *sliderOwner=b.sliderOwner;
        if (!sliderOwner) {
            for (UIView *p=anchor.superview; p; p=p.superview) {
                if (C18GlassSliderView(p) || C18GlassIs(p,"MRUContinuousSliderView")) { sliderOwner=p; break; }
                if (p==module) break;
            }
        }
        if (sliderOwner && C18PillSliderShouldBeCapsule(sliderOwner)) {
            nativeRadius=C18PillSliderCapsuleRadius(sliderOwner,anchor.bounds,nativeRadius);
            isCapsule=YES;
        }
    }
    BOOL continuous=!isCapsule &&
        C18GlassShouldUseContinuous(anchor.bounds.size.width,anchor.bounds.size.height,nativeRadius);
    if (b.glass.glassContinuousCorners!=continuous) b.glass.glassContinuousCorners=continuous;
    b.glass.glassCornerRadius=nativeRadius;
    C18GlassApplyVisibility(b);
}

static BOOL C18GlassSliderMaterial(UIView *view) {
    if (!C18GlassIsMaterial(view)) return NO;
    id group=C18FiveObject(view,sel_registerName("groupNameBase"));
    return [group isKindOfClass:NSString.class] && [group isEqualToString:@"ControlCenterModuleBackground"];
}
static BOOL C18GlassSliderView(id view) {
    return C18GlassIs(view,"CCUIBaseSliderView") || C18GlassIs(view,"CCUIContinuousSliderView") ||
        C18GlassIs(view,"CCUISteppedSliderView") || C18GlassIs(view,"MediaControlsVolumeSliderView") ||
        C18GlassIs(view,"MRUVolumeSlider");
}
static CGFloat C18GlassNativeRadius(UIView *view) {
    if (view.layer.cornerRadius>0) return view.layer.cornerRadius;
    SEL selector=sel_registerName("_cornerRadius");
    for (UIView *owner=view.superview; owner; owner=owner.superview) {
        if (!C18GlassIs(owner,"C18ModuleView")) continue;
        if (C18HookCanInstall(object_getClass(owner),selector,"d",@[])) {
            CGFloat radius=((CGFloat(*)(id,SEL))objc_msgSend)(owner,selector);
            if (isfinite(radius) && radius>=0) return radius;
        }
        break;
    }
    return 0;
}
static BOOL C18GlassDedicatedMaterial(UIView *view) {
    if (!C18GlassIsMaterial(view) || view.gestureRecognizers.count || view.isAccessibilityElement) return NO;
    NSArray<UIView *> *direct=view.subviews;
    if (!direct.count) return YES;
    NSMutableArray<UIView *> *todo=[direct mutableCopy];
    NSUInteger budget=64;
    while (todo.count) {
        if (!budget--) return NO;
        UIView *child=todo.lastObject; [todo removeLastObject];
        if ([child isKindOfClass:UIControl.class] || [child isKindOfClass:UILabel.class] ||
            [child isKindOfClass:UIImageView.class] || child.isAccessibilityElement ||
            child.gestureRecognizers.count || child.interactions.count) return NO;
        NSArray<UIView *> *grand=child.subviews;
        if (grand.count) [todo addObjectsFromArray:grand];
    }
    return YES;
}
static UIView *C18GlassExplicitSurface(UIView *view) {
    for (NSUInteger i=0;i<sizeof(targets)/sizeof(*targets);i++) {
        if (!targets[i].ivar || !targetClasses[i] || ![view isKindOfClass:targetClasses[i]]) continue;
        id leaf=C18GlassIvar(view,targets[i].ivar);
        if (![leaf isKindOfClass:UIView.class] || ![leaf isDescendantOfView:view]) continue;
        if (C18GlassIsMaterial(leaf)) { if (!C18GlassDedicatedMaterial(leaf)) continue; }
        else if (targets[i].material || [leaf class]!=UIView.class || [leaf subviews].count || [leaf gestureRecognizers].count || [leaf isAccessibilityElement]) continue;
        return leaf;
    }
    return nil;
}

// Traverse only the contents of modules supplied by the live CC18 Shell.
// Never traverse SpringBoard's window, edit controls or the Settings UI.
static BOOL C18GlassCoveringSurface(UIView *surface, UIView *host) {
    CGRect a=[host convertRect:surface.bounds fromView:surface];
    CGRect b=host.bounds;
    return C18GlassFiniteRect(a) && C18GlassFiniteRect(b) &&
        CGRectContainsRect(CGRectInset(a,-2,-2),b);
}
#include "C18GlassSlider.inc"
#include "C18GlassConnectivity.inc"

#include "C18GlassOptions.inc"

static void C18GlassWalk(UIView *view, UIView *scope, BOOL slider,
                        NSMutableSet<UIView *> *seen, NSUInteger depth, NSUInteger *budget) {
    if (!view || depth>32 || !*budget || [view isKindOfClass:C18GlassView.class] ||
        !C18GlassVisibleInModule(view,scope)) return;
    --*budget;
    // Options visitor already owns these plates (or reserved selected native
    // materials). Do not descend again and create a second nested plate.
    if ([seen containsObject:view] && (C18GlassIsMaterial(view) ||
        objc_getAssociatedObject(view,&c18OptionColorKey))) return;
    if (C18GlassVisitSlider(view,scope,seen)) {
        // The slider visitor owns its rail and intentionally stops normal
        // traversal. Brightness's expanded options are siblings in its
        // background controller; visit only their dedicated material plates.
        if (C18GlassIs(view,"C18BrightnessView") || C18GlassIs(view,"C18VolumeView"))
            C18GlassVisitBrightnessOptions(view,scope,seen);
        return;
    }
    if (C18GlassIs(view,"C18ButtonModuleView")) C18GlassVisitBrightnessOptions(view,scope,seen);
    // Visit connectivity surfaces without skipping the outer platter or CC+ children.
    if (C18GlassIs(view,"C18ConnectivityView")) C18PillApplyConnectivityRadius(view);
    C18GlassVisitConnectivity(view,scope,seen);
    BOOL currentSlider=C18GlassSliderView(view);
    slider = slider || currentSlider || C18GlassIs(view,"C18BrightnessView") || C18GlassIs(view,"C18VolumeView");
    UIView *leaf=C18GlassExplicitSurface(view);
    UIView *skipLeaf=leaf;
    if (leaf && C18GlassIs(view,"C18ModuleView")) {
        UIView *content=C18FiveObject(view,sel_registerName("contentView"));
        UIView *inner=C18GlassIs(content,"C18ButtonModuleView") ? C18GlassExplicitSurface(content) : nil;
        if (inner && !inner.hidden && [inner isDescendantOfView:content] && C18GlassCoveringSurface(inner,content)) {
            C18GlassBinding *outerBinding=objc_getAssociatedObject(leaf,&bindingKey);
            if (outerBinding) C18GlassDetach(outerBinding);
            C18GlassBinding *innerBinding=objc_getAssociatedObject(inner,&bindingKey);
            C18GlassSuppressSurface(leaf,innerBinding.glass.ready);
            leaf=nil;
        }
    }
    if (leaf) C18GlassBind(leaf,scope,YES,NO,leaf.layer.cornerRadius,seen);
    else if (!slider && C18GlassDedicatedMaterial(view)) {
        C18GlassBind(view,scope,YES,NO,view.layer.cornerRadius,seen);
        return;
    }
    if (slider && C18GlassSliderView(view.superview) && C18GlassSliderMaterial(view) && C18GlassDedicatedMaterial(view)) {
        C18GlassBind(view,scope,YES,NO,view.layer.cornerRadius,seen);
        return;
    }
    if (currentSlider) {
        // Some slider versions expose a system background getter instead of
        // the CC18 replacement group. Only a dedicated, full-size material is
        // eligible; never the valueIndicatorClippingView or glyph container.
        UIView *background=C18FiveObject(view,sel_registerName("backgroundView"));
        if (C18GlassDedicatedMaterial(background) && background.superview==view &&
            C18GlassCoveringSurface(background,view)) {
            C18GlassBind(background,scope,YES,NO,background.layer.cornerRadius,seen);
        }
        if (C18GlassIs(view,"CCUISteppedSliderView")) C18PillSyncSliderView(view);
    }
    NSArray<UIView *> *children=view.subviews;
    if (!children.count) return;
    for (UIView *child in [children copy]) {
        if (child==skipLeaf) continue;
        C18GlassWalk(child,scope,slider,seen,depth+1,budget);
    }
}

// These editor accessories are siblings of ordinary module contents. Their
// native controls/gestures stay intact; only dedicated nested material plates
// are routed through the same GlassPlatter visitor as the rest of the module.
static void C18GlassVisitEditAccessories(UIView *module,UIView *root,NSMutableSet<UIView *> *seen) {
    if (!C18GlassIs(module,"C18ModuleView") || !root || ![module isDescendantOfView:root]) return;
    const char *names[]={"_closeBox","_resizeHandle"};
    for (NSUInteger i=0;i<2;i++) {
        UIView *accessory=C18GlassIvar(module,names[i]);
        if (!accessory || accessory.hidden || accessory.alpha<=0.01 ||
            !C18GlassVisibleInModule(accessory,module)) continue;
        NSUInteger budget=512;
        C18GlassWalk(accessory,module,NO,seen,0,&budget);
        // System close-box implementations can use UIVisualEffectView rather
        // than MTMaterialView. Only empty content backgrounds inside these
        // two known accessories are eligible, never the glyph-bearing owner.
        NSMutableArray<UIView *> *todo=[NSMutableArray arrayWithObject:accessory];
        NSUInteger effectBudget=256;
        while (todo.count && effectBudget--) {
            UIView *node=todo.lastObject; [todo removeLastObject];
            if ([node isKindOfClass:C18GlassView.class]) continue;
            if ([node isKindOfClass:UIVisualEffectView.class]) {
                UIVisualEffectView *effect=(UIVisualEffectView *)node;
                if (!effect.contentView.subviews.count && !effect.isAccessibilityElement &&
                    !effect.gestureRecognizers.count && C18GlassVisibleInModule(effect,module))
                    C18GlassBind(effect,module,YES,NO,effect.layer.cornerRadius,seen);
                continue;
            }
            if ([node isKindOfClass:UILabel.class] || [node isKindOfClass:UIImageView.class]) continue;
            NSArray<UIView *> *subs=node.subviews;
            if (subs.count) [todo addObjectsFromArray:[subs copy]];
        }
    }
}

// The Now Playing artwork, ambient glow and routing layers are not plates.
// Use the same _material in compact and expanded states, even after reparenting.
static void C18GlassBindMedia(UIView *media, NSMutableSet<UIView *> *seen) {
    C18PillApplyNowPlayingRadius(media);
    C18GlassUpdateArtwork(media);
    UIView *surface=C18GlassIvar(media,"_material");
    if (C18GlassDedicatedMaterial(surface) && [surface isDescendantOfView:media])
        C18GlassBind(surface,media,YES,NO,surface.layer.cornerRadius,seen);
}

// Give the known uptime module one plate owner instead of walking every
// nested material (including the two full-card CC18 wrapper candidates).
static BOOL C18GlassVisitUptime(UIView *wrapper, UIView *content, NSMutableSet<UIView *> *seen) {
    id identifier=C18FiveObject(wrapper,sel_registerName("identifier"));
    if (![identifier isEqual:@"com.mtac.uptimemodule"] || ![content isKindOfClass:UIView.class]) return NO;
    UIView *inner=C18GlassExplicitSurface(content), *outer=C18GlassExplicitSurface(wrapper);
    UIView *anchor=nil, *scope=nil;
    if (inner && !inner.hidden && C18GlassCoveringSurface(inner,content)) { anchor=inner; scope=content; }
    else if (outer && !outer.hidden && C18GlassCoveringSurface(outer,wrapper)) { anchor=outer; scope=wrapper; }
    // Retire an older uptime overlay if the native wrapper switched owners.
    UIView *closeBox=C18GlassIvar(wrapper,"_closeBox");
    UIView *resizeHandle=C18GlassIvar(wrapper,"_resizeHandle");
    for (C18GlassBinding *binding in bindings.allObjects) {
        UIView *old=binding.anchor;
        if (old && ((closeBox && [old isDescendantOfView:closeBox]) ||
                    (resizeHandle && [old isDescendantOfView:resizeHandle]))) continue;
        if (old && old!=anchor && ([old isDescendantOfView:wrapper] ||
                                    [old isDescendantOfView:content])) C18GlassDetach(binding);
    }
    if (anchor) C18GlassBind(anchor,scope,YES,NO,anchor.layer.cornerRadius,seen);
    if (outer && outer!=anchor) {
        C18GlassBinding *anchorBinding=anchor ? objc_getAssociatedObject(anchor,&bindingKey) : nil;
        C18GlassSuppressSurface(outer, anchorBinding.glass.ready);
    }
    return YES;
}

#include "C18GlassPanels.inc"
#include "C18GlassEditHandle.inc"
#include "C18GlassPillRadius.inc"
#include "C18GlassBackdrop.inc"

static BOOL refreshing;
static BOOL finishingCollapse;
static BOOL pending;
static BOOL pendingCoalesced;
static NSUInteger c18RefreshCoalesceGen;

// Assign a Z-plane-isolated backdrop group name for _material (UIVisualEffectView Light)
// so non-overlapping peer modules on the same Z-plane share ONE single GPU blur pass
// in backboardd instead of ~25 separate framebuffer resolves & tile flushes per frame.
static NSString *C18GlassBackdropGroupFor(UIView *anchor, UIView *module, BOOL inside, C18GlassBinding *binding) {
    if (!anchor || inside || binding.panelHost) return nil;
    id shell=C18FiveLiveShell();
    UIView *exp=c18RefreshSnapshotActive ? c18RefreshExpanded : C18GlassIvar(shell,"_expandedModule");
    UIView *expContent=exp ? C18FiveObject(exp,sel_registerName("contentView")) : nil;
    UIView *drag=c18RefreshSnapshotActive ? c18RefreshDrag : C18GlassIvar(shell,"_dragView");
    UIView *rsz=c18RefreshSnapshotActive ? c18RefreshResize : C18GlassIvar(shell,"_resizeView");
    UIView *rszf=c18RefreshSnapshotActive ? c18RefreshResizeFinish : C18GlassIvar(shell,"_resizeFinishView");
    UIView *conn=nil;
    BOOL isConnOuter=NO;
    for (UIView *p=anchor; p; p=p.superview) {
        if (p==drag || p==rsz || p==rszf || C18GlassIs(p,"C18ScaledHostView") ||
            C18GlassIs(p,"C18ResizeHandle")) return nil;
        if (C18GlassIs(p,"C18ConnectivityView")) {
            conn=p;
            isConnOuter=(anchor==C18GlassIvar(p,"_backgroundMaterial"));
        }
        if (C18GlassIs(p,"C18ModuleView")) {
            UIView *closeBox=C18GlassIvar(p,"_closeBox");
            UIView *resizeHandle=C18GlassIvar(p,"_resizeHandle");
            if ((closeBox && [anchor isDescendantOfView:closeBox]) ||
                (resizeHandle && [anchor isDescendantOfView:resizeHandle])) return nil;
        }
        if (p==exp || p==expContent) {
            // Peer tiles/buttons inside an expanded Connectivity modal still share
            // one non-overlapping Z-plane; everything else floating stays ungrouped.
            if (conn && !isConnOuter) break;
            return nil;
        }
    }
    if (conn && !isConnOuter) {
        return [NSString stringWithFormat:@"C18GlassConn.%p",conn];
    }
    if (module && (module==exp || module==expContent || module==drag || module==rsz || module==rszf))
        return nil;
    return @"C18GlassGrid.L0";
}

static void C18GlassDetachGroupForModule(id module) {
    if (![module isKindOfClass:UIView.class]) return;
    UIView *mod=(UIView *)module;
    UIView *content=C18FiveObject(mod,sel_registerName("contentView"));
    for (C18GlassBinding *b in bindings.allObjects) {
        UIView *a=b.anchor;
        if (!a) continue;
        if (b.module==mod || b.module==content || [a isDescendantOfView:mod] ||
            ([content isKindOfClass:UIView.class] && [a isDescendantOfView:content])) {
            b.glass.glassBackdropGroupName=nil;
        }
    }
}

void C18GlassRefreshModules(id shell) {
    if (!NSThread.isMainThread || !shell || shell!=C18FiveLiveShell() || refreshing) return;
    id list=C18FiveObject(shell,sel_registerName("moduleViews"));
    if (![list isKindOfClass:NSArray.class]) return;
    refreshing=YES;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        C18GlassEnsureShellBackdrop(shell);
        NSMutableSet<UIView *> *seen=[NSMutableSet set];
        NSMutableArray *modules=[list mutableCopy];
        id expanded=C18GlassIvar(shell,"_expandedModule");
        if ([expanded isKindOfClass:UIView.class] && [modules indexOfObjectIdenticalTo:expanded]==NSNotFound)
            [modules addObject:expanded];
        UIView *shellRoot=C18GlassIvar(shell,"_root");
        UIView *dragV=C18GlassIvar(shell,"_dragView");
        UIView *resizeV=C18GlassIvar(shell,"_resizeView");
        UIView *resizeFinV=C18GlassIvar(shell,"_resizeFinishView");
        c18RefreshExpanded=[expanded isKindOfClass:UIView.class] ? expanded : nil;
        c18RefreshDrag=[dragV isKindOfClass:UIView.class] ? dragV : nil;
        c18RefreshResize=[resizeV isKindOfClass:UIView.class] ? resizeV : nil;
        c18RefreshResizeFinish=[resizeFinV isKindOfClass:UIView.class] ? resizeFinV : nil;
        c18RefreshSnapshotActive=YES;
        UIView *transientViews[3]={c18RefreshDrag,c18RefreshResize,c18RefreshResizeFinish};
        for (NSUInteger i=0;i<3;i++) {
            UIView *view=transientViews[i];
            if (view && [modules indexOfObjectIdenticalTo:view]==NSNotFound)
                [modules addObject:view];
        }
        BOOL shellEditing=c18EditHandlePositions.count>0 || C18FiveBool(shell,sel_registerName("isEditing"));
        for (UIView *wrapper in modules) {
            if (![wrapper isKindOfClass:UIView.class]) continue;
            // Also cover outlines already attached before our window hook ran.
            C18GlassUpdateEditBorder(C18GlassIvar(wrapper,"_editBorder"));
            // Expanded content can be reparented outside its module wrapper.
            UIView *content=C18FiveObject(wrapper,sel_registerName("contentView"));
            if (C18GlassIs(content,"C18NowPlayingView")) {
                if ([content isDescendantOfView:shellRoot]) C18GlassBindMedia(content,seen);
                C18GlassVisitEditAccessories(wrapper,shellRoot,seen);
                continue;
            }
            if ([wrapper isDescendantOfView:shellRoot] && C18GlassVisitUptime(wrapper,content,seen)) {
                C18GlassVisitEditAccessories(wrapper,shellRoot,seen);
                continue;
            }
            NSUInteger budget=4096;
            if ([wrapper isDescendantOfView:shellRoot]) C18GlassWalk(wrapper,wrapper,NO,seen,0,&budget);
            if ([content isKindOfClass:UIView.class] && content.window &&
                [content isDescendantOfView:shellRoot] && ![content isDescendantOfView:wrapper]) {
                NSUInteger expandedBudget=2048;
                C18GlassWalk(content,content,NO,seen,0,&expandedBudget);
            }
        }
        C18GlassVisitPanels(shell,shellRoot,seen);
        // Resolve the current painted page edge only after tile/media binding.
        if (shellEditing) {
            for (UIView *wrapper in modules) C18GlassAlignEditHandle(wrapper);
        }
        for (C18GlassBinding *b in bindings.allObjects) {
            if (!b.anchor) { C18GlassDetach(b); continue; }
            if ([seen containsObject:b.anchor]) continue;
            if (C18PanelRetainWhileAttached(b,shellRoot)) continue;
            if (!finishingCollapse && C18SliderRetainReparentedBinding(b,shellRoot)) continue;
            if (!finishingCollapse && b.anchor.superview && b.shellRoot==shellRoot && b.module &&
                b.glass.superview==(b.inside ? b.anchor : b.anchor.superview) &&
                [b.anchor isDescendantOfView:b.module] && [b.anchor isDescendantOfView:shellRoot]) {
                C18GlassApplyVisibility(b);
                continue;
            }
            C18GlassDetach(b);
        }
    } @finally {
        c18RefreshSnapshotActive=NO;
        c18RefreshExpanded=c18RefreshDrag=c18RefreshResize=c18RefreshResizeFinish=nil;
        [CATransaction commit];
        refreshing=NO;
    }
}
void C18GlassEndPresentation(void) {
    C18MediaStop();
    C18SliderStopObserving();
    c18RefreshCoalesceGen++;
    pendingCoalesced=NO;
    // Called before native dismiss cleanup. Defer detach one main-queue turn;
    // if a new presentation already began, keep the same live bindings.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (C18FiveIsPresented()) return;
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        for (C18GlassBinding *b in bindings.allObjects) C18GlassDetach(b);
        for (C18GlassSuppression *s in suppressions.allObjects) [s restore];
        [suppressions removeAllObjects];
        C18GlassRestoreAllArtwork();
        C18GlassRestoreAllEditHandles();
        [CATransaction commit];
    });
}
static void C18GlassQueueRefresh(void) {
    if (!NSThread.isMainThread || pending || refreshing || !C18FiveIsPresented()) return;
    pending=YES;
    const NSUInteger generation=C18FivePresentationGeneration();
    dispatch_async(dispatch_get_main_queue(), ^{
        pending=NO;
        id shell=C18FiveLiveShell();
        if (shell && generation==C18FivePresentationGeneration()) C18GlassRefreshModules(shell);
    });
}
// Coalesce high-frequency layoutSubviews / async raster readiness callbacks
// (e.g. screen-recording badge pulse, uptime 1s ticks, 25 cold mounts) so
// full Control Center hierarchy walks never run back-to-back on every frame.
static void C18GlassQueueCoalescedRefresh(void) {
    if (!NSThread.isMainThread || pending || pendingCoalesced || refreshing || !C18FiveIsPresented()) return;
    pendingCoalesced=YES;
    const NSUInteger generation=C18FivePresentationGeneration();
    const NSUInteger coalesceGen=c18RefreshCoalesceGen;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (coalesceGen!=c18RefreshCoalesceGen) return;
        pendingCoalesced=NO;
        if (pending || refreshing) return;
        id shell=C18FiveLiveShell();
        if (shell && generation==C18FivePresentationGeneration()) C18GlassRefreshModules(shell);
    });
}
#define C18_GLASS_LAYOUT(N) \
    static IMP c18Original##N; \
    static void c18Layout##N(id view, SEL cmd) { \
        if (c18Original##N) ((void(*)(id,SEL))c18Original##N)(view,cmd); \
        C18GlassQueueCoalescedRefresh(); \
    }
static IMP c18Original0;
static void c18Layout0(UIView *view,SEL cmd) {
    BOOL editActive=c18EditHandlePositions.count>0 || C18FiveBool(view,sel_registerName("isEditing"));
    if (editActive) {
        // Hand native layout its own coordinates; never compound the correction.
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        C18GlassRestoreEditHandle(view);
        [CATransaction commit];
    }
    if (c18Original0) ((void(*)(id,SEL))c18Original0)(view,cmd);
    if (editActive) {
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        C18GlassAlignEditHandle(view);
        [CATransaction commit];
    }
    C18GlassQueueCoalescedRefresh();
}
static IMP c18Original1;
static void c18Layout1(id view, SEL cmd) {
    if (c18Original1) ((void(*)(id,SEL))c18Original1)(view,cmd);
    C18PillApplyConnectivityRadius(view);
    C18GlassQueueCoalescedRefresh();
}
static IMP c18Original3;
static void c18Layout3(id view, SEL cmd) {
    if (c18Original3) ((void(*)(id,SEL))c18Original3)(view,cmd);
    if (C18PillViewIsExpanded(view)) C18PillSyncSliders(view);
    C18GlassQueueCoalescedRefresh();
}
static IMP c18Original2;
static void c18Layout2(id view,SEL cmd) {
    if (c18Original2) ((void(*)(id,SEL))c18Original2)(view,cmd);
    if (!NSThread.isMainThread) return;
    C18PillApplyNowPlayingRadius(view);
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    if (!root || ![view isDescendantOfView:root]) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    C18GlassBindMedia(view,[NSMutableSet set]);
    [CATransaction commit];
}
static IMP c18Original4;
static void c18Layout4(id view, SEL cmd) {
    if (c18Original4) ((void(*)(id,SEL))c18Original4)(view,cmd);
    C18PillApplyFocusRadius(view);
    C18GlassQueueCoalescedRefresh();
}
C18_GLASS_LAYOUT(5)
static IMP c18Original6;
static void c18Layout6(id view,SEL cmd) {
    if (c18Original6) ((void(*)(id,SEL))c18Original6)(view,cmd);
    C18GlassRefreshRound(view);
}
static IMP c18Original7;
static void c18Layout7(id view, SEL cmd) {
    C18PillPrepareTile(view);
    if (c18Original7) ((void(*)(id,SEL))c18Original7)(view,cmd);
    C18GlassQueueCoalescedRefresh();
}
C18_GLASS_LAYOUT(8) C18_GLASS_LAYOUT(9) C18_GLASS_LAYOUT(10)
#define C18_SLIDER_LAYOUT(N) \
    static IMP c18Original##N; \
    static void c18Layout##N(id view,SEL cmd) { \
        if (c18Original##N) ((void(*)(id,SEL))c18Original##N)(view,cmd); \
        C18PillSyncSliders(view); \
        C18SliderRefreshOwner(view); \
    }
C18_SLIDER_LAYOUT(11) C18_SLIDER_LAYOUT(12)
#undef C18_SLIDER_LAYOUT
C18_GLASS_LAYOUT(13)
#undef C18_GLASS_LAYOUT
static void C18GlassRefreshLive(void) {
    id shell=C18FiveLiveShell();
    if (shell) C18GlassRefreshModules(shell);
}
static IMP relayoutOriginal, expandOriginal, collapseOriginal, finishOriginal;
static IMP editingOriginal, resizeChangedOriginal, resizeFinishOriginal;
static IMP dragFinishOriginal, dragPressOriginal;
static IMP moduleSizeOriginal, moduleResizeContentOriginal;
static void C18GlassRelayout(id shell,SEL cmd) {
    if (relayoutOriginal) ((void(*)(id,SEL))relayoutOriginal)(shell,cmd);
    C18GlassRefreshLive();
}
static void C18GlassExpand(id shell,SEL cmd,id module) {
    // Arm before native setters execute inside the still-uncommitted animator.
    C18GlassDetachGroupForModule(module);
    C18SliderBeginShellTransition(shell,module);
    if (expandOriginal) ((void(*)(id,SEL,id))expandOriginal)(shell,cmd,module);
    C18GlassRefreshLive();
}
// The native animator changes _material geometry in NowPlaying layout. Read
// its presentation layer, not its already-final model bounds, during collapse.
static BOOL C18MediaAlign(C18GlassBinding *binding) {
    UIView *media=C18MediaClosing;
    if (!media || binding.anchor!=C18GlassIvar(media,"_material") || binding.inside ||
        !binding.anchor.superview || binding.anchor.superview!=binding.glass.superview) return NO;
    CALayer *native=binding.anchor.layer.presentationLayer ?: binding.anchor.layer;
    if (!C18GlassFiniteRect(native.bounds) || !isfinite(native.cornerRadius) ||
        !isfinite(native.position.x) || !isfinite(native.position.y) || !CATransform3DIsAffine(native.transform)) return NO;
    binding.glass.layer.transform=native.transform;
    binding.glass.layer.anchorPoint=native.anchorPoint;
    binding.glass.layer.position=native.position;
    if (!CGRectEqualToRect(binding.glass.bounds,native.bounds) ||
        fabs(binding.glass.glassCornerRadius-native.cornerRadius)>=0.01 || !binding.glass.ready) {
        [binding.glass followTransitionBounds:native.bounds radius:native.cornerRadius];
    }
    return YES;
}
static void C18MediaStop(void) {
    UIView *anchor=C18GlassIvar(C18MediaClosing,"_material");
    C18GlassBinding *binding=anchor ? objc_getAssociatedObject(anchor,&bindingKey) : nil;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    if (binding && binding.glass.superview==anchor.superview && C18GlassFiniteRect(anchor.bounds)) {
        binding.glass.layer.anchorPoint=anchor.layer.anchorPoint;
        binding.glass.layer.position=anchor.layer.position;
        binding.glass.layer.transform=anchor.layer.transform;
        [binding.glass followTransitionBounds:anchor.bounds radius:anchor.layer.cornerRadius];
    }
    C18MediaClosing=nil;
    C18MediaFinishing=NO; C18MediaSettledFrames=0;
    [C18MediaLink invalidate]; C18MediaLink=nil;
    [binding.glass endTransitionGeometry];
    [CATransaction commit];
}
@interface C18MediaFrameObserver : NSObject
- (void)tick:(CADisplayLink *)link;
@end
@implementation C18MediaFrameObserver
- (void)tick:(CADisplayLink *)link {
    if (link!=C18MediaLink) return;
    if (!C18MediaClosing || C18MediaGeneration!=C18FivePresentationGeneration() ||
        CACurrentMediaTime()>C18MediaDeadline) {
        C18MediaStop(); C18GlassRefreshLive(); return;
    }
    UIView *anchor=C18GlassIvar(C18MediaClosing,"_material");
    C18GlassBinding *binding=anchor ? objc_getAssociatedObject(anchor,&bindingKey) : nil;
    if (!binding) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    C18MediaAlign(binding);
    C18MediaSettledFrames=C18GlassSettledFrames((unsigned)C18MediaSettledFrames,
                                               C18MediaFinishing,C18GlassChainInFlight(anchor));
    [CATransaction commit];
    if (C18MediaSettledFrames>=2) { C18MediaStop(); C18GlassRefreshLive(); }
}
@end
static void C18GlassCollapse(id shell,SEL cmd) {
    C18SliderBeginShellTransition(shell,C18GlassIvar(shell,"_expandedModule"));
    if (shell==C18FiveLiveShell() && !C18MediaLink) {
        id module=C18GlassIvar(shell,"_expandedModule");
        UIView *media=C18FiveObject(module,sel_registerName("contentView"));
        if (C18GlassIs(media,"C18NowPlayingView")) {
            C18MediaClosing=media;
            C18MediaGeneration=C18FivePresentationGeneration();
            C18MediaDeadline=CACurrentMediaTime()+3.0;
            C18MediaFinishing=NO; C18MediaSettledFrames=0;
            C18MediaLink=[CADisplayLink displayLinkWithTarget:[C18MediaFrameObserver new] selector:@selector(tick:)];
            [C18MediaLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
    }
    if (collapseOriginal) ((void(*)(id,SEL))collapseOriginal)(shell,cmd);
    C18GlassRefreshLive();
}
static void C18GlassFinish(id shell,SEL cmd,id module,BOOL animated) {
    NSUInteger gen=C18FivePresentationGeneration();
    if (finishOriginal) ((void(*)(id,SEL,id,BOOL))finishOriginal)(shell,cmd,module,animated);
    if (shell!=C18FiveLiveShell() || gen!=C18FivePresentationGeneration()) return;
    UIView *content=C18FiveObject(module,sel_registerName("contentView"));
    if (C18GlassIs(content,"C18NowPlayingView")) [content layoutIfNeeded];
    // Keep presentation-layer sampling alive through both native layout passes.
    // NowPlaying's layout hook can change _material after the shell animation
    // completes; stopping before these calls leaves the overlay on stale bounds.
    if ([module isKindOfClass:UIView.class]) [(UIView *)module layoutIfNeeded];
    if (C18MediaClosing==content && C18MediaLink) {
        C18MediaFinishing=YES;
        C18MediaSettledFrames=0;
        C18MediaDeadline=CACurrentMediaTime()+3.0;
    }
    finishingCollapse=YES;
    @try { C18GlassRefreshModules(shell); } @finally { finishingCollapse=NO; }
    C18GlassQueueRefresh();
}
static void C18GlassEditing(id shell,SEL cmd,BOOL value) {
    if (editingOriginal) ((void(*)(id,SEL,BOOL))editingOriginal)(shell,cmd,value);
    C18GlassRefreshModules(shell);
}
static void C18GlassResizeChanged(id shell,SEL cmd,id pan) {
    if (resizeChangedOriginal) ((void(*)(id,SEL,id))resizeChangedOriginal)(shell,cmd,pan);
    C18GlassRefreshModules(shell);
}
static void C18GlassResizeFinished(id shell,SEL cmd) {
    if (resizeFinishOriginal) ((void(*)(id,SEL))resizeFinishOriginal)(shell,cmd);
    C18GlassRefreshModules(shell);
}
static void C18GlassDragFinished(id shell,SEL cmd,id module,BOOL cancelled) {
    if (dragFinishOriginal) ((void(*)(id,SEL,id,BOOL))dragFinishOriginal)(shell,cmd,module,cancelled);
    C18GlassRefreshModules(shell);
}
static void C18GlassDragPress(id shell,SEL cmd,id module) {
    C18GlassDetachGroupForModule(module);
    C18GlassRefreshModules(shell);
    if (dragPressOriginal) ((void(*)(id,SEL,id))dragPressOriginal)(shell,cmd,module);
    C18GlassRefreshModules(shell);
}
static void C18GlassModuleSize(id view,SEL cmd,long long size) {
    if (moduleSizeOriginal) ((void(*)(id,SEL,long long))moduleSizeOriginal)(view,cmd,size);
    C18GlassRefreshLive();
}
static void C18GlassModuleResizeContent(id view,SEL cmd,CGSize size) {
    if (moduleResizeContentOriginal) ((void(*)(id,SEL,CGSize))moduleResizeContentOriginal)(view,cmd,size);
    C18GlassRefreshLive();
}
void C18GlassInstall(void) {
    if (!NSThread.isMainThread) return;
    materialClass=objc_getClass("MTMaterialView");
    C18GlassInstallPanels();
    C18GlassInstallConnectivity();
    C18GlassInstallSliders();
    C18GlassInstallPillRadius();
    C18GlassInstallBackdropRecipe();
    C18GlassInstallEditBorders();
    C18GlassInstallArtwork();
    SEL selector=@selector(layoutSubviews);
#define C18_PAIR(N) {(IMP)c18Layout##N, &c18Original##N}
    const struct { IMP hook; IMP *original; } hooks[]={
        C18_PAIR(0),C18_PAIR(1),C18_PAIR(2),C18_PAIR(3),C18_PAIR(4),C18_PAIR(5),
        C18_PAIR(6),C18_PAIR(7),C18_PAIR(8),C18_PAIR(9),C18_PAIR(10),C18_PAIR(11),C18_PAIR(12),C18_PAIR(13)
    };
#undef C18_PAIR
    _Static_assert(sizeof(hooks)/sizeof(*hooks)==sizeof(targets)/sizeof(*targets),"host/hook mismatch");
    Class shell=objc_getClass("C18Shell");
    static BOOL shellInstalled[9];
    const struct {const char *name; IMP hook; IMP *original; NSArray *types;} lifecycle[]={
        {"relayoutExpandedModule",(IMP)C18GlassRelayout,&relayoutOriginal,@[]},
        {"expandModuleView:",(IMP)C18GlassExpand,&expandOriginal,@[@"@"]},
        {"collapseExpandedModule",(IMP)C18GlassCollapse,&collapseOriginal,@[]},
        {"_finishCollapse:animated:",(IMP)C18GlassFinish,&finishOriginal,@[@"@",@"B"]},
        {"setEditing:",(IMP)C18GlassEditing,&editingOriginal,@[@"B"]},
        {"_resizeChanged:",(IMP)C18GlassResizeChanged,&resizeChangedOriginal,@[@"@"]},
        {"_finishResize",(IMP)C18GlassResizeFinished,&resizeFinishOriginal,@[]},
        {"_dragModuleEnded:cancelled:",(IMP)C18GlassDragFinished,&dragFinishOriginal,@[@"@",@"B"]},
        {"handleModuleDragPress:",(IMP)C18GlassDragPress,&dragPressOriginal,@[@"@"]}
    };
    for (NSUInteger i=0;i<sizeof(lifecycle)/sizeof(*lifecycle);i++) {
        if (shellInstalled[i]) continue;
        SEL sel=sel_registerName(lifecycle[i].name);
        if (!C18HookCanInstall(shell,sel,"v",lifecycle[i].types)) continue;
        shellInstalled[i]=YES;
        MSHookMessageEx(shell,sel,lifecycle[i].hook,lifecycle[i].original);
    }
    Class moduleClass=objc_getClass("C18ModuleView");
    static BOOL moduleInstalled[2];
    const struct {SEL sel; IMP hook; IMP *original; const char *ret; NSArray *types;} moduleHooks[]={
        {sel_registerName("setSize:"),(IMP)C18GlassModuleSize,&moduleSizeOriginal,"v",@[@"q"]},
        {sel_registerName("setResizeContentSize:"),(IMP)C18GlassModuleResizeContent,&moduleResizeContentOriginal,"v",@[@"{CGSize=dd}"]}
    };
    for (NSUInteger i=0;i<2;i++) {
        if (moduleInstalled[i] || !C18HookCanInstall(moduleClass,moduleHooks[i].sel,moduleHooks[i].ret,moduleHooks[i].types)) continue;
        moduleInstalled[i]=YES;
        MSHookMessageEx(moduleClass,moduleHooks[i].sel,moduleHooks[i].hook,moduleHooks[i].original);
    }
    static BOOL installed[sizeof(targets)/sizeof(*targets)];
    for (NSUInteger i=0;i<sizeof(targets)/sizeof(*targets);i++) {
        if (installed[i]) continue;
        Class cls=objc_getClass(targets[i].name);
        targetClasses[i]=cls;
        if (!C18HookCanInstall(cls,selector,"v",@[])) continue;
        installed[i]=YES;
        MSHookMessageEx(cls,selector,hooks[i].hook,hooks[i].original);
    }
}
