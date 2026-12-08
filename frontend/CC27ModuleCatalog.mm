#import "CC27ModuleCatalog.h"
#import "CC27Assets.h"
#import <objc/message.h>

// Forward declarations
static NSString *CC27LocalizedNameForBundle(NSBundle *bundle, NSString *fallbackId);
static CC27CatalogItem *CC27MakeNativeKnownItem(NSString *modId,
                                                NSString *cnName,
                                                NSString *enKeywords,
                                                NSString *category,
                                                NSString *symbol,
                                                NSString * _Nullable pdf,
                                                UIColor *accent,
                                                uint8_t defCols,
                                                uint8_t defRows);

@implementation CC27CatalogItem

- (std::vector<cc27::GridSize>)supportedSizes {
    return cc27::DefaultSupportedSizesForModule(self.moduleId.UTF8String ?: "", self.sourceKind);
}

- (UIImage *)previewIconWithPointSize:(CGFloat)pointSize {
    if (self.sourceKind == cc27::TileSourceKind::NativeModule && self.moduleBundle) {
        UIImage *bundleImg = CC27LoadIconFromModuleBundle(self.moduleBundle, self.moduleId, pointSize);
        if (bundleImg) return bundleImg;
    }
    if (self.sourceKind == cc27::TileSourceKind::AppLauncher && self.launchBundleId.length) {
        SEL iconSel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
        if ([UIImage respondsToSelector:iconSel]) {
            UIImage *appIcon = ((id (*)(id, SEL, id, int, CGFloat))objc_msgSend)(
                UIImage.class, iconSel, self.launchBundleId, 0, UIScreen.mainScreen.scale);
            if (appIcon) return appIcon;
        }
    }
    return CC27LoadIconImage(self.symbolName, self.pdfName, pointSize, UIImageSymbolWeightSemibold);
}

- (NSString *)supportedSizesSummary {
    auto sizes = [self supportedSizes];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:sizes.size()];
    for (const auto &s : sizes) {
        [parts addObject:[NSString stringWithFormat:@"%u×%u", s.cols, s.rows]];
    }
    return [parts componentsJoinedByString:@" · "];
}

@end

static NSString *CC27LocalizedNameForBundle(NSBundle *bundle, NSString *fallbackId) {
    if (bundle) {
        NSString *name = [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"];
        if (![name isKindOfClass:NSString.class] || !name.length) {
            name = [bundle objectForInfoDictionaryKey:@"CFBundleName"];
        }
        if ([name isKindOfClass:NSString.class] && name.length) {
            return name;
        }
    }
    NSArray<NSString *> *comps = [fallbackId componentsSeparatedByString:@"."];
    return comps.lastObject ?: fallbackId;
}

static CC27CatalogItem *CC27MakeNativeKnownItem(NSString *modId,
                                                NSString *cnName,
                                                NSString *enKeywords,
                                                NSString *category,
                                                NSString *symbol,
                                                NSString *pdf,
                                                UIColor *accent,
                                                uint8_t defCols,
                                                uint8_t defRows) {
    CC27CatalogItem *item = [CC27CatalogItem new];
    item.moduleId = modId;
    item.displayName = cnName;
    item.englishKeywords = enKeywords;
    item.category = category;
    item.symbolName = symbol;
    item.pdfName = pdf;
    item.accentColor = accent;
    item.sourceKind = cc27::TileSourceKind::NativeModule;
    item.defaultSize = { defCols, defRows };
    return item;
}

@interface CC27ModuleCatalog ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, CC27CatalogItem *> *itemsById;
@property (nonatomic, strong) NSMutableArray<CC27CatalogItem *> *orderedList;
@end

@implementation CC27ModuleCatalog

+ (instancetype)sharedCatalog {
    static CC27ModuleCatalog *sCat = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sCat = [[CC27ModuleCatalog alloc] init];
    });
    return sCat;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _itemsById = [NSMutableDictionary dictionary];
        _orderedList = [NSMutableArray array];
        [self refreshFromSystemRepository];
    }
    return self;
}

- (NSArray<NSString *> *)orderedCategories {
    return @[
        @"连接与网络",
        @"显示与声音",
        @"实用工具",
        @"媒体与家庭",
        @"辅助功能",
        @"第三方与越狱模块",
        @"快捷打开 App",
    ];
}

