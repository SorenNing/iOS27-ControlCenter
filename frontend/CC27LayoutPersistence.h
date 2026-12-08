#pragma once

#import <Foundation/Foundation.h>
#include "../common/CC27GridModel.h"
#include <vector>

NS_ASSUME_NONNULL_BEGIN

// Persists and loads multi-page 27.3 Control Center layout cleanly (RootHide + Rootless safe)
@interface CC27LayoutPersistence : NSObject

+ (std::vector<cc27::PageRecord>)loadPagesOrDefault;
+ (BOOL)savePages:(const std::vector<cc27::PageRecord> &)pages;
+ (void)resetToDefault;

@end

NS_ASSUME_NONNULL_END
