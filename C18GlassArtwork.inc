// Only the native no-artwork placeholder is retinted. Never change the
// artwork/image view alpha, filters, shadow or the media card's outer plate.
static char c18ArtworkStateKey;
static char c18ArtworkNativeDepthKey;
static NSUInteger C18GlassArtworkNativeDepth(id media) {
    return [objc_getAssociatedObject(media,&c18ArtworkNativeDepthKey) unsignedIntegerValue];
}
static void C18GlassBeginArtworkNativeCall(id media) {
    objc_setAssociatedObject(media,&c18ArtworkNativeDepthKey,
        @(C18GlassArtworkNativeDepth(media)+1),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL C18GlassEndArtworkNativeCall(id media) {
    NSUInteger depth=C18GlassArtworkNativeDepth(media);
    if (depth<=1) {
        objc_setAssociatedObject(media,&c18ArtworkNativeDepthKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return YES;
    }
    objc_setAssociatedObject(media,&c18ArtworkNativeDepthKey,@(depth-1),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return NO;
}
@interface C18ArtworkPlaceholderState : NSObject
@property(nonatomic,weak) id media;
@property(nonatomic,weak) UIView *surface;
@property(nonatomic,strong) UIColor *originalColor;
@property(nonatomic,strong) UIColor *appliedColor;
@property(nonatomic,strong) id originalCompositing;
@property(nonatomic) BOOL removedCompositing;
@property(nonatomic) BOOL applied;
- (void)captureNativeChanges;
- (void)restore;
@end
@implementation C18ArtworkPlaceholderState
- (void)captureNativeChanges {
    if (!_applied || !_surface) return;
    if (![_surface.backgroundColor isEqual:_appliedColor])
        _originalColor=_surface.backgroundColor;
    id nativeCompositing=_surface.layer.compositingFilter;
    if (_removedCompositing && !nativeCompositing) return;
    _originalCompositing=nativeCompositing;
    _removedCompositing=[nativeCompositing isEqual:@"plusL"];
}
- (void)restore {
    if (!_applied) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    if ([_surface.backgroundColor isEqual:_appliedColor])
        _surface.backgroundColor=_originalColor;
    if (_removedCompositing && !_surface.layer.compositingFilter)
        _surface.layer.compositingFilter=_originalCompositing;
    [CATransaction commit];
    _applied=NO;
    _originalColor=nil;
    _originalCompositing=nil;
}
- (void)dealloc { [self restore]; }
@end
static NSHashTable<C18ArtworkPlaceholderState *> *c18ArtworkStates;
static void C18GlassRestoreArtwork(id media) {
    C18ArtworkPlaceholderState *state=objc_getAssociatedObject(media,&c18ArtworkStateKey);
    [state restore];
}
static void C18GlassRestoreAllArtwork(void) {
    for (C18ArtworkPlaceholderState *state in c18ArtworkStates.allObjects) [state restore];
}
static void C18GlassUpdateArtwork(id media) {
    if (!NSThread.isMainThread || !C18GlassIs(media,"C18NowPlayingView") ||
        C18GlassArtworkNativeDepth(media)) return;
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    id artwork=C18FiveObject(C18GlassIvar(media,"_np"),sel_registerName("artworkView"));
    UIView *placeholder=C18FiveObject(artwork,sel_registerName("placeholderBackground"));
    SEL imageSelector=sel_registerName("artworkImage");
    // Do not use _np15Placeholder: that flag controls text, not album art.
    BOOL imageKnown=artwork && C18HookCanInstall(object_getClass(artwork),imageSelector,"@",@[]);
    id image=imageKnown ? C18FiveObject(artwork,imageSelector) : nil;
    BOOL active=root && [artwork isKindOfClass:UIView.class] &&
        [placeholder isKindOfClass:UIView.class] && imageKnown && !image &&
        !placeholder.hidden && [placeholder isDescendantOfView:artwork] &&
        [artwork isDescendantOfView:root];
    C18ArtworkPlaceholderState *state=objc_getAssociatedObject(media,&c18ArtworkStateKey);
    if (state && (!active || state.surface!=placeholder)) [state restore];
    if (!active) return;
    if (!state) {
        state=[C18ArtworkPlaceholderState new];
        objc_setAssociatedObject(media,&c18ArtworkStateKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!c18ArtworkStates) c18ArtworkStates=[NSHashTable weakObjectsHashTable];
        [c18ArtworkStates addObject:state];
    }
    if (state.applied) [state captureNativeChanges];
    else {
        state.surface=placeholder;
        state.originalColor=placeholder.backgroundColor;
        state.originalCompositing=placeholder.layer.compositingFilter;
        state.removedCompositing=[state.originalCompositing isEqual:@"plusL"];
        state.appliedColor=[UIColor colorWithWhite:0.50 alpha:0.35];
        state.applied=YES;
    }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    if (state.removedCompositing) placeholder.layer.compositingFilter=nil;
    placeholder.backgroundColor=state.appliedColor;
    [CATransaction commit];
}
static IMP c18ArtworkTuneOriginal, c18ArtworkChangeOriginal;
static void C18GlassArtworkTune(id media,SEL cmd) {
    // Restore our placeholder before native tuning so native code owns the
    // next baseline. Suppress nested _artworkChanged callbacks until it ends.
    C18GlassRestoreArtwork(media);
    C18GlassBeginArtworkNativeCall(media);
    @try {
        if (c18ArtworkTuneOriginal) ((void(*)(id,SEL))c18ArtworkTuneOriginal)(media,cmd);
    } @finally {
        if (C18GlassEndArtworkNativeCall(media)) C18GlassUpdateArtwork(media);
    }
}
static void C18GlassArtworkChanged(id media,SEL cmd) {
    C18GlassRestoreArtwork(media);
    C18GlassBeginArtworkNativeCall(media);
    @try {
        if (c18ArtworkChangeOriginal) ((void(*)(id,SEL))c18ArtworkChangeOriginal)(media,cmd);
    } @finally {
        if (C18GlassEndArtworkNativeCall(media)) C18GlassUpdateArtwork(media);
    }
}
static void C18GlassInstallArtwork(void) {
    Class cls=objc_getClass("C18NowPlayingView");
    static BOOL installed[2];
    const struct {const char *name; IMP hook; IMP *original;} hooks[]={
        {"_tuneArtwork",(IMP)C18GlassArtworkTune,&c18ArtworkTuneOriginal},
        {"_artworkChanged",(IMP)C18GlassArtworkChanged,&c18ArtworkChangeOriginal}
    };
    for (NSUInteger i=0;i<2;i++) {
        SEL sel=sel_registerName(hooks[i].name);
        if (installed[i] || !C18HookCanInstall(cls,sel,"v",@[])) continue;
        installed[i]=YES;
        MSHookMessageEx(cls,sel,hooks[i].hook,hooks[i].original);
    }
}
