// Only the native no-artwork placeholder is retinted. Never change the
// artwork/image view alpha, filters, shadow or the media card's outer plate.
static char c27ArtworkStateKey;
static char c27ArtworkNativeDepthKey;
static NSUInteger C27GlassArtworkNativeDepth(id media) {
    return [objc_getAssociatedObject(media,&c27ArtworkNativeDepthKey) unsignedIntegerValue];
}
static void C27GlassBeginArtworkNativeCall(id media) {
    objc_setAssociatedObject(media,&c27ArtworkNativeDepthKey,
        @(C27GlassArtworkNativeDepth(media)+1),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL C27GlassEndArtworkNativeCall(id media) {
    NSUInteger depth=C27GlassArtworkNativeDepth(media);
    if (depth<=1) {
        objc_setAssociatedObject(media,&c27ArtworkNativeDepthKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return YES;
    }
    objc_setAssociatedObject(media,&c27ArtworkNativeDepthKey,@(depth-1),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return NO;
}
@interface C27ArtworkPlaceholderState : NSObject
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
@implementation C27ArtworkPlaceholderState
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
static NSHashTable<C27ArtworkPlaceholderState *> *c27ArtworkStates;
static void C27GlassRestoreArtwork(id media) {
    C27ArtworkPlaceholderState *state=objc_getAssociatedObject(media,&c27ArtworkStateKey);
    [state restore];
}
static void C27GlassRestoreAllArtwork(void) {
    for (C27ArtworkPlaceholderState *state in c27ArtworkStates.allObjects) [state restore];
}
static void C27GlassUpdateArtwork(id media) {
    if (!NSThread.isMainThread || !C27GlassIs(media,"C27NowPlayingView") ||
        C27GlassArtworkNativeDepth(media)) return;
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    id artwork=C27FiveObject(C27GlassIvar(media,"_np"),sel_registerName("artworkView"));
    UIView *placeholder=C27FiveObject(artwork,sel_registerName("placeholderBackground"));
    SEL imageSelector=sel_registerName("artworkImage");
    // Do not use _np15Placeholder: that flag controls text, not album art.
    BOOL imageKnown=artwork && C27HookCanInstall(object_getClass(artwork),imageSelector,"@",@[]);
    id image=imageKnown ? C27FiveObject(artwork,imageSelector) : nil;
    BOOL active=root && [artwork isKindOfClass:UIView.class] &&
        [placeholder isKindOfClass:UIView.class] && imageKnown && !image &&
        !placeholder.hidden && [placeholder isDescendantOfView:artwork] &&
        [artwork isDescendantOfView:root];
    C27ArtworkPlaceholderState *state=objc_getAssociatedObject(media,&c27ArtworkStateKey);
    if (state && (!active || state.surface!=placeholder)) [state restore];
    if (!active) return;
    if (!state) {
        state=[C27ArtworkPlaceholderState new];
        objc_setAssociatedObject(media,&c27ArtworkStateKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!c27ArtworkStates) c27ArtworkStates=[NSHashTable weakObjectsHashTable];
        [c27ArtworkStates addObject:state];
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
static IMP c27ArtworkTuneOriginal, c27ArtworkChangeOriginal;
static void C27GlassArtworkTune(id media,SEL cmd) {
    // Restore our placeholder before native tuning so native code owns the
    // next baseline. Suppress nested _artworkChanged callbacks until it ends.
    C27GlassRestoreArtwork(media);
    C27GlassBeginArtworkNativeCall(media);
    @try {
        if (c27ArtworkTuneOriginal) ((void(*)(id,SEL))c27ArtworkTuneOriginal)(media,cmd);
    } @finally {
        if (C27GlassEndArtworkNativeCall(media)) C27GlassUpdateArtwork(media);
    }
}
static void C27GlassArtworkChanged(id media,SEL cmd) {
    C27GlassRestoreArtwork(media);
    C27GlassBeginArtworkNativeCall(media);
    @try {
        if (c27ArtworkChangeOriginal) ((void(*)(id,SEL))c27ArtworkChangeOriginal)(media,cmd);
    } @finally {
        if (C27GlassEndArtworkNativeCall(media)) C27GlassUpdateArtwork(media);
    }
}
static void C27GlassInstallArtwork(void) {
    Class cls=objc_getClass("C27NowPlayingView");
    static BOOL installed[2];
    const struct {const char *name; IMP hook; IMP *original;} hooks[]={
        {"_tuneArtwork",(IMP)C27GlassArtworkTune,&c27ArtworkTuneOriginal},
        {"_artworkChanged",(IMP)C27GlassArtworkChanged,&c27ArtworkChangeOriginal}
    };
    for (NSUInteger i=0;i<2;i++) {
        SEL sel=sel_registerName(hooks[i].name);
        if (installed[i] || !C27HookCanInstall(cls,sel,"v",@[])) continue;
        installed[i]=YES;
        MSHookMessageEx(cls,sel,hooks[i].hook,hooks[i].original);
    }
}
