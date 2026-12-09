#ifndef C27_FILL_MASK_ANIMATION_H
#define C27_FILL_MASK_ANIMATION_H
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import "C27SliderAnimation.h"
#include <math.h>
#include <string.h>

// Must match C27BodyInset in C27GlassView.m (2/3 pt = 2 px @3x) so the white fill
// sits flush inside the glass body circular contour without spilling onto the rim.
static const CGFloat C27FillMaskBodyInset = 2.0 / 3.0;

typedef NS_ENUM(NSUInteger, C27FillMaskRole) {
    C27FillMaskRoleSibling = 0,
    C27FillMaskRoleParent = 1,
};

static inline NSUInteger C27FillAnimDims(NSString *key) {
    if ([key isEqual:@"bounds"]) return 4;
    if ([key isEqual:@"bounds.size"] || [key isEqual:@"bounds.origin"] || [key isEqual:@"position"]) return 2;
    if ([key isEqual:@"bounds.size.width"] || [key isEqual:@"bounds.size.height"] ||
        [key isEqual:@"bounds.origin.x"] || [key isEqual:@"bounds.origin.y"] ||
        [key isEqual:@"position.x"] || [key isEqual:@"position.y"] ||
        [key isEqual:@"cornerRadius"]) return 1;
    return 0;
}

static inline BOOL C27FillAnimRead(id value, NSString *key, CGFloat out[4]) {
    NSUInteger n = C27FillAnimDims(key);
    if (!value || !n) return NO;
    if (n == 1) {
        if (![value isKindOfClass:NSNumber.class]) return NO;
        out[0] = [value doubleValue];
    } else {
        if (![value isKindOfClass:NSValue.class]) return NO;
        NSUInteger size = 0;
        NSGetSizeAndAlignment([value objCType], &size, NULL);
        if (size != n * sizeof(CGFloat)) return NO;
        [value getValue:out size:size];
    }
    for (NSUInteger i = 0; i < n; i++) if (!isfinite(out[i])) return NO;
    return YES;
}

static inline id C27FillAnimValue(const CGFloat v[4], NSUInteger count, NSString *key) {
    if (count == 1) return @(v[0]);
    if (count == 4) {
        CGRect r = CGRectMake(v[0], v[1], v[2], v[3]);
        return [NSValue valueWithBytes:&r objCType:@encode(CGRect)];
    }
    if ([key hasPrefix:@"bounds.size"]) {
        CGSize s = CGSizeMake(v[0], v[1]);
        return [NSValue valueWithBytes:&s objCType:@encode(CGSize)];
    }
    CGPoint p = CGPointMake(v[0], v[1]);
    return [NSValue valueWithBytes:&p objCType:@encode(CGPoint)];
}

static inline BOOL C27FillAnimEndpoints(CABasicAnimation *a, CALayer *native, NSString *key,
                                        CGFloat from[4], CGFloat to[4]) {
    NSUInteger n = C27FillAnimDims(key);
    CGFloat by[4] = {0};
    BOOL f = C27FillAnimRead(a.fromValue, key, from);
    BOOL t = C27FillAnimRead(a.toValue, key, to);
    BOOL b = C27FillAnimRead(a.byValue, key, by);
    if (a.fromValue && !f) return NO;
    if (a.toValue && !t) return NO;
    if (a.byValue && !b) return NO;
    if (!f && t && b) { for (NSUInteger i = 0; i < n; i++) from[i] = to[i] - by[i]; f = YES; }
    if (!f) {
        if (a.additive) return NO;
        f = C27FillAnimRead([(native.presentationLayer ?: native) valueForKeyPath:key], key, from);
    }
    if (!t && f && b) { for (NSUInteger i = 0; i < n; i++) to[i] = from[i] + by[i]; t = YES; }
    if (!t && !a.additive) t = C27FillAnimRead([native valueForKeyPath:key], key, to);
    return f && t;
}

static inline BOOL C27FillMaskFiniteRect(CGRect r) {
    return !CGRectIsNull(r) && !CGRectIsInfinite(r) &&
           isfinite(r.origin.x) && isfinite(r.origin.y) &&
           isfinite(r.size.width) && isfinite(r.size.height) &&
           r.size.width > 0 && r.size.height > 0;
}

static inline CALayer *C27FillMaskLayerRoot(CALayer *layer) {
    for (CALayer *p = layer; p.superlayer; p = p.superlayer) layer = p.superlayer;
    return layer;
}

