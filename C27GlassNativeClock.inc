// Methods of C27GlassView. Explicit animations are installed in the SAME CA
// transaction as the native layer; no presentation sample is replayed here.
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

static CAAnimation *C27NativeClockCloneProperty(CAAnimation *src, NSString *keyPath,
                                                id fromVal, id toVal) {
    if (!src || !keyPath.length || !fromVal || !toVal || [fromVal isEqual:toVal]) return nil;
    CAAnimation *timing = src;
    if ([timing isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation *child in ((CAAnimationGroup *)timing).animations) {
            if (C27SliderAnimationHasGeometry(child)) { timing = child; break; }
        }
    }
    if ([timing isKindOfClass:CASpringAnimation.class]) {
        CASpringAnimation *s = (CASpringAnimation *)timing;
        CASpringAnimation *out = [CASpringAnimation animationWithKeyPath:keyPath];
        out.mass = s.mass;
        out.stiffness = s.stiffness;
        out.damping = s.damping;
        out.initialVelocity = s.initialVelocity;
        out.duration = s.duration;
        out.beginTime = s.beginTime;
        out.speed = s.speed;
        out.timeOffset = s.timeOffset;
        out.timingFunction = s.timingFunction;
        out.fillMode = s.fillMode;
        out.removedOnCompletion = s.removedOnCompletion;
        out.additive = NO;
        out.fromValue = fromVal;
        out.toValue = toVal;
        return out;
    }
    if ([timing isKindOfClass:CABasicAnimation.class]) {
        CABasicAnimation *b = (CABasicAnimation *)timing;
        CABasicAnimation *out = [CABasicAnimation animationWithKeyPath:keyPath];
        out.duration = b.duration;
        out.beginTime = b.beginTime;
        out.speed = b.speed;
        out.timeOffset = b.timeOffset;
        out.timingFunction = b.timingFunction;
        out.fillMode = b.fillMode;
        out.removedOnCompletion = b.removedOnCompletion;
        out.additive = NO;
        out.fromValue = fromVal;
        out.toValue = toVal;
        return out;
    }
    return nil;
}

