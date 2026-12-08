// Post-native editor layout, limited to the two page-style content owners.
#import "C18EditHandleMath.h"
static char c18EditHandlePositionKey;
@interface C18EditHandlePosition : NSObject
@property(nonatomic,weak) UIView *handle;
@property(nonatomic,weak) UIView *parent;
@property(nonatomic) CGPoint nativeCenter;
@property(nonatomic) CGPoint appliedCenter;
@property(nonatomic) BOOL applied;
- (void)restore;
@end
@implementation C18EditHandlePosition
- (void)restore {
    if (_applied && _handle.superview==_parent &&
        CGPointEqualToPoint(_handle.center,_appliedCenter)) _handle.center=_nativeCenter;
    _applied=NO;
}
- (void)dealloc { [self restore]; }
@end
static NSHashTable<C18EditHandlePosition *> *c18EditHandlePositions;
static BOOL C18EditHandleVisible(UIView *v,UIView *root) {
    if (!C18GlassVisibleInModule(v,root)) return NO;
    for (UIView *p=v;p;p=p.superview) {
        if (p.hidden || p.alpha<=0.01) return NO;
        if (p==root) return YES;
    }
    return NO;
}
static void C18GlassRestoreEditHandle(UIView *module) {
    C18EditHandlePosition *state=objc_getAssociatedObject(module,&c18EditHandlePositionKey);
    [state restore];
}
static void C18GlassRestoreAllEditHandles(void) {
    for (C18EditHandlePosition *state in c18EditHandlePositions.allObjects) [state restore];
}
static void C18GlassAlignEditHandle(UIView *module) {
    if (!NSThread.isMainThread || !C18GlassIs(module,"C18ModuleView")) return;
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    UIView *content=C18FiveObject(module,sel_registerName("contentView"));
    UIView *handle=C18GlassIvar(module,"_resizeHandle");
    UIView *parent=handle.superview;
    C18EditHandlePosition *state=objc_getAssociatedObject(module,&c18EditHandlePositionKey);
    BOOL supported=C18GlassIs(content,"C18NowPlayingView") || C18GlassIs(content,"C18ConnectivityView");
    if (!supported || !C18FiveBool(module,sel_registerName("isEditing")) ||
        !C18GlassIs(handle,"C18ResizeHandle") || !parent || !root ||
        ![module isDescendantOfView:root] || ![content isDescendantOfView:module] ||
        ![parent isDescendantOfView:module] || !C18EditHandleVisible(handle,module) ||
        !CGAffineTransformIsIdentity(handle.transform)) { [state restore];return; }
    CGRect visible=CGRectNull;
    if (C18GlassIs(content,"C18NowPlayingView")) {
        UIView *plate=C18GlassIvar(content,"_material");
        if (C18EditHandleVisible(plate,content) && C18GlassFiniteRect(plate.bounds))
            visible=[parent convertRect:plate.bounds fromView:plate];
    } else {
        // The connectivity page has separate tile plates, not one full-page
        // card. Union ONLY C18Tile paint surfaces, excluding editor and icons.
        for (C18GlassBinding *binding in bindings.allObjects) {
            UIView *plate=binding.anchor;
            if (![plate isDescendantOfView:content] || !C18EditHandleVisible(plate,content)) continue;
            UIView *owner=plate.superview;
            while (owner && owner!=content && !C18GlassIs(owner,"C18Tile")) owner=owner.superview;
            if (!C18GlassIs(owner,"C18Tile") || plate!=C18GlassIvar(owner,"_material") ||
                !C18GlassFiniteRect(plate.bounds)) continue;
            CGRect box=[parent convertRect:plate.bounds fromView:plate];
            if (C18GlassFiniteRect(box)) visible=CGRectIsNull(visible) ? box : CGRectUnion(visible,box);
        }
    }
    CGRect wrapper=[parent convertRect:module.bounds fromView:module];
    if (!C18GlassFiniteRect(visible) || !C18GlassFiniteRect(wrapper)) { [state restore];return; }
    if (state && (state.handle!=handle || state.parent!=parent)) [state restore];
    if (!state) {
        state=[C18EditHandlePosition new];
        objc_setAssociatedObject(module,&c18EditHandlePositionKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!c18EditHandlePositions) c18EditHandlePositions=[NSHashTable weakObjectsHashTable];
        [c18EditHandlePositions addObject:state];
    }
    CGPoint native=state.applied && state.handle==handle && state.parent==parent &&
        CGPointEqualToPoint(handle.center,state.appliedCenter) ? state.nativeCenter : handle.center;
    double x,y;
    if (!C18EditHandleCenter(native.x,native.y,CGRectGetMaxX(wrapper),CGRectGetMaxY(wrapper),
                            CGRectGetMaxX(visible),CGRectGetMaxY(visible),&x,&y)) { [state restore];return; }
    state.handle=handle;state.parent=parent;state.nativeCenter=native;
    state.appliedCenter=CGPointMake(x,y);state.applied=YES;
    if (!CGPointEqualToPoint(handle.center,state.appliedCenter)) handle.center=state.appliedCenter;
}
