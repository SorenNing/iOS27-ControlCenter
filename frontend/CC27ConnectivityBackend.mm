#import "CC27ConnectivityBackend.h"
#import "CC27ModuleHost.h"
#import <objc/message.h>
#include <dlfcn.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>

// Forward declarations
static id _Nullable CC27RadiosPreferencesInstance(void);
static id _Nullable CC27BluetoothManagerInstance(void);
static id _Nullable CC27WiFiManagerInstance(void);
static id _Nullable CC27TelephonyManagerInstance(void);
static UIViewController * _Nullable CC27FindNativeConnectivityButtonVC(NSString *classNameHint);
static BOOL CC27ReadCellularDataEnabled(void);
static void CC27WriteCellularDataEnabled(BOOL enabled);
static BOOL CC27HasActiveVPNInterface(void);
static NSString *CC27AirDropModeLabel(NSInteger mode);
static NSInteger CC27ReadAirDropMode(void);
static void CC27WriteAirDropMode(NSInteger mode);
static BOOL CC27ReadHotspotEnabled(NSInteger *outClients);
static void CC27ToggleHotspotState(void);
static void CC27OpenSettingsURL(NSString *urlString);
static id _Nullable CC27CreateAirDropController(void);
static id _Nullable CC27NEVPNManagerShared(void);

@implementation CC27ConnectivitySnapshot
@end

static id CC27RadiosPreferencesInstance(void) {
    static id sRadios = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/AppSupport.framework/AppSupport", RTLD_LAZY);
        Class cls = NSClassFromString(@"RadiosPreferences");
        if (cls) {
            sRadios = [[cls alloc] init];
        }
    });
    if (sRadios && [sRadios respondsToSelector:@selector(refresh)]) {
        ((void (*)(id, SEL))objc_msgSend)(sRadios, @selector(refresh));
    }
    return sRadios;
}

static id CC27BluetoothManagerInstance(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
    });
    Class cls = NSClassFromString(@"BluetoothManager");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (cls && [cls respondsToSelector:sharedSel]) {
        return ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    }
    return nil;
}

static id CC27WiFiManagerInstance(void) {
    Class cls = NSClassFromString(@"SBWiFiManager");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (cls && [cls respondsToSelector:sharedSel]) {
        return ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    }
    return nil;
}

static id CC27TelephonyManagerInstance(void) {
    Class cls = NSClassFromString(@"SBTelephonyManager");
    SEL sharedSel = NSSelectorFromString(@"sharedTelephonyManager");
    if (cls && [cls respondsToSelector:sharedSel]) {
        return ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    }
    return nil;
}

// Reuses iOS 17's live ConnectivityModule child button view controllers when mounted in SpringBoard
static UIViewController *CC27FindNativeConnectivityButtonVC(NSString *classNameHint) {
    if (!classNameHint.length) return nil;
    UIViewController *connContainer = [CC27ModuleHost.sharedHost containerViewControllerForModuleId:@"com.apple.control-center.ConnectivityModule"];
    if (!connContainer) return nil;

    NSMutableArray<UIViewController *> *queue = [NSMutableArray arrayWithObject:connContainer];
    NSMutableSet<UIViewController *> *visited = [NSMutableSet set];
    while (queue.count > 0) {
        UIViewController *cur = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([visited containsObject:cur]) continue;
        [visited addObject:cur];

        NSString *clsName = NSStringFromClass(cur.class);
        if ([clsName containsString:classNameHint]) {
            return cur;
        }
        for (UIViewController *ch in cur.childViewControllers) {
            if (![visited containsObject:ch]) [queue addObject:ch];
        }
        @try {
            id contentVC = [cur valueForKey:@"contentViewController"];
            if ([contentVC isKindOfClass:UIViewController.class] && ![visited containsObject:contentVC]) {
                [queue addObject:contentVC];
            }
        } @catch (__unused NSException *ex) {}
        @try {
            id btnVCs = [cur valueForKey:@"_buttonViewControllers"];
            if ([btnVCs isKindOfClass:NSArray.class]) {
                for (id item in (NSArray *)btnVCs) {
                    if ([item isKindOfClass:UIViewController.class] && ![visited containsObject:item]) {
                        [queue addObject:item];
                    }
                }
            }
        } @catch (__unused NSException *ex) {}
    }
    return nil;
}

