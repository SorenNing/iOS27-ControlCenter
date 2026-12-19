// Scoped native-clock coupling. Only a discovered slider background layer is
// registered; hooks on CALayer never inspect or alter unrelated layers.
@interface C27SliderNativeClock : NSObject
@property(nonatomic,weak) C27GlassBinding *binding;
@property(nonatomic,weak) UIView *slider;
@property(nonatomic,weak) CALayer *source;
@property(nonatomic,strong) NSMutableSet<NSString *> *mirroredKeys;
@property(nonatomic,strong) NSMutableSet<NSString *> *blockedKeys;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSDictionary *> *modelBaselines;
@property(nonatomic,copy) NSString *pendingKey;
@property(nonatomic) BOOL deferVisibility;
@property(nonatomic) BOOL writing;
@property(nonatomic) BOOL validGeometry;
@property(nonatomic) BOOL blockedUnnamed;
@property(nonatomic) BOOL installedBeforeAnimation;
@property(nonatomic) uintptr_t watchedPtr;
@property(nonatomic) NSUInteger settleEpoch;
@end
@implementation C27SliderNativeClock
- (void)dealloc {
    if (_watchedPtr) {
        C27ClockWatchRemovePtr(_watchedPtr);
        _watchedPtr = 0;
    }
}
@end
static char c27SliderNativeClockKey;
static BOOL c27SliderNativeClockAvailable;

// Lock-free watched-layer pointer filter for the 12 global CALayer hooks.
// When Control Center is closed (count == 0), every SpringBoard CALayer
// mutation executes a single relaxed atomic load (<1 ns, 0 locks, 0 ObjC).
// When open, only active slider anchor/fill layers (typically 4-8) pass.
enum { C27ClockWatchCapacity = 32 };
static os_unfair_lock c27ClockWatchLock = OS_UNFAIR_LOCK_INIT;
static _Atomic(uint32_t) c27ClockWatchCount;
static _Atomic(uint32_t) c27ClockWatchOverflow;
static _Atomic(int) c27ClockWatchHighWater;
static _Atomic(uintptr_t) c27ClockWatchSlots[C27ClockWatchCapacity];
static uint32_t c27ClockWatchRefs[C27ClockWatchCapacity];

static void C27ClockWatchAdd(CALayer *layer) {
    if (!layer) return;
    uintptr_t ptr = (uintptr_t)(__bridge void *)layer;
    os_unfair_lock_lock(&c27ClockWatchLock);
    int freeIdx = -1;
    for (int i = 0; i < C27ClockWatchCapacity; i++) {
        uintptr_t cur = atomic_load_explicit(&c27ClockWatchSlots[i], memory_order_relaxed);
        if (cur == ptr && c27ClockWatchRefs[i] > 0) {
            c27ClockWatchRefs[i]++;
            os_unfair_lock_unlock(&c27ClockWatchLock);
            return;
        }
        if (cur == 0 && freeIdx < 0) freeIdx = i;
    }
    if (freeIdx >= 0) {
        c27ClockWatchRefs[freeIdx] = 1;
        atomic_store_explicit(&c27ClockWatchSlots[freeIdx], ptr, memory_order_release);
        int hw = atomic_load_explicit(&c27ClockWatchHighWater, memory_order_relaxed);
        if (freeIdx + 1 > hw) atomic_store_explicit(&c27ClockWatchHighWater, freeIdx + 1, memory_order_release);
    } else {
        atomic_fetch_add_explicit(&c27ClockWatchOverflow, 1, memory_order_release);
    }
    atomic_fetch_add_explicit(&c27ClockWatchCount, 1, memory_order_release);
    os_unfair_lock_unlock(&c27ClockWatchLock);
}

