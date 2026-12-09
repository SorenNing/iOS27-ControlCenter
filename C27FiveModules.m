#import "C27Five.h"
#import "C27GlyphSources.h"
#import "C27GlyphGeometry.h"
#import "C27PressDriver.h"
#import "C27HookRuntime.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <string.h>

extern void MSHookMessageEx(Class,SEL,IMP,IMP *);
UIView *C27FiveNativeMaterial(NSString *recipe) {
    typedef UIView *(*Factory)(NSString *,CGFloat);
    Factory factory=(Factory)dlsym(RTLD_DEFAULT,"C27Material");
    if (!factory) {
        Class cls=objc_getClass("C27ConnectivityView"); const char *path=cls?class_getImageName(cls):NULL;
        void *image=path?dlopen(path,RTLD_LAZY|RTLD_NOLOAD):NULL;
        if (image) { factory=(Factory)dlsym(image,"C27Material"); dlclose(image); }
    }
    UIView *view=nil; if (factory) { @try { view=factory(recipe?:@"modulesSheer",1.0); } @catch (__unused NSException *e) {} }
    if (![view isKindOfClass:UIView.class]) view=[[UIView alloc] initWithFrame:CGRectZero];
    view.userInteractionEnabled=NO; return view;
}
static char kModuleOwner;
static BOOL gPresented;
static NSHashTable<C27FiveModuleHost *> *gHosts;
static void C27CompactSync(C27FiveModuleHost *);
static void C27Isolation(C27FiveModuleHost *);
static void C27RestoreLiveGlyph(C27FiveModuleHost *);
static BOOL C27UseLiveGlyph(C27FiveModuleHost *,UIView *);
static BOOL C27Method(id,SEL,const char *,NSArray<NSString *> *);
static BOOL C27State(id,NSString *,BOOL);
static id C27Object(id,NSString *);
static void C27Void(id,NSString *);
static void C27Set(id,NSString *,id);
static C27FiveModuleHost *C27Owner(id);
extern BOOL C27CellularRateOpenForController(id controller,UIView *source);
static BOOL C27RateController(id controller) {
    Class cls=objc_getClass("CCCellularRateModuleViewController");
    return cls && [controller isKindOfClass:cls];
}