static BOOL CC27ReadCellularDataEnabled(void) {
    typedef Boolean (*CTGetFn)(void);
    static CTGetFn sGetFn = nullptr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_LAZY);
        if (h) {
            sGetFn = (CTGetFn)dlsym(h, "CTCellularDataPlanGetIsEnabled");
        }
    });
    if (sGetFn) {
        return sGetFn() ? YES : NO;
    }
    UIViewController *cellVC = CC27FindNativeConnectivityButtonVC(@"CellularData");
    if (cellVC && [cellVC respondsToSelector:@selector(isEnabled)]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(cellVC, @selector(isEnabled));
    }
    return NO;
}

static void CC27WriteCellularDataEnabled(BOOL enabled) {
    typedef void (*CTSetFn)(Boolean);
    static CTSetFn sSetFn = nullptr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_LAZY);
        if (h) {
            sSetFn = (CTSetFn)dlsym(h, "CTCellularDataPlanSetIsEnabled");
        }
    });
    if (sSetFn) {
        sSetFn(enabled ? true : false);
        return;
    }
    UIViewController *cellVC = CC27FindNativeConnectivityButtonVC(@"CellularData");
    SEL toggleSel = NSSelectorFromString(@"_toggleState");
    if (cellVC && [cellVC respondsToSelector:toggleSel]) {
        ((void (*)(id, SEL))objc_msgSend)(cellVC, toggleSel);
    }
}

static BOOL CC27HasActiveVPNInterface(void) {
    struct ifaddrs *addrs = nullptr;
    if (getifaddrs(&addrs) != 0 || !addrs) return NO;
    BOOL active = NO;
    for (struct ifaddrs *cur = addrs; cur != nullptr; cur = cur->ifa_next) {
        if (!cur->ifa_name || !cur->ifa_addr) continue;
        unsigned int flags = cur->ifa_flags;
        if (!(flags & IFF_UP) || !(flags & IFF_RUNNING)) continue;
        if (strncmp(cur->ifa_name, "utun", 4) == 0 ||
            strncmp(cur->ifa_name, "ipsec", 5) == 0 ||
            strncmp(cur->ifa_name, "ppp", 3) == 0) {
            sa_family_t fam = cur->ifa_addr->sa_family;
            if (fam == AF_INET) {
                // utun0/utun1 are often system/iCloud private relay; check if non-link-local IPv4 assigned
                const struct sockaddr_in *sin = (const struct sockaddr_in *)cur->ifa_addr;
                uint32_t ip = ntohl(sin->sin_addr.s_addr);
                // Exclude 127.0.0.0/8 and 169.254.0.0/16
                if (((ip >> 24) != 127) && ((ip >> 16) != 0xA9FE)) {
                    active = YES;
                    break;
                }
            }
        }
    }
    freeifaddrs(addrs);
    return active;
}

static id CC27CreateAirDropController(void) {
    static id sController = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/Sharing.framework/Sharing", RTLD_LAZY);
        Class cls = NSClassFromString(@"SFAirDropDiscoveryController");
        if (cls) {
            sController = [[cls alloc] init];
        }
    });
    return sController;
}

static NSString *CC27AirDropModeLabel(NSInteger mode) {
    switch (mode) {
        case 0: return @"接收关闭";
        case 1: return @"仅限联系人";
        case 2: return @"所有人";
        default: return @"仅限联系人";
    }
}

static NSInteger CC27ReadAirDropMode(void) {
    UIViewController *adVC = CC27FindNativeConnectivityButtonVC(@"AirDrop");
    if (adVC) {
        @try {
            id dc = [adVC valueForKey:@"_airDropDiscoveryController"];
            if (dc && [dc respondsToSelector:@selector(discoverableMode)]) {
                return ((NSInteger (*)(id, SEL))objc_msgSend)(dc, @selector(discoverableMode));
            }
        } @catch (__unused NSException *ex) {}
    }
    id dc = CC27CreateAirDropController();
    if (dc && [dc respondsToSelector:@selector(discoverableMode)]) {
        return ((NSInteger (*)(id, SEL))objc_msgSend)(dc, @selector(discoverableMode));
    }
    return 0;
}

