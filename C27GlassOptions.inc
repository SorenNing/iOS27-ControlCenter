// Local loaded-controller plates only; never discover views through a window.
static char c27OptionColorKey, c27OptionRegistryKey;
@interface C27OptionColorLease : NSObject
@property(nonatomic,weak) UIView *surface;
@property(nonatomic,weak) UIView *owner;
@property(nonatomic,weak) UIView *root;
@property(nonatomic,weak) UIView *scope;
@property(nonatomic,weak) C27GlassBinding *binding;
@property(nonatomic,strong) UIColor *saved;
@property(nonatomic) BOOL material;
- (void)restore;
@end
@implementation C27OptionColorLease
- (void)restore {
    if (_saved && [_surface.backgroundColor isEqual:UIColor.clearColor])
        _surface.backgroundColor=_saved;
    _saved=nil;
}
- (void)dealloc { [self restore]; }
@end
static BOOL C27OptionRound(UIView *v) {
    if (!C27GlassFiniteRect(v.bounds) || !isfinite(v.layer.cornerRadius)) return NO;
    CGFloat w=v.bounds.size.width,h=v.bounds.size.height;
    if (fabs(w-h)>2 || w<28 || w>110) return NO;
    if (v.layer.cornerRadius>=MIN(w,h)*0.45-1) return YES;
    UIView *p=v.superview;
    return p && C27GlassIs(p,"CCUIRoundButton") &&
        (p.clipsToBounds || p.layer.masksToBounds || p.layer.cornerRadius>=MIN(w,h)*0.45-1);
}
static BOOL C27OptionCapsuleSlider(UIView *v) {
    if (!C27GlassFiniteRect(v.bounds) || !isfinite(v.layer.cornerRadius)) return NO;
    CGFloat w=v.bounds.size.width,h=v.bounds.size.height;
    return w>=36 && w<=140 && h>=80 && h>w*1.4 &&
        (v.layer.cornerRadius>=w*0.35 || v.clipsToBounds || v.layer.masksToBounds);
}
static BOOL C27OptionInsideHearing(UIView *v) {
    for (UIView *p=v;p;p=p.superview) {
        if (C27GlassIs(p,"HACCStackView") || C27GlassIs(p,"HACCStatusView")) return YES;
        id next=p.nextResponder;
        if (C27GlassIs(next,"HACCShortcutViewController") || C27GlassIs(next,"HACCContentViewController")) return YES;
    }
    return NO;
}
static BOOL C27OptionRootAttached(UIView *root,UIView *owner) {
    if (!root || !owner) return NO;
    if ([root isDescendantOfView:owner]) return YES;
    UIView *shellRoot=C27GlassIvar(C27FiveLiveShell(),"_root");
    return shellRoot && [root isDescendantOfView:shellRoot] && !root.hidden && root.alpha>0.01;
}
static BOOL C27OptionAvailable(UIView *v,UIView *root,UIView *scope) {
    if (!root || !scope || ![v isDescendantOfView:root] ||
        !C27GlassVisibleInModule(root,scope) || !C27GlassVisibleInModule(v,scope)) return NO;
    for (UIView *p=v;p;p=p.superview) {
        if (p.hidden || p.alpha<=0.01 || ([p isKindOfClass:UIControl.class] && ((UIControl *)p).selected)) return NO;
        if (p==scope) return YES;
    }
    return NO;
}
static BOOL C27OptionEligible(C27OptionColorLease *lease) {
    UIView *v=lease.surface;
    BOOL isRound=C27OptionRound(v), isCapsule=!isRound && C27OptionCapsuleSlider(v);
    if (!lease.owner || !C27OptionRootAttached(lease.root,lease.owner) ||
        !C27OptionAvailable(v,lease.root,lease.scope) || (!isRound && !isCapsule) ||
        C27OptionInsideHearing(v)) return NO;
    if (lease.material) {
        C27GlassBinding *b=lease.binding;
        return C27GlassDedicatedMaterial(v) && (!v.layer.mask ||
            (b.ownsMask && v.layer.mask==b.blank));
    }
    // An explicit background child must remain paint-only. A control or
    // custom capsule slider may keep its native glyphs, labels, fill and gestures intact.
    if (![v isKindOfClass:UIControl.class] && !isCapsule) {
        if ((v.class!=UIView.class && !C27GlassIs(v,"MTMaterialView")) ||
            v.gestureRecognizers.count || v.interactions.count || v.isAccessibilityElement) return NO;
        for (UIView *child in v.subviews) {
            if (child==lease.binding.glass) continue;
            if (![child isKindOfClass:UIImageView.class]) return NO;
        }
    }
    BOOL owned=lease.saved && [v.backgroundColor isEqual:UIColor.clearColor];
    return (C27SliderDarkBase(v) || owned) && !v.layer.mask && !v.layer.contents &&
        !v.layer.filters.count && !v.layer.compositingFilter;
}
static void C27OptionRelease(C27OptionColorLease *lease) {
    if (!lease) return;
    [lease restore];
    C27GlassBinding *b=lease.binding;
    // A native/generic/slider binding may have replaced ours since last visit.
    if (b && objc_getAssociatedObject(lease.surface,&bindingKey)==b &&
        objc_getAssociatedObject(b,&c27OptionColorKey)==lease) C27GlassDetach(b);
    if (lease.surface && objc_getAssociatedObject(lease.surface,&c27OptionColorKey)==lease)
        objc_setAssociatedObject(lease.surface,&c27OptionColorKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// The owner may disappear while native controllers/views survive elsewhere.
// Weak anchors avoid retaining native UI; destruction releases only orphaned leases.
@interface C27OptionRegistry : NSObject
@property(nonatomic,strong) NSHashTable<UIView *> *anchors;
@end
@implementation C27OptionRegistry
- (void)dealloc {
    for (UIView *v in _anchors.allObjects) {
        C27OptionColorLease *lease=objc_getAssociatedObject(v,&c27OptionColorKey);
        if (!lease.owner) C27OptionRelease(lease);
    }
}
@end
static void C27OptionPlate(UIView *v,UIView *owner,UIView *root,UIView *scope,BOOL material,
                           NSMutableSet<UIView *> *seen,NSMutableSet<UIView *> *current) {
    C27OptionColorLease *lease=objc_getAssociatedObject(v,&c27OptionColorKey);
    C27GlassBinding *old=objc_getAssociatedObject(v,&bindingKey);
    // Never take over another visitor's binding or overwrite its callbacks.
    if (old && (!lease || lease.binding!=old ||
        objc_getAssociatedObject(old,&c27OptionColorKey)!=lease)) {
        C27OptionRelease(lease); return;
    }
    if (!lease) { lease=[C27OptionColorLease new]; lease.surface=v; }
    lease.owner=owner; lease.root=root; lease.scope=scope; lease.material=material;
    if (!C27OptionEligible(lease)) {
        C27OptionRelease(lease);
        // The generic walker must not immediately re-mask a selected material.
        if (material) [seen addObject:v];
        return;
    }
    CGFloat radius=v.layer.cornerRadius;
    if (radius<=0 && (C27OptionRound(v) || C27OptionCapsuleSlider(v)))
        radius=MIN(v.bounds.size.width,v.bounds.size.height)*0.5;
    C27GlassBind(v,scope,material,!material,radius,seen);
    C27GlassBinding *b=objc_getAssociatedObject(v,&bindingKey);
    if (!b || ![seen containsObject:v]) { C27OptionRelease(lease); return; }
    lease.binding=b;
    objc_setAssociatedObject(v,&c27OptionColorKey,lease,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [current addObject:v];
    // Install once per binding, not once per refresh. The lease holds only weak
    // references to views/binding, so dismiss/deallocation cannot form a cycle.
    if (!objc_getAssociatedObject(b,&c27OptionColorKey)) {
        objc_setAssociatedObject(b,&c27OptionColorKey,lease,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        b.restoreOwnedAppearance=^{ [lease restore]; };
        void (^previous)(C27GlassView *)=b.glass.readinessChanged;
        b.glass.readinessChanged=^(C27GlassView *g) {
            // Async readiness is another mutation point: selection, ownership,
            // controller attachment and geometry must be checked again first.
            if (objc_getAssociatedObject(lease.surface,&bindingKey)!=lease.binding ||
                !C27OptionEligible(lease)) { C27OptionRelease(lease); return; }
            if (previous) previous(g);
            if (!g.ready) [lease restore];
            else if (!lease.material && C27SliderDarkBase(lease.surface)) {
                lease.saved=lease.surface.backgroundColor;
                lease.surface.backgroundColor=UIColor.clearColor;
            }
        };
    }
    if (!material) {
        if (b.glass.ready && C27SliderDarkBase(v)) {
            lease.saved=v.backgroundColor; v.backgroundColor=UIColor.clearColor;
        }
        if (v.subviews.firstObject!=b.glass) [v sendSubviewToBack:b.glass];
    }
}
static void C27GlassWalkOptions(UIView *root,UIView *owner,UIView *scope,NSMutableSet<UIView *> *seen,
                                NSMutableSet<UIView *> *current) {
    if (!C27GlassVisibleInModule(root,scope)) return;
    NSMutableArray<UIView *> *todo=[NSMutableArray arrayWithObject:root];
    NSUInteger budget=1024;
    while (todo.count && budget--) {
        UIView *v=todo.lastObject;[todo removeLastObject];
        if (!C27GlassVisibleInModule(v,scope) || [v isKindOfClass:C27GlassView.class] ||
            [v isKindOfClass:UILabel.class] || [v isKindOfClass:UIImageView.class]) continue;
        if (C27GlassSliderView(v) || C27GlassIs(v,"MRUContinuousSliderView")) {
            C27SliderTrack(v,scope,seen); continue; // never walk fill/glyphs
        }
        C27OptionColorLease *lease=objc_getAssociatedObject(v,&c27OptionColorKey);
        if (C27GlassIsMaterial(v)) {
            if (lease || C27OptionRound(v) || C27OptionCapsuleSlider(v)) {
                C27OptionPlate(v,owner,root,scope,YES,seen,current);
                if ([current containsObject:v]) continue;
            }
        } else if (C27OptionCapsuleSlider(v) && (C27SliderDarkBase(v) || (lease && lease.saved))) {
            C27OptionPlate(v,owner,root,scope,NO,seen,current);
            if ([current containsObject:v]) continue;
        } else if ([v isKindOfClass:UIControl.class]) {
            C27OptionPlate(v,owner,root,scope,NO,seen,current);
            if ([current containsObject:v]) continue;
            const char *bgNames[]={
                "_backgroundView", "_normalStateBackgroundView",
                "_normalBackground", "_backgroundMaterialView"
            };
            SEL bgSels[]={
                sel_registerName("backgroundView"),
                sel_registerName("normalStateBackgroundView")
            };
            BOOL boundChild=NO;
            for (NSUInteger i=0;i<2 && !boundChild;i++) {
                id bg=C27FiveObject(v,bgSels[i]);
                if ([bg isKindOfClass:UIView.class] && [bg isDescendantOfView:v]) {
                    C27OptionPlate(bg,owner,root,scope,C27GlassIsMaterial(bg),seen,current);
                    boundChild=[current containsObject:bg];
                }
            }
            for (NSUInteger i=0;i<4 && !boundChild;i++) {
                id bg=C27GlassIvar(v,bgNames[i]);
                if ([bg isKindOfClass:UIView.class] && [bg isDescendantOfView:v]) {
                    C27OptionPlate(bg,owner,root,scope,C27GlassIsMaterial(bg),seen,current);
                    boundChild=[current containsObject:bg];
                }
            }
            if (boundChild) continue;
        }
        NSArray<UIView *> *subs=v.subviews;
        if (subs.count) for (UIView *child in [subs copy]) [todo addObject:child];
    }
}
static void C27GlassVisitBrightnessOptions(UIView *owner,UIView *scope,NSMutableSet<UIView *> *seen) {
    if (!C27GlassIs(owner,"C27BrightnessView") && !C27GlassIs(owner,"C27VolumeView") &&
        !C27GlassIs(owner,"C27ButtonModuleView")) return;
    C27OptionRegistry *registry=objc_getAssociatedObject(owner,&c27OptionRegistryKey);
    NSHashTable<UIView *> *previous=registry.anchors;
    // viewIfLoaded must not create controllers, trigger privacy prompts or start recording.
    // _C27SetSliderBackgroundShown attaches _holder / _background.view directly under
    // shellRoot (owner.superview.superview) while expanded, so accept both owner and shellRoot.
    UIView *shellRoot=C27GlassIvar(C27FiveLiveShell(),"_root");
    const char *names[]={"_background","_vc"};
    UIView *loadedContents[2]={nil,nil};
    for (NSUInteger i=0;i<2;i++) {
        UIViewController *vc=C27GlassIvar(owner,names[i]);
        if (![vc isKindOfClass:UIViewController.class]) continue;
        UIView *content=vc.viewIfLoaded;
        if (content && ([content isDescendantOfView:owner] ||
            (shellRoot && [content isDescendantOfView:shellRoot] && !content.hidden && content.alpha>0.01)))
            loadedContents[i]=content;
    }
    UIView *holder=C27GlassIvar(owner,"_holder");
    BOOL hasHolder=C27GlassIs(holder,"C27BackgroundHolder") &&
        ([holder isDescendantOfView:owner] ||
         (shellRoot && [holder isDescendantOfView:shellRoot] && !holder.hidden && holder.alpha>0.01));
    if (!previous.count && !loadedContents[0] && !loadedContents[1] && !hasHolder) return;
    NSMutableSet<UIView *> *current=[NSMutableSet set];
    for (NSUInteger i=0;i<2;i++) {
        UIView *content=loadedContents[i];
        if (!content) continue;
        UIView *effScope=[content isDescendantOfView:scope] ? scope : content;
        C27GlassWalkOptions(content,owner,effScope,seen,current);
    }
    if (hasHolder) {
        UIView *effScope=[holder isDescendantOfView:scope] ? scope : holder;
        C27GlassWalkOptions(holder,owner,effScope,seen,current);
    }
    // The host intentionally retains unseen attached bindings during reparenting.
    // Reconcile OUR previous local anchors explicitly, including replaced/unloaded
    // controllers, removed background children and budget/pruning exclusions.
    for (UIView *v in previous.allObjects) if (![current containsObject:v]) {
        C27OptionColorLease *lease=objc_getAssociatedObject(v,&c27OptionColorKey);
        if (!lease || lease.owner!=owner) continue;
        BOOL material=lease.material;
        C27OptionRelease(lease);
        if (material) [seen addObject:v];
    }
    if (!registry) {
        registry=[C27OptionRegistry new];
        objc_setAssociatedObject(owner,&c27OptionRegistryKey,registry,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    registry.anchors=[NSHashTable weakObjectsHashTable];
    for (UIView *v in current) [registry.anchors addObject:v];
}
