// Connectivity-only surfaces. This fragment is included in C18GlassHost.m
// after the generic glass helpers and before C18GlassWalk.
static IMP c18ConnectivityPreviewOriginal, c18ConnectivityDismissPreviewOriginal;
static UITargetedPreview *C18GlassConnectivityPreview(id self, SEL cmd,
        UIContextMenuInteraction *interaction, UIContextMenuConfiguration *configuration) {
    IMP orig=cmd==sel_registerName("contextMenuInteraction:previewForDismissingMenuWithConfiguration:")
        ? c18ConnectivityDismissPreviewOriginal : c18ConnectivityPreviewOriginal;
    UITargetedPreview *native=orig ? ((id(*)(id,SEL,id,id))orig)(self,cmd,interaction,configuration) : nil;
    // Only customize a C18Tile's own preview; leave unrelated/system menus and
    // every other delegate's preview path intact.
    UIView *source=interaction.view;
    if (!C18GlassIs(self,"C18Tile") || source!=self || !source.window) return native;
    UIView *owner=source.superview;
    while(owner && !C18GlassIs(owner,"C18ConnectivityView")) owner=owner.superview;
    if (!owner) return native;
    UIPreviewParameters *parameters=[UIPreviewParameters new];
    parameters.backgroundColor=UIColor.clearColor;
    CGFloat radius=source.layer.cornerRadius>0 ? source.layer.cornerRadius : MIN(CGRectGetWidth(source.bounds),CGRectGetHeight(source.bounds))*.22;
    parameters.visiblePath=[UIBezierPath bezierPathWithRoundedRect:source.bounds cornerRadius:radius];
    return native.target ? [[UITargetedPreview alloc] initWithView:source parameters:parameters target:native.target] : [[UITargetedPreview alloc] initWithView:source parameters:parameters];
}
static UIView *C18GlassRoundSurface(UIView *button) {
    UIView *surface=C18GlassIvar(button,"_normalBackground");
    if (![surface isKindOfClass:UIView.class] || surface.superview!=button ||
        !C18GlassFiniteRect(surface.bounds) || surface.interactions.count ||
        surface.gestureRecognizers.count || surface.isAccessibilityElement) return nil;
    if (C18GlassIsMaterial(surface)) return C18GlassDedicatedMaterial(surface) ? surface : nil;
    return surface.class==UIView.class && !surface.subviews.count ? surface : nil;
}

static void C18GlassBindRound(UIView *button, UIView *scope, NSMutableSet<UIView *> *seen) {
    UIView *surface=C18GlassRoundSurface(button);
    if (!surface) return;
    CGFloat radius=MIN(surface.bounds.size.width,surface.bounds.size.height)*0.5;
    C18GlassBind(surface,scope,YES,NO,radius,seen);
}

static void C18GlassRefreshRound(UIView *button) {
    if (!NSThread.isMainThread || !button.window) return;
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    if (!root || ![button isDescendantOfView:root]) return;
    UIView *scope=button.superview;
    while (scope && !C18GlassIs(scope,"C18ConnectivityView")) scope=scope.superview;
    if (!scope) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    C18GlassBindRound(button,scope,[NSMutableSet set]);
    [CATransaction commit];
}

static IMP c18RoundStateOriginal;
static void C18GlassRoundState(id self,SEL cmd,BOOL animated) {
    ((void(*)(id,SEL,BOOL))c18RoundStateOriginal)(self,cmd,animated);
    C18GlassRefreshRound(self);
}

static void C18GlassInstallConnectivity(void) {
    static BOOL installed[2], roundInstalled;
    Class round=objc_getClass("C18RoundButton");
    SEL state=sel_registerName("updateForStateChangeAnimated:");
    if (!roundInstalled && C18HookCanInstall(round,state,"v",@[@"B"])) {
        roundInstalled=YES;
        MSHookMessageEx(round,state,(IMP)C18GlassRoundState,&c18RoundStateOriginal);
    }
    Class cls=objc_getClass("C18Tile");
    const char *names[]={"contextMenuInteraction:previewForHighlightingMenuWithConfiguration:",
                        "contextMenuInteraction:previewForDismissingMenuWithConfiguration:"};
    IMP *orig[]={&c18ConnectivityPreviewOriginal,&c18ConnectivityDismissPreviewOriginal};
    for (NSUInteger i=0;i<2;i++) {
        SEL selector=sel_registerName(names[i]);
        if (installed[i] || !C18HookCanInstall(cls,selector,"@",@[@"@",@"@"])) continue;
        installed[i]=YES;
        MSHookMessageEx(cls,selector,(IMP)C18GlassConnectivityPreview,orig[i]);
    }
}
static BOOL C18GlassVisitConnectivity(UIView *view, UIView *scope, NSMutableSet<UIView *> *seen) {
    if (!view || !scope || !seen || !C18GlassIs(view,"C18ConnectivityView") ||
        !C18GlassVisibleInModule(view,scope)) return NO;
    C18GlassInstallConnectivity();

    BOOL visited=NO;
    NSMutableArray<UIView *> *todo=[NSMutableArray arrayWithObject:view];
    NSUInteger budget=1024;
    while (todo.count && budget--) {
        UIView *node=todo.lastObject;
        [todo removeLastObject];
        if (!C18GlassVisibleInModule(node,scope) || [node isKindOfClass:C18GlassView.class]) continue;

        BOOL round=C18GlassIs(node,"C18RoundButton");
        BOOL tile=C18GlassIs(node,"C18Tile");
        if (round) {
            C18GlassBindRound(node,view,seen);
            visited=YES;
        } else if (tile) {
            UIView *surface=C18GlassIvar(node,"_material");
            if (C18GlassDedicatedMaterial(surface) && [surface isDescendantOfView:node]) {
                C18GlassBind(surface,scope,YES,NO,surface.layer.cornerRadius,seen);
                visited=YES;
            }
        }
        // Descend through native connectivity owners only. Stop at C18Tile and
        // C18RoundButton: their internals are not independent glass owners.
        if (node!=view && (round || tile)) continue;
        NSArray<UIView *> *subs=node.subviews;
        if (subs.count) for (UIView *child in [subs copy]) [todo addObject:child];
    }
    return visited;
}
