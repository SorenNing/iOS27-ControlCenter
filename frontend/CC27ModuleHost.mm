#import "CC27ModuleHost.h"
#import "CC27ModuleCatalog.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <spawn.h>

static const void *kCC27AdoptedOwnerTagKey = &kCC27AdoptedOwnerTagKey;

// Forward declarations
static UIViewController * _Nullable CC27FindCollectionVCInOverlay(UIViewController *overlayVC);
static NSDictionary * _Nullable CC27SafeDictIvar(id obj, NSString *key);
static void CC27ApplyCornerRadiusToContainerVC(UIViewController *vc, CGFloat radius);

static UIViewController *CC27FindCollectionVCInOverlay(UIViewController *overlayVC) {
    if (!overlayVC) return nil;
    Class colCls = NSClassFromString(@"CCUIModuleCollectionViewController");
    if (!colCls) return nil;
    for (UIViewController *child in overlayVC.childViewControllers) {
        if ([child isKindOfClass:colCls]) return child;
    }
    @try {
        id candidate = [overlayVC valueForKey:@"_moduleCollectionViewController"];
        if ([candidate isKindOfClass:colCls]) return (UIViewController *)candidate;
    } @catch (__unused NSException *ex) {}
    return nil;
}

static NSDictionary *CC27SafeDictIvar(id obj, NSString *key) {
    if (!obj || !key.length) return nil;
    @try {
        id val = [obj valueForKey:key];
        if ([val isKindOfClass:NSDictionary.class]) return (NSDictionary *)val;
    } @catch (__unused NSException *ex) {}
    return nil;
}

static void CC27ApplyCornerRadiusToContainerVC(UIViewController *vc, CGFloat radius) {
    if (!vc) return;
    @try {
        id contentContainer = [vc valueForKey:@"contentContainerView"];
        if (contentContainer && [contentContainer respondsToSelector:@selector(setCompactContinuousCornerRadius:)]) {
            ((void (*)(id, SEL, CGFloat))objc_msgSend)(contentContainer, @selector(setCompactContinuousCornerRadius:), radius);
        }
        id contentVC = [vc valueForKey:@"contentViewController"];
        if (contentVC && [contentVC respondsToSelector:@selector(setCompactContinuousCornerRadius:)]) {
            ((void (*)(id, SEL, CGFloat))objc_msgSend)(contentVC, @selector(setCompactContinuousCornerRadius:), radius);
        }
    } @catch (__unused NSException *ex) {}
}

@interface CC27ModuleHost ()
@property (nonatomic, weak) UIViewController *overlayVC;
@property (nonatomic, weak) UIViewController *collectionVC;
@property (nonatomic, strong) NSMapTable<NSString *, UIView *> *hostViewsByModuleId;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *ownerTagByModuleId;
@end

@implementation CC27ModuleHost

+ (instancetype)sharedHost {
    static CC27ModuleHost *sHost = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sHost = [[CC27ModuleHost alloc] init];
    });
    return sHost;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _hostViewsByModuleId = [NSMapTable strongToWeakObjectsMapTable];
        _ownerTagByModuleId = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)attachOverlayController:(UIViewController *)overlayVC {
    self.overlayVC = overlayVC;
    self.collectionVC = CC27FindCollectionVCInOverlay(overlayVC);
    [CC27ModuleCatalog.sharedCatalog refreshFromSystemRepository];
}

- (UIViewController *)overlayController {
    return self.overlayVC;
}

- (UIViewController *)collectionController {
    if (!self.collectionVC && self.overlayVC) {
        self.collectionVC = CC27FindCollectionVCInOverlay(self.overlayVC);
    }
    return self.collectionVC;
}

- (UIViewController *)containerViewControllerForModuleId:(NSString *)moduleId {
    if (!moduleId.length) return nil;
    UIViewController *colVC = [self collectionController];
    if (!colVC) return nil;
    NSDictionary *map = CC27SafeDictIvar(colVC, @"_moduleViewControllerByIdentifier");
    id vc = map[moduleId];
    return [vc isKindOfClass:UIViewController.class] ? (UIViewController *)vc : nil;
}

