// Source candidate: do not load alongside the legacy module repository hook.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include <sys/sysctl.h>
#import "C27HookRuntime.h"

extern void MSHookMessageEx(Class cls, SEL sel, IMP replacement, IMP *original);

static NSURL *gModuleDirectory;
static BOOL gSpringBoard;
static atomic_bool gInstalled;
static id (*gDirectories)(id, SEL);
static id (*gAllowed)(id, SEL);
static id (*gFilter)(id, SEL, id);

static NSURL *C27RepositoryModuleDirectory(NSString *image) {
    NSString *directory = @"/Library/ControlCenter27/Bundles";
    if (!image.isAbsolutePath) return nil;
    // dladdr may report the loader alias. Try the physical path as well as
    // the reported path, but never scan some other jailbreak's prefix.
    NSArray<NSString *> *paths = @[image.stringByResolvingSymlinksInPath ?: image, image];
    for (NSString *path in paths) {
        for (NSString *suffix in @[@"/usr/lib/TweakInject/ControlCenter27Modules.dylib",
                                   @"/Library/MobileSubstrate/DynamicLibraries/ControlCenter27Modules.dylib"]) {
            if (![path hasSuffix:suffix]) continue;
            NSString *prefix = [path substringToIndex:path.length - suffix.length];
            NSString *candidate = [prefix stringByAppendingString:directory];
            BOOL isDirectory = NO;
            if ([NSFileManager.defaultManager fileExistsAtPath:candidate isDirectory:&isDirectory] && isDirectory)
                return [NSURL fileURLWithPath:candidate isDirectory:YES];
        }
    }
    return nil;
}

static id C27RepositoryDirectories(id receiver, SEL selector) {
    id current = gDirectories(receiver, selector);
    if (![current isKindOfClass:NSArray.class] || [current containsObject:gModuleDirectory]) return current;
    return [current arrayByAddingObject:gModuleDirectory];
}

static NSSet<NSString *> *C27RepositoryLocalIdentifiers(void) {
    NSArray<NSURL *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtURL:gModuleDirectory
        includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL];
    NSMutableSet<NSString *> *identifiers = [NSMutableSet set];
    for (NSURL *entry in entries) {
        if (![entry.pathExtension isEqualToString:@"bundle"]) continue;
        NSURL *plist = [entry URLByAppendingPathComponent:@"Info.plist" isDirectory:NO];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:plist];
        id identifier = info[@"CFBundleIdentifier"];
        if ([identifier isKindOfClass:NSString.class] && [identifier length]) [identifiers addObject:identifier];
    }
    return identifiers;
}

static id C27RepositoryAllowed(id receiver, SEL selector) {
    id current = gAllowed(receiver, selector);
    if (![current isKindOfClass:NSSet.class]) return current;
    return [current setByAddingObjectsFromSet:C27RepositoryLocalIdentifiers()];
}

static id C27RepositoryFilter(id receiver, SEL selector, id input) {
    id filtered = gFilter(receiver, selector, input);
    if (!gSpringBoard) return filtered;
    BOOL set = [input isKindOfClass:NSSet.class];
    Class family = set ? NSSet.class : NSArray.class;
    if (![input isKindOfClass:family] || ![filtered isKindOfClass:family]) return filtered;

    SEL identifier = sel_registerName("moduleIdentifier");
    for (id metadata in input) {
        if ([filtered containsObject:metadata] ||
            !C27HookCanInstall(object_getClass(metadata), identifier, "@", @[])) continue;
        id value = ((id (*)(id, SEL))objc_msgSend)(metadata, identifier);
        if (![value isKindOfClass:NSString.class] ||
            ![value isEqualToString:@"com.apple.PingMyWatchControlCenterUI"]) continue;
        filtered = set ? [filtered setByAddingObject:metadata] : [filtered arrayByAddingObject:metadata];
    }
    return filtered;
}

static void C27RepositoryImageAdded(const struct mach_header *header, intptr_t slide) {
    (void)header;
    (void)slide;
    if (atomic_load(&gInstalled)) return;
    Class repository = objc_getClass("CCSModuleRepository");
    if (!repository) return;
    Class meta = object_getClass(repository);
    SEL dirs = sel_registerName("_defaultModuleDirectories");
    SEL allowed = sel_registerName("_defaultModuleIdentifierAllowedList");
    SEL filter = sel_registerName("_queue_filterModuleMetadataByVisibilityPreference:");
    if (!C27HookCanInstall(meta, dirs, "@", @[]) || !C27HookCanInstall(meta, allowed, "@", @[]) ||
        !C27HookCanInstall(repository, filter, "@", @[@"@"])) return;
    if (atomic_exchange(&gInstalled, true)) return;
    MSHookMessageEx(meta, dirs, (IMP)C27RepositoryDirectories, (IMP *)&gDirectories);
    MSHookMessageEx(meta, allowed, (IMP)C27RepositoryAllowed, (IMP *)&gAllowed);
    MSHookMessageEx(repository, filter, (IMP)C27RepositoryFilter, (IMP *)&gFilter);
}

__attribute__((constructor)) static void C27RepositoryStart(void) {
    @autoreleasepool {
        NSString *host = NSBundle.mainBundle.bundleIdentifier;
        gSpringBoard = [host isEqualToString:@"com.apple.springboard"];
        if (!gSpringBoard && ![host isEqualToString:@"com.apple.Preferences"]) return;
        // Match the shipped range: iPhone on iOS 16.x or 17.x only.
        NSInteger version = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
        if (version != 16 && version != 17) return;
        char machine[64] = {0};
        size_t length = sizeof(machine);
        if (sysctlbyname("hw.machine", machine, &length, NULL, 0) != 0 ||
            length < 4 || !memcmp(machine, "iPad", 4)) return;
        CFStringRef domain = CFSTR("com.ning.ios27.controlcenter27");
        CFPreferencesAppSynchronize(domain);
        id enabled = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("Enabled"), domain));
        if (![enabled respondsToSelector:@selector(boolValue)] || ![enabled boolValue]) return;
        Dl_info self = {0};
        NSString *image = dladdr((const void *)&C27RepositoryStart, &self) && self.dli_fname ? @(self.dli_fname) : nil;
        gModuleDirectory = C27RepositoryModuleDirectory(image);
        if (!gModuleDirectory) return;
        _dyld_register_func_for_add_image(C27RepositoryImageAdded);
    }
}