// Compute and commit maskLayer's circular full-capsule geometry in fillLayer's local space.
// Plain CALayer with kCACornerCurveCircular matches C27GlassView._material 1:1.
static inline BOOL C27FillMaskSyncGeometry(CALayer *mask, CALayer *refLayer, CALayer *fillLayer,
                                           C27FillMaskRole role, BOOL usePresentation) {
    if (!mask || !refLayer || !fillLayer) return NO;
    CALayer *rLayer = refLayer;
    CALayer *fLayer = fillLayer;
    if (usePresentation) {
        CALayer *rp = refLayer.presentationLayer;
        CALayer *fp = fillLayer.presentationLayer;
        if ((rp == nil) != (fp == nil)) return NO;
        if (rp) { rLayer = rp; fLayer = fp; }
    }
    CGRect refBounds = rLayer.bounds;
    if (!C27FillMaskFiniteRect(refBounds)) return NO;
    CGFloat shortSide = MIN(refBounds.size.width, refBounds.size.height);
    CGFloat longSide = MAX(refBounds.size.width, refBounds.size.height);
    if (longSide < shortSide * 1.15) return NO;
    CGRect insetRef = CGRectInset(refBounds, C27FillMaskBodyInset, C27FillMaskBodyInset);
    if (!C27FillMaskFiniteRect(insetRef)) return NO;

    BOOL identity = CATransform3DIsIdentity(rLayer.transform) && CATransform3DIsIdentity(fLayer.transform);
    CGRect maskBounds = CGRectZero;
    CGPoint maskPos = CGPointZero;
    if (identity && ((role == C27FillMaskRoleSibling && rLayer.superlayer == fLayer.superlayer) ||
                     (role == C27FillMaskRoleParent && rLayer == fLayer.superlayer))) {
        CGPoint refCenter = (role == C27FillMaskRoleParent)
            ? CGPointMake(refBounds.origin.x + 0.5 * refBounds.size.width,
                          refBounds.origin.y + 0.5 * refBounds.size.height)
            : CGPointMake(rLayer.position.x + (0.5 - rLayer.anchorPoint.x) * refBounds.size.width,
                          rLayer.position.y + (0.5 - rLayer.anchorPoint.y) * refBounds.size.height);
        CGPoint fillOrigin = CGPointMake(fLayer.bounds.origin.x + fLayer.anchorPoint.x * fLayer.bounds.size.width,
                                         fLayer.bounds.origin.y + fLayer.anchorPoint.y * fLayer.bounds.size.height);
        maskBounds = CGRectMake(0, 0, insetRef.size.width, insetRef.size.height);
        maskPos = CGPointMake(refCenter.x - fLayer.position.x + fillOrigin.x,
                              refCenter.y - fLayer.position.y + fillOrigin.y);
    } else {
        if (C27FillMaskLayerRoot(rLayer) != C27FillMaskLayerRoot(fLayer)) return NO;
        CGRect conv = [fLayer convertRect:insetRef fromLayer:rLayer];
        if (!C27FillMaskFiniteRect(conv)) return NO;
        maskBounds = CGRectMake(0, 0, conv.size.width, conv.size.height);
        maskPos = CGPointMake(CGRectGetMidX(conv), CGRectGetMidY(conv));
    }
    if (!C27FillMaskFiniteRect(maskBounds) || !isfinite(maskPos.x) || !isfinite(maskPos.y)) return NO;
    CGFloat radius = MIN(maskBounds.size.width, maskBounds.size.height) * 0.5;
    if (!isfinite(radius) || radius < 0) return NO;

    mask.anchorPoint = CGPointMake(0.5, 0.5);
    mask.bounds = maskBounds;
    mask.position = maskPos;
    mask.cornerCurve = kCACornerCurveCircular;
    mask.cornerRadius = radius;
    return YES;
}

static inline CAPropertyAnimation *C27FillMakeMappedAnim(CAPropertyAnimation *property,
                                                         NSString *mappedKey,
                                                         NSArray *mappedValues) {
    CAPropertyAnimation *copy = [property copy];
    copy.delegate = nil;
    copy.keyPath = mappedKey;
    copy.additive = YES;
    if ([copy isKindOfClass:CABasicAnimation.class]) {
        CABasicAnimation *b = (CABasicAnimation *)copy;
        b.fromValue = mappedValues[0];
        b.toValue = mappedValues[1];
        b.byValue = nil;
    } else if ([copy isKindOfClass:CAKeyframeAnimation.class]) {
        ((CAKeyframeAnimation *)copy).values = mappedValues;
    }
    return copy;
}