- (UIView *)adoptModuleViewForModuleId:(NSString *)moduleId
                              ownerTag:(NSString *)tileUid
                            targetHost:(UIView *)hostView {
    if (!moduleId.length || !tileUid.length || !hostView) return nil;
    UIViewController *colVC = [self collectionController];
    if (!colVC) return nil;

    // Prevent two tiles from fighting over the exact same native CCUIContentModuleContainerViewController
    NSString *existingOwner = self.ownerTagByModuleId[moduleId];
    if (existingOwner.length && ![existingOwner isEqualToString:tileUid]) {
        UIView *existingHost = [self.hostViewsByModuleId objectForKey:moduleId];
        if (existingHost && existingHost.window) {
            return nil;
        }
    }

    NSDictionary *containerViews = CC27SafeDictIvar(colVC, @"_moduleContainerViewByIdentifier");
    UIView *moduleView = nil;
    id rawContainer = containerViews[moduleId];
    if ([rawContainer isKindOfClass:UIView.class]) {
        moduleView = (UIView *)rawContainer;
    }

    UIViewController *containerVC = [self containerViewControllerForModuleId:moduleId];
    if (!moduleView && containerVC) {
        moduleView = containerVC.view;
    }
    if (!moduleView) {
        [self ensureSystemModuleLoaded:moduleId];
        return nil;
    }

    self.ownerTagByModuleId[moduleId] = tileUid;
    [self.hostViewsByModuleId setObject:hostView forKey:moduleId];
    objc_setAssociatedObject(moduleView, kCC27AdoptedOwnerTagKey, tileUid, OBJC_ASSOCIATION_COPY_NONATOMIC);

    if (moduleView.superview != hostView) {
        [moduleView removeFromSuperview];
        moduleView.translatesAutoresizingMaskIntoConstraints = YES;
        moduleView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [hostView addSubview:moduleView];
    }
    moduleView.hidden = NO;
    moduleView.alpha = 1.0;
    moduleView.userInteractionEnabled = YES;
    moduleView.frame = hostView.bounds;

    if (containerVC && containerVC.view && containerVC.view != moduleView) {
        containerVC.view.frame = moduleView.bounds;
    }

    CGFloat corner = hostView.layer.cornerRadius;
    if (corner > 0.0 && containerVC) {
        CC27ApplyCornerRadiusToContainerVC(containerVC, corner);
    }
    return moduleView;
}

- (void)releaseModuleViewForModuleId:(NSString *)moduleId ownerTag:(NSString *)tileUid {
    if (!moduleId.length) return;
    NSString *curOwner = self.ownerTagByModuleId[moduleId];
    if (curOwner.length && tileUid.length && ![curOwner isEqualToString:tileUid]) {
        return;
    }
    [self.ownerTagByModuleId removeObjectForKey:moduleId];
    [self.hostViewsByModuleId removeObjectForKey:moduleId];
}

- (void)ensureSystemModuleLoaded:(NSString *)moduleId {
    if (!moduleId.length) return;
    if ([self containerViewControllerForModuleId:moduleId]) return;

    // Ask Apple's official CCSModuleSettingsProvider to enable this module so iOS's own
    // CCUIModuleInstanceManager + CCUIModuleCollectionViewController loads it with a real context!
    Class providerCls = NSClassFromString(@"CCSModuleSettingsProvider");
    SEL sharedSel = NSSelectorFromString(@"sharedProvider");
    if (!providerCls || ![providerCls respondsToSelector:sharedSel]) return;
    id provider = ((id (*)(id, SEL))objc_msgSend)(providerCls, sharedSel);
    if (!provider) return;

    SEL getUserSel = NSSelectorFromString(@"orderedUserEnabledModuleIdentifiers");
    SEL getFixedSel = NSSelectorFromString(@"orderedFixedModuleIdentifiers");
    SEL setUserSel = NSSelectorFromString(@"setAndSaveOrderedUserEnabledModuleIdentifiers:");
    if (![provider respondsToSelector:getUserSel] || ![provider respondsToSelector:setUserSel]) return;

    NSArray *fixed = [provider respondsToSelector:getFixedSel]
        ? ((id (*)(id, SEL))objc_msgSend)(provider, getFixedSel)
        : @[];
    if ([fixed isKindOfClass:NSArray.class] && [fixed containsObject:moduleId]) {
        return;
    }

    NSArray *current = ((id (*)(id, SEL))objc_msgSend)(provider, getUserSel);
    NSMutableArray *updated = [current isKindOfClass:NSArray.class] ? [current mutableCopy] : [NSMutableArray array];
    if (![updated containsObject:moduleId]) {
        [updated addObject:moduleId];
        ((void (*)(id, SEL, id))objc_msgSend)(provider, setUserSel, [updated copy]);
    }
}

- (BOOL)resolveCompactFrameForContainerVC:(UIViewController *)containerVC
                                   inView:(UIView *)targetView
                                  outRect:(CGRect *)outRect {
    if (!containerVC || !targetView || !outRect) return NO;
    NSString *modId = nil;
    @try {
        id raw = [containerVC valueForKey:@"moduleIdentifier"];
        if ([raw isKindOfClass:NSString.class]) modId = (NSString *)raw;
    } @catch (__unused NSException *ex) {}
    if (!modId.length) return NO;

    UIView *hostView = [self.hostViewsByModuleId objectForKey:modId];
    if (!hostView || !hostView.window) return NO;
    *outRect = [hostView convertRect:hostView.bounds toView:targetView];
    return !CGRectIsEmpty(*outRect);
}