static void CC27WriteAirDropMode(NSInteger mode) {
    UIViewController *adVC = CC27FindNativeConnectivityButtonVC(@"AirDrop");
    if (adVC) {
        @try {
            id dc = [adVC valueForKey:@"_airDropDiscoveryController"];
            if (dc && [dc respondsToSelector:@selector(setDiscoverableMode:)]) {
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(dc, @selector(setDiscoverableMode:), mode);
                return;
            }
        } @catch (__unused NSException *ex) {}
    }
    id dc = CC27CreateAirDropController();
    if (dc && [dc respondsToSelector:@selector(setDiscoverableMode:)]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(dc, @selector(setDiscoverableMode:), mode);
    }
}

static BOOL CC27ReadHotspotEnabled(NSInteger *outClients) {
    if (outClients) *outClients = 0;
    UIViewController *hsVC = CC27FindNativeConnectivityButtonVC(@"Hotspot");
    if (hsVC) {
        BOOL disc = NO;
        if ([hsVC respondsToSelector:@selector(isDiscoverable)]) {
            disc = ((BOOL (*)(id, SEL))objc_msgSend)(hsVC, @selector(isDiscoverable));
        } else if ([hsVC respondsToSelector:@selector(isSelected)]) {
            disc = ((BOOL (*)(id, SEL))objc_msgSend)(hsVC, @selector(isSelected));
        }
        @try {
            id num = [hsVC valueForKey:@"_connections"];
            if ([num respondsToSelector:@selector(integerValue)] && outClients) {
                *outClients = [num integerValue];
            }
        } @catch (__unused NSException *ex) {}
        return disc;
    }
    return NO;
}

static void CC27ToggleHotspotState(void) {
    UIViewController *hsVC = CC27FindNativeConnectivityButtonVC(@"Hotspot");
    if (hsVC) {
        SEL toggleSel = NSSelectorFromString(@"_toggleState");
        if ([hsVC respondsToSelector:toggleSel]) {
            ((void (*)(id, SEL))objc_msgSend)(hsVC, toggleSel);
            return;
        }
        SEL setDiscSel = NSSelectorFromString(@"setDiscoverable:");
        if ([hsVC respondsToSelector:setDiscSel]) {
            BOOL cur = CC27ReadHotspotEnabled(nullptr);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(hsVC, setDiscSel, !cur);
            return;
        }
    }
    CC27OpenSettingsURL(@"App-prefs:INTERNET_TETHERING");
}

static id CC27NEVPNManagerShared(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/Frameworks/NetworkExtension.framework/NetworkExtension", RTLD_LAZY);
    });
    Class cls = NSClassFromString(@"NEVPNManager");
    SEL sharedSel = NSSelectorFromString(@"sharedManager");
    if (cls && [cls respondsToSelector:sharedSel]) {
        return ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    }
    return nil;
}

static void CC27OpenSettingsURL(NSString *urlString) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return;
    Class wsCls = NSClassFromString(@"LSApplicationWorkspace");
    SEL defSel = NSSelectorFromString(@"defaultWorkspace");
    if (wsCls && [wsCls respondsToSelector:defSel]) {
        id ws = ((id (*)(id, SEL))objc_msgSend)(wsCls, defSel);
        SEL openSel = NSSelectorFromString(@"openSensitiveURL:withOptions:");
        if (ws && [ws respondsToSelector:openSel]) {
            ((BOOL (*)(id, SEL, id, id))objc_msgSend)(ws, openSel, url, nil);
            return;
        }
    }
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

@implementation CC27ConnectivityBackend

+ (instancetype)sharedBackend {
    static CC27ConnectivityBackend *sBackend = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sBackend = [[CC27ConnectivityBackend alloc] init];
    });
    return sBackend;
}

