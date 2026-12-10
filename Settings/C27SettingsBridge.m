#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#import <dispatch/dispatch.h>
#import <stdatomic.h>
#import "../C27HookRuntime.h"
#import "C27EnableControl.h"
extern void MSHookMessageEx(Class,SEL,IMP,IMP *);
@interface C27NativeSpecifier : NSObject
+ (id)groupSpecifierWithName:(NSString *)name;
+ (id)preferenceSpecifierNamed:(NSString *)name target:(id)target set:(SEL)set get:(SEL)get detail:(Class)detail cell:(NSInteger)cell edit:(Class)edit;
- (void)setProperty:(id)value forKey:(NSString *)key;
- (id)propertyForKey:(NSString *)key;
- (NSString *)identifier;
- (NSInteger)cellType;
@end
@interface C27NativeListState : NSObject
@property(nonatomic,strong) C27EnableControl *control;
@property(nonatomic,strong) C27NativeSpecifier *group;
@property(nonatomic,strong) C27NativeSpecifier *toggle;
@property(nonatomic,strong) NSArray *published;
@property(nonatomic) BOOL reading;
@end
@implementation C27NativeListState @end
static Class gHostClass,gNativeSubclass,gSpecifierClass,gPSListClass;
static atomic_bool gInstalled,gRecoveryQueued;
static id (*gOriginalInit)(id,SEL);
static void (*gOriginalLoad)(id,SEL);
static char kNativeState;
static void C27NativeInstall(void);
static void C27NativeAdopt(id host);
static void C27NativeRecoverPage(void);
static C27NativeListState *C27NativeState(id host) {
    C27NativeListState *state=objc_getAssociatedObject(host,&kNativeState);
    if(!state){state=[C27NativeListState new];state.control=[C27EnableControl new];objc_setAssociatedObject(host,&kNativeState,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);}
    return state;
}
static IMP C27NativeOriginal(SEL selector){return class_getMethodImplementation(gHostClass,selector);}
static BOOL C27NativePathValid(NSIndexPath *path) {
    return [path isKindOfClass:NSIndexPath.class] && path.length==2 && path.section>=0 && path.row>=0;
}
static id C27NativeLiveSpecifier(id host,NSIndexPath *path) {
    if(!C27NativePathValid(path))return nil;
    SEL lookup=sel_registerName("specifierAtIndexPath:");
    // Preferences owns the section/row map. Never reconstruct it by counting
    // group cells: CCSupport and the original bridge can change that map.
    IMP base=class_getMethodImplementation(gPSListClass,lookup);
    return ((id(*)(id,SEL,id))base)(host,lookup,path);
}
static BOOL C27NativeOwnedSection(id host,NSIndexPath *path) {
    C27NativeListState *state=objc_getAssociatedObject(host,&kNativeState);
    id spec=C27NativeLiveSpecifier(host,path);
    return state && spec && (spec==state.toggle || spec==state.group);
}
static BOOL C27NativeModuleRow(id host,NSIndexPath *path) {
    C27NativeSpecifier *spec=C27NativeLiveSpecifier(host,path);
    if(!spec)return NO;
    C27NativeListState *state=objc_getAssociatedObject(host,&kNativeState);
    if(spec==state.toggle || spec==state.group)return NO;
    // The device's _specifiersForIdentifiers: uses PSCellClassKey and the
    // CCUISettingsListCell class. Plain switches/buttons are not module rows,
    // even when stale _enabledSectionIndex claims their section is enabled.
    id value=[spec propertyForKey:@"cellClass"];
    Class cell=Nil;
    if(object_isClass(value))cell=(Class)value;
    else if([value isKindOfClass:NSString.class])cell=NSClassFromString(value);
    Class moduleCell=objc_getClass("CCUISettingsListCell");
    for(Class cls=cell;cls;cls=class_getSuperclass(cls))if(cls==moduleCell)return YES;
    return NO;
}
static id C27NativeSafeIdentifier(id host,NSIndexPath *path) {
    if(!C27NativeModuleRow(host,path))return nil;
    SEL lookup=sel_registerName("_identifiersInSection:");
    id value=((id(*)(id,SEL,NSUInteger))objc_msgSend)(host,lookup,(NSUInteger)path.section);
    if(![value isKindOfClass:NSArray.class])return nil;
    NSArray *identifiers=[value copy];
    if((NSUInteger)path.row>=identifiers.count)return nil;
    return identifiers[(NSUInteger)path.row];
}
static NSInteger C27NativeCellType(id specifier) {
    Method m=class_getInstanceMethod(object_getClass(specifier),@selector(cellType));
    if(C27HookSignatureMatches(m,"q",@[]))return ((NSInteger(*)(id,SEL))objc_msgSend)(specifier,@selector(cellType));
    if(C27HookSignatureMatches(m,"i",@[]))return ((int(*)(id,SEL))objc_msgSend)(specifier,@selector(cellType));
    return NSNotFound;
}
static Class C27NativeReportedClass(id host,SEL cmd) {
    (void)host;(void)cmd;
    // Preferences derives its plist/localization bundle from [self class].
    // Preserve the system resource identity while retaining the routing isa.
    return gHostClass;
}
static void C27NativeRestoreAccess(NSMutableArray *rows,id host) {
    NSUInteger groupIndex=NSNotFound;
    BOOL hasAccess=NO;
    for(NSUInteger index=0;index<rows.count;index++) {
        C27NativeSpecifier *row=rows[index];
        NSString *identifier=[row identifier];
        if([identifier isEqualToString:@"ALLOWED_WITHIN_APPS"])hasAccess=YES;
        if([identifier isEqualToString:@"C27_ACCESS_GROUP"] ||
           [identifier isEqualToString:@"ALLOWED_WITHIN_APPS_FOOTER"])groupIndex=index;
    }
    if(hasAccess || groupIndex==NSNotFound)return;
    // Retain an existing native switch unchanged. Only repair an empty access
    // group, using Apple's original get/set callbacks, never a private default.
    NSBundle *bundle=[NSBundle bundleForClass:gHostClass];
    NSString *title=[bundle localizedStringForKey:@"ALLOWED_WITHIN_APPS" value:@"App 内访问" table:@"ControlCenterSettings"];
    C27NativeSpecifier *access=[gSpecifierClass preferenceSpecifierNamed:title target:host set:sel_registerName("setAllowedWithinApps:specifier:") get:sel_registerName("allowedWithinApps:") detail:Nil cell:6 edit:Nil];
    if(!access)return;
    [access setProperty:@"ALLOWED_WITHIN_APPS" forKey:@"id"];
    [rows insertObject:access atIndex:groupIndex+1];
}
static id C27NativeSpecifiers(id host,SEL command) {
    C27NativeListState *state=C27NativeState(host);
    if(state.reading){
        if(state.published)return state.published;
        Ivar existing=class_getInstanceVariable(gHostClass,"_specifiers");
        return existing?object_getIvar(host,existing):nil;
    }
    state.reading=YES;
    @try {
        id original=((id(*)(id,SEL))C27NativeOriginal(command))(host,command);
        if(![original isKindOfClass:NSArray.class])return original;
        if(!state.group){
            state.group=[gSpecifierClass groupSpecifierWithName:nil];
            [state.group setProperty:@"打开插件并注销，即可看到新的iOS 27.3液态玻璃控制中心。" forKey:@"footerText"];
            state.toggle=[gSpecifierClass preferenceSpecifierNamed:@"启用插件" target:state.control set:@selector(setEnabled:specifier:) get:@selector(readEnabled:) detail:Nil cell:6 edit:Nil];
            [state.toggle setProperty:@"Enabled" forKey:@"key"];
            [state.toggle setProperty:@"com.ning.ios27.controlcenter27" forKey:@"defaults"];
            [state.toggle setProperty:@YES forKey:@"default"];
            [state.toggle setProperty:@"NingCC27Enable" forKey:@"id"];
        }
        if(!state.group || !state.toggle)return original;
        if(C27NativeCellType(state.group)!=0 || C27NativeCellType(state.toggle)!=6)return original;
        for(id existing in original)if(C27NativeCellType(existing)==NSNotFound)return original;
        NSMutableArray *result=[original isKindOfClass:NSMutableArray.class]?original:[original mutableCopy];
        C27NativeRestoreAccess(result,host);
        BOOL isC27Page=NO;
        for(C27NativeSpecifier *row in result)if([[row identifier] isEqualToString:@"C27_TIP_GROUP"]){isC27Page=YES;break;}
        BOOL hasGroup=[result indexOfObjectIdenticalTo:state.group]!=NSNotFound;
        BOOL hasToggle=[result indexOfObjectIdenticalTo:state.toggle]!=NSNotFound;
        if(!isC27Page && result.count>0 && C27NativeCellType(result[0])==0){
            if(hasGroup)[result removeObjectIdenticalTo:state.group];
            if(!hasToggle)[result insertObject:state.toggle atIndex:1];
        }else{
            if(hasGroup!=hasToggle){[result removeObjectIdenticalTo:state.group];[result removeObjectIdenticalTo:state.toggle];hasGroup=hasToggle=NO;}
            if(!hasToggle){
                [result insertObject:state.toggle atIndex:0];
                [result insertObject:state.group atIndex:0];
            }
        }
        Ivar ivar=class_getInstanceVariable(gHostClass,"_specifiers");
        // Preserve the original mutable array and its native bridge cache marker.
        // Strong state ownership also covers hosts returning an immutable array.
        state.published=result;
        object_setIvar(host,ivar,result);
        return result;
    } @finally {state.reading=NO;}
}
static id C27NativeCell(id host,SEL cmd,UITableView *table,NSIndexPath *path) {
    if(!C27NativeSafeIdentifier(host,path)){
        // CCSupport indexes modules unconditionally after its original cell
        // call. Bypass that chain for ALL native rows, not just our switch.
        IMP base=class_getMethodImplementation(gPSListClass,cmd);
        return ((id(*)(id,SEL,id,id))base)(host,cmd,table,path);
    }
    return ((id(*)(id,SEL,id,id))C27NativeOriginal(cmd))(host,cmd,table,path);
}
static BOOL C27NativeModuleSection(id host,SEL cmd,NSIndexPath *path) {
    if(!C27NativeSafeIdentifier(host,path))return NO;
    return ((BOOL(*)(id,SEL,id))C27NativeOriginal(cmd))(host,cmd,path);
}
static BOOL C27NativeTableBool(id host,SEL cmd,id table,NSIndexPath *path) {
    if(C27NativeOwnedSection(host,path))return NO;
    if(C27NativeSafeIdentifier(host,path))
        return ((BOOL(*)(id,SEL,id,id))C27NativeOriginal(cmd))(host,cmd,table,path);
    // Native non-module rows (App Access, Show Home Controls, Tip, Reset) must
    // never enter UITableView editing mode; PSListController defaults canEdit
    // to YES, which breaks PSSwitchTableCell accessory layout while table.editing=YES.
    if(!sel_isEqual(cmd,sel_registerName("tableView:shouldHighlightRowAtIndexPath:")))return NO;
    Method base=class_getInstanceMethod(gPSListClass,cmd);
    if(base)return ((BOOL(*)(id,SEL,id,id))method_getImplementation(base))(host,cmd,table,path);
    return YES;
}
static NSInteger C27NativeEditingStyle(id host,SEL cmd,id table,NSIndexPath *path) {
    if(!C27NativeSafeIdentifier(host,path))return UITableViewCellEditingStyleNone;
    return ((NSInteger(*)(id,SEL,id,id))C27NativeOriginal(cmd))(host,cmd,table,path);
}
static id C27NativeIdentifier(id host,SEL cmd,NSIndexPath *path) {
    (void)cmd;
    // Never invoke the device's unchecked objectAtIndex: implementation.
    return C27NativeSafeIdentifier(host,path);
}
static void C27NativeSelection(id host,SEL cmd,id table,NSIndexPath *path) {
    if(C27NativeOwnedSection(host,path)){[table deselectRowAtIndexPath:path animated:YES];return;}
    ((void(*)(id,SEL,id,id))C27NativeOriginal(cmd))(host,cmd,table,path);
}
static void C27NativeAdopt(id host) {
    if(!NSThread.isMainThread || !host || object_getClass(host)!=gHostClass)return;
    C27NativeState(host);object_setClass(host,gNativeSubclass);
}
static void C27NativeVisit(UIViewController *host,NSUInteger depth,NSUInteger *remaining) {
    if(!host || depth>16 || !*remaining)return;(*remaining)--;
    if(object_getClass(host)==gHostClass && host.isViewLoaded){
        C27NativeAdopt(host);
        SEL reload=sel_registerName("reloadSpecifiers");
        if(object_getClass(host)==gNativeSubclass && C27HookCanInstall(gNativeSubclass,reload,"v",@[]))
            ((void(*)(id,SEL))objc_msgSend)(host,reload);
    }
    for(UIViewController *child in host.childViewControllers){C27NativeVisit(child,depth+1,remaining);if(!*remaining)return;}
    C27NativeVisit(host.presentedViewController,depth+1,remaining);
}
static void C27NativeRecoverPage(void) {
    if(atomic_exchange(&gRecoveryQueued,true))return;
    dispatch_async(dispatch_get_main_queue(),^{
        C27NativeInstall();
        if(gNativeSubclass){
            NSUInteger remaining=128;
            for(UIScene *scene in UIApplication.sharedApplication.connectedScenes){
                if(![scene isKindOfClass:UIWindowScene.class])continue;
                for(UIWindow *window in ((UIWindowScene *)scene).windows){
                    if(!window.hidden)C27NativeVisit(window.rootViewController,0,&remaining);
                    if(!remaining)break;
                }
                if(!remaining)break;
            }
        }
        atomic_store(&gRecoveryQueued,false);
    });
}
static id C27NativeInit(id host,SEL cmd){id result=gOriginalInit(host,cmd);C27NativeAdopt(result);return result;}
static void C27NativeLoad(id host,SEL cmd){C27NativeAdopt(host);gOriginalLoad(host,cmd);}
static BOOL C27NativeAdd(SEL selector,IMP replacement,const char *ret,NSArray *args,BOOL required) {
    Method method=class_getInstanceMethod(gHostClass,selector);
    if(!method)return !required;
    if(!C27HookSignatureMatches(method,ret,args))return NO;
    return class_addMethod(gNativeSubclass,selector,replacement,method_getTypeEncoding(method));
}
static BOOL C27NativeFactoryValid(void) {
    Method factory=class_getClassMethod(gSpecifierClass,@selector(preferenceSpecifierNamed:target:set:get:detail:cell:edit:));
    if(!factory || method_getNumberOfArguments(factory)!=9)return NO;
    char *t=method_copyReturnType(factory);BOOL ok=C27HookTypeMatches(t,"@");free(t);
    const char *types[]={"@",":","@","@",":",":","#","q","#"};
    for(unsigned i=0;ok&&i<9;i++){
        t=method_copyArgumentType(factory,i);
        ok=C27HookTypeMatches(t,types[i]);
        if((i==6||i==8)&&!ok)ok=C27HookTypeMatches(t,"@");
        if(i==7&&!ok)ok=C27HookTypeMatches(t,"i");
        free(t);
    }
    return ok;
}
static void C27NativeInstall(void) {
    if(atomic_load_explicit(&gInstalled,memory_order_acquire))return;
    Class host=objc_getClass("CCUISettingsListController"),spec=objc_getClass("PSSpecifier"),base=objc_getClass("PSListController");
    if(!host||!spec||!base)return;
    if(!C27HookCanInstall(host,@selector(init),"@",@[])||!C27HookCanInstall(host,@selector(viewDidLoad),"v",@[])||!C27HookCanInstall(host,sel_registerName("specifiers"),"@",@[]))return;
    Ivar items=class_getInstanceVariable(host,"_specifiers");
    if(!items || !C27HookTypeMatches(ivar_getTypeEncoding(items),"@"))return;
    SEL cell=sel_registerName("tableView:cellForRowAtIndexPath:");
    if(!C27HookCanInstall(base,cell,"@",@[@"@",@"@"]) ||
       !C27HookCanInstall(base,sel_registerName("specifierAtIndexPath:"),"@",@[@"@"]) ||
       !C27HookCanInstall(spec,sel_registerName("propertyForKey:"),"@",@[@"@"]) ||
       // Device ControlCenterSettings: @24@0:8Q16 (NSUInteger), not q.
       !C27HookCanInstall(host,sel_registerName("_identifiersInSection:"),"@",@[@"Q"]) ||
       !objc_getClass("CCUISettingsListCell") ||
       !C27HookCanInstall(host,sel_registerName("allowedWithinApps:"),"@",@[@"@"]) ||
       !C27HookCanInstall(host,sel_registerName("setAllowedWithinApps:specifier:"),"v",@[@"@",@"@"]) ||
       !C27HookCanInstall(spec,sel_registerName("identifier"),"@",@[]))return;
    gHostClass=host;gSpecifierClass=spec;gPSListClass=base;
    if(!C27NativeFactoryValid()||!C27HookSignatureMatches(class_getClassMethod(spec,@selector(groupSpecifierWithName:)),"@",@[@"@"])||!C27HookCanInstall(spec,@selector(setProperty:forKey:),"v",@[@"@",@"@"]))return;
    BOOL expected=NO;if(!atomic_compare_exchange_strong(&gInstalled,&expected,true))return;
    gNativeSubclass=objc_allocateClassPair(host,"C27EnableNativeListController",0);
    if(!gNativeSubclass)return;
    BOOL ok=C27NativeAdd(@selector(class),(IMP)C27NativeReportedClass,"#",@[],YES);
    ok=ok&&C27NativeAdd(sel_registerName("specifiers"),(IMP)C27NativeSpecifiers,"@",@[],YES);
    ok=ok&&C27NativeAdd(cell,(IMP)C27NativeCell,"@",@[@"@",@"@"],YES);
    for(NSString *s in @[@"_isEnabledModulesSectionAtIndexPath:",@"_isDisabledModulesSectionAtIndexPath:",@"_isModulesSectionAtIndexPath:"])
        ok=ok&&C27NativeAdd(NSSelectorFromString(s),(IMP)C27NativeModuleSection,"B",@[@"@"],YES);
    for(NSString *s in @[@"tableView:canMoveRowAtIndexPath:",@"tableView:canEditRowAtIndexPath:",@"tableView:shouldIndentWhileEditingRowAtIndexPath:",@"tableView:shouldHighlightRowAtIndexPath:"])
        ok=ok&&C27NativeAdd(NSSelectorFromString(s),(IMP)C27NativeTableBool,"B",@[@"@",@"@"],NO);
    ok=ok&&C27NativeAdd(sel_registerName("tableView:editingStyleForRowAtIndexPath:"),(IMP)C27NativeEditingStyle,"q",@[@"@",@"@"],YES);
    ok=ok&&C27NativeAdd(sel_registerName("_identifierAtIndexPath:"),(IMP)C27NativeIdentifier,"@",@[@"@"],YES);
    ok=ok&&C27NativeAdd(sel_registerName("tableView:didSelectRowAtIndexPath:"),(IMP)C27NativeSelection,"v",@[@"@",@"@"],NO);
    if(!ok){objc_disposeClassPair(gNativeSubclass);gNativeSubclass=Nil;return;}
    objc_registerClassPair(gNativeSubclass);
    MSHookMessageEx(host,@selector(init),(IMP)C27NativeInit,(IMP *)&gOriginalInit);
    MSHookMessageEx(host,@selector(viewDidLoad),(IMP)C27NativeLoad,(IMP *)&gOriginalLoad);
    C27NativeRecoverPage();
}
static void C27NativeImageAdded(const struct mach_header *header,intptr_t slide){(void)header;(void)slide;C27NativeInstall();}
__attribute__((constructor)) static void C27NativeInitialize(void) {
    @autoreleasepool {
        if(![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Preferences"])return;
        _dyld_register_func_for_add_image(C27NativeImageAdded);C27NativeInstall();
    }
}
