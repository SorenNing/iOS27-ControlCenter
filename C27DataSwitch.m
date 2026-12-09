#import "C27Five.h"
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <string.h>
#import "C27HookRuntime.h"

extern void C27PowerMenuInstall(void);

// Shared beta6 providers are implemented by Modules/SIM; keep this unit standalone while they land.
extern UIView *C27FiveNativeMaterial(NSString *recipe);
extern void C27FiveResolveCarrierNames(id client,void (^completion)(NSDictionary<NSNumber *,NSString *> *names));

extern void MSHookMessageEx(Class, SEL, IMP, IMP *);

// Original arm64e: updatedMenuItems @16@0:8; buttonTapped v32@0:8@16@24.
// CCUIMenuModuleItem's native performAction dispatches its v8@?0 handler.
// Never cast that handler to a UIAlertAction block or replace the CT backend.
@interface C27DSWeakView : NSObject
@property(nonatomic,weak) UIView *view;
@end
@implementation C27DSWeakView @end

@interface C27DSItem : NSObject
@property(nonatomic,copy) NSString *name;
@property(nonatomic,copy) NSString *nativeTitle; // Original line label, never a carrier-name substitute.
@property(nonatomic) NSInteger slot;
@property(nonatomic,strong) id nativeItem;
@property(nonatomic,copy) void (^invoke)(void);
@property(nonatomic) BOOL active;
@end
@implementation C27DSItem @end

@interface C27DSRequest : NSObject
@property(nonatomic,weak) id module;
@property(nonatomic,weak) id shell;
@property(nonatomic,weak) UIViewController *presenter;
@property(nonatomic,strong) NSObject *token;
@property(nonatomic) CFTimeInterval started;
@property(nonatomic) NSUInteger sessionGeneration;
@property(nonatomic) BOOL consumed;
@end
@implementation C27DSRequest @end

typedef void (*C27DSPresentIMP)(id,SEL,UIViewController *,BOOL,void(^)(void));
@interface C27DSPresenterHook : NSObject {
@public C27DSPresentIMP original;
}
@property(nonatomic) Class owner;
@property(nonatomic) IMP replacement;
@end
@implementation C27DSPresenterHook @end
static NSMutableArray<C27DSPresenterHook *> *gDSPresenters;

@class C27DSController;
static char kDSHost, kDSGestures, kDSRequest, kDSLastOpen, kDSStyling;
static char kDSCarrierNames, kDSCarrierPending, kDSCarrierDate, kDSCarrierToken;
static char kDSRequestToken, kDSNativeTried;
static const char *C27DSUnqualified(const char *type);
static NSInvocation *C27DSInvocation(id object,NSString *name);
static BOOL C27DSInvokeAction(id object,BOOL invoke);
static NSString *C27DSMethodTypes(id object,NSString *name);
static void C27DSReject(NSString *reason,id controller,UIView *source,id item);
static UIImage *C27DSBoundedImage(UIImage *source);
static NSInteger C27DSSlot(id identifier);
static NSString *C27DSDisplayName(C27DSItem *item,NSDictionary<NSNumber *,NSString *> *names);
static void C27DSResolveNames(id controller);
static __thread void *gDSScope;
static BOOL gDSButtonDone, gDSItemsDone, gDSShellDone;
static BOOL gDSMoveDone, gDSLayoutDone, gDSLongDone, gDSContextDone, gDSConfigurationDone;
static BOOL gDSAlertDone;
static void (*gDSButtonOriginal)(id,SEL,id,id);
static id (*gDSItemsOriginal)(id,SEL);
static void (*gDSShellOriginal)(id,SEL,id);
static void (*gDSMoveOriginal)(id,SEL);
static void (*gDSLayoutOriginal)(id,SEL);
static void (*gDSLongOriginal)(id,SEL);
static void (*gDSContextOriginal)(id,SEL);
static id (*gDSConfigurationOriginal)(id,SEL,id,CGPoint);
static UIAlertController *(*gDSAlertOriginal)(id,SEL,NSString *,NSString *,UIAlertControllerStyle);
static void C27DSPresent(C27DSPresenterHook *hook,id self,UIViewController *controller,BOOL animated,void (^completion)(void));
static BOOL C27DSInstallPresenter(UIViewController *presenter);
static BOOL C27DSPrepareCapture(C27DSRequest *request);
static BOOL C27DSRequestLive(C27DSRequest *request);

static BOOL C27DSType(const char *actual,const char *expected);
static BOOL C27DSMatch(Method method,const char *result,NSArray<NSString *> *arguments);
static NSString *C27DSText(id value);
static void C27DSButtonTapped(id self,SEL cmd,id sender,id event);
static id C27DSUpdatedItems(id self,SEL cmd);
static void C27DSShellExpand(id self,SEL cmd,id moduleView);
static void C27DSNativeMoved(id self,SEL cmd);
static void C27DSNativeLayout(id self,SEL cmd);
static void C27DSNativeLong(id self,SEL cmd);
static void C27DSNativeContext(id self,SEL cmd);
static id C27DSNativeConfiguration(id self,SEL cmd,id interaction,CGPoint point);
static UIAlertController *C27DSAlertCreate(id self,SEL cmd,NSString *title,NSString *message,UIAlertControllerStyle style);
void C27DataSwitchActivate(void);
static id C27DSObject(id object,NSString *selector);
static BOOL C27DSReadBool(id object,NSString *selector,BOOL *value);
static BOOL C27DSIsController(id object);
static id C27DSControllerForView(UIView *view);
static UIView *C27DSSource(id controller,UIView *hint);
static id C27DSShell(void);
static BOOL C27DSEditing(void);
static UIImage *C27DSGlyph(void);
static void C27DSApplyAppearance(id controller);
static NSArray<C27DSItem *> *C27DSReadItems(id controller);
static BOOL C27DSOpen(id controller,UIView *source);
static void C27DSInstallOnView(UIView *view);
static void C27DSInstallHooks(void);