- (CC27ConnectivitySnapshot *)snapshotForModuleId:(NSString *)moduleId {
    CC27ConnectivitySnapshot *snap = [CC27ConnectivitySnapshot new];
    snap.available = YES;
    snap.active = NO;
    snap.title = @"连接";
    snap.subtitle = @"关闭";
    snap.activeColor = UIColor.systemBlueColor;

    if ([moduleId isEqualToString:@"cc27.conn.airplane"]) {
        snap.title = @"飞行模式";
        snap.activeColor = UIColor.systemOrangeColor;
        id radios = CC27RadiosPreferencesInstance();
        BOOL on = NO;
        if (radios && [radios respondsToSelector:@selector(airplaneMode)]) {
            on = ((BOOL (*)(id, SEL))objc_msgSend)(radios, @selector(airplaneMode));
        }
        snap.active = on;
        snap.subtitle = on ? @"打开" : @"关闭";
        return snap;
    }

    if ([moduleId isEqualToString:@"cc27.conn.airdrop"]) {
        snap.title = @"隔空投送";
        snap.activeColor = UIColor.systemBlueColor;
        NSInteger mode = CC27ReadAirDropMode();
        snap.active = (mode > 0);
        snap.subtitle = CC27AirDropModeLabel(mode);
        return snap;
    }

    if ([moduleId isEqualToString:@"cc27.conn.wifi"]) {
        snap.title = @"无线局域网";
        snap.activeColor = UIColor.systemBlueColor;
        id wifi = CC27WiFiManagerInstance();
        BOOL on = NO;
        NSString *ssid = nil;
        if (wifi) {
            SEL enabledSel = NSSelectorFromString(@"wiFiEnabled");
            if ([wifi respondsToSelector:enabledSel]) {
                on = ((BOOL (*)(id, SEL))objc_msgSend)(wifi, enabledSel);
            }
            SEL nameSel = NSSelectorFromString(@"currentNetworkName");
            if (on && [wifi respondsToSelector:nameSel]) {
                id raw = ((id (*)(id, SEL))objc_msgSend)(wifi, nameSel);
                if ([raw isKindOfClass:NSString.class] && ((NSString *)raw).length) {
                    ssid = (NSString *)raw;
                }
            }
        }
        snap.active = on;
        snap.subtitle = on ? (ssid ?: @"未连接") : @"关闭";
        return snap;
    }

    if ([moduleId isEqualToString:@"cc27.conn.cellular"]) {
        snap.title = @"蜂窝数据";
        snap.activeColor = UIColor.systemGreenColor;
        BOOL on = CC27ReadCellularDataEnabled();
        snap.active = on;
        NSString *carrier = nil;
        id tel = CC27TelephonyManagerInstance();
        SEL carrierSel = NSSelectorFromString(@"operatorName");
        if (on && tel && [tel respondsToSelector:carrierSel]) {
            id raw = ((id (*)(id, SEL))objc_msgSend)(tel, carrierSel);
            if ([raw isKindOfClass:NSString.class] && ((NSString *)raw).length) {
                carrier = (NSString *)raw;
            }
        }
        snap.subtitle = on ? (carrier ?: @"打开") : @"关闭";
        return snap;
    }

    if ([moduleId isEqualToString:@"cc27.conn.bluetooth"]) {
        snap.title = @"蓝牙";
        snap.activeColor = UIColor.systemBlueColor;
        id bt = CC27BluetoothManagerInstance();
        BOOL on = NO;
        NSString *devName = nil;
        if (bt) {
            SEL enSel = NSSelectorFromString(@"enabled");
            if ([bt respondsToSelector:enSel]) {
                on = ((BOOL (*)(id, SEL))objc_msgSend)(bt, enSel);
            }
            SEL connSel = NSSelectorFromString(@"connectedDevices");
            if (on && [bt respondsToSelector:connSel]) {
                id devs = ((id (*)(id, SEL))objc_msgSend)(bt, connSel);
                if ([devs isKindOfClass:NSArray.class] && ((NSArray *)devs).count > 0) {
                    id first = ((NSArray *)devs).firstObject;
                    if ([first respondsToSelector:@selector(name)]) {
                        id nm = ((id (*)(id, SEL))objc_msgSend)(first, @selector(name));
                        if ([nm isKindOfClass:NSString.class] && ((NSString *)nm).length) {
                            devName = (NSString *)nm;
                        }
                    }
                }
            }
        }
        snap.active = on;
        snap.subtitle = on ? (devName ?: @"未连接") : @"关闭";
        return snap;
    }

    if ([moduleId isEqualToString:@"cc27.conn.hotspot"]) {
        snap.title = @"个人热点";
        snap.activeColor = UIColor.systemGreenColor;
        NSInteger clients = 0;
        BOOL on = CC27ReadHotspotEnabled(&clients);
        snap.active = on;
        if (on && clients > 0) {
            snap.subtitle = [NSString stringWithFormat:@"%ld 台设备已连接", (long)clients];
        } else {
            snap.subtitle = on ? @"可被发现" : @"关闭";
        }
        return snap;
    }

    if ([moduleId isEqualToString:@"cc27.conn.vpn"]) {
        snap.title = @"VPN";
        snap.activeColor = UIColor.systemBlueColor;
        BOOL on = CC27HasActiveVPNInterface();
        snap.active = on;
        snap.subtitle = on ? @"已连接" : @"未连接";
        return snap;
    }

    return snap;
}

