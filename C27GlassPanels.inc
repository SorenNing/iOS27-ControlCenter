// Include after C27GlassWalk. Menu cards are siblings of module wrappers.
static void C27GlassQueueRefresh(void);

static BOOL C27PanelFits(UIView *v, UIView *card) {
    if (!v || v.superview!=card || !CGAffineTransformIsIdentity(v.transform)) return NO;
    CGRect a=v.frame, b=card.bounds;
    return C27GlassFiniteRect(a) && C27GlassFiniteRect(b) &&
        fabs(CGRectGetMinX(a)-CGRectGetMinX(b))<=0.5 && fabs(CGRectGetMaxX(a)-CGRectGetMaxX(b))<=0.5 &&
        fabs(CGRectGetMinY(a)-CGRectGetMinY(b))<=0.5 && fabs(CGRectGetMaxY(a)-CGRectGetMaxY(b))<=0.5;
}

static UIView *C27PanelSurface(UIViewController *vc, UIView *card) {
    BOOL owned=C27GlassIs(vc,"C27DSController") || C27GlassIs(vc,"C27CRPanel") ||
               C27GlassIs(vc,"C27SIMPanelController"); // lazy class in Vendor CCSIM.bundle
    UIView *source=owned ? C27GlassIvar(vc,"_material") : nil;
    if (owned && (![source isKindOfClass:UIView.class] || source.superview!=card)) return nil;
    UIView *previous=nil, *found=nil;
    for (UIView *v in card.subviews) {
        if ([v isKindOfClass:C27GlassView.class]) continue;
        // _C27RestyleMenu (arm64e 0x8d2d4) inserts modulesSheer immediately
        // above the old full-card MTMaterialView, then hides the old view.
        BOOL clone=previous.hidden && C27GlassIsMaterial(previous) &&
            (!owned || previous==source) && C27PanelFits(previous,card);
        if (!v.hidden && (v==source || clone) && C27PanelFits(v,card) &&
            !v.interactions.count && !v.gestureRecognizers.count && !v.isAccessibilityElement) {
            BOOL plain=v==source && v.class==UIView.class && !v.userInteractionEnabled &&
                !v.subviews.count && !v.layer.sublayers.count && !v.layer.contents;
            if (plain || C27GlassDedicatedMaterial(v)) {
                if (found) return nil; // ambiguous under a different presenter version
                found=v;
            }
        }
        previous=v;
    }
    return found;
}

static void C27GlassVisitPanels(id shell, UIView *root, NSMutableSet<UIView *> *seen) {
    if (!NSThread.isMainThread || !shell || shell!=C27FiveLiveShell()) return;
    UIViewController *vc=C27GlassIvar(shell,"_menuController");
    UIView *host=C27GlassIvar(shell,"_menuContainer");
    UIView *card=[vc isKindOfClass:UIViewController.class] ? vc.viewIfLoaded : nil;
    UIView *leaf=nil;
    if ([root isKindOfClass:UIView.class] && root==C27GlassIvar(shell,"_root") && root.window &&
        C27GlassIs(host,"C27ScaledHostView") && host.superview==root && card.superview==host &&
        card.window==root.window) leaf=C27PanelSurface(vc,card);
    if (!leaf) return;
    CGFloat radius=leaf.layer.cornerRadius;
    if (radius<=0 && card.clipsToBounds) radius=card.layer.cornerRadius;
    C27GlassBind(leaf,card,YES,NO,radius,seen);
    if ([seen containsObject:leaf]) {
        C27GlassBinding *binding=objc_getAssociatedObject(leaf,&bindingKey);
        binding.panelHost=host;
    }
    // Also bind footer/accessory round buttons inside expanded menu panels (e.g. Screen Recording Mic toggle).
    NSMutableSet<UIView *> *panelButtons=[NSMutableSet set];
    for (UIView *sub in [host.subviews copy]) {
        if (sub==card) {
            UIView *footer=C27FiveObject(vc,sel_registerName("footerView"));
            if ([footer isKindOfClass:UIView.class] && [footer isDescendantOfView:card]) {
                C27GlassWalkOptions(footer,card,card,seen,panelButtons);
            }
            for (UIView *csub in [card.subviews copy]) {
                if (csub==leaf || [csub isKindOfClass:C27GlassView.class]) continue;
                if ([csub isKindOfClass:UIControl.class] || C27GlassIs(csub,"CCUILabeledRoundButton") ||
                    C27GlassIs(csub,"CCUIRoundButton")) {
                    C27GlassWalkOptions(csub,card,card,seen,panelButtons);
                }
            }
        } else if (![sub isKindOfClass:C27GlassView.class]) {
            C27GlassWalkOptions(sub,host,host,seen,panelButtons);
        }
    }
}

// The native controller pointer can clear before its exit animation ends.
// Keep the exact retiring card masked while it is still in its original host.
static BOOL C27PanelRetainWhileAttached(C27GlassBinding *binding, UIView *root) {
    UIView *host=binding.panelHost, *card=binding.module, *anchor=binding.anchor;
    return host && card && anchor && root.window && host.superview==root &&
        card.superview==host && anchor.superview==card && binding.glass.superview==card;
}

static IMP C27PanelPresentOrig, C27PanelDismissOrig, C27PanelFinishOrig, C27PanelFitOrig;
static void C27PanelPresent(id shell,SEL cmd,id controller,id source) {
    ((void(*)(id,SEL,id,id))C27PanelPresentOrig)(shell,cmd,controller,source);
    C27GlassRefreshModules(shell); // after native restyle/layout, not at VC loadView
    C27GlassQueueRefresh();
}
static void C27PanelDismiss(id shell,SEL cmd) {
    ((void(*)(id,SEL))C27PanelDismissOrig)(shell,cmd);
    C27GlassRefreshModules(shell);
}
static void C27PanelFinish(id shell,SEL cmd) {
    ((void(*)(id,SEL))C27PanelFinishOrig)(shell,cmd);
    C27GlassRefreshModules(shell);
}
static void C27PanelFit(id host,SEL cmd) {
    ((void(*)(id,SEL))C27PanelFitOrig)(host,cmd);
    if (NSThread.isMainThread && host==C27GlassIvar(C27FiveLiveShell(),"_menuContainer"))
        C27GlassQueueRefresh();
}
static void C27GlassInstallPanels(void) {
    if (!NSThread.isMainThread) return;
    // Single-argument presentMenuViewController: tail-calls the two-argument form.
    const struct {const char *cls,*sel; IMP hook,*orig; NSArray *args;} hooks[]={
        {"C27Shell","presentMenuViewController:fromModuleView:",(IMP)C27PanelPresent,&C27PanelPresentOrig,@[@"@",@"@"]},
        {"C27Shell","dismissMenu",(IMP)C27PanelDismiss,&C27PanelDismissOrig,@[]},
        {"C27Shell","_finishSourceMenu",(IMP)C27PanelFinish,&C27PanelFinishOrig,@[]},
        {"C27ScaledHostView","_c27FitChildren",(IMP)C27PanelFit,&C27PanelFitOrig,@[]}
    };
    static BOOL installed[sizeof(hooks)/sizeof(*hooks)];
    for (NSUInteger i=0;i<sizeof(hooks)/sizeof(*hooks);i++) {
        Class c=objc_getClass(hooks[i].cls); SEL s=sel_registerName(hooks[i].sel);
        if (!installed[i] && C27HookCanInstall(c,s,"v",hooks[i].args)) {
            installed[i]=YES;
            MSHookMessageEx(c,s,hooks[i].hook,hooks[i].orig);
        }
    }
}
