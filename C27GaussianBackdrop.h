#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>

static inline void C27SetGaussianBackdropEnabled(CALayer *layer, BOOL enabled) {
    if (!layer) return;
    static SEL getSel, setSel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        getSel=sel_registerName("isEnabled");
        setSel=sel_registerName("setEnabled:");
    });
    if (![layer respondsToSelector:getSel] || ![layer respondsToSelector:setSel]) return;
    if (((BOOL(*)(id,SEL))objc_msgSend)(layer,getSel)!=enabled)
        ((void(*)(id,SEL,BOOL))objc_msgSend)(layer,setSel,enabled);
}

static inline void C27SetBackdropLayersEnabled(CALayer *root, BOOL enabled, NSUInteger maxDepth) {
    if (!root) return;
    static Class backdropCls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ backdropCls = NSClassFromString(@"CABackdropLayer"); });
    if (!backdropCls) return;
    if ([root isKindOfClass:backdropCls]) {
        C27SetGaussianBackdropEnabled(root, enabled);
        return;
    }
    if (!maxDepth) return;
    for (CALayer *sub in root.sublayers) {
        C27SetBackdropLayersEnabled(sub, enabled, maxDepth - 1);
    }
}

// Configure UIVisualEffectView's shared native CABackdropLayer for crisp P3
// color fidelity (no 5-bit BGR5A1 banding) and minimal overdraw margins.
// Single shared backdrop per Z-plane (via _setGroupName:); no second per-card
// Gaussian CABackdropLayer is created.
static inline BOOL C27ConfigureMaterialBackdrop(CALayer *root, NSUInteger maxDepth) {
    if (!root) return NO;
    static Class backdropCls;
    static SEL selReduce, selMargin, selClip;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        backdropCls = NSClassFromString(@"CABackdropLayer");
        selReduce = sel_registerName("setReducesCaptureBitDepth:");
        selMargin = sel_registerName("setMarginWidth:");
        selClip = sel_registerName("setIgnoresScreenClip:");
    });
    if (!backdropCls) return NO;
    if ([root isKindOfClass:backdropCls]) {
        @try {
            if ([root respondsToSelector:selReduce])
                [root setValue:@NO forKey:@"reducesCaptureBitDepth"];
            if ([root respondsToSelector:selMargin])
                [root setValue:@0.0 forKey:@"marginWidth"];
            if ([root respondsToSelector:selClip])
                [root setValue:@NO forKey:@"ignoresScreenClip"];
        } @catch (__unused NSException *exception) {}
        return YES;
    }
    if (!maxDepth) return NO;
    BOOL configured = NO;
    for (CALayer *sub in root.sublayers) {
        if (C27ConfigureMaterialBackdrop(sub, maxDepth - 1)) configured = YES;
    }
    return configured;
}