+ (void)lockDeviceNow {
    Class sbCls = NSClassFromString(@"SpringBoard");
    id app = UIApplication.sharedApplication;
    if (sbCls && [app isKindOfClass:sbCls]) {
        SEL lockSel = NSSelectorFromString(@"_simulateLockButtonPress");
        if ([app respondsToSelector:lockSel]) {
            ((void (*)(id, SEL))objc_msgSend)(app, lockSel);
            return;
        }
    }
    Class lockMgrCls = NSClassFromString(@"SBLockScreenManager");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (lockMgrCls && [lockMgrCls respondsToSelector:sharedSel]) {
        id mgr = ((id (*)(id, SEL))objc_msgSend)(lockMgrCls, sharedSel);
        SEL uiLockSel = NSSelectorFromString(@"lockUIFromSource:withOptions:");
        if (mgr && [mgr respondsToSelector:uiLockSel]) {
            ((void (*)(id, SEL, NSInteger, id))objc_msgSend)(mgr, uiLockSel, 1, nil);
        }
    }
}

+ (void)respringSpringBoard {
    Class fbCls = NSClassFromString(@"FBSystemService");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (fbCls && [fbCls respondsToSelector:sharedSel]) {
        id svc = ((id (*)(id, SEL))objc_msgSend)(fbCls, sharedSel);
        SEL exitSel = NSSelectorFromString(@"exitAndRelaunch:");
        if (svc && [svc respondsToSelector:exitSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(svc, exitSel, YES);
            return;
        }
    }
    exit(0);
}

+ (void)openAppWithBundleId:(NSString *)bundleId {
    if (!bundleId.length) return;
    id app = UIApplication.sharedApplication;
    SEL launchSel = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
    if ([app respondsToSelector:launchSel]) {
        ((BOOL (*)(id, SEL, id, BOOL))objc_msgSend)(app, launchSel, bundleId, NO);
        return;
    }
    Class wsCls = NSClassFromString(@"LSApplicationWorkspace");
    SEL defSel = NSSelectorFromString(@"defaultWorkspace");
    if (wsCls && [wsCls respondsToSelector:defSel]) {
        id ws = ((id (*)(id, SEL))objc_msgSend)(wsCls, defSel);
        SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
        if (ws && [ws respondsToSelector:openSel]) {
            ((BOOL (*)(id, SEL, id))objc_msgSend)(ws, openSel, bundleId);
        }
    }
}

+ (void)triggerNativePowerDownFrom:(UIViewController *)presenter {
    // 1. Try native Apple iOS Slide-to-Power-Off UI first
    Class wsCls = NSClassFromString(@"SBMainWorkspace");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (wsCls && [wsCls respondsToSelector:sharedSel]) {
        id ws = ((id (*)(id, SEL))objc_msgSend)(wsCls, sharedSel);
        SEL pdSel = NSSelectorFromString(@"presentPowerDownTransientOverlay");
        if (ws && [ws respondsToSelector:pdSel]) {
            ((void (*)(id, SEL))objc_msgSend)(ws, pdSel);
            return;
        }
    }
    Class pdMgrCls = NSClassFromString(@"SBPowerDownViewController");
    id app = UIApplication.sharedApplication;
    SEL showPowerSel = NSSelectorFromString(@"_showPowerDown");
    if ([app respondsToSelector:showPowerSel]) {
        ((void (*)(id, SEL))objc_msgSend)(app, showPowerSel);
        return;
    }
    (void)pdMgrCls;

    // 2. Clean native power action sheet fallback (always reliable on jailbroken devices)
    if (!presenter) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"电源选项"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"锁定屏幕" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        [CC27ModuleHost lockDeviceNow];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"注销桌面 (Respring)" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        [CC27ModuleHost respringSpringBoard];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"关机" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a) {
        Class fbCls = NSClassFromString(@"FBSystemService");
        if (fbCls && [fbCls respondsToSelector:@selector(sharedInstance)]) {
            id svc = ((id (*)(id, SEL))objc_msgSend)(fbCls, @selector(sharedInstance));
            SEL shutSel = NSSelectorFromString(@"shutdownAndReboot:");
            if (svc && [svc respondsToSelector:shutSel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(svc, shutSel, NO);
            }
        }
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:sheet animated:YES completion:nil];
}

@end
