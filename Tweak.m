#import "C27Five.h"
#import "C27ConnectivityModel.h"
#import "C27PressDriver.h"
#import "C27Localization.h"
#import "C27HookRuntime.h"
#import "C27GlassHost.h"
#import "C27Symbols27.h"
#import "C27IOS27Experience.h"
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#include <limits.h>
#include <stdlib.h>
#import <string.h>

extern void MSHookMessageEx(Class,SEL,IMP,IMP *);
static char kC27State, kC27ButtonMirror;
static NSHashTable<UIView *> *gViews;
static NSInteger gMode;
static NSArray<NSString *> *gSlots;
static BOOL gConfigLoaded, gInstalled, gShellLayoutInstalled, gShellPresentInstalled, gShellDismissInstalled;
static int gInstallAttempts;
static BOOL gInstallRetryScheduled;
static char kC27Applying;
static __weak id gC27LiveShell;
static BOOL gC27Presenting, gC27Presented, gC27DidPresentInFlight;
static NSUInteger gC27PreparingDepth;
static BOOL gShellBatchInstalled, gShellReloadInstalled;
static NSUInteger gC27PresentationGeneration;
BOOL C27FiveIsPresented(void) { return NSThread.isMainThread && (gC27Presenting || gC27Presented) && gC27LiveShell!=nil; }
BOOL C27FiveIsPreparing(void) { return C27FiveIsPresented() && gMode==5 && gC27PreparingDepth>0; }
id C27FiveLiveShell(void) { return C27FiveIsPresented() ? gC27LiveShell : nil; }
NSUInteger C27FivePresentationGeneration(void) { return C27FiveIsPresented() ? gC27PresentationGeneration : 0; }
static NSUInteger gDepth;
static int gReloadToken;
static void C27ReloadConfig(void);
static void C27InstallButtonMirrors(void);
FOUNDATION_EXPORT void C27PowerMenuInstall(void);
FOUNDATION_EXPORT void C27CellularRateInstall(void);
FOUNDATION_EXPORT void C27UptimeFixInstall(void);
FOUNDATION_EXPORT void C27UptimePrepareModule(UIView *module);
FOUNDATION_EXPORT void C27UptimeSetPresented(BOOL presented);
static void C27ApplyAll(void);
static void C27PrepareShell(id shell);
static BOOL C27ShellSessionMatches(id shell,NSUInteger generation);
static void C27InvalidateShell(id shell,NSUInteger generation);
static void (*oShellReload)(id,SEL);
static void (*oShellBatch)(id,SEL,id,id);
static void C27InstallViewHooks(void);
static void C27DiscoverViews(void);
static void ApplyVisible(UIView *view);
static void Apply(UIView *view);
static void (*oLayout)(id,SEL), (*oRoles)(id,SEL), (*oAlphas)(id,SEL);
static void (*oGrid)(id,SEL,long long), (*oExpanded)(id,SEL,BOOL);
static void (*oWindow)(id,SEL);
static BOOL (*oCanExpand)(id,SEL), (*oShouldExpand)(id,SEL,CGPoint);
static void (*oShellLayout)(id,SEL), (*oShellPresent)(id,SEL), (*oShellDismiss)(id,SEL);

