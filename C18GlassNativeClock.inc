// Methods of C18GlassView. Explicit animations are installed in the SAME CA
// transaction as the native layer; no presentation sample is replayed here.
static NSString *C18NativeClockKey(NSString *key, NSString *part) {
    return [@"c18.slider.clock." stringByAppendingString:
        [NSString stringWithFormat:@"%@.%@",part,key]];
}

static BOOL C18NativeClockFullSublayer(CALayer *sub, CALayer *parent) {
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
        if (!_installedRaster || !self.ready || !CGRectEqualToRect(self.bounds,bounds)) return;
        // Even a cached full raster must use its optical cap insets while its
        // actual layers run native bounds animations (never stretch whole corners).
        [self c18RetargetRaster:_desiredSpec];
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
    if (!key.length || !source || !_installedRaster || !self.ready) return NO;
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
    CAAnimation *root=C18SliderMapAnimation(animation,
        inside ? C18SliderAnimationBounds : C18SliderAnimationRoot,0,0,source,&supported);
    if (!supported) return NO;
    if (root) { [layers addObject:self.layer]; [animations addObject:root];
        [keys addObject:C18NativeClockKey(key,@"root")]; }
    if (inside) {
        CAAnimation *center=C18SliderMapAnimation(animation,C18SliderAnimationCenter,0,0,source,&supported);
        if (!supported) return NO;
        if (center) { [layers addObject:self.layer]; [animations addObject:center];
            [keys addObject:C18NativeClockKey(key,@"rootCenter")]; }
    }
    NSArray<CALayer *> *bodies=_gaussianLayer ?
        @[_material.layer,_gaussianLayer,_neutralTintLayer,_warmTintLayer] :
        @[_material.layer,_neutralTintLayer,_warmTintLayer];
    NSArray<CALayer *> *all=[bodies arrayByAddingObjectsFromArray:@[_shadeLayer,_glowLayer,_shadowLayer]];
    for (NSUInteger i=0;i<all.count;i++) {
        CALayer *layer=all[i];
        CGFloat outset=i<bodies.count ? -C18BodyInset : (layer==_shadowLayer ? C18ShadowMargin : C18EdgeMargin);
        CAAnimation *size=C18SliderMapAnimation(animation,C18SliderAnimationBounds,outset,0,source,&supported);
        if (!supported) return NO;
        CAAnimation *center=C18SliderMapAnimation(animation,
            inside ? C18SliderAnimationZeroCenter : C18SliderAnimationCenter,0,0,source,&supported);
        if (!supported) return NO;
        if (size) { [layers addObject:layer]; [animations addObject:size];
            [keys addObject:C18NativeClockKey(key,@"size")]; }
        if (center) { [layers addObject:layer]; [animations addObject:center];
            [keys addObject:C18NativeClockKey(key,@"center")]; }
        if (i<bodies.count) {
            CAAnimation *radius=C18SliderMapAnimation(animation,
                capsuleRadius ? C18SliderAnimationCapsuleRadius : C18SliderAnimationRadius,
                0,C18BodyInset,source,&supported);
            if (!supported) return NO;
            if (radius) { [layers addObject:layer]; [animations addObject:radius];
                [keys addObject:C18NativeClockKey(key,@"radius")]; }
        }
    }
    // UIVisualEffectView's internal backdrop/overlay subviews live at final model
    // bounds; keep them animated in lockstep during collapse as well as expand.
    CAAnimation *subSize=C18SliderMapAnimation(animation,C18SliderAnimationBounds,-C18BodyInset,0,source,&supported);
    if (!supported) return NO;
    CAAnimation *subCenter=C18SliderMapAnimation(animation,C18SliderAnimationZeroCenter,0,0,source,&supported);
    if (!supported) return NO;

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
            for (CALayer *sub in _material.layer.sublayers) {
                if (!C18NativeClockFullSublayer(sub,_material.layer)) continue;
                if (!_nativeClockSublayers) _nativeClockSublayers=[NSHashTable weakObjectsHashTable];
                [_nativeClockSublayers addObject:sub];
                if (subSize) [sub addAnimation:[subSize copy] forKey:C18NativeClockKey(key,@"size")];
                if (subCenter) [sub addAnimation:[subCenter copy] forKey:C18NativeClockKey(key,@"center")];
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
        _material.layer,_neutralTintLayer,_warmTintLayer,_shadeLayer,_glowLayer,_shadowLayer,nil];
    if (_gaussianLayer) [layers addObject:_gaussianLayer];
    if (_material.layer.sublayers.count) [layers addObjectsFromArray:_material.layer.sublayers];
    if (_nativeClockSublayers.count) [layers addObjectsFromArray:_nativeClockSublayers.allObjects];
    for (CALayer *layer in layers)
        for (NSString *part in @[@"root",@"rootCenter",@"size",@"center",@"radius"])
            [layer removeAnimationForKey:C18NativeClockKey(key,part)];
    [_nativeClockKeys removeObject:key];
    if (!_nativeClockKeys.count) [_nativeClockSublayers removeAllObjects];
}

- (void)removeAllNativeClockAnimations {
    for (NSString *key in _nativeClockKeys.allObjects) [self removeNativeClockAnimationForKey:key];
}
