#import "C27Five.h"
#import "C27Localization.h"
#import <dlfcn.h>
#import <string.h>

extern void MSHookMessageEx(Class,SEL,IMP,IMP *);
static BOOL C27LChinese(void) {
    NSString *language=NSLocale.preferredLanguages.firstObject;
    return [language hasPrefix:@"zh"];
}
NSString *C27LocalizeDisplayString(NSString *value) {
    if (![value isKindOfClass:NSString.class] || !C27LChinese()) return value;
    static NSDictionary<NSString *,NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        Dl_info info={0};
        NSMutableArray<NSString *> *paths=[NSMutableArray array];
        if (dladdr((const void *)&C27LocalizeDisplayString,&info) && info.dli_fname) {
            NSString *imgPath=@(info.dli_fname);
            for (NSString *marker in @[@"/usr/lib/TweakInject/",@"/Library/MobileSubstrate/DynamicLibraries/"]) {
                NSRange r=[imgPath rangeOfString:marker options:NSBackwardsSearch];
                if (r.location!=NSNotFound) {
                    [paths addObject:[[imgPath substringToIndex:r.location] stringByAppendingString:@"/Library/Application Support/ControlCenter27/C27ChineseDisplay.plist"]];
                }
            }
            NSString *dir=[imgPath stringByDeletingLastPathComponent];
            NSString *jbRoot=[[[dir stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
            if (jbRoot.length) {
                [paths addObject:[jbRoot stringByAppendingPathComponent:@"Library/Application Support/ControlCenter27/C27ChineseDisplay.plist"]];
            }
            [paths addObject:[dir stringByAppendingPathComponent:@"C27ChineseDisplay.plist"]];
        }
        [paths addObject:@"/var/jb/Library/Application Support/ControlCenter27/C27ChineseDisplay.plist"];
        [paths addObject:@"/Library/Application Support/ControlCenter27/C27ChineseDisplay.plist"];
        for (NSString *p in paths) {
            id loaded=[NSDictionary dictionaryWithContentsOfFile:p];
            if ([loaded isKindOfClass:NSDictionary.class]) { map=loaded; break; }
        }
        if (!map) map=@{@"On":@"打开",@"Off":@"关闭",@"Locked":@"已锁定",@"Unlocked":@"未锁定"};
    });
    NSString *translated=map[value];
    return [translated isKindOfClass:NSString.class] ? translated : value;
}
static NSString *C27LTitle(id object,NSString *original) {
    if (!C27LChinese()) return original;
    NSString *identifier=C27FiveObject(object,NSSelectorFromString(@"identifier"));
    if (![identifier isKindOfClass:NSString.class]) return C27LocalizeDisplayString(original);
    NSString *name=[[identifier componentsSeparatedByString:@"."] lastObject];
    return C27FiveDisplayTitle(identifier,C27LocalizeDisplayString(original),name);
}
static id (*oValueB)(id,SEL,BOOL);
static id (*oValueC)(id,SEL,signed char);
static id (*oTitle)(id,SEL);
static id (*oGalleryTitle)(id,SEL);
static id (*oContextMenu)(id,SEL);
static id (*oAirDropMenu)(id,SEL);
static __thread NSUInteger gMenuScope;
static id (*oActionFactory)(id,SEL,id,id,id,id);
static id (*oNativeItemTitle)(id,SEL);
static id C27LValueB(id self,SEL cmd,BOOL value) { return C27LocalizeDisplayString(oValueB(self,cmd,value)); }
static id C27LValueC(id self,SEL cmd,signed char value) { return C27LocalizeDisplayString(oValueC(self,cmd,value)); }
static id C27LTemplateTitle(id self,SEL cmd) { return C27LTitle(self,oTitle(self,cmd)); }
static id C27LGalleryTitle(id self,SEL cmd) { return C27LTitle(self,oGalleryTitle(self,cmd)); }
static UIMenuElement *C27LElement(UIMenuElement *element) {
    if ([element isKindOfClass:UIAction.class]) {
        UIAction *action=[(UIAction *)element copy];
        action.title=C27LocalizeDisplayString(action.title);
        action.subtitle=C27LocalizeDisplayString(action.subtitle);
        action.discoverabilityTitle=C27LocalizeDisplayString(action.discoverabilityTitle);
        return action;
    }
    if ([element isKindOfClass:UIMenu.class]) {
        UIMenu *menu=(UIMenu *)element;
        NSMutableArray *children=[NSMutableArray arrayWithCapacity:menu.children.count];
        for (UIMenuElement *child in menu.children) [children addObject:C27LElement(child)];
        UIMenu *copy=[UIMenu menuWithTitle:C27LocalizeDisplayString(menu.title) image:menu.image identifier:menu.identifier options:menu.options children:children];
        copy.subtitle=C27LocalizeDisplayString(menu.subtitle);
        if (@available(iOS 16.0,*)) copy.preferredElementSize=menu.preferredElementSize;
        return copy;
    }
    return element;
}
static id C27LContext(id self,SEL cmd) {
    gMenuScope++;id menu=nil;
    @try {menu=oContextMenu(self,cmd);} @finally {gMenuScope--;}
    return C27LChinese() && [menu isKindOfClass:UIMenu.class] ? C27LElement(menu) : menu;
}
static id C27LAirDrop(id self,SEL cmd) {
    gMenuScope++;id menu=nil;
    @try {menu=oAirDropMenu(self,cmd);} @finally {gMenuScope--;}
    return C27LChinese() && [menu isKindOfClass:UIMenu.class] ? C27LElement(menu) : menu;
}
static BOOL C27LCaller(const void *address) {
    Dl_info info={0};if (!address || !dladdr(address,&info) || !info.dli_fname) return NO;
    const char *p=info.dli_fname;
    return strstr(p,"/ControlCenter/") || strstr(p,"/ControlCenter27/") || strstr(p,"/ControlCenter27Core.dylib") || strstr(p,"/ControlCenter27.dylib") || strstr(p,"/C27ConnectivityFive.dylib");
}
static id C27LActionFactory(id cls,SEL cmd,id title,id image,id identifier,id handler) {
    if (gMenuScope || C27LCaller(__builtin_return_address(0))) title=C27LocalizeDisplayString(title);
    return oActionFactory(cls,cmd,title,image,identifier,handler);
}
static id C27LNativeItemTitle(id self,SEL cmd) {
    id title=oNativeItemTitle(self,cmd);
    return C27LCaller(__builtin_return_address(0)) ? C27LocalizeDisplayString(title) : title;
}
static BOOL C27LType(const char *actual,const char *expected) {
    if (!actual || !expected) return NO;
    while (*actual && strchr("rnNoORV",*actual)) actual++;
    if (expected[0]=='B') return actual[0]=='B' || actual[0]=='c';
    if (expected[0]=='@') return actual[0]=='@';
    return actual[0]==expected[0];
}
static BOOL C27LMethod(Class cls,SEL sel,const char *result,const char *argument,NSUInteger count) {
    Method m=class_getInstanceMethod(cls,sel);if (!m || method_getNumberOfArguments(m)!=count) return NO;
    char *ret=method_copyReturnType(m);BOOL ok=C27LType(ret,result);free(ret);
    for (NSUInteger i=2;ok && i<count;i++) {
        char *arg=method_copyArgumentType(m,(unsigned int)i);ok=C27LType(arg,argument ?: "@");free(arg);
    }
    return ok;
}
void C27LocalizationInstall(void) {
    static BOOL doneValue,doneTitle,doneGallery,doneContext,doneAirDrop,doneAction,doneItem;
    Class button=objc_getClass("C27ButtonModuleView");
    SEL value=NSSelectorFromString(@"_templateValue:");
    if (!doneValue && C27LMethod(button,value,"@","B",3)) {doneValue=YES;MSHookMessageEx(button,value,(IMP)C27LValueB,(IMP *)&oValueB);}
    else if (!doneValue && C27LMethod(button,value,"@","c",3)) {doneValue=YES;MSHookMessageEx(button,value,(IMP)C27LValueC,(IMP *)&oValueC);}
    SEL title=NSSelectorFromString(@"_templateTitle");
    if (!doneTitle && C27LMethod(button,title,"@",NULL,2)) {doneTitle=YES;MSHookMessageEx(button,title,(IMP)C27LTemplateTitle,(IMP *)&oTitle);}
    Class gallery=objc_getClass("C27GalleryItem");
    if (!doneGallery && C27LMethod(gallery,@selector(title),"@",NULL,2)) {doneGallery=YES;MSHookMessageEx(gallery,@selector(title),(IMP)C27LGalleryTitle,(IMP *)&oGalleryTitle);}
    SEL context=NSSelectorFromString(@"_contextMenu");
    if (!doneContext && C27LMethod(button,context,"@",NULL,2)) {doneContext=YES;MSHookMessageEx(button,context,(IMP)C27LContext,(IMP *)&oContextMenu);}
    Class connectivity=objc_getClass("C27ConnectivityView");SEL air=NSSelectorFromString(@"_airDropMenu");
    if (!doneAirDrop && C27LMethod(connectivity,air,"@",NULL,2)) {doneAirDrop=YES;MSHookMessageEx(connectivity,air,(IMP)C27LAirDrop,(IMP *)&oAirDropMenu);}
    Class action=object_getClass(UIAction.class);SEL factory=@selector(actionWithTitle:image:identifier:handler:);
    if (!doneAction && C27LMethod(action,factory,"@",NULL,6)) {doneAction=YES;MSHookMessageEx(action,factory,(IMP)C27LActionFactory,(IMP *)&oActionFactory);}
    Class item=objc_getClass("CCUIMenuModuleItem");
    if (!doneItem && C27LMethod(item,@selector(title),"@",NULL,2)) {doneItem=YES;MSHookMessageEx(item,@selector(title),(IMP)C27LNativeItemTitle,(IMP *)&oNativeItemTitle);}
}