- (void)toggleModuleId:(NSString *)moduleId completion:(void (^)(void))completion {
    if ([moduleId isEqualToString:@"cc27.conn.airplane"]) {
        id radios = CC27RadiosPreferencesInstance();
        if (radios && [radios respondsToSelector:@selector(airplaneMode)] && [radios respondsToSelector:@selector(setAirplaneMode:)]) {
            BOOL cur = ((BOOL (*)(id, SEL))objc_msgSend)(radios, @selector(airplaneMode));
            ((void (*)(id, SEL, BOOL))objc_msgSend)(radios, @selector(setAirplaneMode:), !cur);
        }
    } else if ([moduleId isEqualToString:@"cc27.conn.airdrop"]) {
        NSInteger cur = CC27ReadAirDropMode();
        NSInteger next = (cur == 0) ? 1 : (cur == 1 ? 2 : 0);
        CC27WriteAirDropMode(next);
    } else if ([moduleId isEqualToString:@"cc27.conn.wifi"]) {
        id wifi = CC27WiFiManagerInstance();
        SEL enSel = NSSelectorFromString(@"wiFiEnabled");
        SEL setSel = NSSelectorFromString(@"setWiFiEnabled:");
        if (wifi && [wifi respondsToSelector:enSel] && [wifi respondsToSelector:setSel]) {
            BOOL cur = ((BOOL (*)(id, SEL))objc_msgSend)(wifi, enSel);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(wifi, setSel, !cur);
        } else {
            UIViewController *wvc = CC27FindNativeConnectivityButtonVC(@"WiFi");
            SEL tog = NSSelectorFromString(@"_toggleState");
            if (wvc && [wvc respondsToSelector:tog]) {
                ((void (*)(id, SEL))objc_msgSend)(wvc, tog);
            }
        }
    } else if ([moduleId isEqualToString:@"cc27.conn.cellular"]) {
        BOOL cur = CC27ReadCellularDataEnabled();
        CC27WriteCellularDataEnabled(!cur);
    } else if ([moduleId isEqualToString:@"cc27.conn.bluetooth"]) {
        id bt = CC27BluetoothManagerInstance();
        SEL enSel = NSSelectorFromString(@"enabled");
        SEL setSel = NSSelectorFromString(@"setEnabled:");
        SEL powSel = NSSelectorFromString(@"setPowered:");
        if (bt && [bt respondsToSelector:enSel] && [bt respondsToSelector:setSel]) {
            BOOL cur = ((BOOL (*)(id, SEL))objc_msgSend)(bt, enSel);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(bt, setSel, !cur);
            if ([bt respondsToSelector:powSel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(bt, powSel, !cur);
            }
        }
    } else if ([moduleId isEqualToString:@"cc27.conn.hotspot"]) {
        CC27ToggleHotspotState();
    } else if ([moduleId isEqualToString:@"cc27.conn.vpn"]) {
        id vpn = CC27NEVPNManagerShared();
        if (vpn && [vpn respondsToSelector:@selector(connection)]) {
            id conn = ((id (*)(id, SEL))objc_msgSend)(vpn, @selector(connection));
            BOOL active = CC27HasActiveVPNInterface();
            SEL stopSel = NSSelectorFromString(@"stopVPNTunnel");
            SEL startSel = NSSelectorFromString(@"startVPNTunnelAndReturnError:");
            if (active && conn && [conn respondsToSelector:stopSel]) {
                ((void (*)(id, SEL))objc_msgSend)(conn, stopSel);
            } else if (!active && conn && [conn respondsToSelector:startSel]) {
                NSError *err = nil;
                BOOL ok = ((BOOL (*)(id, SEL, NSError **))objc_msgSend)(conn, startSel, &err);
                if (!ok) {
                    CC27OpenSettingsURL(@"App-prefs:General&path=ManagedConfigurationList/VPN");
                }
            } else {
                CC27OpenSettingsURL(@"App-prefs:General&path=ManagedConfigurationList/VPN");
            }
        } else {
            CC27OpenSettingsURL(@"App-prefs:General&path=ManagedConfigurationList/VPN");
        }
    }

    if (completion) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), completion);
    }
}

