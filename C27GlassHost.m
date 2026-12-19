#import "C27GlassHost.h"
#import "C27GlassView.h"
#import "C27GlassMath.h"
#import "C27GaussianBackdrop.h"
#import "C27SliderGeometry.h"
#import "C27SliderAnimation.h"
#import "C27FillMaskAnimation.h"
#import "C27HookRuntime.h"
#import "C27Five.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <string.h>

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

typedef struct { const char *name; const char *ivar; BOOL material; } C27GlassTarget;
static const C27GlassTarget targets[] = {
    {"C27ModuleView", "_platter", YES},
    {"C27ConnectivityView", "_backgroundMaterial", YES},
    {"C27NowPlayingView", "_material", YES},
    {"C27ButtonModuleView", "_platter", YES},
    {"C27FocusView", "_background", YES},
    {"C27RoundButton", "_normalBackground", NO},
    {"C27Tile", "_material", YES},
    {"C27HomeView", "_platter", YES},
    {"C27HomeTile", "_platter", YES},
    {"C27EffectControl", "_backgroundView", YES},
    {"C27BrightnessView", NULL, NO},
    {"C27VolumeView", NULL, NO},
    {"C27FocusTile", NULL, NO}
};
static Class targetClasses[sizeof(targets)/sizeof(*targets)];
static NSHashTable *bindings;
static char bindingKey;
static Class materialClass;

@interface C27GlassBinding : NSObject
@property(nonatomic, weak) UIView *anchor;
@property(nonatomic, weak) UIView *module;
@property(nonatomic, strong) C27GlassView *glass;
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