- (BOOL)prepareNativeClockBounds:(CGRect)bounds radius:(CGFloat)radius {
    if (!self.window || !isfinite(radius) || radius<0) return NO;
    __block BOOL ok=NO;
    void (^work)(void)=^{
        const CGSize prevMaterialSize = _material.layer.bounds.size;
        [self followTransitionBounds:bounds radius:radius];
        if (!_installedRaster || !self.ready || !CGRectEqualToRect(self.bounds,bounds)) return;
        // Even a cached full raster must use its optical cap insets while its
        // actual layers run native bounds animations (never stretch whole corners).
        [self c27RetargetRaster:_desiredSpec];
#if TARGET_OS_IPHONE && defined(UIKIT_EXTERN)
        if (!CGSizeEqualToSize(prevMaterialSize, _material.layer.bounds.size)) {
            [_material layoutIfNeeded];
        }
#else
        (void)prevMaterialSize;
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
    NSMutableArray<CALayer *> *bodies=[NSMutableArray arrayWithObject:_material.layer];
    if (_gaussianLayer) [bodies addObject:_gaussianLayer];
    [bodies addObjectsFromArray:@[_neutralTintLayer,_warmTintLayer]];
    if (_transitionShadowLayer) [bodies addObject:_transitionShadowLayer];
    if (_transitionShadeLayer) [bodies addObject:_transitionShadeLayer];
    if (_transitionRimGroup) [bodies addObject:_transitionRimGroup];
    else if (_transitionRimLayer) [bodies addObject:_transitionRimLayer];
    NSArray<CALayer *> *all=[bodies arrayByAddingObjectsFromArray:@[_shadeLayer,_glowLayer,_shadowLayer]];
    for (NSUInteger i=0;i<all.count;i++) {
        CALayer *layer=all[i];
        CGFloat outset=i<bodies.count ? -C27BodyInset : (layer==_shadowLayer ? C27ShadowMargin : C27EdgeMargin);
        CAAnimation *size=C27SliderMapAnimation(animation,C27SliderAnimationBounds,outset,0,source,&supported);
        if (!supported) return NO;
        CAAnimation *center=C27SliderMapAnimation(animation,
            inside ? C27SliderAnimationZeroCenter : C27SliderAnimationCenter,0,0,source,&supported);
        if (!supported) return NO;
        if (size) { [layers addObject:layer]; [animations addObject:size];
            [keys addObject:C27NativeClockKey(key,@"size")]; }
        if (center) { [layers addObject:layer]; [animations addObject:center];
            [keys addObject:C27NativeClockKey(key,@"center")]; }
        if (i<bodies.count && layer!=_transitionRimGroup) {
            const CGFloat rInset = (layer == _transitionShadeLayer) ? 0.0 : C27BodyInset;
            CAAnimation *radius=C27SliderMapAnimation(animation,
                capsuleRadius ? C27SliderAnimationCapsuleRadius : C27SliderAnimationRadius,
                0,rInset,source,&supported);
            if (!supported) return NO;
            if (radius) { [layers addObject:layer]; [animations addObject:radius];
                [keys addObject:C27NativeClockKey(key,@"radius")]; }
        }
    }
    // UIVisualEffectView's internal backdrop/overlay subviews live at final model
    // bounds; keep them animated in lockstep during collapse as well as expand.
    CAAnimation *subSize=C27SliderMapAnimation(animation,C27SliderAnimationBounds,-C27BodyInset,0,source,&supported);
    if (!supported) return NO;
    CAAnimation *subCenter=C27SliderMapAnimation(animation,C27SliderAnimationZeroCenter,0,0,source,&supported);
    if (!supported) return NO;
    CAAnimation *subRadius=C27SliderMapAnimation(animation,
        capsuleRadius ? C27SliderAnimationCapsuleRadius : C27SliderAnimationRadius,
        0,C27BodyInset,source,&supported);
    if (!supported) return NO;
    CAAnimation *shadeSubRadius=C27SliderMapAnimation(animation,
        capsuleRadius ? C27SliderAnimationCapsuleRadius : C27SliderAnimationRadius,
        0,0.0,source,&supported);
    if (!supported) return NO;

    BOOL radiusTransition = capsuleRadius || _radiusChangedInTransition ||
        C27SliderAnimationContainsPath(animation, @"cornerRadius") ||
        (_installedRaster && fabs(_installedSpec.radius - _desiredSpec.radius) > 1.5);

    __block BOOL installed=NO;
    void (^commitWork)(void)=^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        CAGradientLayer *rimPres = (CAGradientLayer *)_transitionRimMask.presentationLayer;
        CAGradientLayer *shadePres = (CAGradientLayer *)_transitionShadeMask.presentationLayer;
        NSArray<NSNumber *> *prevRimLocs = (_nativeClockKeys.count && rimPres.locations.count == 10)
            ? rimPres.locations : (_committedRimMaskLocations.count == 10 ? _committedRimMaskLocations : _transitionRimMask.locations);
        NSArray<NSNumber *> *prevShadeLocs = (_nativeClockKeys.count && shadePres.locations.count == 10)
            ? shadePres.locations : (_committedShadeMaskLocations.count == 10 ? _committedShadeMaskLocations : _transitionShadeMask.locations);
        const CGFloat prevScale = _committedTransitionScale > 0.5 ? _committedTransitionScale : (_desiredSpec.scale > 0.5 ? _desiredSpec.scale : 3.0);
        if (![self prepareNativeClockBounds:self.bounds radius:self.glassCornerRadius]) {
            [CATransaction commit]; return;
        }
        [self removeNativeClockAnimationForKey:key];
        if (!_nativeClockKeys) _nativeClockKeys=[NSMutableSet set];
        [_nativeClockKeys addObject:key];
        for (NSUInteger i=0;i<layers.count;i++) [layers[i] addAnimation:animations[i] forKey:keys[i]];
        const CGFloat nextScale = _desiredSpec.scale > 0.5 ? _desiredSpec.scale : 3.0;
        const BOOL scaleShift = prevScale > 0.5 && fabs(prevScale - nextScale) > 0.02;
        if (subSize || subCenter || subRadius || shadeSubRadius) {
            CALayer *masks[2]={_transitionRimMask,_transitionShadeMask};
            for (NSUInteger m=0;m<2;m++) {
                CALayer *ml=masks[m];
                if (!ml) continue;
                if (!_nativeClockSublayers) _nativeClockSublayers=[NSHashTable weakObjectsHashTable];
                [_nativeClockSublayers addObject:ml];
                if (subSize) [ml addAnimation:[subSize copy] forKey:C27NativeClockKey(key,@"size")];
                if (subCenter) [ml addAnimation:[subCenter copy] forKey:C27NativeClockKey(key,@"center")];
            }
            if (_transitionRimMask && prevRimLocs.count == 10 && _transitionRimMask.locations.count == 10) {
                CAAnimation *locAnim = C27NativeClockCloneProperty(animation, @"locations", prevRimLocs, _transitionRimMask.locations);
                if (locAnim) [_transitionRimMask addAnimation:locAnim forKey:C27NativeClockKey(key,@"locations")];
            }
            if (_transitionShadeMask && prevShadeLocs.count == 10 && _transitionShadeMask.locations.count == 10) {
                CAAnimation *locAnim = C27NativeClockCloneProperty(animation, @"locations", prevShadeLocs, _transitionShadeMask.locations);
                if (locAnim) [_transitionShadeMask addAnimation:locAnim forKey:C27NativeClockKey(key,@"locations")];
            }
            if (scaleShift && _transitionShadeLayer) {
                CAAnimation *bwAnim = C27NativeClockCloneProperty(animation, @"borderWidth", @(2.8 / prevScale), @(2.8 / nextScale));
                if (bwAnim) [_transitionShadeLayer addAnimation:bwAnim forKey:C27NativeClockKey(key,@"borderWidth")];
            }
            if (_transitionShadeInnerLayer) {
                if (!_nativeClockSublayers) _nativeClockSublayers=[NSHashTable weakObjectsHashTable];
                [_nativeClockSublayers addObject:_transitionShadeInnerLayer];
                if (subSize) [_transitionShadeInnerLayer addAnimation:[subSize copy] forKey:C27NativeClockKey(key,@"size")];
                if (subCenter) [_transitionShadeInnerLayer addAnimation:[subCenter copy] forKey:C27NativeClockKey(key,@"center")];
                if (shadeSubRadius) [_transitionShadeInnerLayer addAnimation:[shadeSubRadius copy] forKey:C27NativeClockKey(key,@"radius")];
                if (scaleShift) {
                    CAAnimation *bwAnim = C27NativeClockCloneProperty(animation, @"borderWidth", @(1.4 / prevScale), @(1.4 / nextScale));
                    if (bwAnim) [_transitionShadeInnerLayer addAnimation:bwAnim forKey:C27NativeClockKey(key,@"borderWidth")];
                }
            }
            if (_transitionRimGroup) {
                CALayer *rimSubs[5]={_transitionTailGlowLayer,_transitionOuterBloomLayer,_transitionInnerGlowLayer,_transitionMidGlowLayer,_transitionRimLayer};
                const BOOL dark = _desiredSpec.dark;
                const CGFloat pxWidths[5]={
                    dark ? 20.35 : 12.53,
                    dark ? 10.05 : 7.06,
                    dark ? 4.34 : 4.16,
                    dark ? 3.08 : 2.86,
                    dark ? 1.58 : 1.55
                };
                for (NSUInteger r=0;r<5;r++) {
                    CALayer *rl=rimSubs[r];
                    if (!rl) continue;
                    if (!_nativeClockSublayers) _nativeClockSublayers=[NSHashTable weakObjectsHashTable];
                    [_nativeClockSublayers addObject:rl];
                    if (subSize) [rl addAnimation:[subSize copy] forKey:C27NativeClockKey(key,@"size")];
                    if (subCenter) [rl addAnimation:[subCenter copy] forKey:C27NativeClockKey(key,@"center")];
                    if (subRadius) [rl addAnimation:[subRadius copy] forKey:C27NativeClockKey(key,@"radius")];
                    if (scaleShift) {
                        CAAnimation *bwAnim = C27NativeClockCloneProperty(animation, @"borderWidth", @(pxWidths[r] / prevScale), @(pxWidths[r] / nextScale));
                        if (bwAnim) [rl addAnimation:bwAnim forKey:C27NativeClockKey(key,@"borderWidth")];
                    }
                }
            }
            if (subSize || subCenter) {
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
        }
        // Whenever cornerRadius changes during expand/collapse (capsule sliders
        // 34pt<->62pt or Now Playing 42pt<->31pt), fixed-radius 9-slice bitmaps
        // cannot match the live curvature. Swap smoothly to the 120Hz lockstep
        // top/bottom-masked _transitionRimLayer so edges never flash or ghost.
        if (radiusTransition) {
            [self c27SetTransitionRimActive:YES animated:NO];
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
        _material.layer,_neutralTintLayer,_warmTintLayer,_transitionRimLayer,_shadeLayer,_glowLayer,_shadowLayer,nil];
    if (_gaussianLayer) [layers addObject:_gaussianLayer];
    if (_transitionShadowLayer) [layers addObject:_transitionShadowLayer];
    if (_transitionShadeLayer) [layers addObject:_transitionShadeLayer];
    if (_transitionShadeInnerLayer) [layers addObject:_transitionShadeInnerLayer];
    if (_transitionShadeMask) [layers addObject:_transitionShadeMask];
    if (_transitionRimGroup) [layers addObject:_transitionRimGroup];
    if (_transitionTailGlowLayer) [layers addObject:_transitionTailGlowLayer];
    if (_transitionOuterBloomLayer) [layers addObject:_transitionOuterBloomLayer];
    if (_transitionInnerGlowLayer) [layers addObject:_transitionInnerGlowLayer];
    if (_transitionMidGlowLayer) [layers addObject:_transitionMidGlowLayer];
    if (_transitionRimMask) [layers addObject:_transitionRimMask];
    if (_material.layer.sublayers.count) [layers addObjectsFromArray:_material.layer.sublayers];
    if (_nativeClockSublayers.count) [layers addObjectsFromArray:_nativeClockSublayers.allObjects];
    for (CALayer *layer in layers)
        for (NSString *part in @[@"root",@"rootCenter",@"size",@"center",@"radius",@"locations",@"borderWidth"])
            [layer removeAnimationForKey:C27NativeClockKey(key,part)];
    [_nativeClockKeys removeObject:key];
    if (!_nativeClockKeys.count) {
        [_nativeClockSublayers removeAllObjects];
        if (!_followingTransition) {
            if (_transitionRimMask.locations.count == 10) _committedRimMaskLocations = _transitionRimMask.locations;
            if (_transitionShadeMask.locations.count == 10) _committedShadeMaskLocations = _transitionShadeMask.locations;
            if (_desiredSpec.scale > 0.5) _committedTransitionScale = _desiredSpec.scale;
            _radiusChangedInTransition = NO;
            [self c27SetTransitionRimActive:NO animated:YES];
        }
    }
}

- (void)removeAllNativeClockAnimations {
    for (NSString *key in _nativeClockKeys.allObjects) [self removeNativeClockAnimationForKey:key];
}

// CoreAnimation removes naturally completed animations without calling ObjC
// removeAnimationForKey:; reconcile _nativeClockKeys against live source keys
// so _transitionRimActive never stays stuck after expand/collapse settles.
- (void)reconcileNativeClockWithSource:(CALayer *)source {
    if (!_nativeClockKeys.count) return;
    NSArray<NSString *> *live = source ? source.animationKeys : nil;
    NSSet<NSString *> *liveSet = live.count ? [NSSet setWithArray:live] : nil;
    for (NSString *key in _nativeClockKeys.allObjects) {
        if (!liveSet || ![liveSet containsObject:key]) {
            [self removeNativeClockAnimationForKey:key];
        }
    }
}
