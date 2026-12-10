// Methods of C27GlassView. Explicit animations are installed in the SAME CA
// transaction as the native layer; no presentation sample is replayed here.
// Route A: every layer in the glass stack is a live GPU CALayer interpolated
// directly by CoreAnimation at 120Hz with zero layer swapping or raster swaps.
static NSString *C27NativeClockKey(NSString *key, NSString *part) {
    return [@"c27.slider.clock." stringByAppendingString:
        [NSString stringWithFormat:@"%@.%@",part,key]];
}

static BOOL C27NativeClockFullSublayer(CALayer *sub, CALayer *parent) {
    CGRect pb=parent.bounds, sb=sub.bounds;
    return fabs(sb.size.width-pb.size.width)<=1.0 && fabs(sb.size.height-pb.size.height)<=1.0 &&
        CGPointEqualToPoint(sub.anchorPoint,CGPointMake(0.5,0.5)) &&
        fabs(sub.position.x-CGRectGetMidX(pb))<=1.0 && fabs(sub.position.y-CGRectGetMidY(pb))<=1.0;
}

- (BOOL)prepareNativeClockBounds:(CGRect)bounds radius:(CGFloat)radius {
    if (!self.window || !isfinite(radius) || radius<0) return NO;
    __block BOOL ok=NO;
    void (^work)(void)=^{
        [self followTransitionBounds:bounds radius:radius];
        if (!self.ready || !CGRectEqualToRect(self.bounds,bounds)) return;
#if TARGET_OS_IPHONE && defined(UIKIT_EXTERN)
        [_material layoutIfNeeded];
#endif
        ok=YES;
    };
#if TARGET_OS_IPHONE && defined(UIKIT_EXTERN)
    [UIView performWithoutAnimation:work];
#else
    work();
#endif
    return ok;
}

- (BOOL)copyNativeClockAnimation:(CAAnimation *)animation forKey:(NSString *)key
                      fromLayer:(CALayer *)source inside:(BOOL)inside {
    return [self copyNativeClockAnimation:animation forKey:key fromLayer:source inside:inside capsuleRadius:NO];
}