- (void)presentExpandedMenuForModuleId:(NSString *)moduleId
                        fromController:(UIViewController *)presenter
                            completion:(void (^)(void))completion {
    if (!presenter) return;
    CC27ConnectivitySnapshot *snap = [self snapshotForModuleId:moduleId];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:snap.title
                                                                   message:[NSString stringWithFormat:@"当前状态：%@", snap.subtitle]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    if ([moduleId isEqualToString:@"cc27.conn.airdrop"]) {
        NSArray<NSString *> *labels = @[ @"接收关闭", @"仅限联系人", @"所有人（10 分钟）" ];
        for (NSInteger m = 0; m < 3; ++m) {
            [sheet addAction:[UIAlertAction actionWithTitle:labels[m]
                                                      style:UIAlertActionStyleDefault
                                                    handler:^(__unused UIAlertAction *a) {
                CC27WriteAirDropMode(m);
                if (completion) completion();
            }]];
        }
    } else {
        NSString *toggleTitle = snap.active ? [NSString stringWithFormat:@"关闭%@", snap.title] : [NSString stringWithFormat:@"打开%@", snap.title];
        [sheet addAction:[UIAlertAction actionWithTitle:toggleTitle
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *a) {
            [self toggleModuleId:moduleId completion:completion];
        }]];

        NSString *settingsURL = nil;
        NSString *settingsTitle = @"打开系统设置";
        if ([moduleId isEqualToString:@"cc27.conn.wifi"]) {
            settingsURL = @"App-prefs:WIFI";
            settingsTitle = @"无线局域网设置…";
        } else if ([moduleId isEqualToString:@"cc27.conn.bluetooth"]) {
            settingsURL = @"App-prefs:Bluetooth";
            settingsTitle = @"蓝牙设置…";
        } else if ([moduleId isEqualToString:@"cc27.conn.cellular"]) {
            settingsURL = @"App-prefs:MOBILE_DATA_SETTINGS_ID";
            settingsTitle = @"蜂窝网络设置…";
        } else if ([moduleId isEqualToString:@"cc27.conn.hotspot"]) {
            settingsURL = @"App-prefs:INTERNET_TETHERING";
            settingsTitle = @"个人热点设置…";
        } else if ([moduleId isEqualToString:@"cc27.conn.vpn"]) {
            settingsURL = @"App-prefs:General&path=ManagedConfigurationList/VPN";
            settingsTitle = @"VPN 与设备管理…";
        } else if ([moduleId isEqualToString:@"cc27.conn.airplane"]) {
            settingsURL = @"App-prefs:root=AIRPLANE_MODE";
            settingsTitle = @"前往设置…";
        }
        if (settingsURL) {
            [sheet addAction:[UIAlertAction actionWithTitle:settingsTitle
                                                      style:UIAlertActionStyleDefault
                                                    handler:^(__unused UIAlertAction *a) {
                CC27OpenSettingsURL(settingsURL);
            }]];
        }
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:sheet animated:YES completion:nil];
}

@end