static void C27ClockWatchRemovePtr(uintptr_t ptr) {
    if (!ptr) return;
    os_unfair_lock_lock(&c27ClockWatchLock);
    for (int i = 0; i < C27ClockWatchCapacity; i++) {
        uintptr_t cur = atomic_load_explicit(&c27ClockWatchSlots[i], memory_order_relaxed);
        if (cur == ptr && c27ClockWatchRefs[i] > 0) {
            if (--c27ClockWatchRefs[i] == 0) {
                atomic_store_explicit(&c27ClockWatchSlots[i], 0, memory_order_release);
                int hw = atomic_load_explicit(&c27ClockWatchHighWater, memory_order_relaxed);
                if (i + 1 == hw) {
                    int nextHw = i;
                    while (nextHw > 0 && c27ClockWatchRefs[nextHw - 1] == 0) nextHw--;
                    atomic_store_explicit(&c27ClockWatchHighWater, nextHw, memory_order_release);
                }
                uint32_t prev = atomic_load_explicit(&c27ClockWatchCount, memory_order_relaxed);
                if (prev > 0) atomic_store_explicit(&c27ClockWatchCount, prev - 1, memory_order_release);
            }
            os_unfair_lock_unlock(&c27ClockWatchLock);
            return;
        }
    }
    uint32_t ov = atomic_load_explicit(&c27ClockWatchOverflow, memory_order_relaxed);
    if (ov > 0) {
        atomic_store_explicit(&c27ClockWatchOverflow, ov - 1, memory_order_release);
        uint32_t prev = atomic_load_explicit(&c27ClockWatchCount, memory_order_relaxed);
        if (prev > 0) atomic_store_explicit(&c27ClockWatchCount, prev - 1, memory_order_release);
    }
    os_unfair_lock_unlock(&c27ClockWatchLock);
}

static void C27ClockWatchRemove(CALayer *layer) {
    if (!layer) return;
    C27ClockWatchRemovePtr((uintptr_t)(__bridge void *)layer);
}

static inline BOOL C27ClockLayerMaybeWatched(CALayer *layer) {
    if (__builtin_expect(atomic_load_explicit(&c27ClockWatchCount, memory_order_relaxed) == 0, 1))
        return NO;
    if (__builtin_expect(atomic_load_explicit(&c27ClockWatchOverflow, memory_order_relaxed) != 0, 0))
        return YES;
    uintptr_t ptr = (uintptr_t)(__bridge void *)layer;
    int hw = atomic_load_explicit(&c27ClockWatchHighWater, memory_order_acquire);
    if (hw > C27ClockWatchCapacity) hw = C27ClockWatchCapacity;
    for (int i = 0; i < hw; i++) {
        if (atomic_load_explicit(&c27ClockWatchSlots[i], memory_order_relaxed) == ptr) return YES;
    }
    return NO;
}

