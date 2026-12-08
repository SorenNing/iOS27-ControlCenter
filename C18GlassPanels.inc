// Include after C18GlassWalk. Menu cards are siblings of module wrappers.
static void C18GlassQueueRefresh(void);

static BOOL C18PanelFits(UIView *v, UIView *card) {
    if (!v || v.superview!=card || !CGAffineTransformIsIdentity(v.transform)) return NO;
    CGRect a=v.frame, b=card.bounds;
    return C18GlassFiniteRect(a) && C18GlassFiniteRect(b) &&
        fabs(CGRectGetMinX(a)-CGRectGetMinX(b))<=0.5 && fabs(CGRectGetMaxX(a)-CGRectGetMaxX(b))<=0.5 &&
        fabs(CGRectGetMinY(a)-CGRectGetMinY(b))<=0.5 && fabs(CGRectGetMaxY(a)-CGRectGetMaxY(b))<=0.5;
}

static UIView *C18PanelSurface(UIViewController *vc, UIView *card) {
    BOOL owned=C18GlassIs(vc,"C18DSController") || C18GlassIs(vc,"C18CRPanel") ||
               C18GlassIs(vc,"C18SIMPanelController"); // lazy class in Vendor CCSIM.bundle
    UIView *source=owned ? C18GlassIvar(vc,"_material") : nil;
    if (owned && (![source isKindOfClass:UIView.class] || source.superview!=card)) return nil;
    UIView *previous=nil, *found=nil;
    for (UIView *v in card.subviews) {
        if ([v isKindOfClass:C18GlassView.class]) continue;
        // _C18RestyleMenu (arm64e 0x8d2d4) inserts modulesSheer immediately
        // above the old full-card MTMaterialView, then hides the old view.
        BOOL clone=previous.hidden && C18GlassIsMaterial(previous) &&
            (!owned || previous==source) && C18PanelFits(previous,card);
        if (!v.hidden && (v==source || clone) && C18PanelFits(v,card) &&
            !v.interactions.count && !v.gestureRecognizers.count && !v.isAccessibilityElement) {
            BOOL plain=v==source && v.class==UIView.class && !v.userInteractionEnabled &&
                !v.subviews.count && !v.layer.sublayers.count && !v.layer.contents;
            if (plain || C18GlassDedicatedMaterial(v)) {
                if (found) return nil; // ambiguous under a different presenter version
                found=v;
            }
        }
        previous=v;
    }
    return found;
}

static void C18GlassVisitPanels(id shell, UIView *root, NSMutableSet<UIView *> *seen) {
    if (!NSThread.isMainThread || !shell || shell!=C18FiveLiveShell()) return;
    UIViewController *vc=C18GlassIvar(shell,"_menuController");
    UIView *host=C18GlassIvar(shell,"_menuContainer");
    UIView *card=[vc isKindOfClass:UIViewController.class] ? vc.viewIfLoaded : nil;
    UIView *leaf=nil;
    if ([root isKindOfClass:UIView.class] && root==C18GlassIvar(shell,"_root") && root.window &&
        C18GlassIs(host,"C18ScaledHostView") && host.superview==root && card.superview==host &&
        card.window==root.window) leaf=C18PanelSurface(vc,card);
    if (!leaf) return;
    CGFloat radius=leaf.layer.cornerRadius;
    if (radius<=0 && card.clipsToBounds) radius=card.layer.cornerRadius;
    C18GlassBind(leaf,card,YES,NO,radius,seen);
    if ([seen containsObject:leaf]) {
        C18GlassBinding *binding=objc_getAssociatedObject(leaf,&bindingKey);
        binding.panelHost=host;
    }
}

// The native controller pointer can clear before its exit animation ends.
// Keep the exact retiring card masked while it is still in its original host.
static BOOL C18PanelRetainWhileAttached(C18GlassBinding *binding, UIView *root) {
    UIView *host=binding.panelHost, *card=binding.module, *anchor=binding.anchor;
    return host && card && anchor && root.window && host.superview==root &&
        card.superview==host && anchor.superview==card && binding.glass.superview==card;
}

static IMP C18PanelPresentOrig, C18PanelDismissOrig, C18PanelFinishOrig, C18PanelFitOrig;
static void C18PanelPresent(id shell,SEL cmd,id controller,id source) {
    ((void(*)(id,SEL,id,id))C18PanelPresentOrig)(shell,cmd,controller,source);
    C18GlassRefreshModules(shell); // after native restyle/layout, not at VC loadView
    C18GlassQueueRefresh();
}
static void C18PanelDismiss(id shell,SEL cmd) {
    ((void(*)(id,SEL))C18PanelDismissOrig)(shell,cmd);
    C18GlassRefreshModules(shell);
}
static void C18PanelFinish(id shell,SEL cmd) {
    ((void(*)(id,SEL))C18PanelFinishOrig)(shell,cmd);
    C18GlassRefreshModules(shell);
}
static void C18PanelFit(id host,SEL cmd) {
    ((void(*)(id,SEL))C18PanelFitOrig)(host,cmd);
    if (NSThread.isMainThread && host==C18GlassIvar(C18FiveLiveShell(),"_menuContainer"))
        C18GlassQueueRefresh();
}
static void C18GlassInstallPanels(void) {
    if (!NSThread.isMainThread) return;
    // Single-argument presentMenuViewController: tail-calls the two-argument form.
    const struct {const char *cls,*sel; IMP hook,*orig; NSArray *args;} hooks[]={
        {"C18Shell","presentMenuViewController:fromModuleView:",(IMP)C18PanelPresent,&C18PanelPresentOrig,@[@"@",@"@"]},
        {"C18Shell","dismissMenu",(IMP)C18PanelDismiss,&C18PanelDismissOrig,@[]},
        {"C18Shell","_finishSourceMenu",(IMP)C18PanelFinish,&C18PanelFinishOrig,@[]},
        {"C18ScaledHostView","_c18FitChildren",(IMP)C18PanelFit,&C18PanelFitOrig,@[]}
    };
    static BOOL installed[sizeof(hooks)/sizeof(*hooks)];
    for (NSUInteger i=0;i<sizeof(hooks)/sizeof(*hooks);i++) {
        Class c=objc_getClass(hooks[i].cls); SEL s=sel_registerName(hooks[i].sel);
        if (!installed[i] && C18HookCanInstall(c,s,"v",hooks[i].args)) {
            installed[i]=YES;
            MSHookMessageEx(c,s,hooks[i].hook,hooks[i].orig);
        }
    }
}