@interface C27FiveModuleHost () <UIGestureRecognizerDelegate,UIContextMenuInteractionDelegate>
@property(nonatomic,copy,readwrite) NSString *slotID;
@property(nonatomic,copy,readwrite) NSString *failure;
@property(nonatomic,strong,readwrite) UIView *nativeHost;
@property(nonatomic,strong) UIView *moduleView;
@property(nonatomic,strong) UIControl *roundButton;
@property(nonatomic,strong) id instance;
@property(nonatomic) BOOL syncing;
@property(nonatomic) BOOL closed;
@property(nonatomic,strong) UIImage *sourceGlyph;
@property(nonatomic,strong) UIImage *boundedGlyph;
@property(nonatomic) CGFloat glyphSide;
@property(nonatomic,strong) UIView *glyphContainer;
@property(nonatomic,strong) UIView *liveGlyph;
@property(nonatomic,strong) UIView *glyphHome;
@property(nonatomic) NSUInteger glyphHomeIndex;
@property(nonatomic) CGAffineTransform glyphHomeTransform;
@property(nonatomic) CATransform3D glyphHomeLayerTransform;
@property(nonatomic) CGPoint glyphHomeCenter;
@property(nonatomic) CGRect glyphHomeBounds;
@property(nonatomic) UIViewAutoresizing glyphHomeAutoresizing;
@property(nonatomic,copy) NSArray<NSLayoutConstraint *> *glyphHomeConstraints;
- (BOOL)canHold;
@end
static const char *C27Type(const char *t) { if (!t) return ""; while (*t && strchr("rnNoORV",*t)) t++; return t; }
static BOOL C27EqualType(const char *a,const char *b) {
    a=C27Type(a); if (!strcmp(b,"@")) return a[0]=='@' && a[1]!='?';
    if (!strcmp(b,"B")) return !strcmp(a,"B") || !strcmp(a,"c"); return !strcmp(a,b);
}
static BOOL C27Method(id object,SEL sel,const char *ret,NSArray<NSString *> *args) {
    Method m=object?class_getInstanceMethod(object_getClass(object),sel):NULL;
    if (!m || method_getNumberOfArguments(m)!=args.count+2) return NO;
    char *t=method_copyReturnType(m); BOOL valid=C27EqualType(t,ret); free(t);
    for (NSUInteger i=0;valid && i<args.count;i++) { t=method_copyArgumentType(m,(unsigned)i+2); valid=C27EqualType(t,args[i].UTF8String); free(t); }
    return valid;
}
static id C27Object(id object,NSString *name) {
    SEL sel=NSSelectorFromString(name); if (!C27Method(object,sel,"@",@[])) return nil;
    @try { return ((id(*)(id,SEL))objc_msgSend)(object,sel); } @catch (__unused NSException *e) { return nil; }
}
static void C27Void(id object,NSString *name) { SEL sel=NSSelectorFromString(name); if (C27Method(object,sel,"v",@[])) ((void(*)(id,SEL))objc_msgSend)(object,sel); }
static void C27Set(id object,NSString *name,id value) { SEL sel=NSSelectorFromString(name); if (C27Method(object,sel,"v",@[@"@"])) ((void(*)(id,SEL,id))objc_msgSend)(object,sel,value); }
static BOOL C27State(id object,NSString *name,BOOL fallback) { SEL sel=NSSelectorFromString(name); return C27Method(object,sel,"B",@[])?((BOOL(*)(id,SEL))objc_msgSend)(object,sel):fallback; }
static id C27Shell(void) { return C27FiveLiveShell(); }
static BOOL C27Editing(void) { return C27State(C27Shell(),@"isEditing",NO); }
static C27FiveModuleHost *C27Owner(id object) { NSHashTable *refs=objc_getAssociatedObject(object,&kModuleOwner); return refs.anyObject; }
static BOOL C27Detached(C27FiveModuleHost *host) { return host.nativeHost && host.moduleView && ![host.nativeHost isDescendantOfView:host.moduleView]; }
static BOOL C27Expanded(C27FiveModuleHost *host) { return C27State(host.nativeHost,@"isExpanded",NO) || C27Detached(host); }
static id C27Controller(C27FiveModuleHost *host) { return C27FiveGet(host.nativeHost,@"_vc"); }
static id C27Module(C27FiveModuleHost *host) { return C27FiveGet(host.nativeHost,@"_module")?:host.instance; }
static UIControl *C27FirstControl(UIView *view,NSUInteger depth) {
    if (!view || depth>6) return nil;
    if ([view isKindOfClass:UIControl.class]) return (UIControl *)view;
    for (UIView *child in view.subviews) { UIControl *control=C27FirstControl(child,depth+1); if (control) return control; }
    return nil;
}
static id C27Button(C27FiveModuleHost *host) {
    id vc=C27Controller(host); id button=C27Object(vc,@"buttonView")?:C27Object(vc,@"compactButton");
    if (!button && [vc isKindOfClass:UIViewController.class]) button=C27FirstControl([(UIViewController *)vc viewIfLoaded],0);
    return button;
}
static void C27Remember(id object,C27FiveModuleHost *host) {
    if (!object) return; NSHashTable *refs=[NSHashTable weakObjectsHashTable]; [refs addObject:host];
    objc_setAssociatedObject(object,&kModuleOwner,refs,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static UIImage *C27ImageInView(UIView *view,NSUInteger depth) {
    if (!view || depth>7) return nil;
    if ([view isKindOfClass:UIImageView.class]) { UIImage *image=C27GlyphImageIfVisible([(UIImageView *)view image]); if (image) return image; }
    for (UIView *sub in view.subviews) { UIImage *image=C27ImageInView(sub,depth+1); if (image) return image; }
    return nil;
}
static UIImage *C27Glyph(C27FiveModuleHost *host,BOOL selected) {
    id vc=C27Controller(host), module=C27Module(host), button=C27Button(host);
    NSArray *sources=@[button?:NSNull.null,vc?:NSNull.null,module?:NSNull.null,host.instance?:NSNull.null];
    for (id source in sources) {
        UIImage *image=selected?C27GlyphImageIfVisible(C27Object(source,@"selectedGlyphImage")):nil;
        if (!image) image=C27GlyphImageIfVisible(C27Object(source,@"glyphImage"));
        if (!image) image=C27GlyphImageIfVisible(C27Object(source,@"iconGlyph"));
        if (image) return image;
    }
    UIImage *image=[button isKindOfClass:UIButton.class]?C27GlyphImageIfVisible([(UIButton *)button currentImage]):nil;
    if (!image && [button isKindOfClass:UIView.class]) image=C27ImageInView(button,0);
    if (!image && [vc isKindOfClass:UIViewController.class]) image=C27ImageInView([(UIViewController *)vc viewIfLoaded],0);
    if (!image) image=C27GlyphImageIfVisible(C27Object(vc,@"c27ControlIconImage"));
    return image;
}
static CGFloat C27GlyphTarget(C27FiveModuleHost *host) {
    NSArray *buttons=C27FiveGet(host.owner,@"_buttons");
    id reference=[buttons isKindOfClass:NSArray.class] && buttons.count>2?buttons[2]:nil;
    UIImage *image=C27Object(reference,@"glyphImage");
    CGRect ink=C27GlyphImageVisibleBounds(image);
    CGFloat side=CGRectIsNull(ink)?0:MAX(ink.size.width,ink.size.height);
    // Fixed primary items use glyphScale 1.0. Compare their visible ink, not
    // their transparent UIImage canvas or a hidden auxiliary item's scale.
    return isfinite(side) && side>0 && side<100?side:25.0;
}
static CGFloat C27GlyphLegacyTarget(C27FiveModuleHost *host) {
    NSArray *buttons=C27FiveGet(host.owner,@"_buttons");
    id reference=[buttons isKindOfClass:NSArray.class] && buttons.count>2?buttons[2]:nil;
    UIImage *image=C27Object(reference,@"glyphImage");
    CGFloat side=[image isKindOfClass:UIImage.class]?MAX(image.size.width,image.size.height):0;
    return isfinite(side) && side>0 && side<100?side:25.0;
}
static UIImage *C27BoundedGlyph(UIImage *source,CGFloat legacyTarget,CGFloat referenceInk) {
    CGRect ink=C27GlyphImageVisibleBounds(source);
    CGFloat desired=C27GlyphDesiredVisibleSide(MAX(ink.size.width,ink.size.height),
        MAX(source.size.width,source.size.height),legacyTarget,referenceInk);
    return desired>0?C27GlyphImageWithVisibleSide(source,desired):nil;
}
static void C27RestoreLiveGlyph(C27FiveModuleHost *host) {
    UIView *glyph=host.liveGlyph, *home=host.glyphHome;
    if (glyph && home && glyph.superview==host.glyphContainer) {
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        [UIView performWithoutAnimation:^{
            [home insertSubview:glyph atIndex:MIN(host.glyphHomeIndex,home.subviews.count)];
            glyph.bounds=host.glyphHomeBounds;
            glyph.transform=host.glyphHomeTransform; glyph.layer.transform=host.glyphHomeLayerTransform;
            glyph.center=host.glyphHomeCenter; glyph.autoresizingMask=host.glyphHomeAutoresizing;
            [NSLayoutConstraint activateConstraints:host.glyphHomeConstraints];
        }];
        [CATransaction commit]; [home setNeedsLayout];
    }
    // If UIKit already reparented the view, it owns the new geometry. Do not
    // overwrite it with a compact snapshot or pull it out of an expanded card.
    if (glyph) { host.sourceGlyph=nil; host.boundedGlyph=nil; }
    host.liveGlyph=nil; host.glyphHome=nil; host.glyphHomeConstraints=nil; host.glyphContainer.hidden=YES;
}
static NSArray<NSLayoutConstraint *> *C27GlyphParentConstraints(UIView *glyph) {
    NSMutableArray *result=[NSMutableArray array];
    for (UIView *parent=glyph.superview;parent;parent=parent.superview) for (NSLayoutConstraint *c in parent.constraints)
        if (c.active && (c.firstItem==glyph || c.secondItem==glyph)) [result addObject:c];
    return result;
}
static BOOL C27UseLiveGlyph(C27FiveModuleHost *host,UIView *glyph) {
    if (C27Expanded(host)) { C27RestoreLiveGlyph(host); return NO; }
    if (!glyph || !glyph.superview) { C27RestoreLiveGlyph(host); return NO; }
    CGRect ink=C27GlyphPackageVisibleBounds(glyph);
    if (CGRectIsNull(ink) || CGRectIsEmpty(ink)) { C27RestoreLiveGlyph(host); return NO; }
    if (host.liveGlyph!=glyph || glyph.superview!=host.glyphContainer) {
        C27RestoreLiveGlyph(host);
        if (!host.glyphContainer) {
            host.glyphContainer=[[UIView alloc] initWithFrame:CGRectZero];
            host.glyphContainer.userInteractionEnabled=NO; host.glyphContainer.backgroundColor=UIColor.clearColor;
            [host.roundButton addSubview:host.glyphContainer];
        }
        host.glyphHome=glyph.superview;host.glyphHomeIndex=[glyph.superview.subviews indexOfObjectIdenticalTo:glyph];
        host.glyphHomeTransform=glyph.transform;host.glyphHomeLayerTransform=glyph.layer.transform;
        host.glyphHomeCenter=glyph.center;host.glyphHomeBounds=glyph.bounds;
        host.glyphHomeAutoresizing=glyph.autoresizingMask;host.glyphHomeConstraints=C27GlyphParentConstraints(glyph);
        host.liveGlyph=glyph;
        [NSLayoutConstraint deactivateConstraints:host.glyphHomeConstraints];
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        [UIView performWithoutAnimation:^{ [host.glyphContainer addSubview:glyph]; glyph.autoresizingMask=UIViewAutoresizingNone; }];
        [CATransaction commit];
    }
    // Keep CCUICAPackageView.scale, its original transform and every animation
    // layer intact. Converting actual ink into our container includes all inner
    // package scale/sublayerTransform/anchorPoint values (including non-1 ones).
    CGRect painted=[glyph.layer convertRect:ink toLayer:host.glyphContainer.layer];
    CGFloat side=MAX(painted.size.width,painted.size.height);
    if (!isfinite(side) || side<=0 || !isfinite(painted.origin.x) || !isfinite(painted.origin.y)) { C27RestoreLiveGlyph(host); return NO; }
    CGFloat localSide=MAX(ink.size.width,ink.size.height),canvas=MAX(glyph.bounds.size.width,glyph.bounds.size.height);
    CGFloat target=C27GlyphDesiredVisibleSide(localSide,canvas,C27GlyphLegacyTarget(host),C27GlyphTarget(host));
    if (!isfinite(target) || target<=0) { C27RestoreLiveGlyph(host); return NO; }
    CGFloat scale=target/side;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        host.glyphContainer.transform=CGAffineTransformIdentity;
        host.glyphContainer.bounds=CGRectMake(0,0,side,side);
        CGPoint anchor=host.glyphContainer.layer.anchorPoint;
        host.glyphContainer.bounds=CGRectMake(CGRectGetMidX(painted)-anchor.x*side,CGRectGetMidY(painted)-anchor.y*side,side,side);
        host.glyphContainer.center=CGPointMake(CGRectGetMidX(host.roundButton.bounds),CGRectGetMidY(host.roundButton.bounds));
        host.glyphContainer.transform=CGAffineTransformMakeScale(scale,scale); host.glyphContainer.hidden=NO;
        C27Set(host.roundButton,@"setGlyphImage:",nil);
        [host.roundButton bringSubviewToFront:host.glyphContainer];
    }];
    [CATransaction commit]; return YES;
}
static void C27CompactSync(C27FiveModuleHost *host) {
    if (!C27FiveIsPresented() || !host || host.closed || host.syncing || !host.roundButton) return;
    host.syncing=YES;
    @try {
        id vc=C27Controller(host), module=C27Module(host), button=C27Button(host);
        C27Remember(button,host); C27Remember(vc,host); C27Remember(module,host);
        BOOL selected=C27State(button,@"isSelected",C27State(vc,@"isSelected",C27State(module,@"isSelected",NO)));
        BOOL enabled=C27State(button,@"isEnabled",C27State(vc,@"isEnabled",YES));
        host.roundButton.selected=selected; host.roundButton.enabled=enabled;
        NSArray *buttons=C27FiveGet(host.owner,@"_buttons");
        UIColor *color=[buttons isKindOfClass:NSArray.class] && buttons.count>2?C27Object(buttons[2],@"highlightColor"):nil;
        if ([color isKindOfClass:UIColor.class]) C27Set(host.roundButton,@"setHighlightColor:",color);
        if (C27Expanded(host)) { C27RestoreLiveGlyph(host); return; }
        // Use the module's visible native source, rather than its off-screen
        // UIImage alternative. Modules with an active package also expose a
        // small static glyph; preferring that image discarded the real sizing.
        UIView *package=C27GlyphPackageView(button);
        if (package && C27UseLiveGlyph(host,package)) return;
        C27RestoreLiveGlyph(host);
        UIImage *image=C27Glyph(host,selected);
        if (!image) image=C27GlyphFallbackForSlot(host.slotID);
        CGFloat reference=C27GlyphTarget(host),legacy=C27GlyphLegacyTarget(host);
        CGFloat metric=reference+legacy*1024;
        if (image && (host.sourceGlyph!=image || fabs(host.glyphSide-metric)>.01)) {
            host.sourceGlyph=image; host.glyphSide=metric; host.boundedGlyph=C27BoundedGlyph(image,legacy,reference);
            C27Set(host.roundButton,@"setGlyphImage:",host.boundedGlyph);
        }
        SEL scale=NSSelectorFromString(@"setGlyphScale:");
        if (C27Method(host.roundButton,scale,"v",@[@"d"])) ((void(*)(id,SEL,double))objc_msgSend)(host.roundButton,scale,1.0);
    } @finally { host.syncing=NO; }
}
static void C27Isolation(C27FiveModuleHost *host) {
    if (!host || host.closed || !host.moduleView) return;
    // Original surface remains untouched. Only its outer compact wrapper is
    // hidden; when Shell reparents content to its expanded container it is
    // fully visible, with the original platter/material and controller intact.
    host.moduleView.hidden=YES;
    host.moduleView.userInteractionEnabled=NO;
    C27CompactSync(host);
}
static void (*oLayout)(id,SEL), (*oRefresh)(id,SEL), (*oMove)(id,SEL), (*oPrepare)(id,SEL), (*oState)(id,SEL);
static void (*oExpanded)(id,SEL,BOOL);
static void (*oObserve)(id,SEL,NSString *,id,NSDictionary *,void *);
static BOOL (*oAppearance)(id,SEL);
static void C27NativeLayout(id self,SEL cmd) { if (oLayout) oLayout(self,cmd); C27Isolation(C27Owner(self)); }
static void C27NativeRefresh(id self,SEL cmd) { if (oRefresh) oRefresh(self,cmd); C27CompactSync(C27Owner(self)); }
static void C27NativeMove(id self,SEL cmd) { if (oMove) oMove(self,cmd); C27Isolation(C27Owner(self)); }
static void C27NativeState(id self,SEL cmd) { if (oState) oState(self,cmd); C27CompactSync(C27Owner(self)); }
static void C27NativePrepare(id self,SEL cmd) {
    C27RestoreLiveGlyph(C27Owner(self));
    if (oPrepare) oPrepare(self,cmd);
}
static void C27NativeExpanded(id self,SEL cmd,BOOL expanded) { if (oExpanded) oExpanded(self,cmd,expanded); C27Isolation(C27Owner(self)); }
static void C27NativeObserve(id self,SEL cmd,NSString *path,id object,NSDictionary *change,void *context) {
    if (oObserve) oObserve(self,cmd,path,object,change,context); C27CompactSync(C27Owner(self));
}
static BOOL C27NativeAppearance(id self,SEL cmd) {
    C27FiveModuleHost *host=C27Owner(self);
    if (!host) return oAppearance?oAppearance(self,cmd):NO;
    if (!gPresented || !C27FiveIsPresented()) return NO;
    if (C27Expanded(host)) return host.nativeHost.window && !host.closed;
    return gPresented && host.window && !host.hidden && !host.closed && host.alpha>.01;
}
void C27FiveInstallModuleHooks(void) {
    if (!gHosts) gHosts=[NSHashTable weakObjectsHashTable];
    Class cls=objc_getClass("C27ButtonModuleView"); if (!cls) return;
    static BOOL done[8];
    NSString *names[8]={@"layoutSubviews",@"refresh",@"didMoveToWindow",@"prepareToExpand",@"_toggleStateChanged",@"setExpanded:",@"observeValueForKeyPath:ofObject:change:context:",@"_wantsAppearance"};
    IMP hooks[8]={(IMP)C27NativeLayout,(IMP)C27NativeRefresh,(IMP)C27NativeMove,(IMP)C27NativePrepare,(IMP)C27NativeState,(IMP)C27NativeExpanded,(IMP)C27NativeObserve,(IMP)C27NativeAppearance};
    IMP *originals[8]={(IMP *)&oLayout,(IMP *)&oRefresh,(IMP *)&oMove,(IMP *)&oPrepare,(IMP *)&oState,(IMP *)&oExpanded,(IMP *)&oObserve,(IMP *)&oAppearance};
    for (NSUInteger i=0;i<8;i++) if (!done[i]) {
        SEL sel=NSSelectorFromString(names[i]); NSArray<NSString *> *args=i==5?@[@"B"]:i==6?@[@"@",@"@",@"@",@"^v"]:@[];
        if (!C27HookCanInstall(cls,sel,i==7?"B":"v",args)) continue;
        done[i]=YES; MSHookMessageEx(cls,sel,hooks[i],originals[i]);
    }
}
void C27FiveModulesSetPresented(BOOL presented) {
    gPresented=presented;
    for (C27FiveModuleHost *host in gHosts.allObjects) {
        if (presented && host.window && !host.hidden) [host refresh];
        else { C27RestoreLiveGlyph(host); C27Void(host.nativeHost,@"controlCenterDidDismiss"); }
    }
}
static BOOL C27HasSlider(UIView *view,NSUInteger depth) {
    if (!view || depth>8) return NO;
    NSString *name=NSStringFromClass(view.class).lowercaseString;
    if ([view isKindOfClass:UISlider.class] || [name containsString:@"slider"] || [name containsString:@"nowplaying"]) return YES;
    for (UIView *child in view.subviews) if (C27HasSlider(child,depth+1)) return YES;
    return NO;
}
@implementation C27FiveModuleHost
- (instancetype)initWithSlotID:(NSString *)slotID owner:(UIView *)owner {
    if (!C27FiveIsPresented() || (!owner.window && !C27FiveIsPreparing())) return nil;
    if (!(self=[super initWithFrame:CGRectZero])) return nil;
    _slotID=[slotID copy]; _owner=owner; self.backgroundColor=UIColor.clearColor; self.clipsToBounds=NO;
    C27FiveInstallModuleHooks(); Class round=objc_getClass("C27RoundButton");
    if (round && [round isSubclassOfClass:UIControl.class]) self.roundButton=[(UIControl *)[round alloc] initWithFrame:CGRectZero];
    [self.roundButton addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
    NSString *identifier=C27FiveModuleID(slotID); NSDictionary *entry=C27FiveEntry(slotID); id shell=C27Shell();
    SEL create=NSSelectorFromString(@"_instantiateModuleWithIdentifier:"),wrap=NSSelectorFromString(@"_makeModuleViewForIdentifier:size:instance:gallery:");
    @try {
        if (!identifier || !entry || C27FiveExcluded(identifier,entry[@"principal"])) self.failure=@"该项不支持圆形槽位";
        else if (!self.roundButton || !C27Method(shell,create,"@",@[@"@"]) || !C27Method(shell,wrap,"@",@[@"@",@"q",@"@",@"B"])) self.failure=@"原插件模块入口不可用";
        else {
            self.instance=((id(*)(id,SEL,id))objc_msgSend)(shell,create,identifier);
            id wrapper=self.instance?((id(*)(id,SEL,id,long long,id,BOOL))objc_msgSend)(shell,wrap,identifier,0,self.instance,NO):nil;
            UIView *native=C27Object(wrapper,@"contentView"); Class nativeClass=objc_getClass("C27ButtonModuleView");
            id vc=C27FiveGet(native,@"_vc"); UIView *probe=[vc isKindOfClass:UIViewController.class]?[(UIViewController *)vc viewIfLoaded]:nil;
            if (![wrapper isKindOfClass:UIView.class] || !nativeClass || ![native isKindOfClass:nativeClass]) self.failure=@"原模块未创建圆形内容";
            else if (C27HasSlider(probe,0)) self.failure=@"滑杆或播放器不支持圆形槽位";
            else {
                self.moduleView=wrapper; self.nativeHost=native; C27Remember(native,self);
                self.moduleView.hidden=YES; self.moduleView.userInteractionEnabled=NO;
                [self addSubview:self.moduleView]; [gHosts addObject:self];
                C27DataSwitchRegisterHost(C27Module(self),self);
            }
        }
    } @catch (__unused NSException *e) { self.failure=@"原模块初始化异常"; }
    if (self.roundButton) [self addSubview:self.roundButton];
    __weak C27FiveModuleHost *weakHost=self;
    C27PressAttach(self.roundButton,^BOOL{
        C27FiveModuleHost *host=weakHost;
        return host && [host canHold];
    },^{ [weakHost openNativePanel]; });
    if (self.failure) {
        self.roundButton.enabled=NO; self.instance=nil;
        UILabel *label=[[UILabel alloc] initWithFrame:self.bounds]; label.text=@"不可用"; label.font=[UIFont systemFontOfSize:10]; label.textColor=UIColor.secondaryLabelColor; label.textAlignment=NSTextAlignmentCenter;
        label.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight; [self addSubview:label];
    }
    self.accessibilityLabel=entry[@"title"]?:identifier;
    if (identifier.length) {
        NSString *key=[@"Capability." stringByAppendingString:identifier]; NSDictionary *value=@{@"available":@(!self.failure),@"reason":self.failure?:@""};
        CFPreferencesSetAppValue((__bridge CFStringRef)key,(__bridge CFPropertyListRef)value,(__bridge CFStringRef)C27FiveDomain);
        CFPreferencesAppSynchronize((__bridge CFStringRef)C27FiveDomain);
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];if (!CGRectEqualToRect(self.roundButton.frame,self.bounds)) self.roundButton.frame=self.bounds;
    C27PressUpdate(self.roundButton,!self.closed && !self.failure && !C27Editing() && !C27Expanded(self));
    if (!C27Expanded(self)) {
        self.moduleView.transform=CGAffineTransformIdentity; self.moduleView.frame=self.bounds;
        [self.moduleView setNeedsLayout]; [self.moduleView layoutIfNeeded];
    }
    C27Isolation(self);
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window && gPresented) [self refresh];
    else if (!self.window) { C27RestoreLiveGlyph(self); C27Void(self.nativeHost,@"controlCenterDidDismiss"); }
}
- (BOOL)isDataSwitch { Class cls=objc_getClass("CCSwitchDataModuleViewController"); return cls && [C27Controller(self) isKindOfClass:cls]; }
- (void)tap:(id)sender {
    (void)sender; if (!C27FiveIsPresented() || C27Editing() || self.closed || self.failure) return;
    if (C27RateController(C27Controller(self))) { C27CellularRateOpenForController(C27Controller(self),self.nativeHost); return; }
    if ([self isDataSwitch]) { C27DataSwitchOpenForHost(self); return; }
    id button=C27Button(self); id vc=C27Controller(self); SEL action=NSSelectorFromString(@"buttonTapped:forEvent:");
    if (C27Method(vc,action,"v",@[@"@",@"@"])) ((void(*)(id,SEL,id,id))objc_msgSend)(vc,action,button,nil);
    else if ([button isKindOfClass:UIControl.class]) {
        UIControlEvents events=[(UIControl *)button allControlEvents];
        [(UIControl *)button sendActionsForControlEvents:(events&UIControlEventTouchUpInside)?UIControlEventTouchUpInside:UIControlEventPrimaryActionTriggered];
    } else {
        SEL selected=NSSelectorFromString(@"setSelected:"); id module=C27Module(self);
        if (C27Method(module,selected,"v",@[@"B"])) ((void(*)(id,SEL,BOOL))objc_msgSend)(module,selected,!C27State(module,@"isSelected",NO));
    }
    C27CompactSync(self);
}
- (BOOL)canHold {
    if (!C27FiveIsPresented() || self.closed || self.failure || !self.window || self.hidden || !self.userInteractionEnabled || C27Editing() || C27Expanded(self)) return NO;
    if (C27RateController(C27Controller(self)) || [self isDataSwitch] || C27State(self.nativeHost,@"hasContextMenu",NO) || C27State(self.nativeHost,@"canExpand",NO)) return YES;
    // Preserve explicitly supported controller long-press actions; a simple
    // toggle with no panel must never be toggled a second time by a hold.
    return C27Method(C27Controller(self),NSSelectorFromString(@"c27PerformLongPress"),"B",@[]);
}
- (void)openNativePanel {
    if (![self canHold]) return;
    if (C27RateController(C27Controller(self))) { C27CellularRateOpenForController(C27Controller(self),self.nativeHost); return; }
    if ([self isDataSwitch]) { C27DataSwitchOpenForHost(self); return; }
    if (C27State(self.nativeHost,@"hasContextMenu",NO)) {
        __weak C27FiveModuleHost *weakHost=self;
        C27PressPresentMenu(self.roundButton,^UIContextMenuConfiguration *(UIContextMenuInteraction *interaction,CGPoint point){
            return [weakHost contextMenuInteraction:interaction configurationForMenuAtLocation:point];
        });return;
    }
    if (C27State(self.nativeHost,@"canExpand",NO)) {
        SEL expand=NSSelectorFromString(@"expandModuleView:"); id shell=C27Shell();
        if (C27Method(shell,expand,"v",@[@"@"])) {
            ((void(*)(id,SEL,id))objc_msgSend)(shell,expand,self.moduleView);
            C27Isolation(self); return;
        }
    }
    // Preserve the native module's own c27PerformLongPress/tap fallback.
    C27Void(self.nativeHost,@"performTapFromLongPress"); C27CompactSync(self);
}
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)point {
    if (C27Editing() || self.closed || self.failure) return nil;
    if ([self isDataSwitch]) { C27DataSwitchOpenForHost(self); return nil; }
    if (!C27State(self.nativeHost,@"hasContextMenu",NO)) return nil;
    SEL configure=@selector(contextMenuInteraction:configurationForMenuAtLocation:);
    if (C27Method(self.nativeHost,configure,"@",@[@"@",@"{CGPoint=dd}"]))
        return ((id(*)(id,SEL,id,CGPoint))objc_msgSend)(self.nativeHost,configure,interaction,point);
    return nil;
}
- (id)c27ModuleInstance { return C27Module(self); }
- (void)refresh {
    if (!gPresented || !self.window || self.hidden || self.closed) return;
    C27Void(self.nativeHost,@"refresh"); C27Void(self.nativeHost,@"ensureAppeared"); C27CompactSync(self); C27Isolation(self);
}
- (void)close {
    if (self.closed) return;
    C27PressUpdate(self.roundButton,NO);C27RestoreLiveGlyph(self); self.closed=YES;
    C27Void(self.nativeHost,@"controlCenterDidDismiss");
    for (id object in @[self.nativeHost?:NSNull.null,C27Controller(self)?:NSNull.null,C27Module(self)?:NSNull.null,C27Button(self)?:NSNull.null])
        if (C27Owner(object)==self) objc_setAssociatedObject(object,&kModuleOwner,nil,OBJC_ASSOCIATION_ASSIGN);
    [self.moduleView removeFromSuperview]; self.moduleView=nil; self.nativeHost=nil; self.instance=nil; [self removeFromSuperview];
}
@end
