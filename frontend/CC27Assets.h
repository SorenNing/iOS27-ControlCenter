#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Creates a pure native iOS Control Center dark translucent material platter (ZERO custom glass shader!)
UIView *CC27CreateNativePlatterView(void);
UIView *CC27CreateNativeDarkMaterialView(void);
UIView *CC27CreateNativeLightFillView(void);

// Locates packaged 27.3 official CC27Assets.bundle (RootHide + Rootless safe)
NSBundle * _Nullable CC27AssetsBundle(void);

// Loads an authentic symbol (supports iOS private SF symbols such as bluetooth / airdrop,
// official 27.3 extracted vector PDFs in CC27Assets.bundle, or crisp CoreGraphics vector glyph)
UIImage *CC27LoadIconImage(NSString * _Nullable symbolName,
                           NSString * _Nullable pdfName,
                           CGFloat pointSize,
                           UIImageSymbolWeight weight);

// Specific authentic Apple-style vector fallbacks for glyphs absent from public SF Symbols
UIImage *CC27RenderBluetoothGlyph(CGFloat pointSize);
UIImage *CC27RenderAirDropGlyph(CGFloat pointSize);
UIImage *CC27RenderPowerGlyph(CGFloat pointSize);

// Extracts an authentic icon directly from a Control Center .bundle on disk (Assets.car / Info.plist / .ca)
UIImage * _Nullable CC27LoadIconFromModuleBundle(NSBundle * _Nullable bundle,
                                                 NSString *moduleIdentifier,
                                                 CGFloat pointSize);

NS_ASSUME_NONNULL_END
