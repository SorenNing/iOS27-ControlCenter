#import "CC27LayoutPersistence.h"
#include "../common/CC27Metrics.h"
#include <dlfcn.h>

static constexpr NSInteger kCC27LayoutSchemaVersion = 1;

// Forward declarations
static NSString *CC27ResolveLayoutStatePath(void);

static NSString *CC27ResolveLayoutStatePath(void) {
    NSString *standard = @CC27_LAYOUT_STATE_PATH;
    NSString *dir = [standard stringByDeletingLastPathComponent];
    if ([NSFileManager.defaultManager isWritableFileAtPath:dir] ||
        [NSFileManager.defaultManager isReadableFileAtPath:standard]) {
        return standard;
    }
    Dl_info info = {};
    if (dladdr((const void *)&CC27ResolveLayoutStatePath, &info) && info.dli_fname) {
        NSString *dylibPath = [NSString stringWithUTF8String:info.dli_fname];
        NSRange range = [dylibPath rangeOfString:@"/Library/"];
        if (range.location != NSNotFound) {
            NSString *prefix = [dylibPath substringToIndex:range.location];
            NSString *candidate = [prefix stringByAppendingPathComponent:@"var/mobile/Library/Preferences/com.ning.ios27controlcenter.layout.plist"];
            return candidate;
        }
    }
    return standard;
}

@implementation CC27LayoutPersistence

+ (std::vector<cc27::PageRecord>)loadPagesOrDefault {
    NSString *path = CC27ResolveLayoutStatePath();
    NSDictionary *root = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![root isKindOfClass:NSDictionary.class]) {
        return cc27::BuildDefault27Pages();
    }
    if ([root[@"version"] integerValue] != kCC27LayoutSchemaVersion) {
        return cc27::BuildDefault27Pages();
    }
    NSArray *rawPages = root[@"pages"];
    if (![rawPages isKindOfClass:NSArray.class] || rawPages.count == 0) {
        return cc27::BuildDefault27Pages();
    }

    std::vector<cc27::PageRecord> pages;
    pages.reserve(rawPages.count);
    for (id pObj in rawPages) {
        if (![pObj isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *pd = (NSDictionary *)pObj;
        cc27::PageRecord page;
        NSString *pid = [pd[@"pageId"] isKindOfClass:NSString.class] ? pd[@"pageId"] : @"page.custom";
        NSString *title = [pd[@"title"] isKindOfClass:NSString.class] ? pd[@"title"] : @"自定义";
        NSString *sym = [pd[@"symbolName"] isKindOfClass:NSString.class] ? pd[@"symbolName"] : @"square.grid.2x2.fill";
        NSInteger kindVal = [pd[@"kind"] integerValue];
        if (kindVal < 0 || kindVal > 3) kindVal = 3;

        page.pageId = pid.UTF8String ?: "page.custom";
        page.title = title.UTF8String ?: "自定义";
        page.symbolName = sym.UTF8String ?: "square.grid.2x2.fill";
        page.kind = static_cast<cc27::PageKind>(kindVal);

        NSArray *rawTiles = pd[@"tiles"];
        if ([rawTiles isKindOfClass:NSArray.class]) {
            for (id tObj in rawTiles) {
                if (![tObj isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *td = (NSDictionary *)tObj;
                NSString *uid = [td[@"uid"] isKindOfClass:NSString.class] ? td[@"uid"] : nil;
                NSString *modId = [td[@"moduleId"] isKindOfClass:NSString.class] ? td[@"moduleId"] : nil;
                if (!uid.length || !modId.length) continue;

                NSInteger srcVal = [td[@"sourceKind"] integerValue];
                if (srcVal < 0 || srcVal > 4) srcVal = 0;

                cc27::TileRecord tile;
                tile.uid = uid.UTF8String;
                tile.moduleId = modId.UTF8String;
                tile.sourceKind = static_cast<cc27::TileSourceKind>(srcVal);
                tile.rect.col  = (uint8_t)MAX(0, MIN(255, [td[@"col"] integerValue]));
                tile.rect.row  = (uint8_t)MAX(0, MIN(255, [td[@"row"] integerValue]));
                tile.rect.cols = (uint8_t)MAX(1, MIN(kCC27GridCols, [td[@"cols"] integerValue]));
                tile.rect.rows = (uint8_t)MAX(1, MIN(kCC27GridRows, [td[@"rows"] integerValue]));
                tile.supportedSizes = cc27::DefaultSupportedSizesForModule(tile.moduleId, tile.sourceKind);

                if (cc27::RectFitsGrid(tile.rect)) {
                    page.tiles.push_back(std::move(tile));
                }
            }
        }
        if (!cc27::PageHasNoOverlaps(page.tiles)) {
            return cc27::BuildDefault27Pages();
        }
        pages.push_back(std::move(page));
    }

    if (pages.empty()) {
        return cc27::BuildDefault27Pages();
    }
    cc27::PruneEmptyTrailingPages(pages);
    return pages;
}

+ (BOOL)savePages:(const std::vector<cc27::PageRecord> &)pages {
    std::vector<cc27::PageRecord> copy = pages;
    cc27::PruneEmptyTrailingPages(copy);

    NSMutableArray *serializedPages = [NSMutableArray arrayWithCapacity:copy.size()];
    for (const auto &p : copy) {
        NSMutableArray *serializedTiles = [NSMutableArray arrayWithCapacity:p.tiles.size()];
        for (const auto &t : p.tiles) {
            [serializedTiles addObject:@{
                @"uid":        [NSString stringWithUTF8String:t.uid.c_str()] ?: @"",
                @"moduleId":   [NSString stringWithUTF8String:t.moduleId.c_str()] ?: @"",
                @"sourceKind": @(static_cast<NSInteger>(t.sourceKind)),
                @"col":        @(t.rect.col),
                @"row":        @(t.rect.row),
                @"cols":       @(t.rect.cols),
                @"rows":       @(t.rect.rows),
            }];
        }
        [serializedPages addObject:@{
            @"pageId":     [NSString stringWithUTF8String:p.pageId.c_str()] ?: @"page.custom",
            @"title":      [NSString stringWithUTF8String:p.title.c_str()] ?: @"自定义",
            @"symbolName": [NSString stringWithUTF8String:p.symbolName.c_str()] ?: @"square.grid.2x2.fill",
            @"kind":       @(static_cast<NSInteger>(p.kind)),
            @"tiles":      serializedTiles,
        }];
    }

    NSDictionary *payload = @{
        @"version": @(kCC27LayoutSchemaVersion),
        @"pages":   serializedPages,
    };

    NSString *path = CC27ResolveLayoutStatePath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [payload writeToFile:path atomically:YES];
}

+ (void)resetToDefault {
    NSString *path = CC27ResolveLayoutStatePath();
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

@end