static inline NSArray<CAAnimation *> *C27FillMaskMapDepth(CAAnimation *a, CALayer *source,
                                                          BOOL isFillSource, C27FillMaskRole role,
                                                          BOOL *supported, NSUInteger depth,
                                                          NSUInteger *budget) {
    if (!a || !*supported) return @[];
    if (depth > 8 || !*budget) { *supported = NO; return @[]; }
    --*budget;
    if ([a isKindOfClass:CAAnimationGroup.class]) {
        NSMutableArray<CAAnimation *> *children = [NSMutableArray array];
        for (CAAnimation *child in ((CAAnimationGroup *)a).animations) {
            NSArray<CAAnimation *> *mapped = C27FillMaskMapDepth(child, source, isFillSource, role,
                                                                 supported, depth + 1, budget);
            if (!*supported) return @[];
            if (mapped.count) [children addObjectsFromArray:mapped];
        }
        if (!children.count) return @[];
        CAAnimationGroup *copy = [a copy];
        copy.delegate = nil;
        copy.animations = children;
        return @[copy];
    }
    if (!C27SliderAnimationHasGeometry(a)) return @[];
    if (![a isKindOfClass:CAPropertyAnimation.class]) { *supported = NO; return @[]; }
    CAPropertyAnimation *property = (CAPropertyAnimation *)a;
    NSString *key = property.keyPath;
    // Mask cornerRadius is driven 1:1 by 0.5 * ref shortSide; ignore standalone cornerRadius animations.
    if ([key isEqual:@"cornerRadius"]) return @[];
    // Parent's position moves fill and its mask together; no local delta inside fill.
    if (!isFillSource && role == C27FillMaskRoleParent &&
        ([key isEqual:@"position"] || [key hasPrefix:@"position."])) return @[];
    // Sibling's bounds.origin only shifts sibling's own sublayers, not its visual box.
    if (!isFillSource && role == C27FillMaskRoleSibling &&
        ([key isEqual:@"bounds.origin"] || [key hasPrefix:@"bounds.origin."])) return @[];

    NSUInteger dims = C27FillAnimDims(key);
    if (!dims || property.valueFunction || property.cumulative) { *supported = NO; return @[]; }

    CGFloat base[4] = {0};
    if (!property.additive && !C27FillAnimRead([source valueForKeyPath:key], key, base)) {
        *supported = NO; return @[];
    }
    NSMutableArray *rawValues = [NSMutableArray array];
    CABasicAnimation *basic = [a isKindOfClass:CABasicAnimation.class] ? (CABasicAnimation *)a : nil;
    CAKeyframeAnimation *frames = [a isKindOfClass:CAKeyframeAnimation.class] ? (CAKeyframeAnimation *)a : nil;
    if (basic) {
        CGFloat f[4] = {0}, t[4] = {0};
        if (!C27FillAnimEndpoints(basic, source, key, f, t)) { *supported = NO; return @[]; }
        [rawValues addObject:C27FillAnimValue(f, dims, key)];
        [rawValues addObject:C27FillAnimValue(t, dims, key)];
    } else if (frames) {
        if (frames.path || !frames.values.count || frames.values.count > 512 ||
            [frames.calculationMode isEqual:kCAAnimationPaced] ||
            [frames.calculationMode isEqual:kCAAnimationCubicPaced]) { *supported = NO; return @[]; }
        [rawValues addObjectsFromArray:frames.values];
    } else { *supported = NO; return @[]; }

    // Precompute delta vectors for each sample.
    NSUInteger count = rawValues.count;
    CGFloat *deltas = calloc(count * 4, sizeof(CGFloat));
    if (!deltas) { *supported = NO; return @[]; }
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat v[4] = {0};
        if (!C27FillAnimRead(rawValues[i], key, v)) { free(deltas); *supported = NO; return @[]; }
        for (NSUInteger j = 0; j < dims; j++) {
            CGFloat d = property.additive ? v[j] : (v[j] - base[j]);
            if (!isfinite(d)) { free(deltas); *supported = NO; return @[]; }
            deltas[i * 4 + j] = d;
        }
    }

    NSMutableArray<CAAnimation *> *out = [NSMutableArray array];
    CGPoint ap = source.anchorPoint;

    if (isFillSource) {
        // fill.layer animation -> compensating maskLayer.position delta:
        // maskPos = refCenter - fillPos + fillOrigin + fillAnchor * fillSize
        NSString *posKey = nil;
        NSUInteger posDims = 0;
        if ([key isEqual:@"position"] || [key isEqual:@"bounds"] ||
            [key isEqual:@"bounds.size"] || [key isEqual:@"bounds.origin"]) {
            posKey = @"position"; posDims = 2;
        } else if ([key isEqual:@"position.x"] || [key isEqual:@"bounds.size.width"] || [key isEqual:@"bounds.origin.x"]) {
            posKey = @"position.x"; posDims = 1;
        } else if ([key isEqual:@"position.y"] || [key isEqual:@"bounds.size.height"] || [key isEqual:@"bounds.origin.y"]) {
            posKey = @"position.y"; posDims = 1;
        }
        if (posKey) {
            NSMutableArray *vals = [NSMutableArray arrayWithCapacity:count];
            for (NSUInteger i = 0; i < count; i++) {
                const CGFloat *d = deltas + i * 4;
                CGFloat o[4] = {0};
                if ([key isEqual:@"position"]) { o[0] = -d[0]; o[1] = -d[1]; }
                else if ([key isEqual:@"position.x"] || [key isEqual:@"position.y"]) { o[0] = -d[0]; }
                else if ([key isEqual:@"bounds"]) { o[0] = d[0] + ap.x * d[2]; o[1] = d[1] + ap.y * d[3]; }
                else if ([key isEqual:@"bounds.size"]) { o[0] = ap.x * d[0]; o[1] = ap.y * d[1]; }
                else if ([key isEqual:@"bounds.size.width"]) { o[0] = ap.x * d[0]; }
                else if ([key isEqual:@"bounds.size.height"]) { o[0] = ap.y * d[0]; }
                else if ([key isEqual:@"bounds.origin"]) { o[0] = d[0]; o[1] = d[1]; }
                else if ([key isEqual:@"bounds.origin.x"] || [key isEqual:@"bounds.origin.y"]) { o[0] = d[0]; }
                [vals addObject:C27FillAnimValue(o, posDims, posKey)];
            }
            [out addObject:C27FillMakeMappedAnim(property, posKey, vals)];
        }
        free(deltas);
        return out;
    }

    // ref.layer animation -> maskLayer.bounds / maskLayer.position / maskLayer.cornerRadius
    if ([key isEqual:@"position"] || [key isEqual:@"position.x"] || [key isEqual:@"position.y"]) {
        // Sibling position delta (+1.0)
        NSMutableArray *vals = [NSMutableArray arrayWithCapacity:count];
        for (NSUInteger i = 0; i < count; i++) {
            [vals addObject:C27FillAnimValue(deltas + i * 4, dims, key)];
        }
        [out addObject:C27FillMakeMappedAnim(property, key, vals)];
        free(deltas);
        return out;
    }

    // 1) maskLayer.bounds (size-only delta; maskLayer.bounds.origin stays 0)
    if ([key isEqual:@"bounds"] || [key isEqual:@"bounds.size"] ||
        [key isEqual:@"bounds.size.width"] || [key isEqual:@"bounds.size.height"]) {
        NSMutableArray *bVals = [NSMutableArray arrayWithCapacity:count];
        for (NSUInteger i = 0; i < count; i++) {
            const CGFloat *d = deltas + i * 4;
            CGFloat o[4] = {0};
            if ([key isEqual:@"bounds"]) { o[2] = d[2]; o[3] = d[3]; }
            else if ([key isEqual:@"bounds.size"]) { o[0] = d[0]; o[1] = d[1]; }
            else { o[0] = d[0]; }
            [bVals addObject:C27FillAnimValue(o, dims, key)];
        }
        [out addObject:C27FillMakeMappedAnim(property, key, bVals)];
    }

    // 2) maskLayer.position (ref center delta)
    CGFloat cx = (role == C27FillMaskRoleParent) ? 0.5 : (0.5 - ap.x);
    CGFloat cy = (role == C27FillMaskRoleParent) ? 0.5 : (0.5 - ap.y);
    BOOL hasOrigin = (role == C27FillMaskRoleParent);
    NSString *posKey = nil;
    NSUInteger posDims = 0;
    if ([key isEqual:@"bounds"] || [key isEqual:@"bounds.size"]) {
        if (hasOrigin || fabs(cx) > 1e-6 || fabs(cy) > 1e-6) { posKey = @"position"; posDims = 2; }
    } else if ([key isEqual:@"bounds.size.width"] && fabs(cx) > 1e-6) {
        posKey = @"position.x"; posDims = 1;
    } else if ([key isEqual:@"bounds.size.height"] && fabs(cy) > 1e-6) {
        posKey = @"position.y"; posDims = 1;
    } else if (hasOrigin && [key isEqual:@"bounds.origin"]) {
        posKey = @"position"; posDims = 2;
    } else if (hasOrigin && [key isEqual:@"bounds.origin.x"]) {
        posKey = @"position.x"; posDims = 1;
    } else if (hasOrigin && [key isEqual:@"bounds.origin.y"]) {
        posKey = @"position.y"; posDims = 1;
    }
    if (posKey) {
        NSMutableArray *pVals = [NSMutableArray arrayWithCapacity:count];
        for (NSUInteger i = 0; i < count; i++) {
            const CGFloat *d = deltas + i * 4;
            CGFloat o[4] = {0};
            if ([key isEqual:@"bounds"]) { o[0] = (hasOrigin ? d[0] : 0) + cx * d[2]; o[1] = (hasOrigin ? d[1] : 0) + cy * d[3]; }
            else if ([key isEqual:@"bounds.size"]) { o[0] = cx * d[0]; o[1] = cy * d[1]; }
            else if ([key isEqual:@"bounds.size.width"]) { o[0] = cx * d[0]; }
            else if ([key isEqual:@"bounds.size.height"]) { o[0] = cy * d[0]; }
            else if ([key isEqual:@"bounds.origin"]) { o[0] = d[0]; o[1] = d[1]; }
            else { o[0] = d[0]; }
            [pVals addObject:C27FillAnimValue(o, posDims, posKey)];
        }
        [out addObject:C27FillMakeMappedAnim(property, posKey, pVals)];
    }

    // 3) maskLayer.cornerRadius = 0.5 * shortSide delta (keeps true circular capsule at every frame)
    BOOL widthIsShort = (source.bounds.size.width <= source.bounds.size.height);
    BOOL affectsShort = [key isEqual:@"bounds"] || [key isEqual:@"bounds.size"] ||
                        (widthIsShort ? [key isEqual:@"bounds.size.width"] : [key isEqual:@"bounds.size.height"]);
    if (affectsShort) {
        CGFloat modelShort = widthIsShort ? source.bounds.size.width : source.bounds.size.height;
        CGFloat fromR = 0, toR = 0;
        NSMutableArray *rVals = [NSMutableArray arrayWithCapacity:count];
        for (NSUInteger i = 0; i < count; i++) {
            const CGFloat *d = deltas + i * 4;
            CGFloat dShort = 0;
            if ([key isEqual:@"bounds"]) dShort = widthIsShort ? d[2] : d[3];
            else if ([key isEqual:@"bounds.size"]) dShort = widthIsShort ? d[0] : d[1];
            else dShort = d[0];
            CGFloat absShort = modelShort + dShort;
            if (!isfinite(absShort) || absShort < 2.0 * C27FillMaskBodyInset) {
                free(deltas); *supported = NO; return @[];
            }
            if (i == 0) fromR = absShort * 0.5;
            toR = absShort * 0.5;
            [rVals addObject:@(dShort * 0.5)];
        }
        if ([a isKindOfClass:CASpringAnimation.class] &&
            !C27SliderSpringRadiusSafe((CASpringAnimation *)a, fromR, toR, C27FillMaskBodyInset)) {
            free(deltas); *supported = NO; return @[];
        }
        [out addObject:C27FillMakeMappedAnim(property, @"cornerRadius", rVals)];
    }

    free(deltas);
    return out;
}

static inline NSArray<CAAnimation *> *C27FillMaskMapAnimation(CAAnimation *sourceAnim, CALayer *sourceLayer,
                                                              BOOL isFillSource, C27FillMaskRole role,
                                                              BOOL *supported) {
    BOOL ok = (sourceAnim != nil && sourceLayer != nil);
    NSUInteger budget = 256;
    NSArray<CAAnimation *> *result = ok
        ? C27FillMaskMapDepth(sourceAnim, sourceLayer, isFillSource, role, &ok, 0, &budget)
        : @[];
    if (supported) *supported = ok;
    return ok ? result : @[];
}

#endif