static C27SliderNativeClock *C27SliderClockForLayer(CALayer *layer) {
    return objc_getAssociatedObject(layer,&c27SliderNativeClockKey);
}
static BOOL C27SliderClockIsAnimating(C27GlassBinding *binding) {
    C27SliderNativeClock *clock=binding.sliderClock;
    return clock && (clock.mirroredKeys.count || clock.blockedKeys.count || clock.blockedUnnamed);
}
static BOOL C27SliderClockHasGeometry(CALayer *layer) {
    for (NSString *key in layer.animationKeys)
        if (C27GlassGeometryAnimation([layer animationForKey:key])) return YES;
    return NO;
}
static void C27SliderClockCaptureModel(CAAnimation *animation,CALayer *source,NSMutableDictionary *values) {
    if ([animation isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation *child in ((CAAnimationGroup *)animation).animations)
            C27SliderClockCaptureModel(child,source,values);
    } else if ([animation isKindOfClass:CAPropertyAnimation.class]) {
        CAPropertyAnimation *p=(CAPropertyAnimation *)animation;
        if (!p.additive && C27SliderAnimationDimensions(p.keyPath))
            values[p.keyPath]=[source valueForKeyPath:p.keyPath];
    }
}
static BOOL C27SliderNativeClockSync(UIView *slider, C27SliderSelection *selection) {
    C27GlassBinding *binding=selection.binding;
    C27SliderNativeClock *clock=binding.sliderClock;
    if (!clock || clock.writing) return clock!=nil;
    C27GlassView *glass=binding.glass; UIView *anchor=binding.anchor;
    CALayer *source=anchor.layer;
    UIView *host=binding.inside ? anchor : anchor.superview;
    CGRect bounds=source.bounds;
    CGFloat radius=source.cornerRadius>0 ? source.cornerRadius : C27GlassNativeRadius(anchor);
    radius=C27PillSliderCapsuleRadius(slider,bounds,radius);
    __block BOOL valid=c27SliderNativeClockAvailable && glass && binding.sliderOwner==slider && clock.slider==slider && clock.source==source &&
        binding.module && C27SliderCanFollowAnchor(slider,anchor) && host &&
        source.superlayer==anchor.superview.layer && C27GlassFiniteRect(bounds) &&
        C27SliderAffineFinite(source.transform) && isfinite(radius) && radius>=0 &&
        isfinite(source.anchorPoint.x) && isfinite(source.anchorPoint.y) &&
        isfinite(source.position.x) && isfinite(source.position.y) &&
        isfinite(source.speed) && isfinite(source.timeOffset) && isfinite(source.beginTime) &&
        C27SliderAffineFinite(source.sublayerTransform);
    if (binding.inside && !CATransform3DEqualToTransform(source.sublayerTransform,CATransform3DIdentity)) valid=NO;
    clock.writing=YES;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        binding.geometrySynchronized=NO;
        if (valid) valid=C27SliderRehomeGlass(binding,anchor);
        CGRect geometry=binding.inside ? (CGRect){CGPointZero,bounds.size} : bounds;
        CGFloat clampedRadius=MIN(radius,MIN(geometry.size.width,geometry.size.height)*0.5);
        if (valid && (!CGRectEqualToRect(glass.bounds,geometry) ||
            fabs(glass.glassCornerRadius-clampedRadius)>=0.01 || !glass.ready)) {
            valid=[glass prepareNativeClockBounds:geometry radius:radius];
            selection.followingGeometry=valid;
        }
        clock.validGeometry=valid;
        if (valid) {
            // The source and sibling have exactly the same local clock. An inside
            // plate ALREADY inherits source time, transform and position: never
            // apply those properties twice.
            float targetSpeed=binding.inside ? 1 : source.speed;
            CFTimeInterval targetOffset=binding.inside ? 0 : source.timeOffset;
            CFTimeInterval targetBegin=binding.inside ? 0 : source.beginTime;
            CGPoint targetAnchor=binding.inside ? CGPointMake(.5,.5) : source.anchorPoint;
            CGPoint targetPos=binding.inside ? CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds)) : source.position;
            CATransform3D targetTransform=binding.inside ? CATransform3DIdentity : source.transform;
            CATransform3D targetSub=binding.inside ? CATransform3DIdentity : source.sublayerTransform;
            if (glass.layer.speed!=targetSpeed) glass.layer.speed=binding.inside ? 1 : source.speed;
            if (glass.layer.timeOffset!=targetOffset) glass.layer.timeOffset=binding.inside ? 0 : source.timeOffset;
            if (glass.layer.beginTime!=targetBegin) glass.layer.beginTime=binding.inside ? 0 : source.beginTime;
            if (!CGPointEqualToPoint(glass.layer.anchorPoint,targetAnchor)) glass.layer.anchorPoint=targetAnchor;
            if (!CGPointEqualToPoint(glass.layer.position,targetPos)) glass.layer.position=targetPos;
            if (!CATransform3DEqualToTransform(glass.layer.transform,targetTransform)) glass.layer.transform=targetTransform;
            if (!CATransform3DEqualToTransform(glass.layer.sublayerTransform,targetSub)) glass.layer.sublayerTransform=targetSub;
            if (!binding.inside && glass.layer.zPosition!=source.zPosition) glass.layer.zPosition=source.zPosition;
            NSString *pending=clock.pendingKey;
            NSArray<NSString *> *animKeys=source.animationKeys;
            if (animKeys.count || clock.blockedKeys.count || clock.mirroredKeys.count) {
                NSSet<NSString *> *current=[NSSet setWithArray:animKeys ?: @[]];
                for (NSString *key in current)
                    if (![key isEqualToString:pending] && ![clock.mirroredKeys containsObject:key] &&
                        C27GlassGeometryAnimation([source animationForKey:key])) [clock.blockedKeys addObject:key];
                for (NSString *key in clock.blockedKeys.allObjects)
                    if (![current containsObject:key]) [clock.blockedKeys removeObject:key];
                for (NSString *key in clock.mirroredKeys.allObjects) if (![current containsObject:key]) {
                    [glass removeNativeClockAnimationForKey:key]; [clock.mirroredKeys removeObject:key];
                    [clock.modelBaselines removeObjectForKey:key];
                }
                // Absolute source animations were rebased once to our final model.
                // If native changes that endpoint while the SAME animation is active,
                // its absolute trajectory does not move but our additive base would.
                // Fail closed until its keyed replacement arrives in this transaction.
                for (NSString *key in clock.mirroredKeys.allObjects) {
                    if ([key isEqualToString:pending]) continue;
                    NSDictionary *base=clock.modelBaselines[key];
                    for (NSString *path in base) if (!C27SliderValuesNearEqual([source valueForKeyPath:path],base[path],path)) {
                        [clock.blockedKeys addObject:key]; break;
                    }
                }
            }
            // A previously anonymous unsupported animation cannot be timed or
            // removed by identity. Keep native paint until the next idle binding.
            valid=!clock.blockedKeys.count && !clock.blockedUnnamed;
        }
        binding.geometrySynchronized=valid;
        if (!clock.deferVisibility) C27GlassApplyVisibility(binding);
        [CATransaction commit];
    }];
    clock.writing=NO;
    return valid;
}

