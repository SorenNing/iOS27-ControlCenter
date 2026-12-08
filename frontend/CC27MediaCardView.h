#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Real MediaRemote-driven iOS 27.3 Full Media Card (supports 4x4, 4x2, 2x2 cleanly)
// Uses pure native MTMaterialView background, live MediaRemote artwork/title/scrubber/commands,
// native AVRoutePickerView AirPlay output switcher, and live AVSystemController volume slider.
@interface CC27MediaCardView : UIView

- (void)refreshNowPlaying;
- (void)setEditingActive:(BOOL)editing;

@end

NS_ASSUME_NONNULL_END