@interface C27FiveState : NSObject <UIGestureRecognizerDelegate,UIContextMenuInteractionDelegate>
@property(nonatomic,strong) NSMutableDictionary<NSString *,C27FiveModuleHost *> *hosts;
@property(nonatomic,strong) NSMutableDictionary<NSNumber *,UIControl *> *buttons;
@property(nonatomic,strong) UIView *compactBar;
@property(nonatomic,strong) UIControl *auxiliary;
@property(nonatomic,weak) UIView *owner;
@property(nonatomic,weak) UIView *registeredModule;
@property(nonatomic) BOOL applied;
- (void)tap:(UIControl *)sender;
- (BOOL)canHold:(UIView *)button;
- (void)openForButton:(UIView *)button;
- (void)expand:(id)sender;
@end
static BOOL C27Signature(id object,SEL sel,const char *ret,NSUInteger arguments) {
    NSMethodSignature *sig=[object methodSignatureForSelector:sel];
    return sig && sig.numberOfArguments==arguments && !strcmp(sig.methodReturnType,ret);
}
static id C27Shell(void) { return C27FiveLiveShell(); }
static BOOL C27Editing(void) { return C27FiveBool(C27Shell(),NSSelectorFromString(@"isEditing")); }
static UIView *C27OuterModule(UIView *view) {
    Class cls=objc_getClass("C27ModuleView");
    for (UIView *p=view.superview;p;p=p.superview) if (cls && [p isKindOfClass:cls]) return p;
    C27FiveState *state=objc_getAssociatedObject(view,&kC27State);
    return state.registeredModule;
}
@implementation C27FiveState
- (instancetype)init { if ((self=[super init])) { _hosts=[NSMutableDictionary dictionary]; _buttons=[NSMutableDictionary dictionary]; } return self; }
- (BOOL)canHold:(UIView *)button {
    if (!gC27Presented || !C27FiveIsPresented() || C27Editing() || !button.window || !button.userInteractionEnabled || !self.applied || C27FiveBool(self.owner,NSSelectorFromString(@"isExpanded"))) return NO;
    NSArray *tiles=C27FiveGet(self.owner,@"_tiles");NSInteger item=button.tag;
    if (![tiles isKindOfClass:NSArray.class] || item<0 || item>=(NSInteger)tiles.count) return NO;
    return C27FiveGet(tiles[item],@"listHandler") || C27FiveGet(tiles[item],@"menuProvider") || item==2 || item==4;
}
- (void)tap:(UIControl *)sender {
    if (!gC27Presented || !C27FiveIsPresented() || C27Editing()) return;
    NSArray *native=C27FiveGet(self.owner,@"_buttons");
    if ([native isKindOfClass:NSArray.class] && sender.tag>=0 && sender.tag<(NSInteger)native.count) {
        SEL action=NSSelectorFromString(@"_itemTapped:");
        if (C27Signature(self.owner,action,"v",3)) ((void(*)(id,SEL,id))objc_msgSend)(self.owner,action,native[sender.tag]);
    }
}
- (void)openForButton:(UIView *)button {
    if (![self canHold:button]) return;
    NSInteger item=button.tag;NSArray *tiles=C27FiveGet(self.owner,@"_tiles");id tile=tiles[item];
    id list=C27FiveGet(tile,@"listHandler");if (list) { ((void(^)(void))list)();return; }
    if (item==2 || item==4) {
        SEL sel=NSSelectorFromString(@"_presentListForItem:");NSMethodSignature *sig=[self.owner methodSignatureForSelector:sel];
        if (sig.numberOfArguments==3 && sig.methodReturnType[0]=='v' && [sig getArgumentTypeAtIndex:2][0]=='q')
            ((void(*)(id,SEL,long long))objc_msgSend)(self.owner,sel,item);
        return;
    }
    id provider=C27FiveGet(tile,@"menuProvider");if (!provider) return;
    C27PressPresentMenu(button,^UIContextMenuConfiguration *(UIContextMenuInteraction *interaction,CGPoint point){
        (void)interaction;(void)point;
        return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested){
            (void)suggested;id menu=((id(^)(void))provider)();return [menu isKindOfClass:UIMenu.class]?menu:nil;
        }];
    });
}
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)location {
    (void)location; if (C27Editing() || !self.applied) return nil;
    NSInteger item=interaction.view.tag; NSArray *tiles=C27FiveGet(self.owner,@"_tiles");
    if (![tiles isKindOfClass:NSArray.class] || item<0 || item>=(NSInteger)tiles.count) return nil;
    id provider=C27FiveGet(tiles[item],@"menuProvider"); if (!provider) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested){
        (void)suggested; id menu=((id(^)(void))provider)(); return [menu isKindOfClass:UIMenu.class]?menu:nil;
    }];
}
- (void)expand:(id)sender {
    (void)sender; if (C27Editing()) return;
    UIView *module=C27OuterModule(self.owner); id shell=C27Shell(); SEL sel=NSSelectorFromString(@"expandModuleView:");
    if (module && C27Signature(shell,sel,"v",3)) ((void(*)(id,SEL,id))objc_msgSend)(shell,sel,module);
}
@end
static C27FiveState *State(UIView *view, BOOL create) {
    C27FiveState *state=objc_getAssociatedObject(view,&kC27State);
    if (!state && create) { state=[C27FiveState new]; state.owner=view; state.registeredModule=C27OuterModule(view); objc_setAssociatedObject(view,&kC27State,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    return state;
}
static BOOL Parts(id view, NSArray **buttons, NSArray **tiles, UIView **cluster) {
    id b=C27FiveGet(view,@"_buttons"), t=C27FiveGet(view,@"_tiles"), c=C27FiveGet(view,@"_cluster");
    if (![b isKindOfClass:NSArray.class] || [b count]!=7 || ![t isKindOfClass:NSArray.class] || [t count]!=7 || ![c isKindOfClass:UIView.class]) return NO;
    for (NSInteger i=0;i<7;i++) if (![b[i] isKindOfClass:UIControl.class] || [b[i] tag]!=i || ![t[i] isKindOfClass:UIView.class]) return NO;
    if (buttons) *buttons=b; if (tiles) *tiles=t; if (cluster) *cluster=c; return YES;
}
static BOOL C27Managed(UIView *view) {
    id live=C27FiveObject(C27Shell(),NSSelectorFromString(@"moduleViews")); UIView *module=C27OuterModule(view);
    return module && [live isKindOfClass:NSArray.class] && [live containsObject:module] && Parts(view,NULL,NULL,NULL);
}
static CGSize C27CompactSize(UIView *view) {
    UIView *module=C27OuterModule(view); C27Position positions[7];
    CGSize size=module.bounds.size;
    if (C27CalculatePositions((int)gMode,size.width,size.height,positions)>0) return size;
    return view.bounds.size;
}
static BOOL Eligible(UIView *view) {
    C27Position p[7]; CGSize size=C27CompactSize(view);
    return (gC27Presented || C27FiveIsPreparing()) && C27FiveIsPresented() && (view.window || C27FiveIsPreparing()) && gMode && C27Managed(view) && !C27FiveBool(view,NSSelectorFromString(@"isExpanded")) &&
        !C27FiveBool(view,NSSelectorFromString(@"isImplicitlyExpanded")) &&
        C27CalculatePositions((int)gMode,size.width,size.height,p)>0;
}
static void Restore(UIView *view, BOOL removeHosts) {
    UIView *cluster=C27FiveGet(view,@"_cluster"); if ([cluster isKindOfClass:UIView.class]) cluster.hidden=NO;
    C27FiveState *state=State(view,NO); if (!state) return;
    state.applied=NO; state.compactBar.hidden=YES;
    for (UIControl *button in state.buttons.allValues) C27PressUpdate(button,NO);
    for (C27FiveModuleHost *host in state.hosts.allValues) host.hidden=YES;
    if (removeHosts) { for (C27FiveModuleHost *host in state.hosts.allValues) [host close]; [state.hosts removeAllObjects]; }
}
static void C27ReloadConfig(void) {
    NSArray *slots=nil; NSInteger mode=0;
    C27FiveRead(&mode,&slots); gMode=mode; gSlots=[slots copy] ?: C27FiveDefaultSlots(); gConfigLoaded=YES;
}
static void LoadConfig(void) { C27ReloadConfig(); }
static void C27SetObject(id object,NSString *name,id value) {
    SEL sel=NSSelectorFromString(name); NSMethodSignature *sig=[object methodSignatureForSelector:sel];
    if (sig.numberOfArguments==3 && sig.methodReturnType[0]=='v' && [sig getArgumentTypeAtIndex:2][0]=='@')
        ((void(*)(id,SEL,id))objc_msgSend)(object,sel,value);
}
static void C27SyncButton(UIControl *button,UIControl *source,BOOL primary) {
    id image=C27FiveObject(source,NSSelectorFromString(@"glyphImage"));
    if ([image isKindOfClass:UIImage.class]) C27SetObject(button,@"setGlyphImage:",image);
    C27SetObject(button,@"setHighlightColor:",C27FiveObject(source,NSSelectorFromString(@"highlightColor")));
    button.selected=source.selected; button.enabled=source.enabled;
    button.accessibilityLabel=source.accessibilityLabel; button.accessibilityValue=source.accessibilityValue;
    double scale=(source.tag==3?1.25:1.0)*(primary?1.0:0.45);
    SEL sel=NSSelectorFromString(@"setGlyphScale:"); NSMethodSignature *sig=[button methodSignatureForSelector:sel];
    if (sig.numberOfArguments==3 && [sig getArgumentTypeAtIndex:2][0]=='d') ((void(*)(id,SEL,double))objc_msgSend)(button,sel,scale);
}
static void Apply(UIView *view) {
    if ((!gC27Presented && !C27FiveIsPreparing()) || !C27FiveIsPresented() || (!view.window && !C27FiveIsPreparing()) || [objc_getAssociatedObject(view,&kC27Applying) boolValue]) return;
    objc_setAssociatedObject(view,&kC27Applying,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try { ApplyVisible(view); } @finally { objc_setAssociatedObject(view,&kC27Applying,nil,OBJC_ASSOCIATION_ASSIGN); }
}
static void ApplyVisible(UIView *view) {
    if (!gConfigLoaded) LoadConfig();
    C27FiveState *existing=State(view,NO);
    BOOL managed=gMode && C27Managed(view);
    if (!managed) { Restore(view,gMode==0); return; }
    UIView *cluster=C27FiveGet(view,@"_cluster");
    // Original compact buttons are never repositioned or restored into a live
    // animation. They continue to own the native expanded-card lifecycle.
    if (!Eligible(view)) {
        BOOL expanded=C27FiveBool(view,NSSelectorFromString(@"isExpanded")) || C27FiveBool(view,NSSelectorFromString(@"isImplicitlyExpanded"));
        if (!expanded) { Restore(view,NO); return; }
        cluster.hidden=existing.compactBar!=nil;
        existing.applied=NO;
        for (UIControl *button in existing.buttons.allValues) C27PressUpdate(button,NO);
        existing.compactBar.alpha=cluster.alpha; existing.compactBar.userInteractionEnabled=NO; return;
    }
    cluster.hidden=YES;
    NSArray *buttons; if (!Parts(view,&buttons,NULL,NULL)) return;
    C27FiveState *state=State(view,YES);
    if (!state.compactBar) {
        state.compactBar=[[UIView alloc] initWithFrame:view.bounds]; state.compactBar.backgroundColor=UIColor.clearColor;
        state.compactBar.clipsToBounds=NO; [view addSubview:state.compactBar];
        state.auxiliary=[[UIControl alloc] initWithFrame:CGRectZero]; state.auxiliary.accessibilityLabel=@"展开连接面板";
        [state.auxiliary addTarget:state action:@selector(expand:) forControlEvents:UIControlEventTouchUpInside]; [state.compactBar addSubview:state.auxiliary];
    }
    state.applied=YES; state.compactBar.hidden=NO; state.compactBar.alpha=cluster.alpha;
    state.compactBar.userInteractionEnabled=!C27Editing();
    // Bounds are computed once for the compact representation; native expanded
    // geometry cannot overwrite these button frames during collapse.
    CGSize compactSize=C27CompactSize(view);
    state.compactBar.frame=(CGRect){CGPointZero,compactSize};
    C27Position p[7]; int count=C27CalculatePositions((int)gMode,compactSize.width,compactSize.height,p);
    NSMutableArray<NSString *> *items=[[gSlots subarrayWithRange:NSMakeRange(0,gMode)] mutableCopy];
    if (gMode==4) for (NSInteger i=0;i<7 && items.count<7;i++) { NSString *s=C27FiveBuiltinID(i); if (![items containsObject:s]) [items addObject:s]; }
    NSSet *wanted=[NSSet setWithArray:items];
    for (NSString *key in state.hosts.allKeys) if (![wanted containsObject:key]) { [state.hosts[key] close]; [state.hosts removeObjectForKey:key]; }
    NSMutableSet *usedBuiltins=[NSMutableSet set];
    for (NSString *slot in items) { NSInteger index=C27FiveBuiltinIndex(slot);if (index!=NSNotFound) [usedBuiltins addObject:@(index)]; }
    for (NSNumber *index in state.buttons) if (![usedBuiltins containsObject:index]) {
        UIControl *unused=state.buttons[index];if (!unused.hidden) unused.hidden=YES;C27PressUpdate(unused,NO);
    }
    // Do not briefly hide/re-show controls that remain in the current layout:
    // changing hidden during a stationary touch cancels its gesture tracking.
    CGRect auxiliary=CGRectNull;
    for (int i=0;i<count;i++) {
        NSString *slot=items[i]; NSInteger item=C27FiveBuiltinIndex(slot); UIView *v=nil;
        if (item!=NSNotFound) {
            UIControl *button=state.buttons[@(item)];
            if (!button) {
                Class cls=objc_getClass("C27RoundButton"); if (!cls || ![cls isSubclassOfClass:UIControl.class]) continue;
                button=[(UIControl *)[cls alloc] initWithFrame:CGRectZero]; button.tag=item;
                [button addTarget:state action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
                // Long-press is installed below only for a primary custom slot.
                // Auxiliary three-icon region retains its existing whole-area tap.
                state.buttons[@(item)]=button; [state.compactBar addSubview:button];
            }
            NSHashTable *mirror=objc_getAssociatedObject(buttons[item],&kC27ButtonMirror);
            if (!mirror) { mirror=[NSHashTable weakObjectsHashTable]; objc_setAssociatedObject(buttons[item],&kC27ButtonMirror,mirror,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            [mirror addObject:button];
            C27SyncButton(button,buttons[item],p[i].primary); v=button;
        } else {
            C27FiveModuleHost *host=state.hosts[slot];
            if (!host) { host=[[C27FiveModuleHost alloc] initWithSlotID:slot owner:view]; state.hosts[slot]=host; [state.compactBar addSubview:host]; }
            v=host;
        }
        if (p[i].primary) {
            CGRect frame=CGRectMake(p[i].x,p[i].y,p[i].side,p[i].side);if (!CGRectEqualToRect(v.frame,frame)) v.frame=frame;
            if (v.hidden) v.hidden=NO;if (v.alpha!=1) v.alpha=1;
            BOOL interactive=!C27Editing();if (v.userInteractionEnabled!=interactive) v.userInteractionEnabled=interactive;
            if ([v isKindOfClass:UIControl.class]) {
                __weak C27FiveState *weakState=state;__weak UIView *weakButton=v;
                C27PressAttach(v,^BOOL{ return [weakState canHold:weakButton]; },^{ [weakState openForButton:weakButton]; });
                C27PressUpdate(v,interactive);
            }
        } else {
            // Keep the auxiliary icons' geometry, disabled individual touches
            // and their single whole-area expand control exactly as before.
            v.frame=CGRectMake(p[i].x,p[i].y,p[i].side,p[i].side);v.hidden=NO;v.alpha=1;v.userInteractionEnabled=NO;
            if ([v isKindOfClass:UIControl.class]) C27PressUpdate(v,NO);
        }
        [v setNeedsLayout];
        if (!p[i].primary) auxiliary=CGRectIsNull(auxiliary)?v.frame:CGRectUnion(auxiliary,v.frame);
        if ([v isKindOfClass:C27FiveModuleHost.class]) [(C27FiveModuleHost *)v refresh];
    }
    state.auxiliary.hidden=gMode!=4 || CGRectIsNull(auxiliary);
    if (!state.auxiliary.hidden) { state.auxiliary.frame=CGRectInset(auxiliary,-2,-2); [state.compactBar bringSubviewToFront:state.auxiliary]; }
}
static void (*oButtonImage)(id,SEL,id), (*oButtonColor)(id,SEL,id);
static void (*oButtonSelected)(id,SEL,BOOL), (*oButtonEnabled)(id,SEL,BOOL);
static void C27ButtonImage(id self,SEL cmd,id value) {
    if (oButtonImage) oButtonImage(self,cmd,value);
    NSHashTable *refs=objc_getAssociatedObject(self,&kC27ButtonMirror);
    for (UIControl *target in refs.allObjects) C27SetObject(target,@"setGlyphImage:",value);
}
static void C27ButtonColor(id self,SEL cmd,id value) {
    if (oButtonColor) oButtonColor(self,cmd,value);
    NSHashTable *refs=objc_getAssociatedObject(self,&kC27ButtonMirror);
    for (UIControl *target in refs.allObjects) C27SetObject(target,@"setHighlightColor:",value);
}
static void C27ButtonSelected(id self,SEL cmd,BOOL value) {
    if (oButtonSelected) oButtonSelected(self,cmd,value);
    NSHashTable *refs=objc_getAssociatedObject(self,&kC27ButtonMirror);
    for (UIControl *target in refs.allObjects) target.selected=value;
}
static void C27ButtonEnabled(id self,SEL cmd,BOOL value) {
    if (oButtonEnabled) oButtonEnabled(self,cmd,value);
    NSHashTable *refs=objc_getAssociatedObject(self,&kC27ButtonMirror);
    for (UIControl *target in refs.allObjects) target.enabled=value;
}
static void C27InstallButtonMirrors(void) {
    Class cls=objc_getClass("C27RoundButton"); if (!cls) return;
    static BOOL done[4];
    SEL selectors[4]={NSSelectorFromString(@"setGlyphImage:"),NSSelectorFromString(@"setHighlightColor:"),@selector(setSelected:),@selector(setEnabled:)};
    IMP replacements[4]={(IMP)C27ButtonImage,(IMP)C27ButtonColor,(IMP)C27ButtonSelected,(IMP)C27ButtonEnabled};
    IMP *originals[4]={(IMP *)&oButtonImage,(IMP *)&oButtonColor,(IMP *)&oButtonSelected,(IMP *)&oButtonEnabled};
    for (NSUInteger i=0;i<4;i++) if (!done[i]) {
        Method m=class_getInstanceMethod(cls,selectors[i]); if (!m || method_getNumberOfArguments(m)!=3) continue;
        char *ret=method_copyReturnType(m), *arg=method_copyArgumentType(m,2);
        BOOL valid=ret && !strcmp(ret,"v") && arg && (i<2?arg[0]=='@':(!strcmp(arg,"B")||!strcmp(arg,"c")));
        free(ret); free(arg); if (!valid) continue;
        done[i]=YES; MSHookMessageEx(cls,selectors[i],replacements[i],originals[i]);
    }
}
static void C27DiscoverViews(void) {
    if ((!gC27Presented && !C27FiveIsPreparing()) || !C27FiveIsPresented() || !gInstalled || !gViews) return;
    id shell=C27FiveLiveShell();
    id live=C27FiveObject(shell,NSSelectorFromString(@"moduleViews"));
    Class cls=objc_getClass("C27ConnectivityView");
    if (![live isKindOfClass:NSArray.class] || !cls) return;
    C27UptimeFixInstall();
    for (id module in [(NSArray *)live copy]) {
        if ([module isKindOfClass:UIView.class]) C27UptimePrepareModule(module);
        id content=C27FiveObject(module,NSSelectorFromString(@"contentView"));
        if ([content isKindOfClass:cls]) [gViews addObject:content];
    }
}
static void C27ApplyAll(void) {
    static BOOL applying=NO;
    if ((!gC27Presented && !C27FiveIsPreparing()) || !C27FiveIsPresented() || !gInstalled || applying) return;
    applying=YES;
    @try {
        C27DiscoverViews();
        for (UIView *v in gViews.allObjects) {
            Apply(v);
        }
    } @finally { applying=NO; }
}
static void C27BeforeNative(id self) {
    gDepth++;
    if ((gC27Presented || C27FiveIsPreparing()) && C27FiveIsPresented() && ([(UIView *)self window] || C27FiveIsPreparing()) && gMode && C27Managed(self)) { UIView *cluster=C27FiveGet(self,@"_cluster"); cluster.hidden=YES; }
}
static void C27AfterNative(id self) {
    if (gDepth) gDepth--;
    if (gDepth==0) Apply(self);
}
static void C27LayoutHook(id self, SEL cmd) {
    C27BeforeNative(self);
    @try { if (oLayout) oLayout(self,cmd); }
    @finally { C27AfterNative(self); }
    if (gViews) [gViews addObject:self];
}
static void C27RolesHook(id self, SEL cmd) { C27BeforeNative(self); @try { if (oRoles) oRoles(self,cmd); } @finally { C27AfterNative(self); } }
static void C27AlphasHook(id self, SEL cmd) { C27BeforeNative(self); @try { if (oAlphas) oAlphas(self,cmd); } @finally { C27AfterNative(self); } }
static void C27GridHook(id self, SEL cmd, long long size) { C27BeforeNative(self); @try { if (oGrid) oGrid(self,cmd,size); } @finally { C27AfterNative(self); } }
static void C27ExpandedHook(id self, SEL cmd, BOOL value) { C27BeforeNative(self); @try { if (oExpanded) oExpanded(self,cmd,value); } @finally { C27AfterNative(self); } }
static void C27WindowHook(id self, SEL cmd) {
    C27BeforeNative(self); @try { if (oWindow) oWindow(self,cmd); } @finally { C27AfterNative(self); }
    if (gViews) [gViews addObject:self];
    // Native layout/window callbacks apply only inside a live presentation.
}
static BOOL C27CanExpandHook(id self, SEL cmd) { if (gMode==5 && Eligible(self)) return NO; return oCanExpand ? oCanExpand(self,cmd) : NO; }
static BOOL C27ShouldExpandHook(id self, SEL cmd, CGPoint point) {
    if (Eligible(self)) {
        if (C27Editing() || gMode==5) return NO;
        C27FiveState *state=State(self,NO);
        return state && !state.auxiliary.hidden && CGRectContainsPoint(state.auxiliary.frame,point);
    }
    return oShouldExpand ? oShouldExpand(self,cmd,point) : NO;
}
// The real native animation entry, not the post-animation didPresent
// notification, owns cold first-frame preparation. All work remains on the
// actual Shell supplied by a user-driven batch; no +shared/startup graph load.
static BOOL C27ShellSessionMatches(id shell,NSUInteger generation) {
    return shell==gC27LiveShell && generation==gC27PresentationGeneration;
}
static void C27InvalidateShell(id shell,NSUInteger generation) {
    if (!C27ShellSessionMatches(shell,generation)) return;
    gC27PresentationGeneration++;gC27Presenting=NO;gC27Presented=NO;
    gC27DidPresentInFlight=NO;gC27PreparingDepth=0;gC27LiveShell=nil;
    C27UptimeSetPresented(NO);
    C27FiveModulesSetPresented(NO);
    C27GlassEndPresentation();
}
static void C27PrepareShell(id shell) {
    if (gMode!=5 || shell!=gC27LiveShell || !C27FiveIsPreparing()) return;
    [CATransaction begin];[CATransaction setDisableActions:YES];
    @try {
        [UIView performWithoutAnimation:^{
            C27ApplyAll();
            for (UIView *view in gViews.allObjects) {
                C27FiveState *state=State(view,NO);
                if (state.applied) [state.compactBar layoutIfNeeded];
            }
        }];
    } @finally {[CATransaction commit];}
}
static void C27ShellReloadHook(id self,SEL cmd) {
    if (oShellReload) oShellReload(self,cmd);
    // Only a natural native reload within the live animation batch. Never
    // initiate reloadModules ourselves (it builds the full native module graph).
    if (C27FiveIsPreparing() && self==gC27LiveShell) C27PrepareShell(self);
}
static BOOL C27PresentationBatch(id batch,id state) {
    if (!NSThread.isMainThread || !batch || !state) return NO;
    SEL selector=NSSelectorFromString(@"type");
    if (!C27HookCanInstall(object_getClass(state),selector,"q",@[]) &&
        !C27HookCanInstall(object_getClass(state),selector,"Q",@[])) return NO;
    // Native addAnimationsToBatch uses type==1 for ensureAppeared/presentation.
    return ((NSUInteger(*)(id,SEL))objc_msgSend)(state,selector)==1;
}
static void C27ShellBatchHook(id self,SEL cmd,id batch,id state) {
    if (!C27PresentationBatch(batch,state)) {if (oShellBatch) oShellBatch(self,cmd,batch,state);return;}
    if (!gConfigLoaded) C27ReloadConfig();
    if (gC27LiveShell!=self || (!gC27Presenting && !gC27Presented)) {
        gC27PresentationGeneration++;gC27PreparingDepth=0;gC27DidPresentInFlight=NO;
    }
    gC27LiveShell=self;gC27Presenting=YES;gC27PreparingDepth++;
    NSUInteger generation=gC27PresentationGeneration;BOOL completed=NO;
    @try {
        if (!gConfigLoaded) C27ReloadConfig();
        // Existing graph is prepared BEFORE native animations/snapshots. If
        // empty, native reloadModules naturally calls our reload/layout hooks.
        C27PrepareShell(self);
        C27GlassRefreshModules(self);
        if (oShellBatch) oShellBatch(self,cmd,batch,state);
        if (C27ShellSessionMatches(self,generation)) C27PrepareShell(self);
        completed=YES;
    } @finally {
        if (C27ShellSessionMatches(self,generation)) {
            if (gC27PreparingDepth) gC27PreparingDepth--;
            if (!completed) C27InvalidateShell(self,generation);
        }
    }
}
static void C27ShellLayoutHook(id self, SEL cmd) {
    if (oShellLayout) oShellLayout(self,cmd);
    if (C27FiveIsPresented()) {
        C27ApplyAll();
        C27GlassRefreshModules(self);
    }
}
static void C27ShellPresentHook(id self, SEL cmd) {
    // An existing Shell, not +shared, is the authority for this lifecycle.
    // Hook registration itself does not create a singleton or module graph.
    if (gC27DidPresentInFlight && gC27LiveShell==self) return;
    if (gC27LiveShell!=self || (!gC27Presenting && !gC27Presented)) {
        gC27PresentationGeneration++;gC27PreparingDepth=0;gC27DidPresentInFlight=NO;
    }
    gC27LiveShell=self;gC27Presenting=YES;gC27Presented=NO;gC27DidPresentInFlight=YES;gC27PreparingDepth++;
    NSUInteger generation=gC27PresentationGeneration;BOOL completed=NO;
    @try {
        C27InstallViewHooks();
        C27ReloadConfig();
        C27InstallButtonMirrors();
        C27FiveInstallModuleHooks();
        C27FiveInstallEditor();
        C27LocalizationInstall();
        [UIView performWithoutAnimation:^{C27PrepareShell(self);}];
        if (oShellPresent) oShellPresent(self,cmd);
        // An original callback can synchronously dismiss or replace this Shell.
        // Never reactivate its retired session after returning from native code.
        if (!C27ShellSessionMatches(self,generation)) return;
        [UIView performWithoutAnimation:^{C27PrepareShell(self);}];
        completed=YES;gC27Presented=YES;
        C27DataSwitchActivate();C27PowerMenuInstall();C27CellularRateInstall();
        C27ApplyAll();
        C27UptimeSetPresented(YES);
        C27FiveModulesSetPresented(YES);
        C27GlassRefreshModules(self);
    } @finally {
        if (C27ShellSessionMatches(self,generation)) {
            gC27Presenting=NO;gC27DidPresentInFlight=NO;
            if (gC27PreparingDepth) gC27PreparingDepth--;
            if (!completed) C27InvalidateShell(self,generation);
        }
    }
}
static void C27ShellDismissHook(id self, SEL cmd) {
    // Retire before calling native cleanup. A reentrant/new presentation, even
    // on the same Shell object, receives a different generation and survives.
    if (self==gC27LiveShell) C27InvalidateShell(self,gC27PresentationGeneration);
    if (oShellDismiss) oShellDismiss(self,cmd);
}
static void C27InstallViewHooks(void) {
    C27GlassInstall();
    C27IOS27ExperienceInstall();
    C27NativeLayoutRestoreInstall();
    C27InstallButtonMirrors();
    C27PowerMenuInstall();
    Class shellClass=objc_getClass("C27Shell");
    if (!gShellBatchInstalled && C27HookCanInstall(shellClass,NSSelectorFromString(@"addAnimationsToBatch:forState:"),"v",@[@"@",@"@"])) {
        gShellBatchInstalled=YES;
        MSHookMessageEx(shellClass,NSSelectorFromString(@"addAnimationsToBatch:forState:"),(IMP)C27ShellBatchHook,(IMP *)&oShellBatch);
    }
    if (!gShellReloadInstalled && C27HookCanInstall(shellClass,NSSelectorFromString(@"reloadModules"),"v",@[])) {
        gShellReloadInstalled=YES;
        MSHookMessageEx(shellClass,NSSelectorFromString(@"reloadModules"),(IMP)C27ShellReloadHook,(IMP *)&oShellReload);
    }
    if (!gShellLayoutInstalled && C27HookCanInstall(shellClass,@selector(layout),"v",@[])) {
        gShellLayoutInstalled=YES;
        MSHookMessageEx(shellClass,@selector(layout),(IMP)C27ShellLayoutHook,(IMP*)&oShellLayout);
    }
    if (!gShellPresentInstalled && C27HookCanInstall(shellClass,@selector(overlayDidPresent),"v",@[])) {
        gShellPresentInstalled=YES;
        MSHookMessageEx(shellClass,@selector(overlayDidPresent),(IMP)C27ShellPresentHook,(IMP*)&oShellPresent);
    }
    if (!gShellDismissInstalled && C27HookCanInstall(shellClass,@selector(overlayDidDismiss),"v",@[])) {
        gShellDismissInstalled=YES;
        MSHookMessageEx(shellClass,@selector(overlayDidDismiss),(IMP)C27ShellDismissHook,(IMP*)&oShellDismiss);
    }
    Class cls=objc_getClass("C27ConnectivityView");
    if (!cls || !gShellLayoutInstalled || !gShellPresentInstalled || !gShellDismissInstalled || !gShellBatchInstalled || !gShellReloadInstalled) {
        if (!gInstallRetryScheduled && gInstallAttempts++<120) {
            gInstallRetryScheduled=YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                gInstallRetryScheduled=NO;
                C27InstallViewHooks();
            });
        }
        if (!cls) return;
    }
    C27FiveInstallModuleHooks();
    C27FiveInstallEditor();
    if (gInstalled) return;
    SEL selectors[8]={@selector(layoutSubviews),@selector(_applyButtonRoles),@selector(_applyLayoutAlphas),@selector(setGridSize:),@selector(setExpanded:),@selector(didMoveToWindow),@selector(canExpand),@selector(shouldExpandOnTouchAtPoint:)};
    for (NSUInteger i=0;i<8;i++) {
        NSArray *args=i==3?@[@"q"]:i==4?@[@"B"]:i==7?@[@"{CGPoint=dd}"]:@[];
        if (!C27HookCanInstall(cls,selectors[i],i>=6?"B":"v",args)) return;
    }
    gInstalled=YES; gViews=[NSHashTable weakObjectsHashTable];
    MSHookMessageEx(cls,@selector(layoutSubviews),(IMP)C27LayoutHook,(IMP*)&oLayout);
    MSHookMessageEx(cls,@selector(_applyButtonRoles),(IMP)C27RolesHook,(IMP*)&oRoles);
    MSHookMessageEx(cls,@selector(_applyLayoutAlphas),(IMP)C27AlphasHook,(IMP*)&oAlphas);
    MSHookMessageEx(cls,@selector(setGridSize:),(IMP)C27GridHook,(IMP*)&oGrid);
    MSHookMessageEx(cls,@selector(setExpanded:),(IMP)C27ExpandedHook,(IMP*)&oExpanded);
    MSHookMessageEx(cls,@selector(didMoveToWindow),(IMP)C27WindowHook,(IMP*)&oWindow);
    MSHookMessageEx(cls,@selector(canExpand),(IMP)C27CanExpandHook,(IMP*)&oCanExpand);
    MSHookMessageEx(cls,@selector(shouldExpandOnTouchAtPoint:),(IMP)C27ShouldExpandHook,(IMP*)&oShouldExpand);
    notify_register_dispatch(C27FiveReload,&gReloadToken,dispatch_get_main_queue(),^(int t){ (void)t;gConfigLoaded=NO;if (C27FiveIsPresented()) {C27ReloadConfig();C27ApplyAll();} });
    // Deliberately no +shared, state reload, discovery or module construction here.
}
FOUNDATION_EXPORT void C27NativeSettingsInitialize(void);
static NSString *C27ResolveAppSupportDir(const void *symbol) {
    NSFileManager *fm = NSFileManager.defaultManager;
    Dl_info info = {0};
    if (symbol && dladdr(symbol, &info) && info.dli_fname) {
        char realBuf[PATH_MAX];
        const char *resolved = realpath(info.dli_fname, realBuf);
        NSMutableArray<NSString *> *imgPaths = [NSMutableArray arrayWithCapacity:2];
        [imgPaths addObject:@(info.dli_fname)];
        if (resolved && strcmp(resolved, info.dli_fname) != 0) {
            [imgPaths addObject:@(resolved)];
        }
        NSArray<NSString *> *markers = @[
            @"/usr/lib/TweakInject/",
            @"/Library/MobileSubstrate/DynamicLibraries/",
            @"/Library/Application Support/ControlCenter27/"
        ];
        for (NSString *path in imgPaths) {
            for (NSString *marker in markers) {
                NSRange r = [path rangeOfString:marker options:NSBackwardsSearch];
                if (r.location != NSNotFound) {
                    NSString *cand = [[path substringToIndex:r.location] stringByAppendingString:@"/Library/Application Support/ControlCenter27"];
                    if ([fm fileExistsAtPath:cand]) return cand;
                }
            }
            NSString *dynDir = [path stringByDeletingLastPathComponent];
            NSString *jbLink = [dynDir stringByAppendingPathComponent:@".jbroot/Library/Application Support/ControlCenter27"];
            if ([fm fileExistsAtPath:jbLink]) return jbLink;
            NSString *jbRoot = [[[dynDir stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
            if (jbRoot.length) {
                NSString *cand = [jbRoot stringByAppendingPathComponent:@"Library/Application Support/ControlCenter27"];
                if ([fm fileExistsAtPath:cand]) return cand;
            }
        }
    }
    typedef const char *(*C27JBRootFn)(const char *);
    C27JBRootFn jbrootFn = (C27JBRootFn)dlsym(RTLD_DEFAULT, "jbroot");
    if (jbrootFn) {
        const char *p = jbrootFn("/Library/Application Support/ControlCenter27");
        if (p && p[0] == '/') {
            NSString *cand = @(p);
            if ([fm fileExistsAtPath:cand]) return cand;
        }
    }
    for (NSString *fallback in @[
        @"/var/jb/Library/Application Support/ControlCenter27",
        @"/Library/Application Support/ControlCenter27"
    ]) {
        if ([fm fileExistsAtPath:fallback]) return fallback;
    }
    return nil;
}
static void C27LoadPlugIn(NSString *pluginsDir, NSString *name) {
    if (!pluginsDir.length || !name.length) return;
    NSString *path = [pluginsDir stringByAppendingPathComponent:name];
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
        if (!dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL)) {
            const char *err = dlerror();
            NSLog(@"[ControlCenter27] dlopen failed for %@: %s", path, err ? err : "unknown");
        }
    }
}
__attribute__((constructor)) static void C27FiveInit(void) {
    @autoreleasepool {
        NSString *bid = NSBundle.mainBundle.bundleIdentifier;
        NSString *appSup = C27ResolveAppSupportDir((const void *)&C27FiveInit);
        NSString *pluginsDir = appSup ? [appSup stringByAppendingPathComponent:@"PlugIns"] : nil;
        if ([bid isEqualToString:@"com.apple.springboard"]) {
            C27LoadPlugIn(pluginsDir, @"ControlCenter27Core.dylib");
            C27LoadPlugIn(pluginsDir, @"ControlCenter27Modules.dylib");
            C27Symbols27Install();
            dispatch_async(dispatch_get_main_queue(),^{ C27InstallViewHooks(); });
        } else if ([bid isEqualToString:@"com.apple.Preferences"]) {
            C27LoadPlugIn(pluginsDir, @"ControlCenter27Settings.dylib");
            C27LoadPlugIn(pluginsDir, @"ControlCenter27Modules.dylib");
            C27NativeSettingsInitialize();
        } else if ([bid isEqualToString:@"ru.yandex.mobile.music"]) {
            C27LoadPlugIn(pluginsDir, @"ControlCenter27Favorite.dylib");
        }
    }
}