- (BOOL)copyNativeClockAnimation:(CAAnimation *)animation forKey:(NSString *)key
                      fromLayer:(CALayer *)source inside:(BOOL)inside
                  capsuleRadius:(BOOL)capsuleRadius {
    if (!key.length || !source || !self.ready) return NO;
    // For capsule sliders, ignore standalone native cornerRadius animations
    // (which can carry iOS's 35% radius) so body cornerRadius stays locked to
    // 0.5 * shortSide of bounds in exact lockstep with the white fill mask.
    if (capsuleRadius && [animation isKindOfClass:CAPropertyAnimation.class] &&
        [((CAPropertyAnimation *)animation).keyPath isEqual:@"cornerRadius"]) {
        return YES;
    }
    NSMutableArray<CALayer *> *layers=[NSMutableArray array];
    NSMutableArray<CAAnimation *> *animations=[NSMutableArray array];
    NSMutableArray<NSString *> *keys=[NSMutableArray array];
    BOOL supported=YES;
    // Build the complete plan BEFORE touching any owned animation. A rejected
    // member cannot leave half a geometry animation active beside native paint.
    CAAnimation *root=C27SliderMapAnimation(animation,
        inside ? C27SliderAnimationBounds : C27SliderAnimationRoot,0,0,source,&supported);
    if (!supported) return NO;
    if (root) { [layers addObject:self.layer]; [animations addObject:root];
        [keys addObject:C27NativeClockKey(key,@"root")]; }
    if (inside) {
        CAAnimation *center=C27SliderMapAnimation(animation,C27SliderAnimationCenter,0,0,source,&supported);
        if (!supported) return NO;
        if (center) { [layers addObject:self.layer]; [animations addObject:center];
            [keys addObject:C27NativeClockKey(key,@"rootCenter")]; }
    }
    // Direct body sublayers of self.layer (all at body frame; first 4 carry cornerRadius).
    NSArray<CALayer *> *bodies=@[
        _material.layer,
        _neutralTintLayer,
        _warmTintLayer,
        _outerRimLayer,
        _highlightGroupLayer
    ];
    for (NSUInteger i=0;i<bodies.count;i++) {
        CALayer *layer=bodies[i];
        CAAnimation *size=C27SliderMapAnimation(animation,C27SliderAnimationBounds,-C27BodyInset,0,source,&supported);
        if (!supported) return NO;
        CAAnimation *center=C27SliderMapAnimation(animation,
            inside ? C27SliderAnimationZeroCenter : C27SliderAnimationCenter,0,0,source,&supported);
        if (!supported) return NO;
        if (size) { [layers addObject:layer]; [animations addObject:size];
            [keys addObject:C27NativeClockKey(key,@"size")]; }
        if (center) { [layers addObject:layer]; [animations addObject:center];
            [keys addObject:C27NativeClockKey(key,@"center")]; }
        if (i<4) {
            CAAnimation *radius=C27SliderMapAnimation(animation,
                capsuleRadius ? C27SliderAnimationCapsuleRadius : C27SliderAnimationRadius,
                0,C27BodyInset,source,&supported);
            if (!supported) return NO;
            if (radius) { [layers addObject:layer]; [animations addObject:radius];
                [keys addObject:C27NativeClockKey(key,@"radius")]; }
        }
    }
    // Local highlight rim sublayers (_innerGlowLayer, _topHighlightLayer) and
    // _highlightMask live inside _highlightGroupLayer at (0, 0, body.w, body.h).
    CAAnimation *subSize=C27SliderMapAnimation(animation,C27SliderAnimationBounds,-C27BodyInset,0,source,&supported);
    if (!supported) return NO;
    CAAnimation *subCenter=C27SliderMapAnimation(animation,C27SliderAnimationZeroCenter,0,0,source,&supported);
    if (!supported) return NO;
    CAAnimation *subRadius=C27SliderMapAnimation(animation,
        capsuleRadius ? C27SliderAnimationCapsuleRadius : C27SliderAnimationRadius,
        0,C27BodyInset,source,&supported);
    if (!supported) return NO;

    CALayer *highlightRims[2]={_innerGlowLayer,_topHighlightLayer};
    for (NSUInteger i=0;i<2;i++) {
        CALayer *rim=highlightRims[i];
        if (subSize) { [layers addObject:rim]; [animations addObject:[subSize copy]];
            [keys addObject:C27NativeClockKey(key,@"size")]; }
        if (subCenter) { [layers addObject:rim]; [animations addObject:[subCenter copy]];
            [keys addObject:C27NativeClockKey(key,@"center")]; }
        if (subRadius) { [layers addObject:rim]; [animations addObject:[subRadius copy]];
            [keys addObject:C27NativeClockKey(key,@"radius")]; }
    }

    __block BOOL installed=NO;
    void (^commitWork)(void)=^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        if (![self prepareNativeClockBounds:self.bounds radius:self.glassCornerRadius]) {
            [CATransaction commit]; return;
        }
        [self removeNativeClockAnimationForKey:key];
        if (!_nativeClockKeys) _nativeClockKeys=[NSMutableSet set];
        [_nativeClockKeys addObject:key];
        for (NSUInteger i=0;i<layers.count;i++) [layers[i] addAnimation:animations[i] forKey:keys[i]];
        if (subSize || subCenter) {
            if (_highlightMask) {
                if (!_nativeClockSublayers) _nativeClockSublayers=[NSHashTable weakObjectsHashTable];
                [_nativeClockSublayers addObject:_highlightMask];
                if (subSize) [_highlightMask addAnimation:[subSize copy] forKey:C27NativeClockKey(key,@"size")];
                if (subCenter) [_highlightMask addAnimation:[subCenter copy] forKey:C27NativeClockKey(key,@"center")];
            }
            for (CALayer *sub in _material.layer.sublayers) {
                if (!C27NativeClockFullSublayer(sub,_material.layer)) continue;
                if (!_nativeClockSublayers) _nativeClockSublayers=[NSHashTable weakObjectsHashTable];
                [_nativeClockSublayers addObject:sub];
                if (subSize) [sub addAnimation:[subSize copy] forKey:C27NativeClockKey(key,@"size")];
                if (subCenter) [sub addAnimation:[subCenter copy] forKey:C27NativeClockKey(key,@"center")];
                for (CALayer *nested in sub.sublayers) {
                    if (!C27NativeClockFullSublayer(nested,sub)) continue;
                    [_nativeClockSublayers addObject:nested];
                    if (subSize) [nested addAnimation:[subSize copy] forKey:C27NativeClockKey(key,@"size")];
                    if (subCenter) [nested addAnimation:[subCenter copy] forKey:C27NativeClockKey(key,@"center")];
                }
            }
        }
        [CATransaction commit];
        installed=YES;
    };
#if TARGET_OS_IPHONE && defined(UIKIT_EXTERN)
    [UIView performWithoutAnimation:commitWork];
#else
    commitWork();
#endif
    return installed;
}

- (void)removeNativeClockAnimationForKey:(NSString *)key {
    if (!key.length) return;
    NSMutableSet<CALayer *> *layers=[NSMutableSet setWithObjects:self.layer,
        _material.layer,_neutralTintLayer,_warmTintLayer,
        _outerRimLayer,_highlightGroupLayer,_innerGlowLayer,_topHighlightLayer,nil];
    if (_highlightMask) [layers addObject:_highlightMask];
    if (_material.layer.sublayers.count) [layers addObjectsFromArray:_material.layer.sublayers];
    if (_nativeClockSublayers.count) [layers addObjectsFromArray:_nativeClockSublayers.allObjects];
    for (CALayer *layer in layers)
        for (NSString *part in @[@"root",@"rootCenter",@"size",@"center",@"radius"])
            [layer removeAnimationForKey:C27NativeClockKey(key,part)];
    [_nativeClockKeys removeObject:key];
    if (!_nativeClockKeys.count) {
        [_nativeClockSublayers removeAllObjects];
    }
}

- (void)removeAllNativeClockAnimations {
    for (NSString *key in _nativeClockKeys.allObjects) [self removeNativeClockAnimationForKey:key];
}