// Check the complete explicit argument list, not just method availability.
static BOOL C27DSType(const char *actual,const char *expected) {
    if (!actual || !expected) return NO;
    while (*actual && strchr("rnNoORV",*actual)) actual++;
    if (!strcmp(expected,"@")) return actual[0]=='@' && actual[1]!='?';
    return !strcmp(actual,expected);
}
static BOOL C27DSMatch(Method method,const char *result,NSArray<NSString *> *arguments) {
    return C27HookSignatureMatches(method,result,arguments);
}
static const char *C27DSUnqualified(const char *type) {
    if (type) while (*type && strchr("rnNoORV",*type)) type++;
    return type ?: "";
}
static NSInvocation *C27DSInvocation(id object,NSString *name) {
    SEL selector=NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) return nil;
    NSMethodSignature *signature=[object methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments!=2) return nil;
    NSInvocation *invocation=[NSInvocation invocationWithMethodSignature:signature];
    invocation.target=object; invocation.selector=selector; return invocation;
}
static id C27DSObject(id object,NSString *name) {
    @try {
        NSInvocation *invocation=C27DSInvocation(object,name); if (!invocation) return nil;
        NSMethodSignature *signature=invocation.methodSignature;
        if (!C27DSType(C27DSUnqualified(signature.methodReturnType),"@") || signature.methodReturnLength!=sizeof(id)) return nil;
        [invocation invoke]; __unsafe_unretained id result=nil; [invocation getReturnValue:&result]; return result;
    } @catch (__unused NSException *exception) { return nil; }
}
static BOOL C27DSReadBool(id object,NSString *name,BOOL *value) {
    @try {
        NSInvocation *invocation=C27DSInvocation(object,name); if (!invocation) return NO;
        NSMethodSignature *signature=invocation.methodSignature;
        const char *type=C27DSUnqualified(signature.methodReturnType); BOOL result=NO;
        if (C27DSType(type,"@")) {
            id number=C27DSObject(object,name); if (![number isKindOfClass:NSNumber.class]) return NO;
            result=[number boolValue];
        } else {
            if (!type[0] || type[1] || !strchr("BcCsSiIlLqQ",type[0])) return NO;
            [invocation invoke];
#define C27_DS_BOOL_CASE(code, ctype) case code: { ctype number=0; if (signature.methodReturnLength!=sizeof(number)) return NO; [invocation getReturnValue:&number]; result=number!=0; break; }
            switch (type[0]) {
                C27_DS_BOOL_CASE('B', _Bool)
                C27_DS_BOOL_CASE('c', signed char) C27_DS_BOOL_CASE('C', unsigned char)
                C27_DS_BOOL_CASE('s', short) C27_DS_BOOL_CASE('S', unsigned short)
                C27_DS_BOOL_CASE('i', int) C27_DS_BOOL_CASE('I', unsigned int)
                C27_DS_BOOL_CASE('l', long) C27_DS_BOOL_CASE('L', unsigned long)
                C27_DS_BOOL_CASE('q', long long) C27_DS_BOOL_CASE('Q', unsigned long long)
                default: return NO;
            }
#undef C27_DS_BOOL_CASE
        }
        if (value) *value=result; return YES;
    } @catch (__unused NSException *exception) { return NO; }
}
static BOOL C27DSInvokeAction(id object,BOOL invoke) {
    @try {
        NSInvocation *invocation=C27DSInvocation(object,@"performAction"); if (!invocation) return NO;
        const char *type=C27DSUnqualified(invocation.methodSignature.methodReturnType);
        // Accept only zero-argument, void/object/integer returns. NSInvocation owns the ABI.
        if (!C27DSType(type,"@") && !(type[0] && !type[1] && strchr("vBcCsSiIlLqQ",type[0]))) return NO;
        if (invoke) [invocation invoke]; return YES;
    } @catch (__unused NSException *exception) { return NO; }
}
static NSString *C27DSMethodTypes(id object,NSString *name) {
    Method method=class_getInstanceMethod(object_getClass(object),NSSelectorFromString(name));
    const char *types=method?method_getTypeEncoding(method):NULL;
    return types?[NSString stringWithUTF8String:types]:@"missing";
}
static void C27DSReject(NSString *reason,id controller,UIView *source,id item) {
    // No line identifiers, titles, carrier names, numbers or object descriptions in logs.
    static NSUInteger emitted; if (emitted>=24) return; emitted++;
    NSLog(@"[C27DS] Open reject=%@ controller=%@ source=%@ item=%@ updated=%@ menu=%@ title=%@ selected=%@ action=%@",
          reason,controller?NSStringFromClass([controller class]):@"nil",source?NSStringFromClass(source.class):@"nil",
          item?NSStringFromClass([item class]):@"nil",C27DSMethodTypes(controller,@"updatedMenuItems"),
          C27DSMethodTypes(controller,@"_menuItems"),C27DSMethodTypes(item,@"title"),
          C27DSMethodTypes(item,@"isSelected"),C27DSMethodTypes(item,@"performAction"));
}
static NSString *C27DSText(id value) {
    return [value isKindOfClass:NSString.class] && [value length] ? value : nil;
}
static BOOL C27DSIsController(id object) {
    Class cls=objc_getClass("CCSwitchDataModuleViewController"); return object && cls && [object isKindOfClass:cls];
}
static id C27DSShell(void) {
    // These accessors never materialize a singleton; prepare/visible owns the weak live shell.
    return NSThread.isMainThread && C27FiveIsPresented() ? C27FiveLiveShell() : nil;
}
static BOOL C27DSEditing(void) {
    BOOL editing=NO; C27DSReadBool(C27DSShell(),@"isEditing",&editing); return editing;
}
static id C27DSControllerForView(UIView *view) {
    if (!C27DSShell() || ![view isKindOfClass:UIView.class]) return nil;
    if ([view isKindOfClass:C27FiveModuleHost.class]) {
        UIView *native=[(C27FiveModuleHost *)view nativeHost];
        // Only the already-created native controller; module.contentViewController can instantiate.
        return native!=view ? C27DSControllerForView(native) : nil;
    }
    // _vc is an object ivar in C27ButtonModuleView (native offset table 0x100970).
    Class native=objc_getClass("C27ButtonModuleView");
    if (native && [view isKindOfClass:native]) {
        Ivar ivar=class_getInstanceVariable(object_getClass(view),"_vc");
        id controller=ivar && C27HookTypeMatches(ivar_getTypeEncoding(ivar),"@") ? object_getIvar(view,ivar) : nil;
        return C27DSIsController(controller)?controller:nil;
    }
    id content=C27DSObject(view,@"contentView");
    return [content isKindOfClass:UIView.class] && content!=view ? C27DSControllerForView(content) : nil;
}
static UIView *C27DSSource(id controller,UIView *hint) {
    // C27Shell expects a C27ModuleView wrapper, including wrappers embedded in four/five slots.
    Class wrapper=objc_getClass("C27ModuleView");
    C27DSWeakView *reference=objc_getAssociatedObject(controller,&kDSHost);
    UIView *start=hint ?: reference.view;
    if ([start isKindOfClass:C27FiveModuleHost.class]) start=[(C27FiveModuleHost *)start nativeHost];
    if (!start && [controller isKindOfClass:UIViewController.class]) start=[(UIViewController *)controller viewIfLoaded];
    for (UIView *view=start;view;view=view.superview) if (wrapper && [view isKindOfClass:wrapper]) return view;
    id views=C27DSObject(C27DSShell(),@"moduleViews");
    if ([views isKindOfClass:NSArray.class]) for (id view in views) {
        if (wrapper && [view isKindOfClass:wrapper] && C27DSControllerForView(view)==controller) return view;
    }
    return nil;
}
static UIImage *C27DSBoundedImage(UIImage *source) {
    if (!source || source.size.width<=0 || source.size.height<=0) return nil;
    CGSize target=CGSizeMake(32,32),size=source.size;
    UIGraphicsImageRendererFormat *format=[UIGraphicsImageRendererFormat preferredFormat];
    format.opaque=NO; format.scale=MAX(1,UIScreen.mainScreen.scale);
    UIGraphicsImageRenderer *renderer=[[UIGraphicsImageRenderer alloc] initWithSize:target format:format];
    CGFloat factor=MIN(target.width/size.width,target.height/size.height);
    CGSize fit=CGSizeMake(size.width*factor,size.height*factor);
    UIImage *bounded=[renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [source drawInRect:CGRectMake((target.width-fit.width)*.5,(target.height-fit.height)*.5,fit.width,fit.height)];
    }];
    return [bounded imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}
