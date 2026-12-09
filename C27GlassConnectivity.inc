// Connectivity-only surfaces. This fragment is included in C27GlassHost.m
// after the generic glass helpers and before C27GlassWalk.
static IMP c27ConnectivityPreviewOriginal, c27ConnectivityDismissPreviewOriginal;
static UITargetedPreview *C27GlassConnectivityPreview(id self, SEL cmd,
        UIContextMenuInteraction *interaction, UIContextMenuConfiguration *configuration) {
    IMP orig=cmd==sel_registerName("contextMenuInteraction:previewForDismissingMenuWithConfiguration:")
        ? c27ConnectivityDismissPreviewOriginal : c27ConnectivityPreviewOriginal;
    UITargetedPreview *native=orig ? ((id(*)(id,SEL,id,id))orig)(self,cmd,interaction,configuration) : nil;
    // Only customize a C27Tile's own preview; leave unrelated/system menus and
    // every other delegate's preview path intact.
    UIView *source=interaction.view;
    if (!C27GlassIs(self,"C27Tile") || source!=self || !source.window) return native;
    UIView *owner=source.superview;
    while(owner && !C27GlassIs(owner,"C27ConnectivityView")) owner=owner.superview;
    if (!owner) return native;
    UIPreviewParameters *parameters=[UIPreviewParameters new];
    parameters.backgroundColor=UIColor.clearColor;
    CGFloat radius=source.layer.cornerRadius>0 ? source.layer.cornerRadius : MIN(CGRectGetWidth(source.bounds),CGRectGetHeight(source.bounds))*.22;
    parameters.visiblePath=[UIBezierPath bezierPathWithRoundedRect:source.bounds cornerRadius:radius];
    return native.target ? [[UITargetedPreview alloc] initWithView:source parameters:parameters target:native.target] : [[UITargetedPreview alloc] initWithView:source parameters:parameters];
}
static UIView *C27GlassRoundSurface(UIView *button) {
    UIView *surface=C27GlassIvar(button,"_normalBackground");
    if (![surface isKindOfClass:UIView.class] || surface.superview!=button ||
        !C27GlassFiniteRect(surface.bounds) || surface.interactions.count ||
        surface.gestureRecognizers.count || surface.isAccessibilityElement) return nil;
    if (C27GlassIsMaterial(surface)) return C27GlassDedicatedMaterial(surface) ? surface : nil;
    return surface.class==UIView.class && !surface.subviews.count ? surface : nil;
}

static void C27GlassBindRound(UIView *button, UIView *scope, NSMutableSet<UIView *> *seen) {
    UIView *surface=C27GlassRoundSurface(button);
    if (!surface) return;
    CGFloat radius=MIN(surface.bounds.size.width,surface.bounds.size.height)*0.5;
    C27GlassBind(surface,scope,YES,NO,radius,seen);
}

static void C27GlassRefreshRound(UIView *button) {
    if (!NSThread.isMainThread || !button.window) return;
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    if (!root || ![button isDescendantOfView:root]) return;
    UIView *scope=button.superview;
    while (scope && !C27GlassIs(scope,"C27ConnectivityView")) scope=scope.superview;
    if (!scope) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    C27GlassBindRound(button,scope,[NSMutableSet set]);
    [CATransaction commit];
}

static IMP c27RoundStateOriginal;
static void C27GlassRoundState(id self,SEL cmd,BOOL animated) {
    ((void(*)(id,SEL,BOOL))c27RoundStateOriginal)(self,cmd,animated);
    C27GlassRefreshRound(self);
}

static void C27GlassInstallConnectivity(void) {
    static BOOL installed[2], roundInstalled;
    Class round=objc_getClass("C27RoundButton");
    SEL state=sel_registerName("updateForStateChangeAnimated:");
    if (!roundInstalled && C27HookCanInstall(round,state,"v",@[@"B"])) {
        roundInstalled=YES;
        MSHookMessageEx(round,state,(IMP)C27GlassRoundState,&c27RoundStateOriginal);
    }
    Class cls=objc_getClass("C27Tile");
    const char *names[]={"contextMenuInteraction:previewForHighlightingMenuWithConfiguration:",
                        "contextMenuInteraction:previewForDismissingMenuWithConfiguration:"};
    IMP *orig[]={&c27ConnectivityPreviewOriginal,&c27ConnectivityDismissPreviewOriginal};
    for (NSUInteger i=0;i<2;i++) {
        SEL selector=sel_registerName(names[i]);
        if (installed[i] || !C27HookCanInstall(cls,selector,"@",@[@"@",@"@"])) continue;
        installed[i]=YES;
        MSHookMessageEx(cls,selector,(IMP)C27GlassConnectivityPreview,orig[i]);
    }
}
static BOOL C27GlassVisitConnectivity(UIView *view, UIView *scope, NSMutableSet<UIView *> *seen) {
    if (!view || !scope || !seen || !C27GlassIs(view,"C27ConnectivityView") ||
        !C27GlassVisibleInModule(view,scope)) return NO;
    C27GlassInstallConnectivity();

    BOOL visited=NO;
    NSMutableArray<UIView *> *todo=[NSMutableArray arrayWithObject:view];
    NSUInteger budget=1024;
    while (todo.count && budget--) {
        UIView *node=todo.lastObject;
        [todo removeLastObject];
        if (!C27GlassVisibleInModule(node,scope) || [node isKindOfClass:C27GlassView.class]) continue;

        BOOL round=C27GlassIs(node,"C27RoundButton");
        BOOL tile=C27GlassIs(node,"C27Tile");
        if (round) {
            C27GlassBindRound(node,view,seen);
            visited=YES;
        } else if (tile) {
            UIView *surface=C27GlassIvar(node,"_material");
            if (C27GlassDedicatedMaterial(surface) && [surface isDescendantOfView:node]) {
                C27GlassBind(surface,scope,YES,NO,surface.layer.cornerRadius,seen);
                visited=YES;
            }
        }
        // Descend through native connectivity owners only. Stop at C27Tile and
        // C27RoundButton: their internals are not independent glass owners.
        if (node!=view && (round || tile)) continue;
        NSArray<UIView *> *subs=node.subviews;
        if (subs.count) for (UIView *child in [subs copy]) [todo addObject:child];
    }
    return visited;
}
