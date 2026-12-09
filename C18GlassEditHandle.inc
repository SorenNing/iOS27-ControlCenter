// Native editor handle position preserved verbatim: never override
// ControlCenter18's C18ResizeHandle frameForModuleBounds:cornerRadius: center.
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
static void C18GlassRestoreEditHandle(UIView *module) {
    C18EditHandlePosition *state=objc_getAssociatedObject(module,&c18EditHandlePositionKey);
    [state restore];
}
static void C18GlassRestoreAllEditHandles(void) {
    for (C18EditHandlePosition *state in c18EditHandlePositions.allObjects) [state restore];
}
static void C18GlassAlignEditHandle(UIView *module) {
    if (!NSThread.isMainThread || !C18GlassIs(module,"C18ModuleView")) return;
    // Keep ControlCenter18's original native C18ResizeHandle center untouched.
    C18GlassRestoreEditHandle(module);
}