static UIImage *C27DSGlyph(void) {
    static UIImage *image; if (image) return image;
    Dl_info info={0}; NSMutableArray<NSString *> *paths=[NSMutableArray array];
    if (dladdr((const void *)&C27DSGlyph,&info) && info.dli_fname) {
        NSString *imgPath=[NSString stringWithUTF8String:info.dli_fname];
        for (NSString *marker in @[@"/usr/lib/TweakInject/",@"/Library/MobileSubstrate/DynamicLibraries/"]) {
            NSRange r=[imgPath rangeOfString:marker options:NSBackwardsSearch];
            if (r.location!=NSNotFound) {
                [paths addObject:[[imgPath substringToIndex:r.location] stringByAppendingString:@"/Library/Application Support/ControlCenter27/C27DataSwitchGlyph.png"]];
            }
        }
        NSString *directory=[imgPath stringByDeletingLastPathComponent];
        NSString *jbRoot=[[[directory stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
        if (jbRoot.length) {
            [paths addObject:[jbRoot stringByAppendingPathComponent:@"Library/Application Support/ControlCenter27/C27DataSwitchGlyph.png"]];
        }
        [paths addObject:[directory stringByAppendingPathComponent:@"C27DataSwitchGlyph.png"]];
        [paths addObject:[directory stringByAppendingPathComponent:@"Resources/C27DataSwitchGlyph.png"]];
    }
    [paths addObject:@"/var/jb/Library/Application Support/ControlCenter27/C27DataSwitchGlyph.png"];
    [paths addObject:@"/Library/Application Support/ControlCenter27/C27DataSwitchGlyph.png"];
    [paths addObject:@"/Library/MobileSubstrate/DynamicLibraries/C27DataSwitchGlyph.png"];
    for (NSString *path in paths) { image=[UIImage imageWithContentsOfFile:path]; if (image) break; }
    // Retry a missing resource on the next appearance; never cache the fallback.
    if (image) image=C27DSBoundedImage(image);
    static UIImage *fallback;
    if (!image && !fallback) fallback=C27DSBoundedImage([UIImage systemImageNamed:@"simcard"]);
    return image ?: fallback;
}
static void C27DSApplyAppearance(id controller) {
    if (!C27DSShell() || !C27DSIsController(controller) || [objc_getAssociatedObject(controller,&kDSStyling) boolValue]) return;
    // The compact glyph is loaded correctly by the original module initializer
    // from CCSwitchData.png/@2x/@3x. Never replace it after the button is visible.
    objc_setAssociatedObject(controller,&kDSStyling,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        if ([controller isKindOfClass:UIViewController.class] && ![[(UIViewController *)controller title] isEqualToString:@"数据切换"])
            [(UIViewController *)controller setTitle:@"数据切换"];
        SEL selector=NSSelectorFromString(@"setSelectedGlyphColor:");
        if (C27DSMatch(class_getInstanceMethod(object_getClass(controller),selector),"v",@[@"@"]))
            ((void(*)(id,SEL,id))objc_msgSend)(controller,selector,UIColor.whiteColor);
    } @finally { objc_setAssociatedObject(controller,&kDSStyling,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
}
static NSInteger C27DSSlot(id identifier) {
    // arm64e updatedMenuItems: 0x10f80 -> SIM1, 0x10fa0 -> SIM2 (decoded 0x8884 XOR constants).
    if ([identifier isKindOfClass:NSString.class]) {
        if ([identifier isEqualToString:@"SIM1"]) return 1;
        if ([identifier isEqualToString:@"SIM2"]) return 2;
    }
    return 0;
}
static NSString *C27DSDisplayName(C27DSItem *item,NSDictionary<NSNumber *,NSString *> *names) {
    if (item.slot<1 || item.slot>2) return @"运营商未知";
    NSString *name=C27DSText(names[@(item.slot)]);
    // nativeTitle remains available for line identity/accessibility, never promoted to carrier data.
    return name ?: (names?@"运营商未知":@"运营商读取中");
}
static NSArray<C27DSItem *> *C27DSReadItems(id controller) {
    if (!C27DSIsController(controller)) return nil;
    id rawItems=C27DSObject(controller,@"updatedMenuItems");
    if (![rawItems isKindOfClass:NSArray.class] || ![rawItems count]) rawItems=C27DSObject(controller,@"_menuItems");
    if (![rawItems isKindOfClass:NSArray.class] || ![rawItems count]) {
        C27DSReject(@"items-unavailable",controller,nil,nil); return nil;
    }
    NSMutableArray<C27DSItem *> *items=[NSMutableArray array]; BOOL filtered=NO;
    for (id raw in rawItems) {
        BOOL placeholder=NO; C27DSReadBool(raw,@"isPlaceholder",&placeholder);
        if (placeholder) { filtered=YES; continue; }
        BOOL selected=NO; NSString *title=C27DSText(C27DSObject(raw,@"title"));
        if (!title || !C27DSReadBool(raw,@"isSelected",&selected) || !C27DSInvokeAction(raw,NO)) {
            C27DSReject(@"item-signature",controller,nil,raw); return nil;
        }
        C27DSItem *item=[C27DSItem new]; item.nativeTitle=title; item.active=selected; item.nativeItem=raw;
        item.slot=C27DSSlot(C27DSObject(raw,@"identifier"));
        item.invoke=^{ C27DSInvokeAction(raw,YES); }; [items addObject:item];
    }
    // Only the complete, unfiltered pair has the original slot1/slot2 construction order.
    if (!filtered && [rawItems count]==2 && items.count==2 &&
        (!items[0].slot || items[0].slot==1) && (!items[1].slot || items[1].slot==2)) {
        items[0].slot=1; items[1].slot=2;
    }
    NSDictionary *names=objc_getAssociatedObject(controller,&kDSCarrierNames);
    for (C27DSItem *item in items) item.name=C27DSDisplayName(item,names);
    if (items.count) C27DSResolveNames(controller);
    return items.count ? items : nil;
}

@interface C27DSRow : UIControl
@property(nonatomic,strong) UILabel *badge;
@property(nonatomic,strong) UILabel *carrier;
- (instancetype)initWithItem:(C27DSItem *)item;
@end
@implementation C27DSRow
- (instancetype)initWithItem:(C27DSItem *)item {
    if (!(self=[super initWithFrame:CGRectZero])) return nil;
    _badge=[UILabel new]; _badge.text=item.active?@"使用中":@"未选用";
    _badge.textAlignment=NSTextAlignmentCenter; _badge.font=[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _badge.textColor=UIColor.whiteColor;
    _badge.backgroundColor=item.active?[UIColor colorWithRed:.20 green:.78 blue:.35 alpha:1]:[UIColor colorWithWhite:1 alpha:.16];
    _badge.layer.cornerRadius=12; _badge.layer.cornerCurve=kCACornerCurveContinuous; _badge.clipsToBounds=YES;
    _carrier=[UILabel new]; _carrier.text=C27DSText(item.name) ?: C27DSDisplayName(item,nil); _carrier.textColor=UIColor.whiteColor;
    _carrier.font=[UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    _carrier.adjustsFontSizeToFitWidth=YES; _carrier.minimumScaleFactor=.65;
    [self addSubview:_badge]; [self addSubview:_carrier];
    self.isAccessibilityElement=YES; self.accessibilityTraits=UIAccessibilityTraitButton|(item.active?UIAccessibilityTraitSelected:0);
    NSString *identity=item.slot?[NSString stringWithFormat:@"SIM%ld",(long)item.slot]:(item.nativeTitle ?: @"线路");
    self.accessibilityLabel=[NSString stringWithFormat:@"%@，%@，%@",_carrier.text,identity,_badge.text]; return self;
}
- (void)layoutSubviews {
    [super layoutSubviews]; CGFloat w=self.bounds.size.width,h=self.bounds.size.height,gap=12;
    CGFloat bw=MAX(64,ceil([self.badge sizeThatFits:CGSizeMake(CGFLOAT_MAX,24)].width)+20);
    CGFloat cw=MIN(ceil([self.carrier sizeThatFits:CGSizeMake(CGFLOAT_MAX,h)].width),MAX(0,w-40-bw-gap));
    CGFloat x=MAX(0,(w-bw-gap-cw)*.5);
    self.badge.frame=CGRectMake(x,(h-24)*.5,bw,24); self.carrier.frame=CGRectMake(x+bw+gap,0,cw,h);
}
- (void)setHighlighted:(BOOL)value { [super setHighlighted:value]; self.alpha=value?.65:1; }
@end

@interface C27DSController : UIViewController
@property(nonatomic,strong) NSArray<C27DSItem *> *items;
@property(nonatomic,weak) id dataController;
@property(nonatomic,weak) UIView *source;
@property(nonatomic,strong) UIView *material;
@property(nonatomic,strong) UIImageView *icon;
@property(nonatomic,strong) UILabel *heading;
@property(nonatomic,strong) UIView *divider;
@property(nonatomic,strong) UIScrollView *list;
@property(nonatomic,strong) NSArray<C27DSRow *> *rows;
@property(nonatomic,strong) NSTimer *refreshTimer;
@property(nonatomic) BOOL invoked;
- (void)reloadRows;
- (void)refreshState:(NSTimer *)timer;
- (void)selectRow:(C27DSRow *)row;
@end
@implementation C27DSController
- (CGFloat)preferredExpandedContentHeight { return 104+62*MIN((NSUInteger)5,self.items.count); }
- (void)loadView {
    self.title=@"数据切换";
    self.preferredContentSize=CGSizeMake(336,[self preferredExpandedContentHeight]);
    UIView *view=[[UIView alloc] initWithFrame:(CGRect){CGPointZero,self.preferredContentSize}]; self.view=view;
    view.backgroundColor=UIColor.clearColor; view.layer.cornerRadius=44;
    view.layer.cornerCurve=kCACornerCurveContinuous; view.clipsToBounds=YES;
    _material=C27FiveNativeMaterial(@"modulesSheer");
    _material.userInteractionEnabled=NO; if (_material) [view addSubview:_material];
    _icon=[[UIImageView alloc] initWithImage:C27DSGlyph()]; _icon.tintColor=UIColor.whiteColor;
    _icon.contentMode=UIViewContentModeScaleAspectFit; [view addSubview:_icon];
    _heading=[UILabel new]; _heading.text=@"数据切换"; _heading.textColor=UIColor.whiteColor;
    _heading.textAlignment=NSTextAlignmentCenter; _heading.font=[UIFont systemFontOfSize:18 weight:UIFontWeightSemibold]; [view addSubview:_heading];
    _divider=[UIView new]; _divider.backgroundColor=[UIColor colorWithWhite:1 alpha:.25]; [view addSubview:_divider];
    _list=[UIScrollView new]; _list.alwaysBounceVertical=NO; [view addSubview:_list]; [self reloadRows];
}
- (void)reloadRows {
    for (UIView *row in self.rows) [row removeFromSuperview];
    NSMutableArray *rows=[NSMutableArray array];
    for (NSUInteger index=0;index<self.items.count;index++) {
        C27DSRow *row=[[C27DSRow alloc] initWithItem:self.items[index]]; row.tag=index;
        [row addTarget:self action:@selector(selectRow:) forControlEvents:UIControlEventTouchUpInside];
        [self.list addSubview:row]; [rows addObject:row];
    }
    self.rows=rows; self.preferredContentSize=CGSizeMake(336,[self preferredExpandedContentHeight]); [self.view setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews]; CGFloat w=self.view.bounds.size.width,h=self.view.bounds.size.height;
    CGFloat scale=self.view.window.screen.scale ?: UIScreen.mainScreen.scale;
    self.material.frame=self.view.bounds; self.icon.frame=CGRectMake((w-32)*.5,20,32,32);
    self.heading.frame=CGRectMake(16,62,w-32,27); self.divider.frame=CGRectMake(0,102,w,1/MAX(1,scale));
    self.list.frame=CGRectMake(0,104,w,MAX(0,h-104));
    CGFloat rowHeight=MAX(56,MIN(66,MAX(0,h-104)/MAX((NSUInteger)1,self.rows.count)));
    self.list.contentSize=CGSizeMake(w,rowHeight*self.rows.count);
    for (NSUInteger i=0;i<self.rows.count;i++) self.rows[i].frame=CGRectMake(0,i*rowHeight,w,rowHeight);
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated]; [self.refreshTimer invalidate]; __weak C27DSController *weakSelf=self;
    self.refreshTimer=[NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) { [weakSelf refreshState:timer]; }];
}
- (void)viewWillDisappear:(BOOL)animated {
    [self.refreshTimer invalidate]; self.refreshTimer=nil; [super viewWillDisappear:animated];
}
- (void)refreshState:(NSTimer *)timer {
    if (self.invoked || !self.view.window) { [timer invalidate]; return; }
    NSArray<C27DSItem *> *fresh=C27DSReadItems(self.dataController); if (!fresh.count) return;
    BOOL changed=fresh.count!=self.items.count;
    for (NSUInteger i=0;!changed && i<fresh.count;i++)
        changed=fresh[i].active!=self.items[i].active || fresh[i].slot!=self.items[i].slot ||
            ![fresh[i].name isEqualToString:self.items[i].name] || ![fresh[i].nativeTitle isEqualToString:self.items[i].nativeTitle];
    self.items=fresh; if (changed) [self reloadRows];
}
- (void)selectRow:(C27DSRow *)row {
    if (self.invoked || row.tag<0 || (NSUInteger)row.tag>=self.items.count) return;
    C27DSItem *item=self.items[row.tag]; if (!item.invoke) return;
    self.invoked=YES; [self.refreshTimer invalidate]; self.list.userInteractionEnabled=NO;
    // Keep the original item alive until its native handler runs, even while dismissing the panel.
    void (^invoke)(void)=[item.invoke copy]; id controller=self.dataController; __weak UIView *source=self.source;
    NSUInteger session=C27FivePresentationGeneration();
    id shell=C27DSShell(); SEL dismiss=NSSelectorFromString(@"dismissMenu");
    if (C27DSMatch(class_getInstanceMethod(object_getClass(shell),dismiss),"v",@[]))
        ((void(*)(id,SEL))objc_msgSend)(shell,dismiss);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        invoke();
        if (!session || session!=C27FivePresentationGeneration()) return;
        C27DSApplyAppearance(controller);
        // Read back native state on the next open, never optimistically swap the selected line.
        SEL refresh=NSSelectorFromString(@"refresh"); id native=source;
        if ([native isKindOfClass:UIView.class]) native=C27DSObject(native,@"contentView");
        if (C27DSMatch(class_getInstanceMethod(object_getClass(native),refresh),"v",@[]))
            ((void(*)(id,SEL))objc_msgSend)(native,refresh);
    });
}
- (void)dealloc { [_refreshTimer invalidate]; }
@end

static void C27DSResolveNames(id controller) {
    if (!controller || [objc_getAssociatedObject(controller,&kDSCarrierPending) boolValue]) return;
    NSNumber *last=objc_getAssociatedObject(controller,&kDSCarrierDate);
    if (last && CACurrentMediaTime()-last.doubleValue<15) return;
    NSObject *token=[NSObject new];NSUInteger session=C27FivePresentationGeneration();
    objc_setAssociatedObject(controller,&kDSCarrierToken,token,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(controller,&kDSCarrierPending,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id client=C27DSObject(controller,@"coreTelephonyClient"); __weak id weakController=controller;
    C27FiveResolveCarrierNames(client,^(NSDictionary<NSNumber *,NSString *> *names) {
        dispatch_block_t apply=^{
            id owner=weakController; if (!owner || objc_getAssociatedObject(owner,&kDSCarrierToken)!=token) return;
            NSMutableDictionary *valid=[NSMutableDictionary dictionary];
            for (NSNumber *slot in @[@1,@2]) {
                NSString *name=C27DSText(names[slot]); if (name) valid[slot]=name;
            }
            objc_setAssociatedObject(owner,&kDSCarrierNames,[valid copy],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(owner,&kDSCarrierDate,@(CACurrentMediaTime()),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(owner,&kDSCarrierPending,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (!session || session!=C27FivePresentationGeneration()) return;
            id panel=C27FiveGet(C27DSShell(),@"_menuController");
            if ([panel isKindOfClass:C27DSController.class] && [(C27DSController *)panel dataController]==owner) {
                for (C27DSItem *item in [(C27DSController *)panel items]) item.name=C27DSDisplayName(item,valid);
                if ([(C27DSController *)panel isViewLoaded]) [(C27DSController *)panel reloadRows];
            }
        };
        if (NSThread.isMainThread) apply(); else dispatch_async(dispatch_get_main_queue(),apply);
    });
}
static BOOL C27DSOpen(id controller,UIView *hint) {
    if (!controller) return NO; // Other modules also traverse the shared shell hook.
    if (!C27DSShell() || !C27DSIsController(controller) || C27DSEditing()) {
        C27DSReject(@"thread-controller-editing",controller,hint,nil); return NO;
    }
    id shell=C27DSShell(); SEL present=NSSelectorFromString(@"presentMenuViewController:fromModuleView:");
    if (!C27DSMatch(class_getInstanceMethod(object_getClass(shell),present),"v",@[@"@",@"@"])) {
        C27DSReject(@"shell-present-signature",controller,hint,nil); return NO;
    }
    id existing=C27FiveGet(shell,@"_menuController");
    // Only consume duplicate input when our panel actually belongs to this native controller.
    if ([existing isKindOfClass:C27DSController.class] && [(C27DSController *)existing dataController]==controller) return YES;
    if (existing) { C27DSReject(@"shell-menu-busy",controller,hint,existing); return NO; }
    UIView *source=C27DSSource(controller,hint);
    if (!source) { C27DSReject(@"source-wrapper-missing",controller,hint,nil); return NO; }
    NSArray<C27DSItem *> *items=C27DSReadItems(controller);
    if (!items.count) { C27DSReject(@"no-valid-items",controller,source,nil); return NO; }
    C27DSController *panel=[C27DSController new]; panel.items=items; panel.dataController=controller; panel.source=source;
    C27DSApplyAppearance(controller);
    ((void(*)(id,SEL,id,id))objc_msgSend)(shell,present,panel,source);
    BOOL shown=C27FiveGet(shell,@"_menuController")==panel;
    if (shown) objc_setAssociatedObject(controller,&kDSLastOpen,@(CACurrentMediaTime()),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    else C27DSReject(@"shell-did-not-accept-panel",controller,source,panel);
    return shown;
}

@interface C27DSGestureTarget : NSObject <UIGestureRecognizerDelegate>
@property(nonatomic,weak) UIView *view;
- (void)tap:(UITapGestureRecognizer *)gesture;
- (void)press:(UILongPressGestureRecognizer *)gesture;
- (void)open;
@end
@implementation C27DSGestureTarget
- (void)open {
    if ([self.view isKindOfClass:C27FiveModuleHost.class]) {
        C27DataSwitchOpenForHost((C27FiveModuleHost *)self.view); return;
    }
    id controller=C27DSControllerForView(self.view);
    if (!controller || C27DSEditing() || C27DSOpen(controller,self.view)) return;
    SEL selector=NSSelectorFromString(@"buttonTapped:forEvent:");
    if (C27DSMatch(class_getInstanceMethod(object_getClass(controller),selector),"v",@[@"@",@"@"]))
        ((void(*)(id,SEL,id,id))objc_msgSend)(controller,selector,nil,nil);
}
- (void)tap:(UITapGestureRecognizer *)gesture {
    if (gesture.state==UIGestureRecognizerStateRecognized) [self open];
}
- (void)press:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state==UIGestureRecognizerStateBegan) [self open];
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    return !C27DSEditing() && self.view.window && C27DSIsController(C27DSControllerForView(self.view));
}
@end
static void C27DSInstallOnView(UIView *view) {
    id controller=C27DSControllerForView(view); if (!controller) return;
    if (!gDSButtonDone || !gDSItemsDone) C27DSInstallHooks();
    C27DSApplyAppearance(controller);
    // A native host already inside a custom four/five-key host is handled by the outer host.
    if (![view isKindOfClass:C27FiveModuleHost.class])
        for (UIView *parent=view.superview;parent;parent=parent.superview)
            if ([parent isKindOfClass:C27FiveModuleHost.class]) return;
    if (objc_getAssociatedObject(view,&kDSGestures)) return;
    C27DSGestureTarget *target=[C27DSGestureTarget new]; target.view=view;
    UILongPressGestureRecognizer *press=[[UILongPressGestureRecognizer alloc] initWithTarget:target action:@selector(press:)];
    press.minimumPressDuration=.45; press.cancelsTouchesInView=YES; press.delegate=target;
    UITapGestureRecognizer *tap=[[UITapGestureRecognizer alloc] initWithTarget:target action:@selector(tap:)];
    tap.cancelsTouchesInView=YES; tap.delegate=target; [tap requireGestureRecognizerToFail:press];
    [view addGestureRecognizer:press]; [view addGestureRecognizer:tap];
    objc_setAssociatedObject(view,&kDSGestures,target,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void C27DSButtonTapped(id self,SEL cmd,id sender,id event) {
    if (!C27DSShell() || !C27DSIsController(self)) {
        if (gDSButtonOriginal) gDSButtonOriginal(self,cmd,sender,event); return;
    }
    C27DSInstallHooks();
    if (C27DSEditing() || C27DSOpen(self,nil)) return;
    C27DSRequest *request=[C27DSRequest new]; request.module=self; request.shell=C27DSShell();
    request.started=CACurrentMediaTime(); request.token=[NSObject new];request.sessionGeneration=C27FivePresentationGeneration();
    objc_setAssociatedObject(self,&kDSRequestToken,request.token,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BOOL capture=C27DSPrepareCapture(request);
    void *previous=gDSScope; gDSScope=capture?(__bridge void *)request:NULL;
    @try { if (gDSButtonOriginal) gDSButtonOriginal(self,cmd,sender,event); }
    @finally { gDSScope=previous; if (request.consumed && objc_getAssociatedObject(self,&kDSRequestToken)==request.token) objc_setAssociatedObject(self,&kDSRequestToken,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
}
static id C27DSUpdatedItems(id self,SEL cmd) {
    id items=gDSItemsOriginal?gDSItemsOriginal(self,cmd):nil;
    C27DSApplyAppearance(self); return items;
}
static void C27DSShellExpand(id self,SEL cmd,id moduleView) {
    id controller=self==C27DSShell() && [moduleView isKindOfClass:UIView.class]?C27DSControllerForView(moduleView):nil;
    if (controller && C27DSOpen(controller,moduleView)) return;
    if (gDSShellOriginal) gDSShellOriginal(self,cmd,moduleView);
}
static void C27DSNativeTry(UIView *view) {
    id shell=C27DSShell(); if (!shell || !view.window) return;
    C27DSWeakView *tried=objc_getAssociatedObject(view,&kDSNativeTried);
    if (tried.view==(id)shell) return;
    if (!C27DSControllerForView(view)) return;
    C27DSInstallOnView(view);
    if (!objc_getAssociatedObject(view,&kDSGestures)) return;
    tried=[C27DSWeakView new]; tried.view=(id)shell;
    objc_setAssociatedObject(view,&kDSNativeTried,tried,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void C27DSNativeMoved(id self,SEL cmd) {
    if (gDSMoveOriginal) gDSMoveOriginal(self,cmd);
    if ([self isKindOfClass:UIView.class]) C27DSNativeTry(self);
}
static void C27DSNativeLayout(id self,SEL cmd) {
    if (gDSLayoutOriginal) gDSLayoutOriginal(self,cmd);
    if ([self isKindOfClass:UIView.class]) C27DSNativeTry(self);
}
static void C27DSNativeLong(id self,SEL cmd) {
    if (C27DSOpen(C27DSControllerForView(self),self)) return;
    if (gDSLongOriginal) gDSLongOriginal(self,cmd);
}
static void C27DSNativeContext(id self,SEL cmd) {
    if (C27DSOpen(C27DSControllerForView(self),self)) return;
    if (gDSContextOriginal) gDSContextOriginal(self,cmd);
}
static id C27DSNativeConfiguration(id self,SEL cmd,id interaction,CGPoint point) {
    // The native context-menu interaction also initiates long-press on some grid layouts.
    if (C27DSOpen(C27DSControllerForView(self),self)) return nil;
    return gDSConfigurationOriginal?gDSConfigurationOriginal(self,cmd,interaction,point):nil;
}
static BOOL C27DSRequestLive(C27DSRequest *request) {
    id module=request.module, shell=request.shell;
    CFTimeInterval age=CACurrentMediaTime()-request.started;
    return request && !request.consumed && module && shell && shell==C27DSShell() &&
        request.token && request.sessionGeneration==C27FivePresentationGeneration() && objc_getAssociatedObject(module,&kDSRequestToken)==request.token && age>=0 && age<10;
}
static UIAlertController *C27DSAlertCreate(id self,SEL cmd,NSString *title,NSString *message,UIAlertControllerStyle style) {
    // Keep the original alert byte-for-byte when our native-state/card path is unavailable.
    UIAlertController *alert=gDSAlertOriginal(self,cmd,title,message,style);
    C27DSRequest *request=(__bridge C27DSRequest *)gDSScope;
    if (alert && C27DSRequestLive(request)) objc_setAssociatedObject(alert,&kDSRequest,request,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return alert;
}
static void C27DSPresent(C27DSPresenterHook *hook,id self,UIViewController *controller,BOOL animated,void (^completion)(void)) {
    C27DSRequest *request=objc_getAssociatedObject(controller,&kDSRequest);
    // Never synthesize a completion or change its queue/count: non-nil always goes to UIKit.
    if (!completion && self==request.presenter && [controller isKindOfClass:UIAlertController.class] &&
        C27DSRequestLive(request) && C27DSOpen(request.module,nil)) {
        request.consumed=YES; objc_setAssociatedObject(controller,&kDSRequest,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); return;
    }
    hook->original(self,@selector(presentViewController:animated:completion:),controller,animated,completion);
}
static BOOL C27DSInstallPresenter(UIViewController *presenter) {
    Class cls=object_getClass(presenter); SEL selector=@selector(presentViewController:animated:completion:);
    if (!NSThread.isMainThread || ![presenter isKindOfClass:UIViewController.class] || cls==UIViewController.class ||
        !C27HookCanInstall(cls,selector,"v",@[@"@",@"B",@"@?"])) return NO;
    for (C27DSPresenterHook *known in gDSPresenters) if (known.owner==cls) return known->original!=NULL;
    C27DSPresenterHook *hook=[C27DSPresenterHook new]; hook.owner=cls;
    IMP prior=class_getMethodImplementation(cls,selector);
    hook.replacement=imp_implementationWithBlock(^(id receiver,UIViewController *controller,BOOL animated,void(^completion)(void)) {
        C27DSPresent(hook,receiver,controller,animated,completion);
    });
    if (!prior || !hook.replacement) return NO;
    hook->original=(C27DSPresentIMP)prior;
    if (!gDSPresenters) gDSPresenters=[NSMutableArray array]; [gDSPresenters addObject:hook];
    MSHookMessageEx(cls,selector,hook.replacement,(IMP *)&hook->original);
    return hook->original!=NULL;
}
static BOOL C27DSPrepareCapture(C27DSRequest *request) {
    UIView *source=C27DSSource(request.module,nil); UIWindow *window=source.window;
    if (!window || !C27DSRequestLive(request)) return NO;
    // Use only the existing window and top controller. No singleton/overlay getter/view load.
    for (UIWindow *candidate in window.windowScene.windows) if (candidate.isKeyWindow) { window=candidate; break; }
    UIViewController *top=window.rootViewController;
    for (NSUInteger depth=0;top && top.presentedViewController && depth<32;depth++) top=top.presentedViewController;
    if (!top || top.presentedViewController || !C27DSInstallPresenter(top)) return NO;
    request.presenter=top;
    if (!gDSAlertDone) {
        SEL selector=@selector(alertControllerWithTitle:message:preferredStyle:); Class meta=object_getClass(UIAlertController.class);
        if (!C27HookCanInstall(meta,selector,"@",@[@"@",@"@",@(@encode(UIAlertControllerStyle))])) return NO;
        gDSAlertDone=YES;
        MSHookMessageEx(meta,selector,(IMP)C27DSAlertCreate,(IMP *)&gDSAlertOriginal);
    }
    return gDSAlertOriginal!=NULL;
}
void C27DataSwitchRegisterHost(id module,C27FiveModuleHost *host) {
    if (!C27DSShell() || !module || !host) return;
    id controller=C27DSControllerForView(host.nativeHost); if (!C27DSIsController(controller)) return;
    C27DSWeakView *reference=[C27DSWeakView new]; reference.view=host.nativeHost;
    objc_setAssociatedObject(controller,&kDSHost,reference,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    C27DSInstallHooks(); C27DSApplyAppearance(controller);
}
void C27DataSwitchOpenForHost(C27FiveModuleHost *host) {
    if (!host) return; C27DSInstallHooks();
    id controller=C27DSControllerForView(host); if (!controller || C27DSEditing()) return;
    if (C27DSOpen(controller,host.nativeHost)) return;
    SEL selector=NSSelectorFromString(@"buttonTapped:forEvent:");
    if (C27DSMatch(class_getInstanceMethod(object_getClass(controller),selector),"v",@[@"@",@"@"]))
        ((void(*)(id,SEL,id,id))objc_msgSend)(controller,selector,nil,nil);
}
void C27DataSwitchInstallGestures(C27FiveModuleHost *host) {
    if (!host || !C27DSControllerForView(host)) return; C27DSInstallHooks(); C27DSInstallOnView(host);
}

static void C27DSInstallHooks(void) {
    if (!NSThread.isMainThread || !C27FiveIsPresented() || !C27FiveLiveShell()) return;
    Class cls=objc_getClass("CCSwitchDataModuleViewController");
    SEL selector=NSSelectorFromString(@"buttonTapped:forEvent:");
    if (!gDSButtonDone && C27DSMatch(class_getInstanceMethod(cls,selector),"v",@[@"@",@"@"])) {
        gDSButtonDone=YES; MSHookMessageEx(cls,selector,(IMP)C27DSButtonTapped,(IMP *)&gDSButtonOriginal);
    }
    selector=NSSelectorFromString(@"updatedMenuItems");
    if (!gDSItemsDone && C27DSMatch(class_getInstanceMethod(cls,selector),"@",@[])) {
        gDSItemsDone=YES; MSHookMessageEx(cls,selector,(IMP)C27DSUpdatedItems,(IMP *)&gDSItemsOriginal);
    }
    cls=objc_getClass("C27Shell"); selector=NSSelectorFromString(@"expandModuleView:");
    if (!gDSShellDone && C27DSMatch(class_getInstanceMethod(cls,selector),"v",@[@"@"])) {
        gDSShellDone=YES; MSHookMessageEx(cls,selector,(IMP)C27DSShellExpand,(IMP *)&gDSShellOriginal);
    }
    cls=objc_getClass("C27ButtonModuleView"); selector=@selector(didMoveToWindow);
    if (!gDSMoveDone && C27DSMatch(class_getInstanceMethod(cls,selector),"v",@[])) {
        gDSMoveDone=YES; MSHookMessageEx(cls,selector,(IMP)C27DSNativeMoved,(IMP *)&gDSMoveOriginal);
    }
    selector=@selector(layoutSubviews);
    if (!gDSLayoutDone && C27DSMatch(class_getInstanceMethod(cls,selector),"v",@[])) {
        gDSLayoutDone=YES; MSHookMessageEx(cls,selector,(IMP)C27DSNativeLayout,(IMP *)&gDSLayoutOriginal);
    }
    selector=NSSelectorFromString(@"performTapFromLongPress");
    if (!gDSLongDone && C27DSMatch(class_getInstanceMethod(cls,selector),"v",@[])) {
        gDSLongDone=YES; MSHookMessageEx(cls,selector,(IMP)C27DSNativeLong,(IMP *)&gDSLongOriginal);
    }
    selector=NSSelectorFromString(@"presentContextMenu");
    if (!gDSContextDone && C27DSMatch(class_getInstanceMethod(cls,selector),"v",@[])) {
        gDSContextDone=YES; MSHookMessageEx(cls,selector,(IMP)C27DSNativeContext,(IMP *)&gDSContextOriginal);
    }
    selector=@selector(contextMenuInteraction:configurationForMenuAtLocation:);
    if (!gDSConfigurationDone && C27DSMatch(class_getInstanceMethod(cls,selector),"@",@[@"@",@"{CGPoint=dd}"])) {
        gDSConfigurationDone=YES;
        MSHookMessageEx(cls,selector,(IMP)C27DSNativeConfiguration,(IMP *)&gDSConfigurationOriginal);
    }
    // Factories and per-presenter capture are installed on an actual tap only.
}
void C27DataSwitchActivate(void) {
    if (!C27DSShell()) return;
    C27DSInstallHooks();
    // Existing native wrappers may already be on-screen before these hooks
    // attach. Discover only the current Shell's existing moduleViews graph.
    id views=C27DSObject(C27DSShell(),@"moduleViews");
    if ([views isKindOfClass:NSArray.class]) for (id wrapper in [(NSArray *)views copy]) {
        if (![wrapper isKindOfClass:UIView.class]) continue;
        id content=C27DSObject(wrapper,@"contentView");
        if ([content isKindOfClass:UIView.class]) C27DSNativeTry(content);
    }
    C27PowerMenuInstall();
}