- (void)refreshFromSystemRepository {
    [self.itemsById removeAllObjects];
    [self.orderedList removeAllObjects];

    auto addItem = ^(CC27CatalogItem *item) {
        if (!item.moduleId.length) return;
        self.itemsById[item.moduleId] = item;
        [self.orderedList addObject:item];
    };

    // ------------------------------------------------------------------------
    // 1. iOS 27.3 Standalone Connectivity Controls (Real live wireless backends)
    // ------------------------------------------------------------------------
    NSArray<NSDictionary *> *connDefs = @[
        @{ @"id": @"cc27.conn.airplane",  @"cn": @"飞行模式",   @"en": @"airplane mode",    @"sym": @"airplane",                             @"c": UIColor.systemOrangeColor },
        @{ @"id": @"cc27.conn.airdrop",   @"cn": @"隔空投送",   @"en": @"airdrop",          @"sym": @"airdrop",                              @"c": UIColor.systemBlueColor },
        @{ @"id": @"cc27.conn.wifi",      @"cn": @"无线局域网", @"en": @"wifi wlan",        @"sym": @"wifi",                                 @"c": UIColor.systemBlueColor },
        @{ @"id": @"cc27.conn.cellular",  @"cn": @"蜂窝数据",   @"en": @"cellular data 5g", @"sym": @"antenna.radiowaves.left.and.right",    @"c": UIColor.systemGreenColor },
        @{ @"id": @"cc27.conn.bluetooth", @"cn": @"蓝牙",       @"en": @"bluetooth",        @"sym": @"bluetooth",                            @"c": UIColor.systemBlueColor },
        @{ @"id": @"cc27.conn.hotspot",   @"cn": @"个人热点",   @"en": @"personal hotspot", @"sym": @"personalhotspot",                      @"c": UIColor.systemGreenColor },
        @{ @"id": @"cc27.conn.vpn",       @"cn": @"VPN",        @"en": @"vpn network",      @"sym": @"network.badge.shield.half.filled",     @"c": UIColor.systemBlueColor },
    ];
    for (NSDictionary *d in connDefs) {
        CC27CatalogItem *it = [CC27CatalogItem new];
        it.moduleId = d[@"id"];
        it.displayName = d[@"cn"];
        it.englishKeywords = d[@"en"];
        it.category = @"连接与网络";
        it.symbolName = d[@"sym"];
        it.accentColor = d[@"c"];
        it.sourceKind = cc27::TileSourceKind::StandaloneConnectivity;
        it.defaultSize = { 1, 1 };
        addItem(it);
    }

    // ------------------------------------------------------------------------
    // 2. Full Media Card (Page 1 Now Playing)
    // ------------------------------------------------------------------------
    {
        CC27CatalogItem *mediaCard = [CC27CatalogItem new];
        mediaCard.moduleId = @"cc27.media.fullcard";
        mediaCard.displayName = @"媒体播放大卡";
        mediaCard.englishKeywords = @"now playing music media player";
        mediaCard.category = @"媒体与家庭";
        mediaCard.symbolName = @"play.fill";
        mediaCard.accentColor = UIColor.systemPinkColor;
        mediaCard.sourceKind = cc27::TileSourceKind::MediaCard;
        mediaCard.defaultSize = { 4, 4 };
        addItem(mediaCard);
    }

    // ------------------------------------------------------------------------
    // 3. Built-in Dictionary of Known Apple System Control Center Modules
    // ------------------------------------------------------------------------
    NSArray<CC27CatalogItem *> *knownApple = @[
        CC27MakeNativeKnownItem(@"com.apple.control-center.ConnectivityModule",          @"连接组合卡片",   @"connectivity group",     @"连接与网络", @"antenna.radiowaves.left.and.right", nil, UIColor.systemBlueColor, 2, 2),
        CC27MakeNativeKnownItem(@"com.apple.mediaremote.controlcenter.nowplaying",       @"播放控制",       @"now playing music",      @"媒体与家庭", @"music.note", nil, UIColor.systemPinkColor, 2, 2),
        CC27MakeNativeKnownItem(@"com.apple.FocusUIModule",                              @"专注模式",       @"focus dnd do not disturb",@"媒体与家庭", @"moon.fill", nil, UIColor.systemIndigoColor, 2, 1),
        CC27MakeNativeKnownItem(@"com.apple.Home.ControlCenter",                         @"家庭",           @"homekit home",           @"媒体与家庭", @"homekit", nil, UIColor.systemOrangeColor, 2, 2),
        CC27MakeNativeKnownItem(@"com.apple.Home.CompactControlCenter",                  @"家庭精简",       @"home compact",           @"媒体与家庭", @"homekit", nil, UIColor.systemOrangeColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.DisplayModule",               @"亮度滑杆",       @"brightness display",     @"显示与声音", @"sun.max.fill", nil, UIColor.whiteColor, 1, 2),
        CC27MakeNativeKnownItem(@"com.apple.mediaremote.controlcenter.audio",            @"音量滑杆",       @"volume audio",           @"显示与声音", @"speaker.wave.2.fill", nil, UIColor.whiteColor, 1, 2),
        CC27MakeNativeKnownItem(@"com.apple.control-center.AppearanceModule",            @"深色外观",       @"dark mode appearance",   @"显示与声音", @"circle.lefthalf.filled", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.MuteModule",                  @"静音模式",       @"mute silent ringer",     @"显示与声音", @"bell.slash.fill", nil, UIColor.systemRedColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.mediaremote.controlcenter.airplaymirroring", @"屏幕镜像",       @"screen mirroring airplay",@"显示与声音", @"rectangle.on.rectangle", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.OrientationLockModule",       @"竖排方向锁定",   @"orientation rotation lock",@"实用工具", @"lock.rotation", nil, UIColor.systemRedColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.FlashlightModule",            @"手电筒",         @"flashlight torch",       @"实用工具", @"flashlight.on.fill", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.mobiletimer.controlcenter.timer",            @"计时器",         @"timer clock",            @"实用工具", @"timer", nil, UIColor.systemOrangeColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.AlarmModule",                 @"闹钟",           @"alarm clock",            @"实用工具", @"alarm.fill", @"alarm-48.pdf", UIColor.systemOrangeColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.stopwatch",                   @"秒表",           @"stopwatch",              @"实用工具", @"stopwatch.fill", @"stopwatch-48.pdf", UIColor.systemOrangeColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.CalculatorModule",            @"计算器",         @"calculator",             @"实用工具", @"plus.forwardslash.minus", @"calculator-48.pdf", UIColor.systemOrangeColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.CameraModule",                @"相机",           @"camera photo",           @"实用工具", @"camera.fill", @"camera-48.pdf", UIColor.systemGrayColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.LowPowerModule",              @"低电量模式",     @"low power battery",      @"实用工具", @"battery.25", nil, UIColor.systemYellowColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.replaykit.controlcenter.screencapture",      @"屏幕录制",       @"screen recording replaykit",@"实用工具", @"record.circle", nil, UIColor.systemRedColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.QuickNoteModule",             @"快速备忘录",     @"quick note notes",       @"实用工具", @"note.text", nil, UIColor.systemYellowColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.VoiceMemosModule",            @"语音备忘录",     @"voice memos record",     @"实用工具", @"waveform", @"voiceMemo-48.pdf", UIColor.systemRedColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.QRCodeModule",                @"代码扫描器",     @"qr code scanner",        @"实用工具", @"qrcode.viewfinder", @"QRcode-48.pdf", UIColor.whiteColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.MagnifierModule",             @"放大器",         @"magnifier zoom",         @"实用工具", @"plus.magnifyingglass", @"magnifier-48.pdf", UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.WalletModule",                @"钱包",           @"wallet apple pay",       @"实用工具", @"creditcard.fill", @"wallet-48.pdf", UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.AppleTVRemoteModule",         @"Apple TV 遥控器",@"apple tv remote",        @"实用工具", @"appletvremote.gen4.fill", nil, UIColor.whiteColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.shazamkit.controlcenter.ShazamModule",       @"音乐识别",       @"shazam music recognition",@"实用工具", @"shazam.logo.fill", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.NFCModule",                   @"NFC 标签读取器", @"nfc tag reader",         @"实用工具", @"wave.3.right", @"nfc-48.pdf", UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.control-center.PingMyWatchControlCenterUI",  @"呼叫我的 Apple Watch", @"ping watch",       @"实用工具", @"applewatch.radiowaves.left.and.right", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.accessibility.controlcenter.text.size",      @"字体大小",       @"text size font",         @"辅助功能", @"textformat.size", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.accessibility.controlcenter.general",        @"辅助功能快捷键", @"accessibility shortcuts",@"辅助功能", @"accessibility", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.accessibility.controlcenter.hearingdevices", @"听觉",           @"hearing aids",           @"辅助功能", @"ear", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.accessibility.controlcenter.sounddetection", @"声音识别",       @"sound recognition",      @"辅助功能", @"waveform.and.magnifyingglass", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.accessibility.controlcenter.guidedaccess",   @"引导式访问",     @"guided access",          @"辅助功能", @"lock.rectangle.on.rectangle", nil, UIColor.systemBlueColor, 1, 1),
        CC27MakeNativeKnownItem(@"com.apple.siri.controlcenter.spokennotifications",     @"播报通知",       @"announce notifications", @"辅助功能", @"bell.and.waves.left.and.right.fill", nil, UIColor.systemRedColor, 1, 1),
    ];
    NSMutableDictionary<NSString *, CC27CatalogItem *> *knownMap = [NSMutableDictionary dictionary];
    for (CC27CatalogItem *k in knownApple) {
        knownMap[k.moduleId] = k;
    }

    // ------------------------------------------------------------------------
    // 4. Live Discovery via CCSModuleRepository (ALL Apple + Jailbreak Modules!)
    // ------------------------------------------------------------------------
    NSMutableSet<NSString *> *discoveredIds = [NSMutableSet set];
    Class repoCls = NSClassFromString(@"CCSModuleRepository");
    id repo = nil;
    if (repoCls && [repoCls respondsToSelector:@selector(sharedInstance)]) {
        repo = ((id (*)(id, SEL))objc_msgSend)(repoCls, @selector(sharedInstance));
    }
    if (repo) {
        SEL loadableSel = NSSelectorFromString(@"loadableModuleIdentifiers");
        SEL metaSel = NSSelectorFromString(@"moduleMetadataForModuleIdentifier:");
        if ([repo respondsToSelector:loadableSel]) {
            NSSet *ids = ((id (*)(id, SEL))objc_msgSend)(repo, loadableSel);
            if ([ids isKindOfClass:NSSet.class]) {
                NSArray<NSString *> *sortedIds = [ids.allObjects sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
                for (NSString *modId in sortedIds) {
                    if (![modId isKindOfClass:NSString.class] || !modId.length) continue;
                    // Skip internal conference/alert-only modules
                    if ([modId containsString:@"Conference"] || [modId containsString:@"PerformanceTrace"]) continue;

                    [discoveredIds addObject:modId];
                    NSBundle *modBundle = nil;
                    if ([repo respondsToSelector:metaSel]) {
                        id meta = ((id (*)(id, SEL, id))objc_msgSend)(repo, metaSel, modId);
                        if (meta && [meta respondsToSelector:@selector(moduleBundleURL)]) {
                            NSURL *url = ((id (*)(id, SEL))objc_msgSend)(meta, @selector(moduleBundleURL));
                            if ([url isKindOfClass:NSURL.class]) {
                                modBundle = [NSBundle bundleWithURL:url];
                            }
                        }
                    }

                    CC27CatalogItem *item = knownMap[modId];
                    if (item) {
                        item.moduleBundle = modBundle;
                        addItem(item);
                    } else {
                        // Automatically include ALL third-party / jailbreak / unknown Apple CC modules!
                        BOOL isApple = [modId hasPrefix:@"com.apple."];
                        CC27CatalogItem *dyn = [CC27CatalogItem new];
                        dyn.moduleId = modId;
                        dyn.displayName = CC27LocalizedNameForBundle(modBundle, modId);
                        dyn.englishKeywords = [NSString stringWithFormat:@"%@ %@", dyn.displayName, modId];
                        dyn.category = isApple ? @"实用工具" : @"第三方与越狱模块";
                        dyn.symbolName = isApple ? @"square.grid.2x2.fill" : @"puzzlepiece.extension.fill";
                        dyn.accentColor = isApple ? UIColor.systemBlueColor : UIColor.systemPurpleColor;
                        dyn.sourceKind = cc27::TileSourceKind::NativeModule;
                        dyn.defaultSize = { 1, 1 };
                        dyn.moduleBundle = modBundle;
                        addItem(dyn);
                    }
                }
            }
        }
    }

    // Ensure known defaults exist in catalog even before repository finishes warming up
    for (CC27CatalogItem *k in knownApple) {
        if (![discoveredIds containsObject:k.moduleId] && !self.itemsById[k.moduleId]) {
            addItem(k);
        }
    }

    // ------------------------------------------------------------------------
    // 5. System Actions & Quick App Launchers
    // ------------------------------------------------------------------------
    NSArray<NSDictionary *> *sysActions = @[
        @{ @"id": @"cc27.action.lockscreen", @"cn": @"锁定屏幕", @"en": @"lock screen",       @"sym": @"lock.fill",           @"c": UIColor.systemIndigoColor },
        @{ @"id": @"cc27.action.powermenu",  @"cn": @"电源菜单", @"en": @"power shutdown",    @"sym": @"power",               @"c": UIColor.systemRedColor },
        @{ @"id": @"cc27.action.respring",   @"cn": @"注销桌面", @"en": @"respring springboard",@"sym": @"arrow.clockwise",   @"c": UIColor.systemOrangeColor },
    ];
    for (NSDictionary *d in sysActions) {
        CC27CatalogItem *it = [CC27CatalogItem new];
        it.moduleId = d[@"id"];
        it.displayName = d[@"cn"];
        it.englishKeywords = d[@"en"];
        it.category = @"实用工具";
        it.symbolName = d[@"sym"];
        it.accentColor = d[@"c"];
        it.sourceKind = cc27::TileSourceKind::SystemAction;
        it.defaultSize = { 1, 1 };
        addItem(it);
    }

    NSArray<NSDictionary *> *apps = @[
        @{ @"id": @"cc27.app.settings", @"cn": @"设置",   @"en": @"settings preferences", @"sym": @"gearshape.fill", @"bid": @"com.apple.Preferences" },
        @{ @"id": @"cc27.app.photos",   @"cn": @"照片",   @"en": @"photos gallery",       @"sym": @"photo.fill",     @"bid": @"com.apple.mobileslideshow" },
        @{ @"id": @"cc27.app.notes",    @"cn": @"备忘录", @"en": @"notes",                @"sym": @"note.text",      @"bid": @"com.apple.mobilenotes" },
        @{ @"id": @"cc27.app.safari",   @"cn": @"Safari", @"en": @"safari browser",       @"sym": @"safari.fill",    @"bid": @"com.apple.mobilesafari" },
    ];
    for (NSDictionary *d in apps) {
        CC27CatalogItem *it = [CC27CatalogItem new];
        it.moduleId = d[@"id"];
        it.displayName = d[@"cn"];
        it.englishKeywords = d[@"en"];
        it.category = @"快捷打开 App";
        it.symbolName = d[@"sym"];
        it.launchBundleId = d[@"bid"];
        it.accentColor = UIColor.systemBlueColor;
        it.sourceKind = cc27::TileSourceKind::AppLauncher;
        it.defaultSize = { 1, 1 };
        addItem(it);
    }
}

- (NSArray<CC27CatalogItem *> *)allItems {
    return [self.orderedList copy];
}

- (NSArray<CC27CatalogItem *> *)itemsInCategory:(NSString *)category matchingQuery:(NSString *)query {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray<CC27CatalogItem *> *out = [NSMutableArray array];
    for (CC27CatalogItem *item in self.orderedList) {
        if (category.length && ![item.category isEqualToString:category]) continue;
        if (trimmed.length) {
            BOOL hit = ([item.displayName localizedCaseInsensitiveContainsString:trimmed] ||
                        [item.englishKeywords localizedCaseInsensitiveContainsString:trimmed] ||
                        [item.moduleId localizedCaseInsensitiveContainsString:trimmed]);
            if (!hit) continue;
        }
        [out addObject:item];
    }
    return out;
}

- (CC27CatalogItem *)itemForModuleId:(NSString *)moduleId {
    if (!moduleId.length) return nil;
    return self.itemsById[moduleId];
}

@end
