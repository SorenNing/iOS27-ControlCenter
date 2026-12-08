// Local loaded-controller plates only; never discover views through a window.
static char c18OptionColorKey, c18OptionRegistryKey;
@interface C18OptionColorLease : NSObject
@property(nonatomic,weak) UIView *surface;
@property(nonatomic,weak) UIView *owner;
@property(nonatomic,weak) UIView *root;
@property(nonatomic,weak) UIView *scope;
@property(nonatomic,weak) C18GlassBinding *binding;
@property(nonatomic,strong) UIColor *saved;
@property(nonatomic) BOOL material;
- (void)restore;
@end
@implementation C18OptionColorLease
- (void)restore {
    if (_saved && [_surface.backgroundColor isEqual:UIColor.clearColor])
        _surface.backgroundColor=_saved;
    _saved=nil;
}
- (void)dealloc { [self restore]; }
@end
static BOOL C18OptionRound(UIView *v) {
    if (!C18GlassFiniteRect(v.bounds) || !isfinite(v.layer.cornerRadius)) return NO;
    CGFloat w=v.bounds.size.width,h=v.bounds.size.height;
    return fabs(w-h)<=1 && v.layer.cornerRadius>=MIN(w,h)*0.5-1;
}
static BOOL C18OptionAvailable(UIView *v,UIView *root,UIView *scope) {
    if (!root || !scope || ![v isDescendantOfView:root] ||
        !C18GlassVisibleInModule(root,scope) || !C18GlassVisibleInModule(v,scope)) return NO;
    for (UIView *p=v;p;p=p.superview) {
        if (p.hidden || ([p isKindOfClass:UIControl.class] && ((UIControl *)p).selected)) return NO;
        if (p==scope) return YES;
    }
    return NO;
}
static BOOL C18OptionEligible(C18OptionColorLease *lease) {
    UIView *v=lease.surface;
    if (!lease.owner || ![lease.root isDescendantOfView:lease.owner] ||
        !C18OptionAvailable(v,lease.root,lease.scope) || !C18OptionRound(v)) return NO;
    if (lease.material) {
        C18GlassBinding *b=lease.binding;
        return C18GlassDedicatedMaterial(v) && (!v.layer.mask ||
            (b.ownsMask && v.layer.mask==b.blank));
    }
    // An explicit background child must remain paint-only. A control itself
    // may keep its native glyphs, labels, gestures and accessibility intact.
    if (![v isKindOfClass:UIControl.class]) {
        if (v.class!=UIView.class || v.gestureRecognizers.count || v.interactions.count ||
            v.isAccessibilityElement) return NO;
        for (UIView *child in v.subviews) if (child!=lease.binding.glass) return NO;
    }
    BOOL owned=lease.saved && [v.backgroundColor isEqual:UIColor.clearColor];
    return (C18SliderDarkBase(v) || owned) && !v.layer.mask && !v.layer.contents &&
        !v.layer.filters.count && !v.layer.compositingFilter;
}
static void C18OptionRelease(C18OptionColorLease *lease) {
    if (!lease) return;
    [lease restore];
    C18GlassBinding *b=lease.binding;
    // A native/generic/slider binding may have replaced ours since last visit.
    if (b && objc_getAssociatedObject(lease.surface,&bindingKey)==b &&
        objc_getAssociatedObject(b,&c18OptionColorKey)==lease) C18GlassDetach(b);
    if (lease.surface && objc_getAssociatedObject(lease.surface,&c18OptionColorKey)==lease)
        objc_setAssociatedObject(lease.surface,&c18OptionColorKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// The owner may disappear while native controllers/views survive elsewhere.
// Weak anchors avoid retaining native UI; destruction releases only orphaned leases.
@interface C18OptionRegistry : NSObject
@property(nonatomic,strong) NSHashTable<UIView *> *anchors;
@end
@implementation C18OptionRegistry
- (void)dealloc {
    for (UIView *v in _anchors.allObjects) {
        C18OptionColorLease *lease=objc_getAssociatedObject(v,&c18OptionColorKey);
        if (!lease.owner) C18OptionRelease(lease);
    }
}
@end
static void C18OptionPlate(UIView *v,UIView *owner,UIView *root,UIView *scope,BOOL material,
                           NSMutableSet<UIView *> *seen,NSMutableSet<UIView *> *current) {
    C18OptionColorLease *lease=objc_getAssociatedObject(v,&c18OptionColorKey);
    C18GlassBinding *old=objc_getAssociatedObject(v,&bindingKey);
    // Never take over another visitor's binding or overwrite its callbacks.
    if (old && (!lease || lease.binding!=old ||
        objc_getAssociatedObject(old,&c18OptionColorKey)!=lease)) {
        C18OptionRelease(lease); return;
    }
    if (!lease) { lease=[C18OptionColorLease new]; lease.surface=v; }
    lease.owner=owner; lease.root=root; lease.scope=scope; lease.material=material;
    if (!C18OptionEligible(lease)) {
        C18OptionRelease(lease);
        // The generic walker must not immediately re-mask a selected material.
        if (material) [seen addObject:v];
        return;
    }
    C18GlassBind(v,scope,material,!material,v.layer.cornerRadius,seen);
    C18GlassBinding *b=objc_getAssociatedObject(v,&bindingKey);
    if (!b || ![seen containsObject:v]) { C18OptionRelease(lease); return; }
    lease.binding=b;
    objc_setAssociatedObject(v,&c18OptionColorKey,lease,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [current addObject:v];
    // Install once per binding, not once per refresh. The lease holds only weak
    // references to views/binding, so dismiss/deallocation cannot form a cycle.
    if (!objc_getAssociatedObject(b,&c18OptionColorKey)) {
        objc_setAssociatedObject(b,&c18OptionColorKey,lease,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        b.restoreOwnedAppearance=^{ [lease restore]; };
        void (^previous)(C18GlassView *)=b.glass.readinessChanged;
        b.glass.readinessChanged=^(C18GlassView *g) {
            // Async readiness is another mutation point: selection, ownership,
            // controller attachment and geometry must be checked again first.
            if (objc_getAssociatedObject(lease.surface,&bindingKey)!=lease.binding ||
                !C18OptionEligible(lease)) { C18OptionRelease(lease); return; }
            if (previous) previous(g);
            if (!g.ready) [lease restore];
            else if (!lease.material && C18SliderDarkBase(lease.surface)) {
                lease.saved=lease.surface.backgroundColor;
                lease.surface.backgroundColor=UIColor.clearColor;
            }
        };
    }
    if (!material) {
        if (b.glass.ready && C18SliderDarkBase(v)) {
            lease.saved=v.backgroundColor; v.backgroundColor=UIColor.clearColor;
        }
        if (v.subviews.firstObject!=b.glass) [v sendSubviewToBack:b.glass];
    }
}
static void C18GlassWalkOptions(UIView *root,UIView *owner,UIView *scope,NSMutableSet<UIView *> *seen,
                                NSMutableSet<UIView *> *current) {
    if (!C18GlassVisibleInModule(root,scope)) return;
    NSMutableArray<UIView *> *todo=[NSMutableArray arrayWithObject:root];
    NSUInteger budget=1024;
    while (todo.count && budget--) {
        UIView *v=todo.lastObject;[todo removeLastObject];
        if (!C18GlassVisibleInModule(v,scope) || [v isKindOfClass:C18GlassView.class] ||
            [v isKindOfClass:UILabel.class] || [v isKindOfClass:UIImageView.class]) continue;
        if (C18GlassSliderView(v) || C18GlassIs(v,"MRUContinuousSliderView")) {
            C18SliderTrack(v,scope,seen); continue; // never walk fill/glyphs
        }
        C18OptionColorLease *lease=objc_getAssociatedObject(v,&c18OptionColorKey);
        if (C18GlassIsMaterial(v)) {
            if (lease || C18OptionRound(v)) {
                C18OptionPlate(v,owner,root,scope,YES,seen,current);
                if ([current containsObject:v]) continue;
            }
        } else if ([v isKindOfClass:UIControl.class]) {
            C18OptionPlate(v,owner,root,scope,NO,seen,current);
            if ([current containsObject:v]) continue;
            id background=C18FiveObject(v,sel_registerName("backgroundView"));
            if (![background isKindOfClass:UIView.class]) background=C18GlassIvar(v,"_backgroundView");
            if ([background isKindOfClass:UIView.class] && [background class]==UIView.class &&
                [background isDescendantOfView:v])
                C18OptionPlate(background,owner,root,scope,NO,seen,current);
        }
        NSArray<UIView *> *subs=v.subviews;
        if (subs.count) for (UIView *child in [subs copy]) [todo addObject:child];
    }
}
static void C18GlassVisitBrightnessOptions(UIView *owner,UIView *scope,NSMutableSet<UIView *> *seen) {
    if (!C18GlassIs(owner,"C18BrightnessView") && !C18GlassIs(owner,"C18VolumeView") &&
        !C18GlassIs(owner,"C18ButtonModuleView")) return;
    C18OptionRegistry *registry=objc_getAssociatedObject(owner,&c18OptionRegistryKey);
    NSHashTable<UIView *> *previous=registry.anchors;
    // viewIfLoaded must not create controllers, trigger privacy prompts or start recording.
    const char *names[]={"_background","_vc"};
    UIView *loadedContents[2]={nil,nil};
    for (NSUInteger i=0;i<2;i++) {
        UIViewController *vc=C18GlassIvar(owner,names[i]);
        if (![vc isKindOfClass:UIViewController.class]) continue;
        UIView *content=vc.viewIfLoaded;
        if (content && [content isDescendantOfView:owner]) loadedContents[i]=content;
    }
    UIView *holder=C18GlassIvar(owner,"_holder");
    BOOL hasHolder=C18GlassIs(holder,"C18BackgroundHolder") && [holder isDescendantOfView:owner];
    if (!previous.count && !loadedContents[0] && !loadedContents[1] && !hasHolder) return;
    NSMutableSet<UIView *> *current=[NSMutableSet set];
    for (NSUInteger i=0;i<2;i++) {
        if (loadedContents[i]) C18GlassWalkOptions(loadedContents[i],owner,scope,seen,current);
    }
    if (hasHolder)
        C18GlassWalkOptions(holder,owner,scope,seen,current);
    // The host intentionally retains unseen attached bindings during reparenting.
    // Reconcile OUR previous local anchors explicitly, including replaced/unloaded
    // controllers, removed background children and budget/pruning exclusions.
    for (UIView *v in previous.allObjects) if (![current containsObject:v]) {
        C18OptionColorLease *lease=objc_getAssociatedObject(v,&c18OptionColorKey);
        if (!lease || lease.owner!=owner) continue;
        BOOL material=lease.material;
        C18OptionRelease(lease);
        if (material) [seen addObject:v];
    }
    if (!registry) {
        registry=[C18OptionRegistry new];
        objc_setAssociatedObject(owner,&c18OptionRegistryKey,registry,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    registry.anchors=[NSHashTable weakObjectsHashTable];
    for (UIView *v in current) [registry.anchors addObject:v];
}