static BOOL C27GlassFiniteRect(CGRect r) {
    return isfinite(r.origin.x) && isfinite(r.origin.y) && isfinite(r.size.width) &&
           isfinite(r.size.height) && r.size.width >= 2 && r.size.height >= 2;
}
// A removed animation key is not sufficient: the compositor may still
// expose its final presentation sample. Wait for geometry to reach the model.
static BOOL C27GlassLayerInFlight(CALayer *layer) {
    CALayer *p=layer.presentationLayer;
    if (!p) return NO;
    return !CGRectEqualToRect(p.bounds,layer.bounds) ||
        !CGPointEqualToPoint(p.position,layer.position) ||
        !CGPointEqualToPoint(p.anchorPoint,layer.anchorPoint) ||
        !CATransform3DEqualToTransform(p.transform,layer.transform) ||
        !CATransform3DEqualToTransform(p.sublayerTransform,layer.sublayerTransform) ||
        fabs(p.cornerRadius-layer.cornerRadius)>0.01;
}
static BOOL C27GlassLayerReadyForSDFHandoff(CALayer *layer, BOOL capsuleRadius) {
    CALayer *p = layer.presentationLayer;
    if (!p) return YES;
    const CGFloat dw = fabs(p.bounds.size.width - layer.bounds.size.width);
    const CGFloat dh = fabs(p.bounds.size.height - layer.bounds.size.height);
    if (dw > 8.0 || dh > 8.0) return NO;
    if (capsuleRadius) {
        const CGFloat pShort = MIN(p.bounds.size.width, p.bounds.size.height);
        const CGFloat mShort = MIN(layer.bounds.size.width, layer.bounds.size.height);
        return fabs(pShort - mShort) <= 2.4;
    }
    return fabs(p.cornerRadius - layer.cornerRadius) <= 1.2;
}
static BOOL C27GlassIs(id view, const char *name) {
    if (!view || !name) return NO;
    // Cache hot class pointers once resolved non-Nil to avoid thousands of
    // global ObjC runtime hash lookups per second during layout/120Hz drags.
    static struct { const char *name; Class cls; } cache[] = {
        {"C27ModuleView", Nil}, {"C27ConnectivityView", Nil}, {"C27NowPlayingView", Nil},
        {"C27ButtonModuleView", Nil}, {"C27FocusView", Nil}, {"C27FocusButton", Nil}, {"C27RoundButton", Nil},
        {"C27Tile", Nil}, {"C27BrightnessView", Nil}, {"C27VolumeView", Nil},
        {"CCUIBaseSliderView", Nil}, {"CCUIContinuousSliderView", Nil}, {"CCUISteppedSliderView", Nil},
        {"MediaControlsVolumeSliderView", Nil}, {"MRUContinuousSliderView", Nil}, {"MRUVolumeSlider", Nil},
        {"C27EditBorderView", Nil}, {"C27BackgroundHolder", Nil}, {"C27ScaledHostView", Nil},
        {"C27ResizeHandle", Nil}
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
static id C27GlassIvar(id object, const char *name) {
    if (!object || !name) return nil;
    Class cls=object_getClass(object);
    if (NSThread.isMainThread) {
        enum { C27IvarCacheSize = 64 };
        static struct { Class cls; const char *name; Ivar ivar; uint8_t kind; } cache[C27IvarCacheSize];
        uintptr_t h=((uintptr_t)(__bridge void *)cls >> 4) ^ ((uintptr_t)name >> 2);
        NSUInteger slot=(NSUInteger)(h & (C27IvarCacheSize - 1));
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
static BOOL C27GlassGeometryAnimation(CAAnimation *animation) {
    if ([animation isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation *child in ((CAAnimationGroup *)animation).animations)
            if (C27GlassGeometryAnimation(child)) return YES;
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
static BOOL C27GlassChainInFlight(UIView *anchor) {
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    for (UIView *v=anchor; v; v=v.superview) {
        if (C27GlassLayerInFlight(v.layer)) return YES;
        for (NSString *key in v.layer.animationKeys)
            if (C27GlassGeometryAnimation([v.layer animationForKey:key])) return YES;
        if (v==root) break;
    }
    return NO;
}
static BOOL C27GlassVisibleInModule(UIView *view, UIView *module) {
    if (!view.window || !module.window || view.window!=module.window) return NO;
    for (UIView *v=view; v; v=v.superview) {
        if (v==module) return YES;
        if (v==view.window) return NO;
    }
    return NO;
}
static BOOL C27GlassIsMaterial(id view) {
    return materialClass && [view isKindOfClass:materialClass];
}
static CGFloat C27GlassNativeRadius(UIView *view);
static BOOL C27GlassSliderView(id view);
static BOOL C27GlassSliderMaterial(UIView *view);
static __weak UIView *C27MediaClosing;
static CADisplayLink *C27MediaLink;
static NSUInteger C27MediaGeneration;
static CFTimeInterval C27MediaDeadline;
static BOOL C27MediaFinishing;
static NSUInteger C27MediaSettledFrames;
static void C27MediaStop(void);
static void C27GlassQueueRefresh(void);
static void C27GlassQueueCoalescedRefresh(void);
static NSString *C27GlassBackdropGroupFor(UIView *anchor, UIView *module, BOOL inside, C27GlassBinding *binding);
static BOOL C27SliderClockIsAnimating(C27GlassBinding *binding);
static __weak UIView *c27RefreshExpanded, *c27RefreshDrag, *c27RefreshResize, *c27RefreshResizeFinish;
static BOOL c27RefreshSnapshotActive;
static void C27SliderStopObserving(void);
static void C27SliderReleaseNativeClock(C27GlassBinding *binding);
static void C27SliderSyncGeometry(UIView *slider);
static void C27SliderUpdateColorLease(C27GlassBinding *binding);
static void C27SliderRefreshOwner(UIView *owner);
static void C27SliderBeginShellTransition(id shell, id module);
static BOOL C27SliderObservedAnchor(UIView *anchor);
static BOOL C27MediaAlign(C27GlassBinding *binding);
static void C27PillApplyConnectivityRadius(UIView *view);
static void C27PillApplyNowPlayingRadius(UIView *view);
static BOOL C27PillViewIsExpanded(id view);
static BOOL C27PillSliderShouldBeCapsule(UIView *slider);
static CGFloat C27PillSliderCapsuleRadius(UIView *slider, CGRect bounds, CGFloat nativeRadius);
static void C27PillSyncSliderView(UIView *slider);
static void C27PillSyncSliders(UIView *owner);
static void C27PillUpdateSliderFillMask(UIView *slider, BOOL usePresentation);
static void C27PillUpdateSteppedSliderMasks(UIView *slider, BOOL usePresentation);
static void C27ClockWatchAdd(CALayer *layer);
static void C27ClockWatchRemove(CALayer *layer);
static void C27ClockWatchRemovePtr(uintptr_t ptr);
static BOOL C27FillMaskHasLayerHook(CALayer *layer);
static void C27FillMaskLayerChanged(CALayer *layer);
static void C27FillMaskLayerAdded(CALayer *layer, CAAnimation *animation, NSString *key);
static void C27FillMaskLayerRemoved(CALayer *layer, NSString *key, BOOL all);
static BOOL C27FillMaskNeedsPresentation(UIView *slider);
static BOOL C27MediaClockHasLayerHook(CALayer *layer);
static void C27MediaClockLayerChanged(CALayer *layer);
static void C27MediaClockLayerAdded(CALayer *layer, CAAnimation *animation, NSString *key);
static void C27MediaClockLayerRemoved(CALayer *layer, NSString *key, BOOL all);
static void C27MediaClockAttach(UIView *media);
static void C27MediaClockDetachForBinding(C27GlassBinding *binding);
static BOOL C27MediaClockIsActive(C27GlassBinding *binding);
static BOOL C27GlassShellIsScrolling(id shell);
static void C27GlassRefreshSingleModule(id shell, id module);
static BOOL c27CollapsingExpanded;
static BOOL c27SuspendBackgroundDuringExpand;
static CGFloat c27LastScrollSuspendY = CGFLOAT_MAX;
static NSUInteger c27ExpandSuspendEpoch;
static void C27GlassUpdateBackdropSuspension(id shell);
// Pause/resume underlying CABackdropLayer on masked-out native MTMaterialView /
// UIVisualEffectView surfaces so backboardd skips ~22+ dead blur passes/frame
// while the layer is already hidden behind a zero-bounds mask. Strictly reversible.
static void C27GlassSetBackdropPaused(UIView *view, BOOL paused, BOOL *savedFlag, BOOL *savedEnabled) {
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
    static Class cachedCls[8];
    static uint8_t cachedOk[8];
    uint8_t ok=0;
    for (NSUInteger i=0;i<8;i++) {
        if (cachedCls[i]==cls) { ok=cachedOk[i]; break; }
        if (!cachedCls[i]) {
            ok=(C27HookCanInstall(cls,getSel,"B",@[]) && C27HookCanInstall(cls,setSel,"v",@[@"B"])) ? 1 : 2;
            cachedCls[i]=cls;
            cachedOk[i]=ok;
            break;
        }
    }
    if (!ok) ok=(C27HookCanInstall(cls,getSel,"B",@[]) && C27HookCanInstall(cls,setSel,"v",@[@"B"])) ? 1 : 2;
    if (ok!=1) return;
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
static void C27GlassRestoreMask(C27GlassBinding *b) {
    BOOL savedFlag=b.pausedBackdrop, savedEnabled=b.originalBackdropEnabled;
    C27GlassSetBackdropPaused(b.anchor,NO,&savedFlag,&savedEnabled);
    b.pausedBackdrop=savedFlag;
    if (b.ownsMask && b.blank && b.anchor.layer.mask==b.blank)
        b.anchor.layer.mask=b.originalMask;
    b.ownsMask=NO;
    b.originalMask=nil;
}
static void C27GlassDetach(C27GlassBinding *b) {
    if (!b) return;
    C27SliderReleaseNativeClock(b);
    C27MediaClockDetachForBinding(b);
    C27GlassRestoreMask(b);
    if (b.restoreOwnedAppearance) b.restoreOwnedAppearance();
    b.restoreOwnedAppearance=nil;
    b.glass.readinessChanged=nil;
    [b.glass removeFromSuperview];
    if (b.anchor) objc_setAssociatedObject(b.anchor,&bindingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [bindings removeObject:b];
}
static void C27GlassApplyVisibility(C27GlassBinding *b) {
    UIView *a=b.anchor;
    if (!a || !b.module || !b.glass.superview || !b.glass.ready ||
        (b.sliderOwner && !b.geometrySynchronized)) {
        C27GlassRestoreMask(b);
        C27SliderUpdateColorLease(b);
        if (!b.glass.hidden) b.glass.hidden=YES;
        return;
    }
    C27SliderUpdateColorLease(b);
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
        C27GlassSetBackdropPaused(a,YES,&savedFlag,&savedEnabled);
        b.pausedBackdrop=savedFlag; b.originalBackdropEnabled=savedEnabled;
    }
    if (b.inside) {
        if (b.glass.hidden) b.glass.hidden=NO;
        if (b.glass.layer.opacity!=1) b.glass.layer.opacity=1;
        if (b.nativeOpacityAnimation) {
            [b.glass.layer removeAnimationForKey:@"c27.native.opacity"];
            b.nativeOpacityAnimation=nil;
        }
        [b.glass c27SyncBackdropActive];
        return;
    }
    UIView *roundButton=a.superview;
    if (C27GlassIs(b.module,"C27ConnectivityView") && C27GlassIs(roundButton,"C27RoundButton") &&
        [roundButton isKindOfClass:UIControl.class] && a==C27GlassIvar(roundButton,"_normalBackground")) {
        UIControl *control=(UIControl *)roundButton;
        BOOL desiredHidden=roundButton.hidden || control.selected || !b.glass.ready;
        if (b.glass.hidden!=desiredHidden) b.glass.hidden=desiredHidden;
        CALayer *controlLayer=roundButton.layer.presentationLayer ?: roundButton.layer;
        if (b.glass.layer.opacity!=controlLayer.opacity) b.glass.layer.opacity=controlLayer.opacity;
        if (b.nativeOpacityAnimation) {
            [b.glass.layer removeAnimationForKey:@"c27.native.opacity"];
            b.nativeOpacityAnimation=nil;
        }
        [b.glass c27SyncBackdropActive];
        return;
    }
    if (b.sliderTrack) {
        UIView *owner=a.superview;
        while (owner && owner!=b.module && !C27GlassSliderView(owner) &&
               !C27GlassIs(owner,"MRUContinuousSliderView")) owner=owner.superview;
        BOOL desiredHidden=!b.geometrySynchronized || (owner && owner.hidden) || !b.glass.ready;
        if (b.glass.hidden!=desiredHidden) b.glass.hidden=desiredHidden;
        if (b.glass.layer.opacity!=1.0f) b.glass.layer.opacity=1.0f;
        if (b.nativeOpacityAnimation) {
            [b.glass.layer removeAnimationForKey:@"c27.native.opacity"];
            b.nativeOpacityAnimation=nil;
        }
        [b.glass c27SyncBackdropActive];
        return;
    }
    BOOL desiredHidden=a.hidden || !b.glass.ready;
    if (b.glass.hidden!=desiredHidden) b.glass.hidden=desiredHidden;
    if (b.glass.layer.opacity!=a.layer.opacity) b.glass.layer.opacity=a.layer.opacity;
    CAAnimation *animation=[a.layer animationForKey:@"opacity"];
    if (animation && animation!=b.nativeOpacityAnimation) {
        CAAnimation *copy=[animation copy];
        copy.delegate=nil;
        [b.glass.layer addAnimation:copy forKey:@"c27.native.opacity"];
        b.nativeOpacityAnimation=animation;
    } else if (!animation && b.nativeOpacityAnimation) {
        [b.glass.layer removeAnimationForKey:@"c27.native.opacity"];
        b.nativeOpacityAnimation=nil;
    }
    [b.glass c27SyncBackdropActive];
}
@implementation C27GlassBinding
- (void)dealloc {
    [self.glass removeFromSuperview];
}
@end

static char suppressionKey;
@interface C27GlassSuppression : NSObject
@property(nonatomic, weak) UIView *surface;
@property(nonatomic, strong) CALayer *blank;
@property(nonatomic, strong) CALayer *originalMask;
@property(nonatomic) BOOL ownsMask;
@property(nonatomic) BOOL pausedBackdrop;
@property(nonatomic) BOOL originalBackdropEnabled;
@end
@implementation C27GlassSuppression
- (void)restore {
    C27GlassSetBackdropPaused(_surface,NO,&_pausedBackdrop,&_originalBackdropEnabled);
    if (_ownsMask && _blank && _surface.layer.mask==_blank) _surface.layer.mask=_originalMask;
    _ownsMask=NO; _originalMask=nil;
}
- (void)dealloc { [self restore]; }
@end
static NSHashTable *suppressions;
static void C27GlassSuppressSurface(UIView *surface, BOOL suppress) {
    if (![surface isKindOfClass:UIView.class]) return;
    C27GlassSuppression *s=objc_getAssociatedObject(surface,&suppressionKey);
    if (!suppress) {
        if (s) { [s restore]; objc_setAssociatedObject(surface,&suppressionKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); [suppressions removeObject:s]; }
        return;
    }
    if (!s) {
        s=[C27GlassSuppression new]; s.surface=surface;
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
        C27GlassSetBackdropPaused(surface,YES,&savedFlag,&savedEnabled);
        s.pausedBackdrop=savedFlag; s.originalBackdropEnabled=savedEnabled;
    }
}

#include "C27GlassArtwork.inc"

// The edit outline is a dedicated, noninteractive drawing view. Its inner
// _border is NOT the sibling close box or resize handle. Mask only that paint
// surface; leave native layout, pulse state, accessory visibility and gestures
// untouched. The shared suppression lifecycle restores our mask on dismissal.
static void C27GlassUpdateEditBorder(UIView *view) {
    if (!NSThread.isMainThread || !C27GlassIs(view,"C27EditBorderView")) return;
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    BOOL active=root && [view isDescendantOfView:root];
    C27GlassSuppressSurface(C27GlassIvar(view,"_border"),active);
}
static IMP editBorderWindowOriginal, editBorderBoundsOriginal;
static void C27GlassEditBorderWindow(UIView *view,SEL cmd) {
    if (editBorderWindowOriginal) ((void(*)(id,SEL))editBorderWindowOriginal)(view,cmd);
    C27GlassUpdateEditBorder(view);
}
static void C27GlassEditBorderBounds(UIView *view,SEL cmd,CGRect bounds,CGFloat radius) {
    if (editBorderBoundsOriginal)
        ((void(*)(id,SEL,CGRect,CGFloat))editBorderBoundsOriginal)(view,cmd,bounds,radius);
    C27GlassUpdateEditBorder(view);
}
static void C27GlassInstallEditBorders(void) {
    Class cls=objc_getClass("C27EditBorderView");
    static BOOL installed[2];
    const struct {const char *name; IMP hook; IMP *original; NSArray *types;} hooks[]={
        {"didMoveToWindow",(IMP)C27GlassEditBorderWindow,&editBorderWindowOriginal,@[]},
        {"updateModuleBounds:cornerRadius:",(IMP)C27GlassEditBorderBounds,&editBorderBoundsOriginal,
            @[@"{CGRect={CGPoint=dd}{CGSize=dd}}",@"d"]}
    };
    for (NSUInteger i=0;i<2;i++) {
        SEL sel=sel_registerName(hooks[i].name);
        if (installed[i] || !C27HookCanInstall(cls,sel,"v",hooks[i].types)) continue;
        installed[i]=YES;
        MSHookMessageEx(cls,sel,hooks[i].hook,hooks[i].original);
    }
}

static void C27GlassBind(UIView *anchor, UIView *module, BOOL replace, BOOL inside,
                         CGFloat corner, NSMutableSet<UIView *> *seen) {
    if ([seen containsObject:anchor] || ![anchor isKindOfClass:UIView.class] || !C27GlassVisibleInModule(anchor,module) ||
        !C27GlassFiniteRect(anchor.bounds) || !isfinite(corner)) return;
    UIView *parent=inside ? anchor : anchor.superview;
    if (!parent || (!inside && !CATransform3DIsAffine(anchor.layer.transform))) return;
    C27GlassSuppressSurface(anchor,NO);
    if (!inside) {
        for (UIView *p=parent; p; p=p.superview) {
            if (p.clipsToBounds && ![p isKindOfClass:UIScrollView.class] &&
                !C27GlassIsMaterial(p) && ![p isKindOfClass:UIVisualEffectView.class] &&
                !C27GlassIs(p,"C27ConnectivityView")) {
                CGRect ab=[p convertRect:anchor.bounds fromView:anchor];
                if (C27GlassFiniteRect(ab) && CGRectContainsRect(CGRectInset(ab,-2,-2),p.bounds)) p.clipsToBounds=NO;
            }
            if (p==module) break;
        }
    }
    BOOL sliderTrack=NO;
    if (!inside) {
        for (UIView *p=anchor.superview; p; p=p.superview) {
            if (C27GlassSliderView(p) || C27GlassIs(p,"MRUContinuousSliderView")) { sliderTrack=YES; break; }
            if (p==module) break;
        }
    }
    C27GlassBinding *b=objc_getAssociatedObject(anchor,&bindingKey);
    // Slider-owned geometry has exactly one writer. The generic sweep can run
    // between native reparent and display-link sampling; never move this plate
    // from model geometry or overwrite it with an unrelated presentation tree.
    if (b && b.sliderOwner) {
        b.module=module;
        b.shellRoot=C27GlassIvar(C27FiveLiveShell(),"_root");
        [seen addObject:anchor];
        C27SliderSyncGeometry(b.sliderOwner);
        C27GlassApplyVisibility(b);
        return;
    }
    if (b) {
        if (b.replace!=replace || b.inside!=inside) C27GlassRestoreMask(b);
        b.replace=replace; b.module=module; b.inside=inside; b.sliderTrack=sliderTrack;
    }
    [seen addObject:anchor];
    if (!b) {
        b=[C27GlassBinding new];
        b.anchor=anchor; b.module=module; b.replace=replace; b.inside=inside; b.sliderTrack=sliderTrack;
        b.glass=[[C27GlassView alloc] initWithFrame:CGRectZero];
        b.glass.hidden=YES;
        b.glass.accessibilityElementsHidden=YES;
        b.glass.isAccessibilityElement=NO;
        __weak C27GlassBinding *weakBinding=b;
        b.glass.readinessChanged=^(C27GlassView *view) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            C27GlassApplyVisibility(weakBinding);
            [CATransaction commit];
            if (view.ready) C27GlassQueueCoalescedRefresh();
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
    b.shellRoot=C27GlassIvar(C27FiveLiveShell(),"_root");
    if (!C27SliderClockIsAnimating(b)) {
        b.glass.glassBackdropGroupName=C27GlassBackdropGroupFor(anchor,module,inside,b);
    }
    // Never commit final model position/bounds on top of a live presentation sample.
    if (C27MediaAlign(b)) { C27GlassApplyVisibility(b); return; }
    if (b.sliderTrack && !CGRectIsEmpty(b.glass.bounds) && (C27SliderObservedAnchor(anchor) || C27GlassChainInFlight(anchor))) { C27GlassApplyVisibility(b); return; }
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
    if (nativeRadius<=0) nativeRadius=C27GlassNativeRadius(anchor);
    BOOL isCapsule=NO;
    if (b.sliderOwner || b.sliderTrack) {
        UIView *sliderOwner=b.sliderOwner;
        if (!sliderOwner) {
            for (UIView *p=anchor.superview; p; p=p.superview) {
                if (C27GlassSliderView(p) || C27GlassIs(p,"MRUContinuousSliderView")) { sliderOwner=p; break; }
                if (p==module) break;
            }
        }
        if (sliderOwner && C27PillSliderShouldBeCapsule(sliderOwner)) {
            nativeRadius=C27PillSliderCapsuleRadius(sliderOwner,anchor.bounds,nativeRadius);
            isCapsule=YES;
        }
    }
    BOOL continuous=!isCapsule &&
        C27GlassShouldUseContinuous(anchor.bounds.size.width,anchor.bounds.size.height,nativeRadius);
    if (b.glass.glassContinuousCorners!=continuous) b.glass.glassContinuousCorners=continuous;
    b.glass.glassCornerRadius=nativeRadius;
    C27GlassApplyVisibility(b);
}

static BOOL C27GlassSliderMaterial(UIView *view) {
    if (!C27GlassIsMaterial(view)) return NO;
    id group=C27FiveObject(view,sel_registerName("groupNameBase"));
    return [group isKindOfClass:NSString.class] && [group isEqualToString:@"ControlCenterModuleBackground"];
}
static BOOL C27GlassSliderView(id view) {
    return C27GlassIs(view,"CCUIBaseSliderView") || C27GlassIs(view,"CCUIContinuousSliderView") ||
        C27GlassIs(view,"CCUISteppedSliderView") || C27GlassIs(view,"MediaControlsVolumeSliderView") ||
        C27GlassIs(view,"MRUVolumeSlider");
}
static CGFloat C27GlassNativeRadius(UIView *view) {
    if (view.layer.cornerRadius>0) return view.layer.cornerRadius;
    SEL selector=sel_registerName("_cornerRadius");
    for (UIView *owner=view.superview; owner; owner=owner.superview) {
        if (owner.layer.cornerRadius>0 &&
            (owner.layer.masksToBounds || CGSizeEqualToSize(owner.bounds.size, view.bounds.size))) {
            return owner.layer.cornerRadius;
        }
        if (!C27GlassIs(owner,"C27ModuleView")) {
            if (C27HookCanInstall(object_getClass(owner),selector,"d",@[])) {
                CGFloat r=((CGFloat(*)(id,SEL))objc_msgSend)(owner,selector);
                if (isfinite(r) && r>0) return r;
            }
            continue;
        }
        if (C27HookCanInstall(object_getClass(owner),selector,"d",@[])) {
            CGFloat radius=((CGFloat(*)(id,SEL))objc_msgSend)(owner,selector);
            if (isfinite(radius) && radius>0) return radius;
        }
        break;
    }
    CGFloat w=view.bounds.size.width, h=view.bounds.size.height;
    if (w>=40 && h>=40 && !C27GlassIs(view.superview,"C27Shell") && !C27GlassIs(view.superview,"C27ScaledHostView")) {
        return MIN(MIN(w,h)*0.5, 22.0);
    }
    return 0;
}
static BOOL C27GlassDedicatedMaterial(UIView *view) {
    if (!C27GlassIsMaterial(view) || view.gestureRecognizers.count || view.isAccessibilityElement) return NO;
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
static UIView *C27GlassExplicitSurface(UIView *view) {
    for (NSUInteger i=0;i<sizeof(targets)/sizeof(*targets);i++) {
        if (!targets[i].ivar || !targetClasses[i] || ![view isKindOfClass:targetClasses[i]]) continue;
        id leaf=C27GlassIvar(view,targets[i].ivar);
        if (![leaf isKindOfClass:UIView.class] || ![leaf isDescendantOfView:view]) continue;
        if (C27GlassIsMaterial(leaf)) { if (!C27GlassDedicatedMaterial(leaf)) continue; }
        else if (targets[i].material || [leaf class]!=UIView.class || [leaf subviews].count || [leaf gestureRecognizers].count || [leaf isAccessibilityElement]) continue;
        return leaf;
    }
    return nil;
}

// Traverse only the contents of modules supplied by the live CC27 Shell.
// Never traverse SpringBoard's window, edit controls or the Settings UI.
static BOOL C27GlassCoveringSurface(UIView *surface, UIView *host) {
    CGRect a=[host convertRect:surface.bounds fromView:surface];
    CGRect b=host.bounds;
    return C27GlassFiniteRect(a) && C27GlassFiniteRect(b) &&
        CGRectContainsRect(CGRectInset(a,-2,-2),b);
}
#include "C27GlassSlider.inc"
#include "C27GlassConnectivity.inc"

#include "C27GlassOptions.inc"

static UIView *C27GlassFindHearingStack(UIView *root, NSUInteger depth) {
    if (!root || depth > 6) return nil;
    if (C27GlassIs(root, "HACCStackView")) return root;
    for (UIView *sub in root.subviews) {
        UIView *found = C27GlassFindHearingStack(sub, depth + 1);
        if (found) return found;
    }
    if (depth == 0) {
        // Fallback: first UIStackView inside UIScrollView of HACCShortcutViewController
        NSMutableArray<UIView *> *todo = [NSMutableArray arrayWithObject:root];
        NSUInteger budget = 256;
        while (todo.count && budget--) {
            UIView *node = todo.firstObject; [todo removeObjectAtIndex:0];
            if ([node isKindOfClass:UIStackView.class]) return node;
            if (C27GlassIsMaterial(node) || [node isKindOfClass:C27GlassView.class]) continue;
            for (UIView *sub in node.subviews) [todo addObject:sub];
        }
    }
    return nil;
}

static BOOL C27GlassHearingHasContent(UIView *view, NSUInteger depth) {
    if (!view || depth > 4) return NO;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:C27GlassView.class]) continue;
        if ([sub isKindOfClass:UILabel.class] || [sub isKindOfClass:UIImageView.class] ||
            [sub isKindOfClass:UIControl.class]) return YES;
        if (C27GlassHearingHasContent(sub, depth + 1)) return YES;
    }
    return NO;
}

static void C27GlassCollectHearingSurfaces(UIView *node, CGFloat cw, CGFloat ch, NSUInteger depth,
                                           NSMutableArray<UIView *> *mats,
                                           NSMutableArray<UIVisualEffectView *> *vevs) {
    if (!node || depth > 8) return;
    for (UIView *sub in node.subviews) {
        if ([sub isKindOfClass:C27GlassView.class]) continue;
        CGFloat sw = sub.bounds.size.width, sh = sub.bounds.size.height;
        BOOL fullCard = isfinite(sw) && isfinite(sh) && sw >= cw * 0.75 && sh >= ch * 0.75;
        if (fullCard && C27GlassIsMaterial(sub)) {
            [mats addObject:sub];
        } else if (fullCard && [sub isKindOfClass:UIVisualEffectView.class]) {
            [vevs addObject:(UIVisualEffectView *)sub];
        }
        // Always descend into visible containers (e.g. HACCStatusView -> UIStackView
        // -> UIStackView -> MTMaterialView) even if intermediate wrappers are offset.
        if (!sub.hidden && sub.alpha > 0.01) {
            C27GlassCollectHearingSurfaces(sub, cw, ch, depth + 1, mats, vevs);
        }
    }
}

static BOOL C27GlassIsHearingHostView(UIView *view) {
    if (!view || view.bounds.size.width <= 120.0) return NO;
    if (C27GlassIs(view, "HACCStackView")) return YES;
    id nr = view.nextResponder;
    if ([nr isKindOfClass:UIViewController.class]) {
        const char *name = class_getName([nr class]);
        if (name && (strstr(name, "HACCShortcut") != NULL || strstr(name, "HACCModule") != NULL)) return YES;
    }
    return NO;
}

static char hearingHiddenKey;
static char hearingMutedKey;
static char hearingUnclippedKey;
static char hearingBgColorKey;
static char hearingReadyHookKey;

static void C27GlassMuteHearingCardSurfaces(UIView *card, C27GlassBinding *pb,
                                            NSArray<UIView *> *mats,
                                            NSArray<UIVisualEffectView *> *vevs,
                                            NSMutableSet<UIView *> *seen) {
    if (!card || !pb) return;
    BOOL ready = pb.glass.ready;
    NSHashTable<UIView *> *hiddenTable = objc_getAssociatedObject(pb, &hearingHiddenKey);
    NSHashTable<UIView *> *mutedTable = objc_getAssociatedObject(pb, &hearingMutedKey);
    if (!hiddenTable) {
        hiddenTable = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(pb, &hearingHiddenKey, hiddenTable, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!mutedTable) {
        mutedTable = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(pb, &hearingMutedKey, mutedTable, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!objc_getAssociatedObject(pb, &hearingReadyHookKey)) {
        objc_setAssociatedObject(pb, &hearingReadyHookKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak C27GlassBinding *weakPb = pb;
        __weak UIView *weakCard = card;
        void (^prevRestore)(void) = pb.restoreOwnedAppearance;
        pb.restoreOwnedAppearance = ^{
            for (UIView *v in hiddenTable.allObjects) {
                v.hidden = NO;
                C27SetBackdropLayersEnabled(v.layer, YES, 4);
            }
            [hiddenTable removeAllObjects];
            SEL setWeight = sel_registerName("setWeighting:");
            for (UIView *v in mutedTable.allObjects) {
                C27SetBackdropLayersEnabled(v.layer, YES, 2);
                if (C27GlassIsMaterial(v) && C27HookCanInstall(object_getClass(v), setWeight, "v", @[@"d"])) {
                    ((void(*)(id, SEL, double))objc_msgSend)(v, setWeight, 1.0);
                }
            }
            [mutedTable removeAllObjects];
            C27GlassBinding *strongPb = weakPb;
            UIView *strongCard = weakCard;
            if (strongPb && strongCard) {
                if ([objc_getAssociatedObject(strongPb, &hearingUnclippedKey) boolValue]) {
                    strongCard.clipsToBounds = YES;
                    objc_setAssociatedObject(strongPb, &hearingUnclippedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                UIColor *savedBg = objc_getAssociatedObject(strongPb, &hearingBgColorKey);
                if (savedBg) {
                    strongCard.backgroundColor = savedBg;
                    objc_setAssociatedObject(strongPb, &hearingBgColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
            if (prevRestore) prevRestore();
        };
        void (^prevReady)(C27GlassView *) = pb.glass.readinessChanged;
        pb.glass.readinessChanged = ^(C27GlassView *g) {
            if (prevReady) prevReady(g);
            C27GlassBinding *strongPb = weakPb;
            UIView *strongCard = weakCard;
            if (!strongPb || !strongCard || !g.ready) return;
            NSMutableArray<UIView *> *rmats = [NSMutableArray array];
            NSMutableArray<UIVisualEffectView *> *rvevs = [NSMutableArray array];
            CGFloat cw = strongCard.bounds.size.width, ch = strongCard.bounds.size.height;
            if (C27GlassIsMaterial(strongCard)) [rmats addObject:strongCard];
            else if ([strongCard isKindOfClass:UIVisualEffectView.class]) [rvevs addObject:(UIVisualEffectView *)strongCard];
            C27GlassCollectHearingSurfaces(strongCard, cw, ch, 0, rmats, rvevs);
            C27GlassMuteHearingCardSurfaces(strongCard, strongPb, rmats, rvevs, nil);
        };
    }
    if (ready) {
        if (card.subviews.firstObject != pb.glass && pb.glass.superview == card) {
            [card sendSubviewToBack:pb.glass];
        }
        if (card.clipsToBounds) {
            card.clipsToBounds = NO;
            objc_setAssociatedObject(pb, &hearingUnclippedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (card.backgroundColor && ![card.backgroundColor isEqual:UIColor.clearColor]) {
            if (!objc_getAssociatedObject(pb, &hearingBgColorKey)) {
                objc_setAssociatedObject(pb, &hearingBgColorKey, card.backgroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            card.backgroundColor = UIColor.clearColor;
        }
    }
    SEL setWeight = sel_registerName("setWeighting:");
    for (UIView *mat in mats) {
        if (seen) [seen addObject:mat];
        if (!ready) continue;
        if (!C27GlassHearingHasContent(mat, 0)) {
            // Unconditionally hide pure background MTMaterialView layers AND pause
            // their internal CABackdropLayer; HearingUI can reset layer.mask so
            // mask-only suppression leaks dark gray above C27GlassView.
            if (!mat.hidden) {
                mat.hidden = YES;
                [hiddenTable addObject:mat];
            }
            C27SetBackdropLayersEnabled(mat.layer, NO, 4);
        } else {
            // Material wraps live labels/icons: strip only its dark material fill.
            if (C27HookCanInstall(object_getClass(mat), setWeight, "v", @[@"d"])) {
                ((void(*)(id, SEL, double))objc_msgSend)(mat, setWeight, 0.0);
            }
            C27SetBackdropLayersEnabled(mat.layer, NO, 2);
            if (mat.backgroundColor && ![mat.backgroundColor isEqual:UIColor.clearColor]) {
                mat.backgroundColor = UIColor.clearColor;
            }
            [mutedTable addObject:mat];
        }
    }
    for (UIVisualEffectView *vev in vevs) {
        if (seen) [seen addObject:vev];
        if (!ready) continue;
        if (!C27GlassHearingHasContent(vev.contentView, 0)) {
            if (!vev.hidden) {
                vev.hidden = YES;
                [hiddenTable addObject:vev];
            }
            C27SetBackdropLayersEnabled(vev.layer, NO, 4);
        } else {
            for (UIView *sub in vev.subviews) {
                if (sub == vev.contentView || [sub isKindOfClass:C27GlassView.class]) continue;
                if (!sub.hidden) {
                    sub.hidden = YES;
                    [hiddenTable addObject:sub];
                }
            }
            C27SetBackdropLayersEnabled(vev.layer, NO, 2);
            if (vev.backgroundColor && ![vev.backgroundColor isEqual:UIColor.clearColor]) {
                vev.backgroundColor = UIColor.clearColor;
            }
            [mutedTable addObject:vev];
        }
    }
}

static BOOL C27GlassVisitHearingCards(UIView *hostView, UIView *scope, NSMutableSet<UIView *> *seen) {
    if (!hostView || hostView.bounds.size.width <= 120.0) return NO;
    UIView *searchRoot = nil;
    if (C27GlassIsHearingHostView(hostView)) {
        searchRoot = hostView;
    } else {
        id vcObj = C27GlassIvar(hostView, "_vc");
        if (![vcObj isKindOfClass:UIViewController.class]) return NO;
        const char *vcName = class_getName([vcObj class]);
        if (!vcName || strstr(vcName, "HACC") == NULL) return NO;
        UIView *vcView = ((UIViewController *)vcObj).viewIfLoaded;
        if (!vcView || ![vcView isDescendantOfView:hostView]) return NO;
        searchRoot = vcView;
    }
    UIView *stackView = C27GlassFindHearingStack(searchRoot, 0);
    if (![stackView isKindOfClass:UIStackView.class]) return NO;
    UIStackView *stack = (UIStackView *)stackView;
    BOOL boundAny = NO;
    for (UIView *card in [stack.arrangedSubviews copy]) {
        if (!card || card.hidden || card.alpha <= 0.01 || !C27GlassFiniteRect(card.bounds)) continue;
        CGFloat cw = card.bounds.size.width, ch = card.bounds.size.height;
        if (cw < 100.0 || ch < 24.0) continue;
        CGFloat r = MIN(ch * 0.5, 37.0);
        NSMutableArray<UIView *> *mats = [NSMutableArray array];
        NSMutableArray<UIVisualEffectView *> *vevs = [NSMutableArray array];
        if (C27GlassIsMaterial(card)) [mats addObject:card];
        else if ([card isKindOfClass:UIVisualEffectView.class]) [vevs addObject:(UIVisualEffectView *)card];
        C27GlassCollectHearingSurfaces(card, cw, ch, 0, mats, vevs);
        C27GlassBind(card, scope, NO, YES, r, seen);
        C27GlassBinding *pb = objc_getAssociatedObject(card, &bindingKey);
        C27GlassMuteHearingCardSurfaces(card, pb, mats, vevs, seen);
        boundAny = boundAny || [seen containsObject:card];
    }
    return boundAny;
}

static BOOL C27GlassScanHearingInRoot(UIView *root, BOOL skipPaging, NSMutableSet<UIView *> *seen) {
    if (!root || root.hidden || root.alpha <= 0.01) return NO;
    NSMutableArray<UIView *> *todo = [NSMutableArray arrayWithObject:root];
    NSUInteger budget = 512;
    BOOL foundAny = NO;
    while (todo.count && budget--) {
        UIView *node = todo.firstObject; [todo removeObjectAtIndex:0];
        if (!node || node.hidden || node.alpha <= 0.01 || [node isKindOfClass:C27GlassView.class]) continue;
        if (C27GlassIsHearingHostView(node)) {
            if (C27GlassVisitHearingCards(node, node, seen)) foundAny = YES;
            continue;
        }
        if (skipPaging && [node isKindOfClass:UIScrollView.class] && ((UIScrollView *)node).pagingEnabled) continue;
        for (UIView *sub in node.subviews) [todo addObject:sub];
    }
    return foundAny;
}

static void C27GlassWalk(UIView *view, UIView *scope, BOOL slider,
                        NSMutableSet<UIView *> *seen, NSUInteger depth, NSUInteger *budget) {
    if (!view || depth>32 || !*budget || [view isKindOfClass:C27GlassView.class] ||
        !C27GlassVisibleInModule(view,scope)) return;
    if (C27GlassIs(view,"C27FocusButton")) return;
    --*budget;
    // Options visitor already owns these plates (or reserved selected native
    // materials). Do not descend again and create a second nested plate.
    if ([seen containsObject:view] && (C27GlassIsMaterial(view) ||
        objc_getAssociatedObject(view,&c27OptionColorKey))) return;
    if (C27GlassVisitSlider(view,scope,seen)) {
        // The slider visitor owns its rail and intentionally stops normal
        // traversal. Brightness's expanded options are siblings in its
        // background controller or direct sibling sliders; visit them too.
        if (C27GlassIs(view,"C27BrightnessView") || C27GlassIs(view,"C27VolumeView")) {
            C27GlassVisitBrightnessOptions(view,scope,seen);
            if (C27GlassIs(view,"C27BrightnessView")) {
                UIView *primary=C27GlassIvar(view,"_slider");
                NSMutableSet<UIView *> *extra=[NSMutableSet set];
                for (UIView *sub in [view.subviews copy]) {
                    if (sub==primary || [sub isKindOfClass:C27GlassView.class]) continue;
                    C27GlassWalkOptions(sub,view,scope,seen,extra);
                }
            }
        }
        return;
    }
    if (C27GlassIsHearingHostView(view)) {
        if (C27GlassVisitHearingCards(view,scope,seen)) return;
    }
    if (C27GlassIs(view,"C27ButtonModuleView")) {
        C27GlassVisitBrightnessOptions(view,scope,seen);
        if (C27GlassVisitHearingCards(view,scope,seen)) return;
    }
    // Visit connectivity surfaces without skipping the outer platter or CC+ children.
    if (C27GlassIs(view,"C27ConnectivityView")) C27PillApplyConnectivityRadius(view);
    C27GlassVisitConnectivity(view,scope,seen);
    BOOL currentSlider=C27GlassSliderView(view);
    slider = slider || currentSlider || C27GlassIs(view,"C27BrightnessView") || C27GlassIs(view,"C27VolumeView");
    UIView *leaf=C27GlassExplicitSurface(view);
    UIView *skipLeaf=leaf;
    if (leaf && C27GlassIs(view,"C27ModuleView")) {
        UIView *content=C27FiveObject(view,sel_registerName("contentView"));
        UIView *inner=C27GlassIs(content,"C27ButtonModuleView") ? C27GlassExplicitSurface(content) : nil;
        if (inner && !inner.hidden && [inner isDescendantOfView:content] && C27GlassCoveringSurface(inner,content)) {
            C27GlassBinding *outerBinding=objc_getAssociatedObject(leaf,&bindingKey);
            if (outerBinding) C27GlassDetach(outerBinding);
            C27GlassBinding *innerBinding=objc_getAssociatedObject(inner,&bindingKey);
            C27GlassSuppressSurface(leaf,innerBinding.glass.ready);
            leaf=nil;
        }
    }
    if (leaf) C27GlassBind(leaf,scope,YES,NO,leaf.layer.cornerRadius,seen);
    else if (!slider && C27GlassDedicatedMaterial(view)) {
        C27GlassBind(view,scope,YES,NO,view.layer.cornerRadius,seen);
        return;
    }
    if (slider && C27GlassSliderView(view.superview) && C27GlassSliderMaterial(view) && C27GlassDedicatedMaterial(view)) {
        C27GlassBind(view,scope,YES,NO,view.layer.cornerRadius,seen);
        return;
    }
    if (currentSlider) {
        // Some slider versions expose a system background getter instead of
        // the CC27 replacement group. Only a dedicated, full-size material is
        // eligible; never the valueIndicatorClippingView or glyph container.
        UIView *background=C27FiveObject(view,sel_registerName("backgroundView"));
        if (C27GlassDedicatedMaterial(background) && background.superview==view &&
            C27GlassCoveringSurface(background,view)) {
            C27GlassBind(background,scope,YES,NO,background.layer.cornerRadius,seen);
        }
        if (C27GlassIs(view,"CCUISteppedSliderView")) C27PillSyncSliderView(view);
    }
    NSArray<UIView *> *children=view.subviews;
    if (!children.count) return;
    for (UIView *child in [children copy]) {
        if (child==skipLeaf) continue;
        C27GlassWalk(child,scope,slider,seen,depth+1,budget);
    }
}

// These editor accessories are siblings of ordinary module contents. Their
// native controls/gestures stay intact; only dedicated nested material plates
// are routed through the same GlassPlatter visitor as the rest of the module.
static void C27GlassVisitEditAccessories(UIView *module,UIView *root,NSMutableSet<UIView *> *seen) {
    if (!C27GlassIs(module,"C27ModuleView") || !root || ![module isDescendantOfView:root]) return;
    const char *names[]={"_closeBox","_resizeHandle"};
    for (NSUInteger i=0;i<2;i++) {
        UIView *accessory=C27GlassIvar(module,names[i]);
        if (!accessory || accessory.hidden || accessory.alpha<=0.01 ||
            !C27GlassVisibleInModule(accessory,module)) continue;
        NSUInteger budget=512;
        C27GlassWalk(accessory,module,NO,seen,0,&budget);
        // System close-box implementations can use UIVisualEffectView rather
        // than MTMaterialView. Only empty content backgrounds inside these
        // two known accessories are eligible, never the glyph-bearing owner.
        NSMutableArray<UIView *> *todo=[NSMutableArray arrayWithObject:accessory];
        NSUInteger effectBudget=256;
        while (todo.count && effectBudget--) {
            UIView *node=todo.lastObject; [todo removeLastObject];
            if ([node isKindOfClass:C27GlassView.class]) continue;
            if ([node isKindOfClass:UIVisualEffectView.class]) {
                UIVisualEffectView *effect=(UIVisualEffectView *)node;
                if (!effect.contentView.subviews.count && !effect.isAccessibilityElement &&
                    !effect.gestureRecognizers.count && C27GlassVisibleInModule(effect,module))
                    C27GlassBind(effect,module,YES,NO,effect.layer.cornerRadius,seen);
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
static void C27GlassBindMedia(UIView *media, NSMutableSet<UIView *> *seen) {
    C27PillApplyNowPlayingRadius(media);
    C27GlassUpdateArtwork(media);
    UIView *surface=C27GlassIvar(media,"_material");
    if (C27GlassDedicatedMaterial(surface) && [surface isDescendantOfView:media]) {
        C27GlassBind(surface,media,YES,NO,surface.layer.cornerRadius,seen);
        // Keep _glowClip's corner curve matched to C27GlassView (G2 continuous
        // on 2x2/4x2/expanded cards, circular on 1-row pill strips) so album
        // ambient glow never leaks outside the 4 corners.
        UIView *glowClip=C27GlassIvar(media,"_glowClip");
        if ([glowClip isKindOfClass:UIView.class] && C27GlassFiniteRect(surface.bounds)) {
            CGFloat r=surface.layer.cornerRadius>0 ? surface.layer.cornerRadius : C27GlassNativeRadius(surface);
            BOOL cont=C27GlassShouldUseContinuous(surface.bounds.size.width,surface.bounds.size.height,r);
            CALayerCornerCurve want=cont ? kCACornerCurveContinuous : kCACornerCurveCircular;
            if (glowClip.layer.cornerCurve!=want) glowClip.layer.cornerCurve=want;
            if (surface.layer.cornerCurve!=want) surface.layer.cornerCurve=want;
        }
        C27MediaClockAttach(media);
    }
}

// Give the known uptime module one plate owner instead of walking every
// nested material (including the two full-card CC27 wrapper candidates).
static BOOL C27GlassVisitUptime(UIView *wrapper, UIView *content, NSMutableSet<UIView *> *seen) {
    id identifier=C27FiveObject(wrapper,sel_registerName("identifier"));
    if (![identifier isEqual:@"com.mtac.uptimemodule"] || ![content isKindOfClass:UIView.class]) return NO;
    UIView *inner=C27GlassExplicitSurface(content), *outer=C27GlassExplicitSurface(wrapper);
    UIView *anchor=nil, *scope=nil;
    if (inner && !inner.hidden && C27GlassCoveringSurface(inner,content)) { anchor=inner; scope=content; }
    else if (outer && !outer.hidden && C27GlassCoveringSurface(outer,wrapper)) { anchor=outer; scope=wrapper; }
    // Retire an older uptime overlay if the native wrapper switched owners.
    UIView *closeBox=C27GlassIvar(wrapper,"_closeBox");
    UIView *resizeHandle=C27GlassIvar(wrapper,"_resizeHandle");
    for (C27GlassBinding *binding in bindings.allObjects) {
        UIView *old=binding.anchor;
        if (old && ((closeBox && [old isDescendantOfView:closeBox]) ||
                    (resizeHandle && [old isDescendantOfView:resizeHandle]))) continue;
        if (old && old!=anchor && ([old isDescendantOfView:wrapper] ||
                                    [old isDescendantOfView:content])) C27GlassDetach(binding);
    }
    if (anchor) C27GlassBind(anchor,scope,YES,NO,anchor.layer.cornerRadius,seen);
    if (outer && outer!=anchor) {
        C27GlassBinding *anchorBinding=anchor ? objc_getAssociatedObject(anchor,&bindingKey) : nil;
        C27GlassSuppressSurface(outer, anchorBinding.glass.ready);
    }
    return YES;
}

#include "C27GlassPanels.inc"
#include "C27GlassEditHandle.inc"
#include "C27GlassPillRadius.inc"
#include "C27GlassBackdrop.inc"

static BOOL refreshing;
static BOOL finishingCollapse;
static BOOL pending;
static BOOL pendingCoalesced;
static NSUInteger c27RefreshCoalesceGen;

// Assign a Z-plane-isolated backdrop group name for _material (UIVisualEffectView Light)
// so non-overlapping peer modules on the same Z-plane share ONE single GPU blur pass
// in backboardd instead of ~25 separate framebuffer resolves & tile flushes per frame.
static NSString *C27GlassBackdropGroupFor(UIView *anchor, UIView *module, BOOL inside, C27GlassBinding *binding) {
    if (!anchor || inside || binding.panelHost) return nil;
    id shell=C27FiveLiveShell();
    UIView *exp=c27RefreshSnapshotActive ? c27RefreshExpanded : C27GlassIvar(shell,"_expandedModule");
    UIView *expContent=exp ? C27FiveObject(exp,sel_registerName("contentView")) : nil;
    UIView *drag=c27RefreshSnapshotActive ? c27RefreshDrag : C27GlassIvar(shell,"_dragView");
    UIView *rsz=c27RefreshSnapshotActive ? c27RefreshResize : C27GlassIvar(shell,"_resizeView");
    UIView *rszf=c27RefreshSnapshotActive ? c27RefreshResizeFinish : C27GlassIvar(shell,"_resizeFinishView");
    UIView *conn=nil;
    BOOL isConnOuter=NO;
    for (UIView *p=anchor; p; p=p.superview) {
        if (p==drag || p==rsz || p==rszf || C27GlassIs(p,"C27ScaledHostView") ||
            C27GlassIs(p,"C27BackgroundHolder") || C27GlassIs(p,"C27ResizeHandle")) return nil;
        if (C27GlassIs(p,"C27ConnectivityView")) {
            conn=p;
            isConnOuter=(anchor==C27GlassIvar(p,"_backgroundMaterial"));
        }
        if (C27GlassIs(p,"C27ModuleView")) {
            UIView *closeBox=C27GlassIvar(p,"_closeBox");
            UIView *resizeHandle=C27GlassIvar(p,"_resizeHandle");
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
        return [NSString stringWithFormat:@"C27GlassConn.%p",conn];
    }
    if (module && (module==exp || module==expContent || module==drag || module==rsz || module==rszf))
        return nil;
    return @"C27GlassGrid.L0";
}

static void C27GlassDetachGroupForModule(id module) {
    if (![module isKindOfClass:UIView.class]) return;
    UIView *mod=(UIView *)module;
    UIView *content=C27FiveObject(mod,sel_registerName("contentView"));
    for (C27GlassBinding *b in bindings.allObjects) {
        UIView *a=b.anchor;
        if (!a) continue;
        if (b.module==mod || b.module==content || [a isDescendantOfView:mod] ||
            ([content isKindOfClass:UIView.class] && [a isDescendantOfView:content])) {
            b.glass.glassBackdropGroupName=nil;
        }
    }
}

// Suspend CABackdropLayer / gaussian blur capture on off-screen paging cards
// and on background grid cards occluded behind an expanded module, so backboardd
// never runs 20-35 invisible full-screen blur passes per frame.
static void C27GlassUpdateBackdropSuspension(id shell) {
    if (!NSThread.isMainThread || !shell || !bindings.count) return;
    UIScrollView *scroll = C27GlassIvar(shell, "_scrollView");
    BOOL hasScroll = [scroll isKindOfClass:UIScrollView.class] && scroll.bounds.size.height > 10.0;
    CGRect vis = CGRectZero;
    if (hasScroll) {
        vis = CGRectInset((CGRect){scroll.contentOffset, scroll.bounds.size}, -24.0, -120.0);
        c27LastScrollSuspendY = scroll.contentOffset.y;
    }
    UIView *exp = C27GlassIvar(shell, "_expandedModule");
    UIView *expContent = [exp isKindOfClass:UIView.class] ? C27FiveObject(exp, sel_registerName("contentView")) : nil;
    UIView *expContainer = C27GlassIvar(shell, "_expandedContainer");
    BOOL suspendOccluded = c27SuspendBackgroundDuringExpand && !c27CollapsingExpanded &&
                           !finishingCollapse && [exp isKindOfClass:UIView.class];
    for (C27GlassBinding *b in bindings.allObjects) {
        UIView *a = b.anchor;
        C27GlassView *g = b.glass;
        if (!a || !g) continue;
        if (b.panelHost) {
            g.glassBackdropSuspended = NO;
            continue;
        }
        BOOL inExpanded = NO;
        if (exp) {
            inExpanded = (b.module == exp || b.module == expContent ||
                          [a isDescendantOfView:exp] ||
                          ([expContent isKindOfClass:UIView.class] && [a isDescendantOfView:expContent]) ||
                          ([expContainer isKindOfClass:UIView.class] && [a isDescendantOfView:expContainer]));
        }
        if (inExpanded) {
            g.glassBackdropSuspended = NO;
            continue;
        }
        if (suspendOccluded && (!hasScroll || [a isDescendantOfView:scroll])) {
            g.glassBackdropSuspended = YES;
            continue;
        }
        if (hasScroll && [a isDescendantOfView:scroll]) {
            CGRect frameInScroll = [a convertRect:a.bounds toView:scroll];
            BOOL offscreen = !CGRectIsEmpty(frameInScroll) && !CGRectIntersectsRect(vis, frameInScroll);
            g.glassBackdropSuspended = offscreen;
        } else {
            g.glassBackdropSuspended = NO;
        }
    }
}

void C27GlassRefreshModules(id shell) {
    if (!NSThread.isMainThread || !shell || shell!=C27FiveLiveShell() || refreshing) return;
    id list=C27FiveObject(shell,sel_registerName("moduleViews"));
    if (![list isKindOfClass:NSArray.class]) return;
    refreshing=YES;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        C27GlassEnsureShellBackdrop(shell);
        NSMutableSet<UIView *> *seen=[NSMutableSet set];
        NSMutableArray *modules=[list mutableCopy];
        id expanded=C27GlassIvar(shell,"_expandedModule");
        if ([expanded isKindOfClass:UIView.class] && [modules indexOfObjectIdenticalTo:expanded]==NSNotFound)
            [modules addObject:expanded];
        UIView *shellRoot=C27GlassIvar(shell,"_root");
        UIView *dragV=C27GlassIvar(shell,"_dragView");
        UIView *resizeV=C27GlassIvar(shell,"_resizeView");
        UIView *resizeFinV=C27GlassIvar(shell,"_resizeFinishView");
        c27RefreshExpanded=[expanded isKindOfClass:UIView.class] ? expanded : nil;
        c27RefreshDrag=[dragV isKindOfClass:UIView.class] ? dragV : nil;
        c27RefreshResize=[resizeV isKindOfClass:UIView.class] ? resizeV : nil;
        c27RefreshResizeFinish=[resizeFinV isKindOfClass:UIView.class] ? resizeFinV : nil;
        c27RefreshSnapshotActive=YES;
        UIView *transientViews[3]={c27RefreshDrag,c27RefreshResize,c27RefreshResizeFinish};
        for (NSUInteger i=0;i<3;i++) {
            UIView *view=transientViews[i];
            if (view && [modules indexOfObjectIdenticalTo:view]==NSNotFound)
                [modules addObject:view];
        }
        BOOL shellEditing=c27EditHandlePositions.count>0 || C27FiveBool(shell,sel_registerName("isEditing"));
        for (UIView *wrapper in modules) {
            if (![wrapper isKindOfClass:UIView.class]) continue;
            // Also cover outlines already attached before our window hook ran.
            C27GlassUpdateEditBorder(C27GlassIvar(wrapper,"_editBorder"));
            // Expanded content can be reparented outside its module wrapper.
            UIView *content=C27FiveObject(wrapper,sel_registerName("contentView"));
            if (C27GlassIs(content,"C27NowPlayingView")) {
                if ([content isDescendantOfView:shellRoot]) C27GlassBindMedia(content,seen);
                C27GlassVisitEditAccessories(wrapper,shellRoot,seen);
                continue;
            }
            if ([wrapper isDescendantOfView:shellRoot] && C27GlassVisitUptime(wrapper,content,seen)) {
                C27GlassVisitEditAccessories(wrapper,shellRoot,seen);
                continue;
            }
            NSUInteger budget=4096;
            if ([wrapper isDescendantOfView:shellRoot]) C27GlassWalk(wrapper,wrapper,NO,seen,0,&budget);
            if ([content isKindOfClass:UIView.class] && content.window &&
                [content isDescendantOfView:shellRoot] && ![content isDescendantOfView:wrapper]) {
                NSUInteger expandedBudget=2048;
                C27GlassWalk(content,content,NO,seen,0,&expandedBudget);
            }
        }
        UIView *expContainer = C27GlassIvar(shell, "_expandedContainer");
        if (c27RefreshExpanded || (expContainer && expContainer.subviews.count > 0)) {
            // Expanded Hearing module lives inside shell._expandedContainer ->
            // C27ModuleContainerViewController -> HACCModuleViewController.
            // Scan _expandedContainer directly first so paging grid tiles never
            // exhaust the BFS budget before reaching the expanded Hearing cards.
            BOOL foundHearing = C27GlassScanHearingInRoot(expContainer, NO, seen);
            if (!foundHearing && c27RefreshExpanded) {
                foundHearing = C27GlassScanHearingInRoot(c27RefreshExpanded, NO, seen);
            }
            if (!foundHearing && shellRoot) {
                C27GlassScanHearingInRoot(shellRoot, YES, seen);
            }
        }
        C27GlassVisitPanels(shell,shellRoot,seen);
        // Resolve the current painted page edge only after tile/media binding.
        if (shellEditing) {
            for (UIView *wrapper in modules) C27GlassAlignEditHandle(wrapper);
        }
        for (C27GlassBinding *b in bindings.allObjects) {
            if (!b.anchor) { C27GlassDetach(b); continue; }
            if ([seen containsObject:b.anchor]) continue;
            if (C27PanelRetainWhileAttached(b,shellRoot)) continue;
            if (!finishingCollapse && C27SliderRetainReparentedBinding(b,shellRoot)) continue;
            if (!finishingCollapse && b.anchor.superview && b.shellRoot==shellRoot && b.module &&
                b.glass.superview==(b.inside ? b.anchor : b.anchor.superview) &&
                [b.anchor isDescendantOfView:b.module] && [b.anchor isDescendantOfView:shellRoot]) {
                C27GlassApplyVisibility(b);
                continue;
            }
            C27GlassDetach(b);
        }
        C27GlassUpdateBackdropSuspension(shell);
    } @finally {
        c27RefreshSnapshotActive=NO;
        c27RefreshExpanded=c27RefreshDrag=c27RefreshResize=c27RefreshResizeFinish=nil;
        [CATransaction commit];
        refreshing=NO;
    }
}
void C27GlassEndPresentation(void) {
    C27MediaStop();
    C27SliderStopObserving();
    c27RefreshCoalesceGen++;
    c27ExpandSuspendEpoch++;
    c27CollapsingExpanded=NO;
    c27SuspendBackgroundDuringExpand=NO;
    c27LastScrollSuspendY=CGFLOAT_MAX;
    pendingCoalesced=NO;
    // Called before native dismiss cleanup. Defer detach one main-queue turn;
    // if a new presentation already began, keep the same live bindings.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (C27FiveIsPresented()) return;
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        for (C27GlassBinding *b in bindings.allObjects) C27GlassDetach(b);
        for (C27GlassSuppression *s in suppressions.allObjects) [s restore];
        [suppressions removeAllObjects];
        C27GlassRestoreAllArtwork();
        C27GlassRestoreAllEditHandles();
        [CATransaction commit];
    });
}
static void C27GlassQueueRefresh(void) {
    if (!NSThread.isMainThread || pending || refreshing || !C27FiveIsPresented()) return;
    pending=YES;
    const NSUInteger generation=C27FivePresentationGeneration();
    dispatch_async(dispatch_get_main_queue(), ^{
        pending=NO;
        id shell=C27FiveLiveShell();
        if (shell && generation==C27FivePresentationGeneration()) C27GlassRefreshModules(shell);
    });
}
// Coalesce high-frequency layoutSubviews / async raster readiness callbacks
// (e.g. screen-recording badge pulse, uptime 1s ticks, 25 cold mounts) so
// full Control Center hierarchy walks never run back-to-back on every frame.
static BOOL C27GlassShellIsScrolling(id shell) {
    if (!shell) return NO;
    UIScrollView *scroll = C27GlassIvar(shell, "_scrollView");
    if (![scroll isKindOfClass:UIScrollView.class]) return NO;
    return scroll.dragging || scroll.decelerating || scroll.tracking;
}
static BOOL c27PendingAfterScroll;
static void C27GlassQueueCoalescedRefresh(void) {
    if (!NSThread.isMainThread || pending || pendingCoalesced || refreshing || !C27FiveIsPresented()) return;
    if (C27GlassShellIsScrolling(C27FiveLiveShell())) {
        c27PendingAfterScroll=YES;
        return;
    }
    c27PendingAfterScroll=NO;
    pendingCoalesced=YES;
    const NSUInteger generation=C27FivePresentationGeneration();
    const NSUInteger coalesceGen=c27RefreshCoalesceGen;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (coalesceGen!=c27RefreshCoalesceGen) return;
        pendingCoalesced=NO;
        if (pending || refreshing) return;
        id shell=C27FiveLiveShell();
        if (!shell || generation!=C27FivePresentationGeneration()) return;
        if (C27GlassShellIsScrolling(shell)) {
            c27PendingAfterScroll=YES;
            return;
        }
        C27GlassRefreshModules(shell);
    });
}
#define C27_GLASS_LAYOUT(N) \
    static IMP c27Original##N; \
    static void c27Layout##N(id view, SEL cmd) { \
        if (c27Original##N) ((void(*)(id,SEL))c27Original##N)(view,cmd); \
        C27GlassQueueCoalescedRefresh(); \
    }
static IMP c27Original0;
static void c27Layout0(UIView *view,SEL cmd) {
    BOOL editActive=c27EditHandlePositions.count>0 || C27FiveBool(view,sel_registerName("isEditing"));
    if (editActive) {
        // Hand native layout its own coordinates; never compound the correction.
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        C27GlassRestoreEditHandle(view);
        [CATransaction commit];
    }
    if (c27Original0) ((void(*)(id,SEL))c27Original0)(view,cmd);
    if (editActive) {
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        C27GlassAlignEditHandle(view);
        [CATransaction commit];
    }
    C27GlassQueueCoalescedRefresh();
}
static IMP c27Original1;
static void c27Layout1(id view, SEL cmd) {
    if (c27Original1) ((void(*)(id,SEL))c27Original1)(view,cmd);
    C27PillApplyConnectivityRadius(view);
    C27GlassQueueCoalescedRefresh();
}
static IMP c27Original3;
static void c27Layout3(id view, SEL cmd) {
    if (c27Original3) ((void(*)(id,SEL))c27Original3)(view,cmd);
    if (C27PillViewIsExpanded(view)) C27PillSyncSliders(view);
    C27GlassQueueCoalescedRefresh();
}
static IMP c27Original2;
static void c27Layout2(id view,SEL cmd) {
    if (c27Original2) ((void(*)(id,SEL))c27Original2)(view,cmd);
    if (!NSThread.isMainThread) return;
    C27PillApplyNowPlayingRadius(view);
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    if (!root || ![view isDescendantOfView:root]) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    C27GlassBindMedia(view,[NSMutableSet set]);
    [CATransaction commit];
}
static IMP c27Original4;
static void c27Layout4(id view, SEL cmd) {
    if (c27Original4) ((void(*)(id,SEL))c27Original4)(view,cmd);
    C27PillApplyFocusRadius(view);
    C27GlassQueueCoalescedRefresh();
}
static IMP c27Original5;
static void c27Layout5(id view,SEL cmd) {
    if (c27Original5) ((void(*)(id,SEL))c27Original5)(view,cmd);
    C27GlassRefreshRound(view);
}
static IMP c27Original6;
static void c27Layout6(id view, SEL cmd) {
    C27PillPrepareTile(view);
    if (c27Original6) ((void(*)(id,SEL))c27Original6)(view,cmd);
    C27GlassQueueCoalescedRefresh();
}
C27_GLASS_LAYOUT(7) C27_GLASS_LAYOUT(8) C27_GLASS_LAYOUT(9)
#define C27_SLIDER_LAYOUT(N) \
    static IMP c27Original##N; \
    static void c27Layout##N(id view,SEL cmd) { \
        if (c27Original##N) ((void(*)(id,SEL))c27Original##N)(view,cmd); \
        C27PillSyncSliders(view); \
        C27SliderRefreshOwner(view); \
    }
C27_SLIDER_LAYOUT(10) C27_SLIDER_LAYOUT(11)
#undef C27_SLIDER_LAYOUT
C27_GLASS_LAYOUT(12)
#undef C27_GLASS_LAYOUT
static void C27GlassRefreshLive(void) {
    id shell=C27FiveLiveShell();
    if (shell) C27GlassRefreshModules(shell);
}
static void C27GlassRefreshSingleModule(id shell, id module) {
    if (!NSThread.isMainThread || !shell || shell!=C27FiveLiveShell() || refreshing) return;
    UIView *wrapper=[module isKindOfClass:UIView.class] ? (UIView *)module : nil;
    UIView *shellRoot=C27GlassIvar(shell,"_root");
    if (!wrapper || !shellRoot) { C27GlassRefreshModules(shell); return; }
    UIView *expContainer=C27GlassIvar(shell,"_expandedContainer");
    if (![wrapper isDescendantOfView:shellRoot] &&
        !(expContainer && [wrapper isDescendantOfView:expContainer])) {
        C27GlassRefreshModules(shell);
        return;
    }
    refreshing=YES;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
        NSMutableSet<UIView *> *seen=[NSMutableSet set];
        id expanded=C27GlassIvar(shell,"_expandedModule");
        c27RefreshExpanded=[expanded isKindOfClass:UIView.class] ? expanded : wrapper;
        c27RefreshDrag=c27RefreshResize=c27RefreshResizeFinish=nil;
        c27RefreshSnapshotActive=YES;
        UIView *content=C27FiveObject(wrapper,sel_registerName("contentView"));
        if (C27GlassIs(content,"C27NowPlayingView")) {
            if ([content isDescendantOfView:shellRoot]) C27GlassBindMedia(content,seen);
        } else if (!C27GlassVisitUptime(wrapper,content,seen)) {
            NSUInteger budget=4096;
            if ([wrapper isDescendantOfView:shellRoot]) C27GlassWalk(wrapper,wrapper,NO,seen,0,&budget);
            if ([content isKindOfClass:UIView.class] && content.window &&
                [content isDescendantOfView:shellRoot] && ![content isDescendantOfView:wrapper]) {
                NSUInteger expandedBudget=2048;
                C27GlassWalk(content,content,NO,seen,0,&expandedBudget);
            }
        }
        if (expContainer && expContainer.subviews.count > 0 &&
            !C27GlassIs(content, "C27NowPlayingView") &&
            !C27GlassIs(content, "C27BrightnessView") &&
            !C27GlassIs(content, "C27VolumeView")) {
            if (!C27GlassScanHearingInRoot(expContainer, NO, seen)) {
                C27GlassScanHearingInRoot(wrapper, NO, seen);
            }
        }
        for (C27GlassBinding *b in bindings.allObjects) {
            if (!b.anchor) { C27GlassDetach(b); continue; }
            if ([seen containsObject:b.anchor]) continue;
            if (b.anchor.superview && b.shellRoot==shellRoot && b.module) {
                C27GlassApplyVisibility(b);
            }
        }
        C27GlassUpdateBackdropSuspension(shell);
    } @finally {
        c27RefreshSnapshotActive=NO;
        c27RefreshExpanded=c27RefreshDrag=c27RefreshResize=c27RefreshResizeFinish=nil;
        [CATransaction commit];
        refreshing=NO;
    }
}
static IMP relayoutOriginal, expandOriginal, collapseOriginal, finishOriginal;
static IMP editingOriginal, resizeChangedOriginal, resizeFinishOriginal;
static IMP dragFinishOriginal, dragPressOriginal;
static IMP scrollDidScrollOriginal, scrollDidEndDecelOriginal, scrollDidEndDragOriginal;
static IMP moduleSizeOriginal, moduleResizeContentOriginal;
static IMP bgHolderLayoutOriginal, roundBtnSelectedOriginal;
static void C27GlassBgHolderLayout(UIView *view,SEL cmd) {
    if (bgHolderLayoutOriginal) ((void(*)(id,SEL))bgHolderLayoutOriginal)(view,cmd);
    if (!NSThread.isMainThread || !C27FiveIsPresented()) return;
    if (!view.hidden && view.alpha>0.01) C27GlassQueueCoalescedRefresh();
}
static void C27GlassRoundBtnSelected(UIView *view,SEL cmd,BOOL selected) {
    BOOL changed=NO;
    if ([view isKindOfClass:UIControl.class]) changed=(((UIControl *)view).selected!=selected);
    if (roundBtnSelectedOriginal) ((void(*)(id,SEL,BOOL))roundBtnSelectedOriginal)(view,cmd,selected);
    if (changed && NSThread.isMainThread && C27FiveIsPresented()) {
        UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
        if (root && [view isDescendantOfView:root]) C27GlassQueueCoalescedRefresh();
    }
}
static void C27GlassRelayout(id shell,SEL cmd) {
    if (relayoutOriginal) ((void(*)(id,SEL))relayoutOriginal)(shell,cmd);
    C27GlassRefreshLive();
}
extern void C27ExpInstallHearingHooksIfNeeded(void);

static void C27GlassExpand(id shell,SEL cmd,id module) {
    // Arm before native setters execute inside the still-uncommitted animator.
    c27CollapsingExpanded = NO;
    c27SuspendBackgroundDuringExpand = NO;
    const NSUInteger expandEpoch = ++c27ExpandSuspendEpoch;
    C27GlassDetachGroupForModule(module);
    C27SliderBeginShellTransition(shell,module);
    UIView *expContent = C27FiveObject(module, sel_registerName("contentView"));
    if (C27GlassIs(expContent, "C27NowPlayingView")) C27MediaClockAttach(expContent);
    if (expandOriginal) ((void(*)(id,SEL,id))expandOriginal)(shell,cmd,module);
    C27ExpInstallHearingHooksIfNeeded();
    C27GlassRefreshSingleModule(shell, module);
    // After the background fade-out animation settles (~220ms), suspend GPU
    // backdrop capture on occluded grid cards behind the expanded card.
    const NSUInteger suspendGen = C27FivePresentationGeneration();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 280 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (expandEpoch != c27ExpandSuspendEpoch || c27CollapsingExpanded) return;
        if (suspendGen != C27FivePresentationGeneration()) return;
        id live = C27FiveLiveShell();
        if (!live || !C27GlassIvar(live, "_expandedModule")) return;
        c27SuspendBackgroundDuringExpand = YES;
        C27GlassUpdateBackdropSuspension(live);
    });
    // Only schedule delayed Hearing card rescans when expanding non-slider/non-media
    // modules (Hearing lazily constructs HACCShortcutViewController after expand).
    if (!C27GlassIs(expContent, "C27BrightnessView") &&
        !C27GlassIs(expContent, "C27VolumeView") &&
        !C27GlassIs(expContent, "C27NowPlayingView")) {
        const NSUInteger gen = C27FivePresentationGeneration();
        const int64_t delaysMs[2] = {100, 280};
        __weak id weakMod = module;
        for (NSUInteger i = 0; i < 2; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delaysMs[i] * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                if (gen != C27FivePresentationGeneration()) return;
                id live = C27FiveLiveShell();
                if (!live) return;
                UIView *expContainer = C27GlassIvar(live, "_expandedContainer");
                if (expContainer && expContainer.subviews.count > 0) {
                    C27GlassRefreshSingleModule(live, weakMod ?: C27GlassIvar(live, "_expandedModule"));
                }
            });
        }
    }
}

// Native CAAnimation clock coupling for Now Playing (_material) expand/collapse
// transitions so C27GlassView runs at 120Hz in lockstep with zero frame lag.
@interface C27MediaNativeClock : NSObject
@property(nonatomic,weak) C27GlassBinding *binding;
@property(nonatomic,weak) CALayer *source;
@property(nonatomic,strong) NSMutableSet<NSString *> *mirroredKeys;
@property(nonatomic) BOOL writing;
@property(nonatomic) uintptr_t watchedPtr;
@property(nonatomic) NSUInteger settleEpoch;
@end
@implementation C27MediaNativeClock
- (void)dealloc {
    if (_watchedPtr) {
        C27ClockWatchRemovePtr(_watchedPtr);
        _watchedPtr = 0;
    }
}
@end
static char c27MediaClockLayerKey;
static char c27MediaClockBindingKey;

static BOOL C27MediaClockHasLayerHook(CALayer *layer) {
    return layer && objc_getAssociatedObject(layer, &c27MediaClockLayerKey) != nil;
}

static BOOL C27MediaClockIsActive(C27GlassBinding *binding) {
    C27MediaNativeClock *clock = binding ? objc_getAssociatedObject(binding, &c27MediaClockBindingKey) : nil;
    return clock && clock.mirroredKeys.count > 0;
}

static void C27MediaClockSyncModel(C27MediaNativeClock *clock, BOOL keepTransition) {
    C27GlassBinding *binding = clock.binding;
    CALayer *source = clock.source;
    if (!clock || clock.writing || !binding || !source || binding.inside ||
        !binding.anchor.superview || binding.anchor.superview != binding.glass.superview) return;
    CGRect bounds = source.bounds;
    CGFloat radius = source.cornerRadius > 0 ? source.cornerRadius : C27GlassNativeRadius(binding.anchor);
    if (!C27GlassFiniteRect(bounds) || !isfinite(radius) || radius < 0 ||
        !isfinite(source.position.x) || !isfinite(source.position.y) ||
        !C27SliderAffineFinite(source.transform)) return;
    NSArray<NSString *> *liveAnimKeys = source.animationKeys;
    if (clock.mirroredKeys.count) {
        NSSet<NSString *> *liveSet = liveAnimKeys.count ? [NSSet setWithArray:liveAnimKeys] : nil;
        for (NSString *k in clock.mirroredKeys.allObjects) {
            if (!liveSet || ![liveSet containsObject:k]) {
                [clock.mirroredKeys removeObject:k];
            }
        }
    }
    BOOL continuous = C27GlassShouldUseContinuous(bounds.size.width, bounds.size.height, radius);
    BOOL inFlight = keepTransition || clock.mirroredKeys.count > 0 || C27SliderClockHasGeometry(source);
    clock.writing = YES;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        [binding.glass reconcileNativeClockWithSource:source];
        if (binding.glass.glassContinuousCorners != continuous)
            binding.glass.glassContinuousCorners = continuous;
        UIView *glowClip = C27GlassIvar(binding.module, "_glowClip");
        if ([glowClip isKindOfClass:UIView.class]) {
            CALayerCornerCurve want = continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
            if (glowClip.layer.cornerCurve != want) glowClip.layer.cornerCurve = want;
        }
        if (inFlight) {
            [binding.glass prepareNativeClockBounds:bounds radius:radius];
        } else {
            [binding.glass followTransitionBounds:bounds radius:radius];
            [binding.glass endTransitionGeometry];
        }
        if (binding.glass.layer.speed != source.speed) binding.glass.layer.speed = source.speed;
        if (binding.glass.layer.timeOffset != source.timeOffset) binding.glass.layer.timeOffset = source.timeOffset;
        if (binding.glass.layer.beginTime != source.beginTime) binding.glass.layer.beginTime = source.beginTime;
        if (!CGPointEqualToPoint(binding.glass.layer.anchorPoint, source.anchorPoint)) binding.glass.layer.anchorPoint = source.anchorPoint;
        if (!CGPointEqualToPoint(binding.glass.layer.position, source.position)) binding.glass.layer.position = source.position;
        if (!CATransform3DEqualToTransform(binding.glass.layer.transform, source.transform)) binding.glass.layer.transform = source.transform;
        [CATransaction commit];
    }];
    clock.writing = NO;
}

static void C27MediaClockLayerChanged(CALayer *source) {
    C27MediaNativeClock *clock = objc_getAssociatedObject(source, &c27MediaClockLayerKey);
    if (!clock || clock.writing || !NSThread.isMainThread) return;
    C27MediaClockSyncModel(clock, NO);
}

static void C27MediaClockLayerAdded(CALayer *source, CAAnimation *animation, NSString *key) {
    C27MediaNativeClock *clock = objc_getAssociatedObject(source, &c27MediaClockLayerKey);
    if (!clock || clock.writing || !NSThread.isMainThread || !key.length || !C27SliderAnimationHasGeometry(animation)) return;
    C27GlassBinding *binding = clock.binding;
    if (!binding || !binding.glass.ready) return;
    C27MediaClockSyncModel(clock, YES);
    clock.writing = YES;
    __block BOOL ok = NO;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        ok = [binding.glass copyNativeClockAnimation:animation forKey:key fromLayer:source inside:NO capsuleRadius:NO];
        if (ok) {
            [clock.mirroredKeys addObject:key];
        } else {
            [clock.mirroredKeys removeObject:key];
            [binding.glass removeNativeClockAnimationForKey:key];
        }
        [CATransaction commit];
    }];
    clock.writing = NO;
    // Schedule lightweight settle checks so naturally completed CA animations
    // (which never call removeAnimationForKey:) immediately restore full SDF.
    if (ok) {
        const NSUInteger epoch = ++clock.settleEpoch;
        __weak C27MediaNativeClock *weakClock = clock;
        const int64_t checksMs[7] = {140, 190, 240, 300, 380, 520, 750};
        for (NSUInteger i = 0; i < 7; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, checksMs[i] * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                C27MediaNativeClock *live = weakClock;
                if (!live || live.settleEpoch != epoch || live.writing) return;
                CALayer *src = live.source;
                if (!src) return;
                if (!C27SliderClockHasGeometry(src) || !C27GlassLayerInFlight(src)) {
                    [live.binding.glass reconcileNativeClockWithSource:src];
                    C27MediaClockSyncModel(live, NO);
                } else if (C27GlassLayerReadyForSDFHandoff(src, NO)) {
                    [live.binding.glass settleTransitionRimEarly];
                }
            });
        }
    }
}

static void C27MediaClockLayerRemoved(CALayer *source, NSString *key, BOOL all) {
    C27MediaNativeClock *clock = objc_getAssociatedObject(source, &c27MediaClockLayerKey);
    if (!clock || clock.writing || !NSThread.isMainThread) return;
    clock.writing = YES;
    if (all) {
        [clock.binding.glass removeAllNativeClockAnimations];
        [clock.mirroredKeys removeAllObjects];
    } else if (key.length) {
        [clock.binding.glass removeNativeClockAnimationForKey:key];
        [clock.mirroredKeys removeObject:key];
    }
    clock.writing = NO;
    C27MediaClockSyncModel(clock, NO);
}

static void C27MediaClockDetachForBinding(C27GlassBinding *binding) {
    if (!binding) return;
    C27MediaNativeClock *clock = objc_getAssociatedObject(binding, &c27MediaClockBindingKey);
    if (!clock) return;
    clock.writing = YES;
    CALayer *src = clock.source;
    if (src && objc_getAssociatedObject(src, &c27MediaClockLayerKey) == clock) {
        objc_setAssociatedObject(src, &c27MediaClockLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (clock.watchedPtr) {
        C27ClockWatchRemovePtr(clock.watchedPtr);
        clock.watchedPtr = 0;
    }
    [binding.glass removeAllNativeClockAnimations];
    objc_setAssociatedObject(binding, &c27MediaClockBindingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    clock.binding = nil;
}

static void C27MediaClockAttach(UIView *media) {
    if (!NSThread.isMainThread || !C27GlassIs(media, "C27NowPlayingView")) return;
    UIView *anchor = C27GlassIvar(media, "_material");
    C27GlassBinding *binding = anchor ? objc_getAssociatedObject(anchor, &bindingKey) : nil;
    if (!binding || binding.inside || !anchor.layer) return;
    C27MediaNativeClock *existing = objc_getAssociatedObject(binding, &c27MediaClockBindingKey);
    if (existing && existing.source == anchor.layer) return;
    C27MediaClockDetachForBinding(binding);
    C27MediaNativeClock *clock = [C27MediaNativeClock new];
    clock.binding = binding;
    clock.source = anchor.layer;
    clock.mirroredKeys = [NSMutableSet set];
    clock.watchedPtr = (uintptr_t)(__bridge void *)anchor.layer;
    objc_setAssociatedObject(binding, &c27MediaClockBindingKey, clock, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(anchor.layer, &c27MediaClockLayerKey, clock, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    C27ClockWatchAdd(anchor.layer);
}

// The native animator changes _material geometry in NowPlaying layout. Prefer
// lockstep CAAnimation clock replication; fall back to presentationLayer only
// when no native clock animation is active.
static BOOL C27MediaAlign(C27GlassBinding *binding) {
    if (C27MediaClockIsActive(binding)) return YES;
    UIView *media=C27MediaClosing;
    if (!media || binding.anchor!=C27GlassIvar(media,"_material") || binding.inside ||
        !binding.anchor.superview || binding.anchor.superview!=binding.glass.superview) return NO;
    CALayer *native=binding.anchor.layer.presentationLayer ?: binding.anchor.layer;
    if (!C27GlassFiniteRect(native.bounds) || !isfinite(native.cornerRadius) ||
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
static void C27MediaStop(void) {
    UIView *anchor=C27GlassIvar(C27MediaClosing,"_material");
    C27GlassBinding *binding=anchor ? objc_getAssociatedObject(anchor,&bindingKey) : nil;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    if (binding && binding.glass.superview==anchor.superview && C27GlassFiniteRect(anchor.bounds)) {
        CGFloat r=anchor.layer.cornerRadius>0 ? anchor.layer.cornerRadius : C27GlassNativeRadius(anchor);
        BOOL cont=C27GlassShouldUseContinuous(anchor.bounds.size.width,anchor.bounds.size.height,r);
        if (binding.glass.glassContinuousCorners!=cont) binding.glass.glassContinuousCorners=cont;
        UIView *glowClip=C27GlassIvar(C27MediaClosing,"_glowClip");
        if ([glowClip isKindOfClass:UIView.class]) {
            CALayerCornerCurve want=cont ? kCACornerCurveContinuous : kCACornerCurveCircular;
            if (glowClip.layer.cornerCurve!=want) glowClip.layer.cornerCurve=want;
        }
        binding.glass.layer.anchorPoint=anchor.layer.anchorPoint;
        binding.glass.layer.position=anchor.layer.position;
        binding.glass.layer.transform=anchor.layer.transform;
        [binding.glass followTransitionBounds:anchor.bounds radius:r];
    }
    C27MediaClockDetachForBinding(binding);
    C27MediaClosing=nil;
    C27MediaFinishing=NO; C27MediaSettledFrames=0;
    [C27MediaLink invalidate]; C27MediaLink=nil;
    [binding.glass endTransitionGeometry];
    [CATransaction commit];
}
@interface C27MediaFrameObserver : NSObject
- (void)tick:(CADisplayLink *)link;
@end
@implementation C27MediaFrameObserver
- (void)tick:(CADisplayLink *)link {
    if (link!=C27MediaLink) return;
    if (!C27MediaClosing || C27MediaGeneration!=C27FivePresentationGeneration() ||
        CACurrentMediaTime()>C27MediaDeadline) {
        C27MediaStop(); C27GlassRefreshLive(); return;
    }
    UIView *anchor=C27GlassIvar(C27MediaClosing,"_material");
    C27GlassBinding *binding=anchor ? objc_getAssociatedObject(anchor,&bindingKey) : nil;
    if (!binding) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    C27MediaAlign(binding);
    C27MediaSettledFrames=C27GlassSettledFrames((unsigned)C27MediaSettledFrames,
                                               C27MediaFinishing,C27GlassChainInFlight(anchor));
    [CATransaction commit];
    if (C27MediaSettledFrames>=2) { C27MediaStop(); C27GlassRefreshLive(); }
}
@end
static void C27GlassCollapse(id shell,SEL cmd) {
    c27CollapsingExpanded = YES;
    c27SuspendBackgroundDuringExpand = NO;
    c27ExpandSuspendEpoch++;
    C27GlassUpdateBackdropSuspension(shell);
    id collapsingModule = C27GlassIvar(shell, "_expandedModule");
    C27SliderBeginShellTransition(shell, collapsingModule);
    if (shell==C27FiveLiveShell() && !C27MediaLink) {
        UIView *media=C27FiveObject(collapsingModule,sel_registerName("contentView"));
        if (C27GlassIs(media,"C27NowPlayingView")) {
            C27MediaClockAttach(media);
            C27MediaClosing=media;
            C27MediaGeneration=C27FivePresentationGeneration();
            C27MediaDeadline=CACurrentMediaTime()+3.0;
            C27MediaFinishing=NO; C27MediaSettledFrames=0;
            C27MediaLink=[CADisplayLink displayLinkWithTarget:[C27MediaFrameObserver new] selector:@selector(tick:)];
            if (@available(iOS 15.0, *)) {
                C27MediaLink.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
            }
            [C27MediaLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
    }
    if (collapseOriginal) ((void(*)(id,SEL))collapseOriginal)(shell,cmd);
    if (collapsingModule) C27GlassRefreshSingleModule(shell, collapsingModule);
    else C27GlassRefreshLive();
}
static void C27GlassFinish(id shell,SEL cmd,id module,BOOL animated) {
    NSUInteger gen=C27FivePresentationGeneration();
    c27CollapsingExpanded = NO;
    c27SuspendBackgroundDuringExpand = NO;
    if (finishOriginal) ((void(*)(id,SEL,id,BOOL))finishOriginal)(shell,cmd,module,animated);
    if (shell!=C27FiveLiveShell() || gen!=C27FivePresentationGeneration()) return;
    UIView *content=C27FiveObject(module,sel_registerName("contentView"));
    if (C27GlassIs(content,"C27NowPlayingView")) [content layoutIfNeeded];
    // Keep presentation-layer sampling alive through both native layout passes.
    // NowPlaying's layout hook can change _material after the shell animation
    // completes; stopping before these calls leaves the overlay on stale bounds.
    if ([module isKindOfClass:UIView.class]) [(UIView *)module layoutIfNeeded];
    if (C27MediaClosing==content && C27MediaLink) {
        C27MediaFinishing=YES;
        C27MediaSettledFrames=0;
        C27MediaDeadline=CACurrentMediaTime()+3.0;
    }
    finishingCollapse=YES;
    @try {
        if ([module isKindOfClass:UIView.class]) C27GlassRefreshSingleModule(shell, module);
        else C27GlassRefreshModules(shell);
    } @finally { finishingCollapse=NO; }
    C27GlassQueueCoalescedRefresh();
}
static void C27GlassEditing(id shell,SEL cmd,BOOL value) {
    if (editingOriginal) ((void(*)(id,SEL,BOOL))editingOriginal)(shell,cmd,value);
    C27GlassRefreshModules(shell);
}
static void C27GlassResizeChanged(id shell,SEL cmd,id pan) {
    if (resizeChangedOriginal) ((void(*)(id,SEL,id))resizeChangedOriginal)(shell,cmd,pan);
    id resizeView = C27GlassIvar(shell, "_resizeView");
    if (resizeView) C27GlassRefreshSingleModule(shell, resizeView);
    else C27GlassRefreshModules(shell);
}
static void C27GlassResizeFinished(id shell,SEL cmd) {
    if (resizeFinishOriginal) ((void(*)(id,SEL))resizeFinishOriginal)(shell,cmd);
    C27GlassRefreshModules(shell);
}
static void C27GlassDragFinished(id shell,SEL cmd,id module,BOOL cancelled) {
    if (dragFinishOriginal) ((void(*)(id,SEL,id,BOOL))dragFinishOriginal)(shell,cmd,module,cancelled);
    C27GlassRefreshModules(shell);
}
static void C27GlassDragPress(id shell,SEL cmd,id module) {
    C27GlassDetachGroupForModule(module);
    if (dragPressOriginal) ((void(*)(id,SEL,id))dragPressOriginal)(shell,cmd,module);
    if (module) C27GlassRefreshSingleModule(shell, module);
    else C27GlassRefreshModules(shell);
}
static void C27GlassScrollDidScroll(id shell,SEL cmd,UIScrollView *scrollView) {
    if (scrollDidScrollOriginal) ((void(*)(id,SEL,id))scrollDidScrollOriginal)(shell,cmd,scrollView);
    if (!NSThread.isMainThread || shell != C27FiveLiveShell() || ![scrollView isKindOfClass:UIScrollView.class]) return;
    if (fabs(scrollView.contentOffset.y - c27LastScrollSuspendY) >= 40.0) {
        C27GlassUpdateBackdropSuspension(shell);
    }
}
static void C27GlassScrollDidEndDecel(id shell,SEL cmd,UIScrollView *scrollView) {
    if (scrollDidEndDecelOriginal) ((void(*)(id,SEL,id))scrollDidEndDecelOriginal)(shell,cmd,scrollView);
    if (!NSThread.isMainThread || shell != C27FiveLiveShell()) return;
    C27GlassUpdateBackdropSuspension(shell);
    if (c27PendingAfterScroll) {
        c27PendingAfterScroll=NO;
        C27GlassQueueCoalescedRefresh();
    }
}
static void C27GlassScrollDidEndDrag(id shell,SEL cmd,UIScrollView *scrollView,BOOL decelerate) {
    if (scrollDidEndDragOriginal) ((void(*)(id,SEL,id,BOOL))scrollDidEndDragOriginal)(shell,cmd,scrollView,decelerate);
    if (!NSThread.isMainThread || shell != C27FiveLiveShell()) return;
    if (!decelerate) {
        C27GlassUpdateBackdropSuspension(shell);
        if (c27PendingAfterScroll) {
            c27PendingAfterScroll=NO;
            C27GlassQueueCoalescedRefresh();
        }
    }
}
static void C27GlassModuleSize(id view,SEL cmd,long long size) {
    if (moduleSizeOriginal) ((void(*)(id,SEL,long long))moduleSizeOriginal)(view,cmd,size);
    C27GlassRefreshLive();
}
static void C27GlassModuleResizeContent(id view,SEL cmd,CGSize size) {
    if (moduleResizeContentOriginal) ((void(*)(id,SEL,CGSize))moduleResizeContentOriginal)(view,cmd,size);
    C27GlassRefreshLive();
}
void C27GlassInstall(void) {
    if (!NSThread.isMainThread) return;
    static BOOL memObsInstalled;
    if (!memObsInstalled) {
        memObsInstalled = YES;
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            [C27GlassView trimMemoryCaches];
        }];
    }
    materialClass=objc_getClass("MTMaterialView");
    C27GlassInstallPanels();
    C27GlassInstallConnectivity();
    C27GlassInstallSliders();
    C27GlassInstallPillRadius();
    C27GlassInstallBackdropRecipe();
    C27GlassInstallEditBorders();
    C27GlassInstallArtwork();
    SEL selector=@selector(layoutSubviews);
#define C27_PAIR(N) {(IMP)c27Layout##N, &c27Original##N}
    const struct { IMP hook; IMP *original; } hooks[]={
        C27_PAIR(0),C27_PAIR(1),C27_PAIR(2),C27_PAIR(3),C27_PAIR(4),C27_PAIR(5),
        C27_PAIR(6),C27_PAIR(7),C27_PAIR(8),C27_PAIR(9),C27_PAIR(10),C27_PAIR(11),C27_PAIR(12)
    };
#undef C27_PAIR
    _Static_assert(sizeof(hooks)/sizeof(*hooks)==sizeof(targets)/sizeof(*targets),"host/hook mismatch");
    Class shell=objc_getClass("C27Shell");
    static BOOL shellInstalled[12];
    const struct {const char *name; IMP hook; IMP *original; NSArray *types;} lifecycle[]={
        {"relayoutExpandedModule",(IMP)C27GlassRelayout,&relayoutOriginal,@[]},
        {"expandModuleView:",(IMP)C27GlassExpand,&expandOriginal,@[@"@"]},
        {"collapseExpandedModule",(IMP)C27GlassCollapse,&collapseOriginal,@[]},
        {"_finishCollapse:animated:",(IMP)C27GlassFinish,&finishOriginal,@[@"@",@"B"]},
        {"setEditing:",(IMP)C27GlassEditing,&editingOriginal,@[@"B"]},
        {"_resizeChanged:",(IMP)C27GlassResizeChanged,&resizeChangedOriginal,@[@"@"]},
        {"_finishResize",(IMP)C27GlassResizeFinished,&resizeFinishOriginal,@[]},
        {"_dragModuleEnded:cancelled:",(IMP)C27GlassDragFinished,&dragFinishOriginal,@[@"@",@"B"]},
        {"handleModuleDragPress:",(IMP)C27GlassDragPress,&dragPressOriginal,@[@"@"]},
        {"scrollViewDidScroll:",(IMP)C27GlassScrollDidScroll,&scrollDidScrollOriginal,@[@"@"]},
        {"scrollViewDidEndDecelerating:",(IMP)C27GlassScrollDidEndDecel,&scrollDidEndDecelOriginal,@[@"@"]},
        {"scrollViewDidEndDragging:willDecelerate:",(IMP)C27GlassScrollDidEndDrag,&scrollDidEndDragOriginal,@[@"@",@"B"]}
    };
    for (NSUInteger i=0;i<sizeof(lifecycle)/sizeof(*lifecycle);i++) {
        if (shellInstalled[i]) continue;
        SEL sel=sel_registerName(lifecycle[i].name);
        if (!C27HookCanInstall(shell,sel,"v",lifecycle[i].types)) continue;
        shellInstalled[i]=YES;
        MSHookMessageEx(shell,sel,lifecycle[i].hook,lifecycle[i].original);
    }
    Class moduleClass=objc_getClass("C27ModuleView");
    static BOOL moduleInstalled[2];
    const struct {SEL sel; IMP hook; IMP *original; const char *ret; NSArray *types;} moduleHooks[]={
        {sel_registerName("setSize:"),(IMP)C27GlassModuleSize,&moduleSizeOriginal,"v",@[@"q"]},
        {sel_registerName("setResizeContentSize:"),(IMP)C27GlassModuleResizeContent,&moduleResizeContentOriginal,"v",@[@"{CGSize=dd}"]}
    };
    for (NSUInteger i=0;i<2;i++) {
        if (moduleInstalled[i] || !C27HookCanInstall(moduleClass,moduleHooks[i].sel,moduleHooks[i].ret,moduleHooks[i].types)) continue;
        moduleInstalled[i]=YES;
        MSHookMessageEx(moduleClass,moduleHooks[i].sel,moduleHooks[i].hook,moduleHooks[i].original);
    }
    static BOOL bgHolderInstalled, roundBtnInstalled;
    Class bgHolderClass=objc_getClass("C27BackgroundHolder");
    if (!bgHolderInstalled && C27HookCanInstall(bgHolderClass,@selector(layoutSubviews),"v",@[])) {
        bgHolderInstalled=YES;
        MSHookMessageEx(bgHolderClass,@selector(layoutSubviews),(IMP)C27GlassBgHolderLayout,&bgHolderLayoutOriginal);
    }
    Class roundBtnClass=objc_getClass("CCUIRoundButton");
    if (!roundBtnInstalled && C27HookCanInstall(roundBtnClass,@selector(setSelected:),"v",@[@"B"])) {
        roundBtnInstalled=YES;
        MSHookMessageEx(roundBtnClass,@selector(setSelected:),(IMP)C27GlassRoundBtnSelected,&roundBtnSelectedOriginal);
    }
    static BOOL installed[sizeof(targets)/sizeof(*targets)];
    for (NSUInteger i=0;i<sizeof(targets)/sizeof(*targets);i++) {
        if (installed[i]) continue;
        Class cls=objc_getClass(targets[i].name);
        targetClasses[i]=cls;
        if (!C27HookCanInstall(cls,selector,"v",@[])) continue;
        installed[i]=YES;
        MSHookMessageEx(cls,selector,hooks[i].hook,hooks[i].original);
    }
}
