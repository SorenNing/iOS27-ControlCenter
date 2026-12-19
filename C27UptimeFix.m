#import "C27Five.h"
#import "C27HookRuntime.h"
#import <math.h>
#import <string.h>
extern void MSHookMessageEx(Class,SEL,IMP,IMP *);
static char kC27UptimeState;
static BOOL gUptimeInstalled;
static NSHashTable *gUptimeControllers;
static void (*oUptimeLoad)(id,SEL),(*oUptimeLayout)(id,SEL),(*oUptimeRemove)(id,SEL);
static void (*oUptimeAdd)(id,SEL),(*oUptimeText)(id,SEL);
static Class gUptimeButtonClass,gUptimeContentClass;
static id C27UptimeIvar(id object,const char *name) {
    Ivar ivar=object?class_getInstanceVariable(object_getClass(object),name):NULL;
    return ivar && C27HookTypeMatches(ivar_getTypeEncoding(ivar),"@")?object_getIvar(object,ivar):nil;
}
@interface C27UptimeState:NSObject
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic,weak) UIViewController *controller;
@end
@implementation C27UptimeState
- (void)dealloc {[_timer invalidate];}
@end
static void C27UptimeUpdate(id object) {
    if (!NSThread.isMainThread || ![object isKindOfClass:gUptimeButtonClass]) return;
    static SEL selLabel, selSetText;
    static dispatch_once_t selOnce;
    dispatch_once(&selOnce, ^{
        selLabel = sel_registerName("uptimeLabel");
        selSetText = sel_registerName("setUptimeText");
    });
    UIViewController *controller=object;UIView *view=controller.viewIfLoaded;
    UILabel *label=C27FiveObject(object,selLabel);
    if (!view || ![label isKindOfClass:UILabel.class]) return;
    // The old controller positions its fixed-width label before its parent
    // receives real bounds. Use the current local bounds, never view.center.
    CGRect frame=CGRectInset(view.bounds,6,0);
    if (frame.size.width<0) frame.size.width=0;
    if (!CGRectEqualToRect(label.frame,frame)) label.frame=frame;
    if (label.autoresizingMask!=(UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight))
        label.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    // Use the module's formatter verbatim: keep newlines, spaces and units.
    // Only remove a leading heart and its optional variation selector/space.
    if (oUptimeText) oUptimeText(object,selSetText);
    NSString *text=label.text;
    if ([text hasPrefix:@"❤️"]) text=[text substringFromIndex:@"❤️".length];
    else if ([text hasPrefix:@"❤"]) text=[text substringFromIndex:@"❤".length];
    if (text!=label.text) {
        while ([text hasPrefix:@" "]) text=[text substringFromIndex:1];
        if (![text isEqualToString:label.text]) label.text=text;
    }
}
static void C27UptimeStop(id object) {
    C27UptimeState *state=objc_getAssociatedObject(object,&kC27UptimeState);
    [state.timer invalidate];state.timer=nil;
    // Also retires the timer that a naturally loaded old module may already
    // have created before this metadata hook was registered.
    if (oUptimeRemove) oUptimeRemove(object,sel_registerName("removeTimer"));
}
static void C27UptimeAdd(id object,SEL cmd) {
    (void)cmd;if (!NSThread.isMainThread) return;
    if (!gUptimeControllers) gUptimeControllers=[NSHashTable weakObjectsHashTable];
    [gUptimeControllers addObject:object];
    C27UptimeStop(object);C27UptimeUpdate(object);
    if (!C27FiveIsPresented()) return;
    C27UptimeState *state=objc_getAssociatedObject(object,&kC27UptimeState);
    if (!state) {state=[C27UptimeState new];state.controller=object;objc_setAssociatedObject(object,&kC27UptimeState,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);}
    __weak UIViewController *weakController=object;
    state.timer=[NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer){
        UIViewController *controller=weakController;
        if (!controller || !C27FiveIsPresented() || !controller.viewIfLoaded.window) {[timer invalidate];return;}
        C27UptimeUpdate(controller);
    }];
    state.timer.tolerance=0.15;
    // Tracking the control-center pull gesture must not pause the first tick.
    [NSRunLoop.mainRunLoop addTimer:state.timer forMode:NSRunLoopCommonModes];
}
static void C27UptimeRemove(id object,SEL cmd) {(void)cmd;if (NSThread.isMainThread) C27UptimeStop(object);}
static void C27UptimeText(id object,SEL cmd) {(void)cmd;C27UptimeUpdate(object);}
static void C27UptimeLoad(id object,SEL cmd) {if (oUptimeLoad) oUptimeLoad(object,cmd);C27UptimeUpdate(object);}
static void C27UptimeLayout(id object,SEL cmd) {if (oUptimeLayout) oUptimeLayout(object,cmd);C27UptimeUpdate(object);}
void C27UptimeFixInstall(void) {
    if (!NSThread.isMainThread || gUptimeInstalled) return;
    Class cls=objc_getClass("UptimeButtonController");const char *path=cls?class_getImageName(cls):NULL;
    if (!path || !strstr(path,"/UptimeModule.bundle/")) return;
    SEL selectors[5]={@selector(viewDidLoad),@selector(viewDidLayoutSubviews),NSSelectorFromString(@"addTimer"),NSSelectorFromString(@"removeTimer"),NSSelectorFromString(@"setUptimeText")};
    for (NSUInteger i=0;i<5;i++) if (!C27HookCanInstall(cls,selectors[i],"v",@[])) return;
    if (!C27HookCanInstall(cls,NSSelectorFromString(@"getDeviceUptime"),"q",@[]) ||
        !C27HookCanInstall(cls,NSSelectorFromString(@"uptimeLabel"),"@",@[])) return;
    gUptimeButtonClass=cls;gUptimeContentClass=objc_getClass("UptimeModuleContentViewController");gUptimeInstalled=YES;
    IMP hooks[5]={(IMP)C27UptimeLoad,(IMP)C27UptimeLayout,(IMP)C27UptimeAdd,(IMP)C27UptimeRemove,(IMP)C27UptimeText};
    IMP *originals[5]={(IMP *)&oUptimeLoad,(IMP *)&oUptimeLayout,(IMP *)&oUptimeAdd,(IMP *)&oUptimeRemove,(IMP *)&oUptimeText};
    for (NSUInteger i=0;i<5;i++) MSHookMessageEx(cls,selectors[i],hooks[i],originals[i]);
}
void C27UptimePrepareModule(UIView *module) {
    if (!NSThread.isMainThread || !gUptimeInstalled) return;
    id content=C27FiveObject(module,NSSelectorFromString(@"contentView"));
    id controller=C27UptimeIvar(content,"_vc");
    if (![controller isKindOfClass:gUptimeContentClass]) return;
    id button=C27UptimeIvar(controller,"_uptimeButton");
    if (![button isKindOfClass:gUptimeButtonClass]) return;
    if (!gUptimeControllers) gUptimeControllers=[NSHashTable weakObjectsHashTable];
    [gUptimeControllers addObject:button];
    // Adoption also handles a controller whose original wrapper has not yet
    // forwarded presentation. Shell retirement always stops every adopted timer.
    C27UptimeState *state=objc_getAssociatedObject(button,&kC27UptimeState);
    if (C27FiveIsPresented() && !state.timer) C27UptimeAdd(button,NSSelectorFromString(@"addTimer"));
    else if (!C27FiveIsPresented()) C27UptimeStop(button);
    C27UptimeUpdate(button);
}
void C27UptimeSetPresented(BOOL presented) {
    if (!NSThread.isMainThread || !gUptimeInstalled) return;
    for (id button in gUptimeControllers.allObjects) {
        C27UptimeState *state=objc_getAssociatedObject(button,&kC27UptimeState);
        if (presented && !state.timer) C27UptimeAdd(button,NSSelectorFromString(@"addTimer"));
        else if (!presented) C27UptimeStop(button);
    }
}