static void C27SliderReleaseNativeClock(C27GlassBinding *binding) {
    C27SliderNativeClock *clock=binding.sliderClock;
    if (!clock) return;
    clock.writing=YES;
    CALayer *src=clock.source;
    if (src && C27SliderClockForLayer(src)==clock) {
        objc_setAssociatedObject(src,&c27SliderNativeClockKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (clock.watchedPtr) {
        C27ClockWatchRemovePtr(clock.watchedPtr);
        clock.watchedPtr=0;
    }
    [binding.glass removeAllNativeClockAnimations];
    clock.binding=nil; clock.slider=nil; binding.sliderClock=nil;
}

static void C27SliderAdoptNativeClock(UIView *slider,C27SliderSelection *selection) {
    C27GlassBinding *binding=selection.binding;
    if (!binding || !binding.anchor || binding.sliderOwner!=slider) return;
    C27SliderNativeClock *clock=binding.sliderClock;
    if (clock && clock.source==binding.anchor.layer) { clock.slider=slider; return; }
    C27SliderReleaseNativeClock(binding);
    C27SliderNativeClock *foreign=C27SliderClockForLayer(binding.anchor.layer);
    if (foreign) C27SliderReleaseNativeClock(foreign.binding);
    clock=[C27SliderNativeClock new]; clock.binding=binding; clock.slider=slider;
    clock.source=binding.anchor.layer;
    clock.mirroredKeys=[NSMutableSet set]; clock.blockedKeys=[NSMutableSet set];
    clock.modelBaselines=[NSMutableDictionary dictionary];
    binding.sliderClock=clock;
    objc_setAssociatedObject(clock.source,&c27SliderNativeClockKey,clock,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    clock.watchedPtr=(uintptr_t)(__bridge void *)clock.source;
    C27ClockWatchAdd(clock.source);
    // Never restart a beginTime=0 animation that was installed before discovery.
    // Most controls are adopted before shell expand/collapse starts. A late
    // discovered background stays native for its existing active geometry.
    for (NSString *key in clock.source.animationKeys)
        if (C27GlassGeometryAnimation([clock.source animationForKey:key])) [clock.blockedKeys addObject:key];
    clock.installedBeforeAnimation=!clock.blockedKeys.count;
}

static void C27SliderFinishNativeClock(UIView *slider,C27SliderSelection *selection) {
    C27SliderNativeClockSync(slider,selection);
    C27SliderNativeClock *clock=selection.binding.sliderClock;
    if (!clock || C27SliderClockHasGeometry(clock.source)) return;
    [selection.binding.glass reconcileNativeClockWithSource:clock.source];
    if (selection.followingGeometry) {
        [selection.binding.glass endTransitionGeometry]; selection.followingGeometry=NO;
    }
}

static void C27SliderClockSourceChanged(CALayer *source) {
    C27SliderNativeClock *clock=C27SliderClockForLayer(source);
    if (!clock || clock.writing || !NSThread.isMainThread) return;
    C27SliderSelection *selection=objc_getAssociatedObject(clock.slider,&c27SliderSelectionKey);
    if (selection.binding!=clock.binding) return;
    C27SliderNativeClockSync(clock.slider,selection);
    C27PillUpdateSliderFillMask(clock.slider,C27GlassChainInFlight(clock.binding.anchor));
}
static void C27SliderClockAdded(CALayer *source,CAAnimation *animation,NSString *key) {
    C27SliderNativeClock *clock=C27SliderClockForLayer(source);
    if (!clock || clock.writing || !NSThread.isMainThread || !C27SliderAnimationHasGeometry(animation)) return;
    C27SliderSelection *selection=objc_getAssociatedObject(clock.slider,&c27SliderSelectionKey);
    C27GlassBinding *binding=clock.binding;
    if (selection.binding!=binding) return;
    clock.pendingKey=key; clock.deferVisibility=YES;
    C27SliderNativeClockSync(clock.slider,selection);
    clock.pendingKey=nil; clock.deferVisibility=NO;
    clock.writing=YES;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        // A child inherits source.sublayerTransform; this representation is not
        // supported by the inside paint path. Never double-apply it or guess.
        BOOL supported=clock.validGeometry && key.length && !(binding.inside &&
            C27SliderAnimationContainsPath(animation,@"sublayerTransform"));
        BOOL capsule=C27PillSliderShouldBeCapsule(clock.slider);
        if (supported) supported=[binding.glass copyNativeClockAnimation:animation forKey:key fromLayer:source inside:binding.inside capsuleRadius:capsule];
        if (supported) {
            NSMutableDictionary *base=[NSMutableDictionary dictionary];
            C27SliderClockCaptureModel(animation,source,base);
            if (capsule) [base removeObjectForKey:@"cornerRadius"];
            clock.modelBaselines[key]=base;
            [clock.blockedKeys removeObject:key]; [clock.mirroredKeys addObject:key];
            binding.geometrySynchronized=clock.validGeometry && !clock.blockedKeys.count && !clock.blockedUnnamed;
            selection.followingGeometry=YES;
        } else {
            if (key.length) { [clock.blockedKeys addObject:key]; [binding.glass removeNativeClockAnimationForKey:key]; }
            else clock.blockedUnnamed=YES;
            binding.geometrySynchronized=NO;
            NSString *kp=[animation isKindOfClass:CAPropertyAnimation.class] ? ((CAPropertyAnimation *)animation).keyPath : @"-";
            int add=[animation isKindOfClass:CAPropertyAnimation.class] ? (int)((CAPropertyAnimation *)animation).additive : -1;
            NSLog(@"[CC27 SliderClock] native fallback for unsupported %@ key=%@ kp=%@ add=%d valid=%d",
                  NSStringFromClass(animation.class),key ?: @"<unnamed>",kp,add,(int)clock.validGeometry);
        }
        C27GlassApplyVisibility(binding);
        [CATransaction commit];
    }];
    clock.writing=NO;
    const NSUInteger settleEpoch = ++clock.settleEpoch;
    __weak UIView *weakSlider = clock.slider;
    __weak C27SliderNativeClock *weakClock = clock;
    const int64_t settleMs[6] = {150, 200, 260, 330, 440, 620};
    for (NSUInteger i = 0; i < 6; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, settleMs[i] * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            UIView *liveSlider = weakSlider;
            C27SliderNativeClock *liveClock = weakClock;
            if (!liveSlider || !liveClock || liveClock.settleEpoch != settleEpoch || liveClock.writing) return;
            C27SliderSelection *liveSel = objc_getAssociatedObject(liveSlider, &c27SliderSelectionKey);
            if (!liveSel || liveSel.binding != liveClock.binding) return;
            if (!C27SliderClockHasGeometry(liveClock.source)) {
                C27SliderFinishNativeClock(liveSlider, liveSel);
            } else if (C27GlassLayerReadyForSDFHandoff(liveClock.source, C27PillSliderShouldBeCapsule(liveSlider))) {
                [liveClock.binding.glass settleTransitionRimEarly];
            }
        });
    }
    // Observer only finalizes ownership/raster state. It NEVER writes a sampled
    // presentation value to this clock-coupled plate.
    C27SliderSyncGeometry(clock.slider);
}
static void C27SliderClockRemoved(CALayer *source,NSString *key,BOOL all) {
    C27SliderNativeClock *clock=C27SliderClockForLayer(source);
    if (!clock || clock.writing || !NSThread.isMainThread) return;
    clock.writing=YES;
    if (all) {
        [clock.binding.glass removeAllNativeClockAnimations];
        [clock.mirroredKeys removeAllObjects]; [clock.blockedKeys removeAllObjects];
        [clock.modelBaselines removeAllObjects]; clock.blockedUnnamed=NO;
    } else {
        [clock.binding.glass removeNativeClockAnimationForKey:key];
        [clock.mirroredKeys removeObject:key]; [clock.blockedKeys removeObject:key];
        [clock.modelBaselines removeObjectForKey:key];
    }
    clock.writing=NO;
    C27SliderClockSourceChanged(source);
}
static IMP c27ClockAddOriginal,c27ClockRemoveOriginal,c27ClockRemoveAllOriginal;
static void C27SliderClockAddHook(CALayer *self,SEL cmd,CAAnimation *animation,NSString *key) {
    // Give a discovered source ONE explicit outer transaction, even when
    // UIKit calls addAnimation outside a surrounding UIView animation block.
    // Unrelated CALayers bypass associated-object locks via lock-free filter.
    BOOL watched=C27ClockLayerMaybeWatched(self) && NSThread.isMainThread;
    BOOL coupled=watched && (C27SliderClockForLayer(self)!=nil || C27FillMaskHasLayerHook(self) || C27MediaClockHasLayerHook(self));
    if (coupled) [CATransaction begin];
    if (c27ClockAddOriginal) ((void(*)(id,SEL,id,id))c27ClockAddOriginal)(self,cmd,animation,key);
    if (watched) {
        // Mirror fill-mask animations BEFORE C27SliderClockAdded runs C27SliderSyncGeometry;
        // otherwise C27FillMaskStateNeedsFallback sees the newly added key as unmirrored and
        // wipes all previously mapped mask animations into 2-frame-lagged presentation fallback.
        C27FillMaskLayerAdded(self,animation,key);
        C27SliderClockAdded(self,animation,key);
        C27MediaClockLayerAdded(self,animation,key);
    }
    if (coupled) [CATransaction commit];
}
static void C27SliderClockRemoveHook(CALayer *self,SEL cmd,NSString *key) {
    if (c27ClockRemoveOriginal) ((void(*)(id,SEL,id))c27ClockRemoveOriginal)(self,cmd,key);
    if (!C27ClockLayerMaybeWatched(self)) return;
    C27FillMaskLayerRemoved(self,key,NO);
    C27SliderClockRemoved(self,key,NO);
    C27MediaClockLayerRemoved(self,key,NO);
}
static void C27SliderClockRemoveAllHook(CALayer *self,SEL cmd) {
    if (c27ClockRemoveAllOriginal) ((void(*)(id,SEL))c27ClockRemoveAllOriginal)(self,cmd);
    if (!C27ClockLayerMaybeWatched(self)) return;
    C27FillMaskLayerRemoved(self,nil,YES);
    C27SliderClockRemoved(self,nil,YES);
    C27MediaClockLayerRemoved(self,nil,YES);
}
static IMP c27ClockBoundsOriginal,c27ClockPositionOriginal,c27ClockAnchorOriginal;
static IMP c27ClockTransformOriginal,c27ClockSublayerOriginal,c27ClockRadiusOriginal;
static IMP c27ClockSpeedOriginal,c27ClockOffsetOriginal,c27ClockBeginOriginal;
#define C27_CLOCK_SETTER(NAME,TYPE,ORIG) \
static void NAME(CALayer *self,SEL cmd,TYPE value) { \
    if (ORIG) ((void(*)(id,SEL,TYPE))ORIG)(self,cmd,value); \
    if (!C27ClockLayerMaybeWatched(self)) return; \
    C27FillMaskLayerChanged(self); \
    C27SliderClockSourceChanged(self); \
    C27MediaClockLayerChanged(self); \
}
C27_CLOCK_SETTER(C27SliderClockBounds,CGRect,c27ClockBoundsOriginal)
C27_CLOCK_SETTER(C27SliderClockPosition,CGPoint,c27ClockPositionOriginal)
C27_CLOCK_SETTER(C27SliderClockAnchor,CGPoint,c27ClockAnchorOriginal)
C27_CLOCK_SETTER(C27SliderClockTransform,CATransform3D,c27ClockTransformOriginal)
C27_CLOCK_SETTER(C27SliderClockSublayer,CATransform3D,c27ClockSublayerOriginal)
C27_CLOCK_SETTER(C27SliderClockRadius,CGFloat,c27ClockRadiusOriginal)
C27_CLOCK_SETTER(C27SliderClockSpeed,float,c27ClockSpeedOriginal)
C27_CLOCK_SETTER(C27SliderClockOffset,CFTimeInterval,c27ClockOffsetOriginal)
C27_CLOCK_SETTER(C27SliderClockBegin,CFTimeInterval,c27ClockBeginOriginal)
#undef C27_CLOCK_SETTER
static void C27SliderInstallNativeClock(void) {
    static BOOL installed[12];
    Class cls=CALayer.class;
    struct { const char *name; IMP hook; IMP *original; NSArray<NSString *> *args; } hooks[]={
        {"addAnimation:forKey:",(IMP)C27SliderClockAddHook,&c27ClockAddOriginal,@[@"@",@"@"]},
        {"removeAnimationForKey:",(IMP)C27SliderClockRemoveHook,&c27ClockRemoveOriginal,@[@"@"]},
        {"removeAllAnimations",(IMP)C27SliderClockRemoveAllHook,&c27ClockRemoveAllOriginal,@[]},
        {"setBounds:",(IMP)C27SliderClockBounds,&c27ClockBoundsOriginal,@[@"{CGRect={CGPoint=dd}{CGSize=dd}}"]},
        {"setPosition:",(IMP)C27SliderClockPosition,&c27ClockPositionOriginal,@[@"{CGPoint=dd}"]},
        {"setAnchorPoint:",(IMP)C27SliderClockAnchor,&c27ClockAnchorOriginal,@[@"{CGPoint=dd}"]},
        {"setTransform:",(IMP)C27SliderClockTransform,&c27ClockTransformOriginal,@[@"{CATransform3D=dddddddddddddddd}"]},
        {"setSublayerTransform:",(IMP)C27SliderClockSublayer,&c27ClockSublayerOriginal,@[@"{CATransform3D=dddddddddddddddd}"]},
        {"setCornerRadius:",(IMP)C27SliderClockRadius,&c27ClockRadiusOriginal,@[@"d"]},
        {"setSpeed:",(IMP)C27SliderClockSpeed,&c27ClockSpeedOriginal,@[@"f"]},
        {"setTimeOffset:",(IMP)C27SliderClockOffset,&c27ClockOffsetOriginal,@[@"d"]},
        {"setBeginTime:",(IMP)C27SliderClockBegin,&c27ClockBeginOriginal,@[@"d"]}
    };
    for (NSUInteger i=0;i<12;i++) {
        SEL sel=sel_registerName(hooks[i].name);
        if (!installed[i] && C27HookCanInstall(cls,sel,"v",hooks[i].args)) {
            installed[i]=YES; MSHookMessageEx(cls,sel,hooks[i].hook,hooks[i].original);
        }
    }
    c27SliderNativeClockAvailable=YES;
    for (NSUInteger i=0;i<12;i++) if (!installed[i] || !*hooks[i].original) c27SliderNativeClockAvailable=NO;
}
