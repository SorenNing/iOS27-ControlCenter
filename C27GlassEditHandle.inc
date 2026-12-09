// Native editor handle position preserved verbatim: never override
// ControlCenter27's C27ResizeHandle frameForModuleBounds:cornerRadius: center.
#import "C27EditHandleMath.h"
static char c27EditHandlePositionKey;
@interface C27EditHandlePosition : NSObject
@property(nonatomic,weak) UIView *handle;
@property(nonatomic,weak) UIView *parent;
@property(nonatomic) CGPoint nativeCenter;
@property(nonatomic) CGPoint appliedCenter;
@property(nonatomic) BOOL applied;
- (void)restore;
@end
@implementation C27EditHandlePosition
- (void)restore {
    if (_applied && _handle.superview==_parent &&
        CGPointEqualToPoint(_handle.center,_appliedCenter)) _handle.center=_nativeCenter;
    _applied=NO;
}
- (void)dealloc { [self restore]; }
@end
static NSHashTable<C27EditHandlePosition *> *c27EditHandlePositions;
static void C27GlassRestoreEditHandle(UIView *module) {
    C27EditHandlePosition *state=objc_getAssociatedObject(module,&c27EditHandlePositionKey);
    [state restore];
}
static void C27GlassRestoreAllEditHandles(void) {
    for (C27EditHandlePosition *state in c27EditHandlePositions.allObjects) [state restore];
}
static void C27GlassAlignEditHandle(UIView *module) {
    if (!NSThread.isMainThread || !C27GlassIs(module,"C27ModuleView")) return;
    // Keep ControlCenter27's original native C27ResizeHandle center untouched.
    C27GlassRestoreEditHandle(module);
}
