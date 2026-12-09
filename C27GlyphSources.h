#import <UIKit/UIKit.h>
FOUNDATION_EXPORT UIImage *C27GlyphImageIfVisible(id image);
FOUNDATION_EXPORT UIImage *C27GlyphFallbackForSlot(NSString *slotID);
FOUNDATION_EXPORT UIView *C27GlyphPackageView(id button);
// Visible ink in UIImage points / package-view local coordinates. CGRectNull
// means blank or unmeasurable; view bounds are never assumed to be glyph ink.
FOUNDATION_EXPORT CGRect C27GlyphImageVisibleBounds(UIImage *image);
FOUNDATION_EXPORT UIImage *C27GlyphImageWithVisibleSide(UIImage *image, CGFloat side);
FOUNDATION_EXPORT CGRect C27GlyphPackageVisibleBounds(UIView *view);
