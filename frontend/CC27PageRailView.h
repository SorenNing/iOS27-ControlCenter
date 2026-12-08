#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Right-edge iOS 27.3 vertical page rail (❤️ Favorites / 🎵 Media / 📡 Connectivity / Custom)
// Supports both tap-to-jump and vertical pan scrubbing with selection haptics.
@interface CC27PageRailView : UIView

@property (nonatomic, copy, nullable) void (^onSelectPageIndex)(NSUInteger index);

- (void)configureWithSymbolNames:(NSArray<NSString *> *)symbolNames activeIndex:(NSUInteger)activeIndex;
- (void)setActiveIndex:(NSUInteger)activeIndex animated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END
