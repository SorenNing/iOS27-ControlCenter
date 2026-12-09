#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <notify.h>

FOUNDATION_EXPORT NSString * const C27FiveDomain;
FOUNDATION_EXPORT const char * const C27FiveReload;
FOUNDATION_EXPORT NSString *C27FiveBuiltinID(NSInteger item);
FOUNDATION_EXPORT NSInteger C27FiveBuiltinIndex(NSString *identifier);
FOUNDATION_EXPORT NSString *C27FiveModuleID(NSString *identifier);
FOUNDATION_EXPORT NSArray<NSString *> *C27FiveDefaultSlots(void);
FOUNDATION_EXPORT BOOL C27FiveRead(NSInteger *mode, NSArray<NSString *> **slots);
FOUNDATION_EXPORT BOOL C27FiveWrite(NSInteger mode, NSArray<NSString *> *slots);
FOUNDATION_EXPORT BOOL C27FiveExcluded(NSString *identifier, NSString *principal);
FOUNDATION_EXPORT NSArray<NSDictionary *> *C27FiveCatalog(void);
FOUNDATION_EXPORT NSDictionary *C27FiveEntry(NSString *slotID);
FOUNDATION_EXPORT id C27FiveGet(id object, NSString *key);
FOUNDATION_EXPORT id C27FiveObject(id object, SEL selector);
FOUNDATION_EXPORT BOOL C27FiveBool(id object, SEL selector);
FOUNDATION_EXPORT void C27FiveVoid(id object, SEL selector);
FOUNDATION_EXPORT void C27FiveSetInteger(id object, SEL selector, NSInteger value);
FOUNDATION_EXPORT void C27FiveInstallEditor(void);
FOUNDATION_EXPORT void C27FiveInstallModuleHooks(void);
FOUNDATION_EXPORT void C27FiveModulesSetPresented(BOOL presented);
// Only a real Shell presentation supplies this weak, non-creating reference.
FOUNDATION_EXPORT BOOL C27FiveIsPresented(void);
FOUNDATION_EXPORT BOOL C27FiveIsPreparing(void);
FOUNDATION_EXPORT id C27FiveLiveShell(void);
FOUNDATION_EXPORT NSUInteger C27FivePresentationGeneration(void);
FOUNDATION_EXPORT void C27DataSwitchActivate(void);
FOUNDATION_EXPORT UIView *C27FiveNativeMaterial(NSString *recipe);
FOUNDATION_EXPORT void C27FiveResolveCarrierNames(id client, void (^completion)(NSDictionary<NSNumber *,NSString *> *names));

// A real native C27ButtonModuleView owns its own module, controller, state and targets.
@interface C27FiveModuleHost : UIView
@property(nonatomic,copy,readonly) NSString *slotID;
@property(nonatomic,copy,readonly) NSString *failure;
@property(nonatomic,strong,readonly) UIView *nativeHost;
@property(nonatomic,weak) UIView *owner;
- (instancetype)initWithSlotID:(NSString *)slotID owner:(UIView *)owner;
- (void)refresh;
- (void)openNativePanel;
- (void)close;
- (id)c27ModuleInstance;
@end

FOUNDATION_EXPORT void C27DataSwitchOpenForHost(C27FiveModuleHost *host);
FOUNDATION_EXPORT void C27DataSwitchInstallGestures(C27FiveModuleHost *host);
FOUNDATION_EXPORT void C27DataSwitchRegisterHost(id module, C27FiveModuleHost *host);
FOUNDATION_EXPORT void C27NativeLayoutRestoreInstall(void);
