#import "C27Five.h"
#import "C27Localization.h"
#import "C27HookRuntime.h"
#import "C27RemovedModules.h"
#import <CoreFoundation/CoreFoundation.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>

NSString * const C27FiveDomain = @"com.ning.c27connectivity";
const char * const C27FiveReload = "com.ning.c27connectivity.reload";
static NSString * const kNames[7] = {@"飞行模式",@"隔空投送",@"Wi-Fi",@"蜂窝数据",@"蓝牙",@"个人热点",@"VPN"};
static NSString *C27FiveChineseTitle(NSString *identifier, NSString *fallback, NSString *moduleName) {
    static NSDictionary<NSString *,NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once,^{ names=@{
        @"com.apple.control-center.AirDropModule":@"隔空投送",
        @"com.apple.control-center.BluetoothModule":@"蓝牙",
        @"com.ning.ios27.controlcenter27.connectivity2":@"连接中心",
        @"com.apple.shortcuts.OpenAppControl":@"打开 App",
        @"com.apple.WiFiKit.PersonalHotspotControl":@"个人热点",
        @"com.apple.shortcuts.ShortcutsControl":@"快捷指令",
        @"com.apple.coretelephony.ToggleAirplaneMode":@"飞行模式",
        @"com.apple.coretelephony.ToggleCellularData":@"蜂窝数据",
        @"com.apple.Translate.TranslationLiveActivityControl":@"翻译",
        @"com.apple.control-center.VPNModule":@"VPN",
        @"com.apple.control-center.WiFiModule":@"Wi-Fi",
        @"com.apple.control-center.FlashlightModule":@"手电筒",
        @"com.apple.control-center.CameraModule":@"相机",
        @"com.apple.control-center.CalculatorModule":@"计算器",
        @"com.apple.control-center.TimerModule":@"计时器",
        @"com.apple.control-center.AlarmModule":@"闹钟",
        @"com.apple.control-center.ScreenRecordingModule":@"屏幕录制",
        @"com.apple.control-center.LowPowerModule":@"低电量模式",
        @"com.apple.control-center.OrientationLockModule":@"竖排方向锁定",
        @"com.apple.control-center.SilentModeModule":@"静音模式",
        @"com.apple.control-center.AppearanceModule":@"深色模式",
        @"com.apple.control-center.MagnifierModule":@"放大器",
        @"com.apple.control-center.NotesModule":@"备忘录",
        @"com.apple.control-center.QRCodeModule":@"扫码器",
        @"com.apple.control-center.WalletModule":@"钱包",
        @"com.apple.control-center.AppleTVRemoteModule":@"Apple TV 遥控器",
        @"com.apple.control-center.AccessibilityShortcutsModule":@"辅助功能快捷键",
        @"com.apple.control-center.VoiceMemosModule":@"语音备忘录",
        @"com.apple.control-center.MusicRecognitionModule":@"音乐识别",
        @"netskao.ccbadgeclear":@"清理角标", @"com.skypain.ccrespring":@"注销",
        @"netskao.cccellularratemodule":@"蜂窝4/5G切换", @"netskao.ccsim":@"蜂窝管理",
        @"netskao.ccswitchdatamodule":@"数据切换", @"com.skypain.ccvpn":@"CC VPN",
        @"com.mtac.uptimemodule":@"开机计时"
    }; });
    NSString *title=[identifier isKindOfClass:NSString.class] ? names[identifier] : nil;
    if (title.length) return title;
    // Bundle filenames are stable aliases for system modules with non-control-center IDs.
    static NSDictionary<NSString *,NSString *> *systemNames;
    static dispatch_once_t systemOnce;
    dispatch_once(&systemOnce,^{ systemNames=@{
        @"AccessibilityGuidedAccessControlCenterModule":@"引导式访问",
        @"AccessibilityShorcutsModule":@"辅助功能快捷键", @"AccessibilityShortcutsModule":@"辅助功能快捷键",
        @"AccessibilitySoundDetectionControlCenterModule":@"声音识别",
        @"AccessibilityTextSizeModule":@"文字大小", @"AirPlayMirroringModule":@"屏幕镜像",
        @"AskToAirDropControlCenterModule":@"隔空投送接收询问", @"AudioConferenceControlCenterModule":@"麦克风模式",
        @"VideoConferenceControlCenterModule":@"视频效果", @"ContinuousExposeModule":@"台前调度",
        @"FeedbackAssistantModule":@"反馈助理", @"HomeControlCenterModule":@"家庭",
        @"HomeControlCenterCompactModule":@"家庭", @"KeyboardBrightnessModule":@"键盘亮度",
        @"MuteModule":@"静音模式", @"NFCControlCenterModule":@"NFC 标签读取器",
        @"PerformanceTraceModule":@"性能记录", @"PingMyWatchControlCenterUI":@"呼叫 Apple Watch",
        @"QuickNoteModule":@"快速备忘录", @"SystemQuickNoteModule":@"快速备忘录",
        @"ReplayKitModule":@"屏幕录制", @"ShazamModule":@"音乐识别",
        @"SilenceCallsCCWidget":@"静音未知来电", @"SpokenNotificationsModule":@"播报通知",
        @"StopwatchModule":@"秒表", @"TVRemoteModule":@"Apple TV 遥控器"
    }; });
    BOOL apple=[identifier.lowercaseString hasPrefix:@"com.apple."];
    NSString *systemTitle=apple ? systemNames[moduleName?:@""] : nil;
    if (systemTitle.length) return systemTitle;
    // Unknown third-party modules, app brands and author labels retain their original display name.
    if ([fallback isKindOfClass:NSString.class] && fallback.length) return fallback;
    return [identifier isKindOfClass:NSString.class] && identifier.length ? identifier : @"未命名模块";
}
NSString *C27FiveDisplayTitle(NSString *identifier,NSString *fallback,NSString *moduleName) { return C27FiveChineseTitle(identifier,fallback,moduleName); }
NSString *C27FiveBuiltinID(NSInteger i) { return i>=0 && i<7 ? [NSString stringWithFormat:@"builtin:%ld",(long)i] : nil; }
NSInteger C27FiveBuiltinIndex(NSString *s) {
    if (![s isKindOfClass:NSString.class]) return NSNotFound;
    for (NSInteger i=0;i<7;i++) if ([s isEqualToString:C27FiveBuiltinID(i)]) return i;
    return NSNotFound;
}
NSString *C27FiveModuleID(NSString *s) {
    return [s hasPrefix:@"module:"] && s.length>7 ? [s substringFromIndex:7] : nil;
}
NSArray *C27FiveDefaultSlots(void) { return @[@"builtin:4",@"builtin:2",@"builtin:3",@"builtin:1",@"builtin:0"]; }
id C27FiveGet(id object, NSString *key) {
    @try { return object ? [object valueForKey:key] : nil; } @catch(NSException *e) { return nil; }
}
static BOOL C27FiveSigCheck(Class cls, SEL sel, uint8_t kind) {
    if (!cls || !sel) return NO;
    // Direct-mapped 64-slot main-thread cache avoids repeated class_getInstanceMethod
    // + method_getReturnType + NSArray allocation on hot layout/scroll paths.
    if (NSThread.isMainThread) {
        enum { C27SigCacheSize = 64 };
        static struct { Class cls; SEL sel; uint8_t kind; uint8_t ok; } cache[C27SigCacheSize];
        uintptr_t h = ((uintptr_t)(__bridge void *)cls >> 4) ^ ((uintptr_t)(void *)sel >> 2) ^ (uintptr_t)kind;
        NSUInteger slot = (NSUInteger)(h & (C27SigCacheSize - 1));
        if (cache[slot].cls == cls && cache[slot].sel == sel && cache[slot].kind == kind && cache[slot].ok) {
            return cache[slot].ok == 1;
        }
        BOOL valid = NO;
        if (kind == 1) {
            Method method = class_getInstanceMethod(cls, sel);
            if (method && method_getNumberOfArguments(method) == 2) {
                char ret[64]; ret[sizeof(ret)-2] = '\0';
                method_getReturnType(method, ret, sizeof(ret));
                BOOL retOK = ret[sizeof(ret)-2] == '\0'
                    ? (C27HookTypeMatches(ret, "@") || C27HookTypeMatches(ret, "#"))
                    : (C27HookSignatureMatches(method, "@", @[]) || C27HookSignatureMatches(method, "#", @[]));
                if (retOK) {
                    char arg0[32], arg1[32];
                    method_getArgumentType(method, 0, arg0, sizeof(arg0));
                    method_getArgumentType(method, 1, arg1, sizeof(arg1));
                    valid = C27HookTypeMatches(arg0, "@") && C27HookTypeMatches(arg1, ":");
                }
            }
        } else if (kind == 2) {
            valid = C27HookCanInstall(cls, sel, "B", @[]);
        } else if (kind == 3) {
            valid = C27HookCanInstall(cls, sel, "v", @[]);
        } else if (kind == 4) {
            valid = C27HookCanInstall(cls, sel, "v", @[@"q"]);
        }
        cache[slot].cls = cls;
        cache[slot].sel = sel;
        cache[slot].kind = kind;
        cache[slot].ok = valid ? 1 : 2;
        return valid;
    }
    if (kind == 1) {
        Method method = class_getInstanceMethod(cls, sel);
        if (!method || method_getNumberOfArguments(method) != 2) return NO;
        char ret[64]; ret[sizeof(ret)-2] = '\0';
        method_getReturnType(method, ret, sizeof(ret));
        BOOL retOK = ret[sizeof(ret)-2] == '\0'
            ? (C27HookTypeMatches(ret, "@") || C27HookTypeMatches(ret, "#"))
            : (C27HookSignatureMatches(method, "@", @[]) || C27HookSignatureMatches(method, "#", @[]));
        if (!retOK) return NO;
        char arg0[32], arg1[32];
        method_getArgumentType(method, 0, arg0, sizeof(arg0));
        method_getArgumentType(method, 1, arg1, sizeof(arg1));
        return C27HookTypeMatches(arg0, "@") && C27HookTypeMatches(arg1, ":");
    }
    if (kind == 2) return C27HookCanInstall(cls, sel, "B", @[]);
    if (kind == 3) return C27HookCanInstall(cls, sel, "v", @[]);
    return C27HookCanInstall(cls, sel, "v", @[@"q"]);
}
id C27FiveObject(id object, SEL sel) {
    if (!object || !C27FiveSigCheck(object_getClass(object), sel, 1)) return nil;
    return ((id(*)(id,SEL))objc_msgSend)(object,sel);
}
BOOL C27FiveBool(id object, SEL sel) {
    if (!object || !C27FiveSigCheck(object_getClass(object), sel, 2)) return NO;
    return ((BOOL(*)(id,SEL))objc_msgSend)(object,sel);
}
void C27FiveVoid(id object, SEL sel) {
    if (object && C27FiveSigCheck(object_getClass(object), sel, 3)) ((void(*)(id,SEL))objc_msgSend)(object,sel);
}
void C27FiveSetInteger(id object, SEL sel, NSInteger v) {
    if (object && C27FiveSigCheck(object_getClass(object), sel, 4)) ((void(*)(id,SEL,NSInteger))objc_msgSend)(object,sel,v);
}
static BOOL C27FiveValid(NSInteger mode, NSArray *slots) {
    if (mode!=0 && mode!=4 && mode!=5) return NO;
    if (![slots isKindOfClass:NSArray.class] || slots.count!=5) return NO;
    NSMutableSet *seen=[NSMutableSet set];
    for (id slot in slots) {
        if (![slot isKindOfClass:NSString.class] || [seen containsObject:slot]) return NO;
        if (C27FiveBuiltinIndex(slot)==NSNotFound && !C27FiveModuleID(slot)) return NO;
        [seen addObject:slot];
    }
    return YES;
}
BOOL C27FiveRead(NSInteger *mode, NSArray **slots) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)C27FiveDomain);
    id saved=CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("Configuration"),(__bridge CFStringRef)C27FiveDomain));
    NSInteger m=0; NSArray *s=C27FiveDefaultSlots();
    if ([saved isKindOfClass:NSDictionary.class]) {
        id value=saved[@"mode"]; id items=saved[@"slots"];
        if (![value respondsToSelector:@selector(integerValue)] || !C27FiveValid([value integerValue],items)) {
            if (mode) *mode=0; if (slots) *slots=s; return NO;
        }
        m=[value integerValue]; s=[items copy];
    } else if (!saved) {
        // Migrate the initial seven-item integer draft without rewriting its file.
        id old=CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("Mode"),(__bridge CFStringRef)C27FiveDomain));
        if ([old respondsToSelector:@selector(integerValue)]) {
            m=[old integerValue]; NSMutableArray *converted=[s mutableCopy];
            for (NSInteger i=0;i<5;i++) {
                NSString *key=[NSString stringWithFormat:@"Slot%ld",(long)(i+1)];
                id v=CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,(__bridge CFStringRef)C27FiveDomain));
                if (v && [v respondsToSelector:@selector(integerValue)]) {
                    NSString *slot=C27FiveBuiltinID([v integerValue]);
                    if (!slot) { m=0; break; }
                    converted[i]=slot;
                }
            }
            if (C27FiveValid(m,converted)) s=[converted copy]; else m=0;
        }
    }
    // A deleted third-party module may have been assigned to a custom slot.
    // Replace only those slots, preserving every other configured item.
    NSMutableArray *clean=[s mutableCopy];BOOL pruned=NO;
    NSMutableSet *used=[NSMutableSet setWithArray:s];
    for (NSUInteger i=0;i<clean.count;i++) if (C27RemovedModuleID(C27FiveModuleID(clean[i]))) {
        for (NSInteger builtin=0;builtin<7;builtin++) {
            NSString *replacement=C27FiveBuiltinID(builtin);
            if (![used containsObject:replacement]) { clean[i]=replacement;[used addObject:replacement];pruned=YES;break; }
        }
    }
    if (pruned) { s=[clean copy]; C27FiveWrite(m,s); }
    if (mode) *mode=m; if (slots) *slots=s;
    return YES;
}
BOOL C27FiveWrite(NSInteger mode, NSArray *slots) {
    if (!C27FiveValid(mode,slots)) return NO;
    NSDictionary *value=@{@"mode":@(mode),@"slots":[slots copy],@"version":@2};
    CFPreferencesSetAppValue(CFSTR("Configuration"),(__bridge CFPropertyListRef)value,(__bridge CFStringRef)C27FiveDomain);
    BOOL ok=CFPreferencesAppSynchronize((__bridge CFStringRef)C27FiveDomain);
    if (ok) notify_post(C27FiveReload);
    return ok;
}
BOOL C27FiveExcluded(NSString *identifier, NSString *principal) {
    NSString *s=[[NSString stringWithFormat:@"%@ %@",identifier?:@"",principal?:@""] lowercaseString];
    if (C27RemovedModuleID(identifier)) return YES;
    // No slider, player, live statistics, grouped panel, or configurable custom card.
    NSArray *blocked=@[@"displaymodule",@"tinydisplay",@"tinymediaaudio",@"controlcenter.audio",@"nowplaying",@"mediacontrol",@"volumemodule",@"brightnessmodule",@"uptime",@"cpumagic",@"caperfhud",@"connectivity",@"focusuimodule",@"home.compact",@"homecontrol",@"text-size",@"hearing"];
    for (NSString *part in blocked) if ([s containsString:part]) return YES;
    return NO;
}
static void C27FiveAddRoot(NSMutableArray *roots, NSString *prefix) {
    if (![prefix isKindOfClass:NSString.class]) return;
    for (NSArray *item in @[@[@"/Library/ControlCenter/Bundles",@"CC+"],@[@"/Library/ControlCenter27/Bundles",@"系统模块"]]) {
        NSArray *root=@[[prefix stringByAppendingString:item[0]],item[1]];
        if (![roots containsObject:root]) [roots addObject:root];
    }
}
static void C27FiveAddImageRoots(NSMutableArray *roots, NSString *imagePath) {
    if (![imagePath isKindOfClass:NSString.class]) return;
    // RootHide relocates MobileSubstrate libraries into usr/lib/TweakInject.
    for (NSString *marker in @[@"/usr/lib/TweakInject/",@"/Library/MobileSubstrate/",@"/Library/PreferenceBundles/"]) {
        NSRange r=[imagePath rangeOfString:marker];
        if (r.location!=NSNotFound) {
            C27FiveAddRoot(roots,[imagePath substringToIndex:r.location]);
            return;
        }
    }
}
static NSString *C27FiveBundleGroup(NSString *identifier, NSString *path) {
    // RootHide aliases and relocated bundles must not change a module's origin.
    if ([identifier.lowercaseString hasPrefix:@"com.apple."]) return @"系统模块";
    NSString *resolved=path.stringByResolvingSymlinksInPath.stringByStandardizingPath;
    if ([resolved hasPrefix:@"/System/Library/ControlCenter/Bundles/"]) return @"系统模块";
    return @"CC+";
}
static NSInteger C27FiveEntryPriority(NSDictionary *entry) {
    NSString *path=entry[@"path"];
    // Prefer CC27's compatible implementation over the same stock system ID.
    NSInteger score=[path containsString:@"/Library/ControlCenter27/Bundles/"] ? 300 :
        ([path hasPrefix:@"/System/Library/ControlCenter/Bundles/"] ? 200 : 100);
    if ([entry[@"principal"] length]) score+=10;
    return score;
}
static NSDictionary *C27FiveBundleEntry(NSString *path) {
    NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
    NSString *bid=info[@"CFBundleIdentifier"], *principal=info[@"NSPrincipalClass"];
    if (![principal isKindOfClass:NSString.class]) principal=nil;
    if (![bid isKindOfClass:NSString.class] || !bid.length || C27FiveExcluded(bid,principal)) return nil;
    if ([info[@"UIDeviceFamily"] isKindOfClass:NSArray.class] && ![info[@"UIDeviceFamily"] containsObject:@1]) return nil;
    // Read localization data as files. NSBundle localization may dlopen/dlclose
    // frameworks and initialize NSLocale while another dylib is initializing.
    NSDictionary *localized=nil;
    for (NSString *language in @[@"zh-Hans",@"zh_CN",@"zh",@"Base",@"en"]) {
        NSString *file=[path stringByAppendingPathComponent:[language stringByAppendingString:@".lproj/InfoPlist.strings"]];
        NSDictionary *strings=[NSDictionary dictionaryWithContentsOfFile:file];
        if (strings.count) { localized=strings; break; }
    }
    NSString *displayName=nil;
    for (id value in @[localized[@"CFBundleDisplayName"]?:@"",localized[@"CFBundleName"]?:@"",info[@"CFBundleDisplayName"]?:@"",info[@"CFBundleName"]?:@"",bid]) {
        if ([value isKindOfClass:NSString.class] && [value length]) { displayName=value; break; }
    }
    NSMutableOrderedSet<NSString *> *iconNames=[NSMutableOrderedSet orderedSet];
    for (NSString *key in @[@"CCSModuleIconName",@"CCSModuleGlyphName",@"CFBundleIconFile"]) {
        id name=info[key]; if ([name isKindOfClass:NSString.class] && [name length]) [iconNames addObject:name];
    }
    id files=info[@"CFBundleIconFiles"];
    for (NSString *key in @[@"CFBundleIcons",@"CFBundleIcons~iphone"]) {
        id icons=info[key]; id primary=[icons isKindOfClass:NSDictionary.class] ? icons[@"CFBundlePrimaryIcon"] : nil;
        id declared=[primary isKindOfClass:NSDictionary.class] ? primary[@"CFBundleIconFiles"] : nil;
        if ([declared isKindOfClass:NSArray.class]) for (id name in declared)
            if ([name isKindOfClass:NSString.class] && [name length]) [iconNames addObject:name];
    }
    if ([files isKindOfClass:NSArray.class]) for (id name in files)
        if ([name isKindOfClass:NSString.class] && [name length]) [iconNames addObject:name];
    NSString *moduleName=path.lastPathComponent.stringByDeletingPathExtension;
    NSDictionary *descriptor=[info[@"CCUISettingsIconDescriptor"] isKindOfClass:NSDictionary.class] ? info[@"CCUISettingsIconDescriptor"] : nil;
    NSDictionary *moduleImage=[descriptor[@"ModuleImage"] isKindOfClass:NSDictionary.class] ? descriptor[@"ModuleImage"] : nil;
    NSString *nativeSymbol=moduleImage[@"InternalSymbolName"] ?: moduleImage[@"SymbolName"];
    if (![nativeSymbol isKindOfClass:NSString.class]) nativeSymbol=@"";
    for (NSString *key in @[@"ImageName",@"AssetName"]) {
        id name=moduleImage[key]; if ([name isKindOfClass:NSString.class] && [name length]) [iconNames addObject:name];
    }
    return @{@"id":[@"module:" stringByAppendingString:bid],@"identifier":bid,@"title":C27FiveChineseTitle(bid,displayName,moduleName),@"displayName":displayName?:bid,@"group":C27FiveBundleGroup(bid,path),@"path":path,@"principal":principal?:@"",@"iconNames":iconNames.array,@"moduleName":moduleName,@"nativeSymbol":nativeSymbol};
}
// Only immutable snapshot references cross the cache lock. All loader, bundle,
// localization, sorting and filesystem calls run AFTER the lock is released.
static NSDictionary *gC27FiveCatalogSnapshot;
static CFAbsoluteTime gC27FiveCatalogPublishedAt;
static NSObject *C27FiveCatalogLock(void) {
    static NSObject *lock; static dispatch_once_t once;
    dispatch_once(&once,^{ lock=[NSObject new]; });
    return lock;
}
static NSDictionary *C27FiveReadCatalogSnapshot(void) {
    NSDictionary *snapshot;
    @synchronized(C27FiveCatalogLock()) { snapshot=gC27FiveCatalogSnapshot; }
    return snapshot;
}
static NSDictionary *C27FivePublishCatalogSnapshot(NSDictionary *candidate) {
    CFAbsoluteTime checked=[candidate[@"checked"] doubleValue];
    __attribute__((objc_precise_lifetime)) NSDictionary *previous;
    NSDictionary *selected;
    @synchronized(C27FiveCatalogLock()) {
        previous=gC27FiveCatalogSnapshot;
        // Scans can overlap. Compare primitives only, then swap immutable refs.
        if (gC27FiveCatalogPublishedAt>checked) selected=previous;
        else {
            gC27FiveCatalogSnapshot=candidate;
            gC27FiveCatalogPublishedAt=checked; selected=candidate;
        }
    }
    // Old graph destruction also runs outside the synchronization scope.
    (void)previous;
    return selected;
}
static NSDictionary *C27FiveCatalogSnapshot(void) {
    CFAbsoluteTime now=CFAbsoluteTimeGetCurrent();
    NSDictionary *cached=C27FiveReadCatalogSnapshot();
    if (cached && now-[cached[@"checked"] doubleValue]<5.0) return cached;
    NSMutableArray *roots=[NSMutableArray array];
    Dl_info ownImage={0};
    if (dladdr((const void *)&C27FiveCatalog,&ownImage) && ownImage.dli_fname)
        C27FiveAddImageRoots(roots,@(ownImage.dli_fname));
    Class cls=objc_getClass("C27ConnectivityView"); const char *image=cls?class_getImageName(cls):NULL;
    if (image) C27FiveAddImageRoots(roots,@(image));
    // Both known loaded images already identify the current RootHide prefix.
    // Do not enumerate every dyld image while initializing the module catalog.
    C27FiveAddRoot(roots,@""); C27FiveAddRoot(roots,@"/var/jb");
    [roots addObject:@[@"/System/Library/ControlCenter/Bundles",@"系统模块"]];
    NSMutableArray *signature=[NSMutableArray array];
    for (NSArray *root in roots) {
        NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:root[0] error:NULL];
        [signature addObject:@[root[0],attrs[NSFileModificationDate]?:NSNull.null]];
    }
    NSArray *entries; NSDictionary *byID;
    if (cached && [signature isEqual:cached[@"roots"]]) {
        entries=cached[@"entries"]; byID=cached[@"byID"];
    } else {
        NSMutableArray *result=[NSMutableArray array];
        NSMutableDictionary<NSString *,NSDictionary *> *modules=[NSMutableDictionary dictionary];
        for (NSInteger i=0;i<7;i++) [result addObject:@{@"id":C27FiveBuiltinID(i),@"title":kNames[i],@"group":@"连接功能"}];
        for (NSArray *root in roots) {
            NSArray *names=[[NSFileManager.defaultManager contentsOfDirectoryAtPath:root[0] error:NULL]
                sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b) {
                    return [a compare:b options:NSLiteralSearch];
                }];
            for (NSString *name in names) {
                if (![name.pathExtension isEqualToString:@"bundle"]) continue;
                NSDictionary *entry=C27FiveBundleEntry([root[0] stringByAppendingPathComponent:name]);
                if (!entry) continue;
                NSDictionary *previous=modules[entry[@"id"]];
                if (!previous || C27FiveEntryPriority(entry)>C27FiveEntryPriority(previous)) modules[entry[@"id"]]=entry;
            }
        }
        NSArray *ordered=[modules.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b) {
            NSComparisonResult order=[a[@"title"] compare:b[@"title"] options:NSLiteralSearch];
            return order==NSOrderedSame?[a[@"id"] compare:b[@"id"] options:NSLiteralSearch]:order;
        }];
        [result addObjectsFromArray:ordered];
        NSMutableDictionary *index=[NSMutableDictionary dictionaryWithCapacity:result.count];
        for (NSDictionary *entry in result) index[entry[@"id"]]=entry;
        entries=[result copy]; byID=[index copy];
    }
    NSDictionary *snapshot=@{@"entries":entries,@"byID":byID,@"roots":[signature copy],@"checked":@(now)};
    return C27FivePublishCatalogSnapshot(snapshot);
}
NSArray<NSDictionary *> *C27FiveCatalog(void) { return C27FiveCatalogSnapshot()[@"entries"]; }
NSDictionary *C27FiveEntry(NSString *slotID) {
    if (![slotID isKindOfClass:NSString.class] || !slotID.length) return nil;
    return C27FiveCatalogSnapshot()[@"byID"][slotID];
}
