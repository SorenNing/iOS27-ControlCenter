// Scoped native-clock coupling. Only a discovered slider background layer is
// registered; hooks on CALayer never inspect or alter unrelated layers.
@interface C18SliderNativeClock : NSObject
@property(nonatomic,weak) C18GlassBinding *binding;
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
@end
@implementation C18SliderNativeClock
- (void)dealloc {
    if (_watchedPtr) {
        C18ClockWatchRemovePtr(_watchedPtr);
        _watchedPtr = 0;
    }
}
@end
static char c18SliderNativeClockKey;
static BOOL c18SliderNativeClockAvailable;

// Lock-free watched-layer pointer filter for the 12 global CALayer hooks.
// When Control Center is closed (count == 0), every SpringBoard CALayer
// mutation executes a single relaxed atomic load (<1 ns, 0 locks, 0 ObjC).
// When open, only active slider anchor/fill layers (typically 4-8) pass.
enum { C18ClockWatchCapacity = 32 };
static os_unfair_lock c18ClockWatchLock = OS_UNFAIR_LOCK_INIT;
static _Atomic(uint32_t) c18ClockWatchCount;
static _Atomic(uint32_t) c18ClockWatchOverflow;
static _Atomic(uintptr_t) c18ClockWatchSlots[C18ClockWatchCapacity];
static uint32_t c18ClockWatchRefs[C18ClockWatchCapacity];

static void C18ClockWatchAdd(CALayer *layer) {
    if (!layer) return;
    uintptr_t ptr = (uintptr_t)(__bridge void *)layer;
    os_unfair_lock_lock(&c18ClockWatchLock);
    int freeIdx = -1;
    for (int i = 0; i < C18ClockWatchCapacity; i++) {
        uintptr_t cur = atomic_load_explicit(&c18ClockWatchSlots[i], memory_order_relaxed);
        if (cur == ptr && c18ClockWatchRefs[i] > 0) {
            c18ClockWatchRefs[i]++;
            os_unfair_lock_unlock(&c18ClockWatchLock);
            return;
        }
        if (cur == 0 && freeIdx < 0) freeIdx = i;
    }
    if (freeIdx >= 0) {
        c18ClockWatchRefs[freeIdx] = 1;
        atomic_store_explicit(&c18ClockWatchSlots[freeIdx], ptr, memory_order_release);
    } else {
        atomic_fetch_add_explicit(&c18ClockWatchOverflow, 1, memory_order_release);
    }
    atomic_fetch_add_explicit(&c18ClockWatchCount, 1, memory_order_release);
    os_unfair_lock_unlock(&c18ClockWatchLock);
}

static void C18ClockWatchRemovePtr(uintptr_t ptr) {
    if (!ptr) return;
    os_unfair_lock_lock(&c18ClockWatchLock);
    for (int i = 0; i < C18ClockWatchCapacity; i++) {
        uintptr_t cur = atomic_load_explicit(&c18ClockWatchSlots[i], memory_order_relaxed);
        if (cur == ptr && c18ClockWatchRefs[i] > 0) {
            if (--c18ClockWatchRefs[i] == 0) {
                atomic_store_explicit(&c18ClockWatchSlots[i], 0, memory_order_release);
                uint32_t prev = atomic_load_explicit(&c18ClockWatchCount, memory_order_relaxed);
                if (prev > 0) atomic_store_explicit(&c18ClockWatchCount, prev - 1, memory_order_release);
            }
            os_unfair_lock_unlock(&c18ClockWatchLock);
            return;
        }
    }
    uint32_t ov = atomic_load_explicit(&c18ClockWatchOverflow, memory_order_relaxed);
    if (ov > 0) {
        atomic_store_explicit(&c18ClockWatchOverflow, ov - 1, memory_order_release);
        uint32_t prev = atomic_load_explicit(&c18ClockWatchCount, memory_order_relaxed);
        if (prev > 0) atomic_store_explicit(&c18ClockWatchCount, prev - 1, memory_order_release);
    }
    os_unfair_lock_unlock(&c18ClockWatchLock);
}

static void C18ClockWatchRemove(CALayer *layer) {
    if (!layer) return;
    C18ClockWatchRemovePtr((uintptr_t)(__bridge void *)layer);
}

static inline BOOL C18ClockLayerMaybeWatched(CALayer *layer) {
    if (__builtin_expect(atomic_load_explicit(&c18ClockWatchCount, memory_order_relaxed) == 0, 1))
        return NO;
    if (__builtin_expect(atomic_load_explicit(&c18ClockWatchOverflow, memory_order_relaxed) != 0, 0))
        return YES;
    uintptr_t ptr = (uintptr_t)(__bridge void *)layer;
    for (int i = 0; i < C18ClockWatchCapacity; i++) {
        if (atomic_load_explicit(&c18ClockWatchSlots[i], memory_order_relaxed) == ptr) return YES;
    }
    return NO;
}

static C18SliderNativeClock *C18SliderClockForLayer(CALayer *layer) {
    return objc_getAssociatedObject(layer,&c18SliderNativeClockKey);
}
static BOOL C18SliderClockIsAnimating(C18GlassBinding *binding) {
    C18SliderNativeClock *clock=binding.sliderClock;
    return clock && (clock.mirroredKeys.count || clock.blockedKeys.count || clock.blockedUnnamed);
}
static BOOL C18SliderClockHasGeometry(CALayer *layer) {
    for (NSString *key in layer.animationKeys)
        if (C18GlassGeometryAnimation([layer animationForKey:key])) return YES;
    return NO;
}
static void C18SliderClockCaptureModel(CAAnimation *animation,CALayer *source,NSMutableDictionary *values) {
    if ([animation isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation *child in ((CAAnimationGroup *)animation).animations)
            C18SliderClockCaptureModel(child,source,values);
    } else if ([animation isKindOfClass:CAPropertyAnimation.class]) {
        CAPropertyAnimation *p=(CAPropertyAnimation *)animation;
        if (!p.additive && C18SliderAnimationDimensions(p.keyPath))
            values[p.keyPath]=[source valueForKeyPath:p.keyPath];
    }
}
static BOOL C18SliderNativeClockSync(UIView *slider, C18SliderSelection *selection) {
    C18GlassBinding *binding=selection.binding;
    C18SliderNativeClock *clock=binding.sliderClock;
    if (!clock || clock.writing) return clock!=nil;
    C18GlassView *glass=binding.glass; UIView *anchor=binding.anchor;
    CALayer *source=anchor.layer;
    UIView *host=binding.inside ? anchor : anchor.superview;
    CGRect bounds=source.bounds;
    CGFloat radius=source.cornerRadius>0 ? source.cornerRadius : C18GlassNativeRadius(anchor);
    radius=C18PillSliderCapsuleRadius(slider,bounds,radius);
    __block BOOL valid=c18SliderNativeClockAvailable && glass && binding.sliderOwner==slider && clock.slider==slider && clock.source==source &&
        binding.module && C18SliderCanFollowAnchor(slider,anchor) && host &&
        source.superlayer==anchor.superview.layer && C18GlassFiniteRect(bounds) &&
        C18SliderAffineFinite(source.transform) && isfinite(radius) && radius>=0 &&
        isfinite(source.anchorPoint.x) && isfinite(source.anchorPoint.y) &&
        isfinite(source.position.x) && isfinite(source.position.y) &&
        isfinite(source.speed) && isfinite(source.timeOffset) && isfinite(source.beginTime) &&
        C18SliderAffineFinite(source.sublayerTransform);
    if (binding.inside && !CATransform3DEqualToTransform(source.sublayerTransform,CATransform3DIdentity)) valid=NO;
    clock.writing=YES;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        binding.geometrySynchronized=NO;
        if (valid) valid=C18SliderRehomeGlass(binding,anchor);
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
                        C18GlassGeometryAnimation([source animationForKey:key])) [clock.blockedKeys addObject:key];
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
                    for (NSString *path in base) if (!C18SliderValuesNearEqual([source valueForKeyPath:path],base[path],path)) {
                        [clock.blockedKeys addObject:key]; break;
                    }
                }
            }
            // A previously anonymous unsupported animation cannot be timed or
            // removed by identity. Keep native paint until the next idle binding.
            valid=!clock.blockedKeys.count && !clock.blockedUnnamed;
        }
        binding.geometrySynchronized=valid;
        if (!clock.deferVisibility) C18GlassApplyVisibility(binding);
        [CATransaction commit];
    }];
    clock.writing=NO;
    return valid;
}

static void C18SliderReleaseNativeClock(C18GlassBinding *binding) {
    C18SliderNativeClock *clock=binding.sliderClock;
    if (!clock) return;
    clock.writing=YES;
    CALayer *src=clock.source;
    if (src && C18SliderClockForLayer(src)==clock) {
        objc_setAssociatedObject(src,&c18SliderNativeClockKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (clock.watchedPtr) {
        C18ClockWatchRemovePtr(clock.watchedPtr);
        clock.watchedPtr=0;
    }
    [binding.glass removeAllNativeClockAnimations];
    clock.binding=nil; clock.slider=nil; binding.sliderClock=nil;
}

static void C18SliderAdoptNativeClock(UIView *slider,C18SliderSelection *selection) {
    C18GlassBinding *binding=selection.binding;
    if (!binding || !binding.anchor || binding.sliderOwner!=slider) return;
    C18SliderNativeClock *clock=binding.sliderClock;
    if (clock && clock.source==binding.anchor.layer) { clock.slider=slider; return; }
    C18SliderReleaseNativeClock(binding);
    C18SliderNativeClock *foreign=C18SliderClockForLayer(binding.anchor.layer);
    if (foreign) C18SliderReleaseNativeClock(foreign.binding);
    clock=[C18SliderNativeClock new]; clock.binding=binding; clock.slider=slider;
    clock.source=binding.anchor.layer;
    clock.mirroredKeys=[NSMutableSet set]; clock.blockedKeys=[NSMutableSet set];
    clock.modelBaselines=[NSMutableDictionary dictionary];
    binding.sliderClock=clock;
    objc_setAssociatedObject(clock.source,&c18SliderNativeClockKey,clock,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    clock.watchedPtr=(uintptr_t)(__bridge void *)clock.source;
    C18ClockWatchAdd(clock.source);
    // Never restart a beginTime=0 animation that was installed before discovery.
    // Most controls are adopted before shell expand/collapse starts. A late
    // discovered background stays native for its existing active geometry.
    for (NSString *key in clock.source.animationKeys)
        if (C18GlassGeometryAnimation([clock.source animationForKey:key])) [clock.blockedKeys addObject:key];
    clock.installedBeforeAnimation=!clock.blockedKeys.count;
}

static void C18SliderFinishNativeClock(UIView *slider,C18SliderSelection *selection) {
    C18SliderNativeClockSync(slider,selection);
    C18SliderNativeClock *clock=selection.binding.sliderClock;
    if (!clock || C18SliderClockHasGeometry(clock.source)) return;
    if (selection.followingGeometry) {
        [selection.binding.glass endTransitionGeometry]; selection.followingGeometry=NO;
    }
}

static void C18SliderClockSourceChanged(CALayer *source) {
    C18SliderNativeClock *clock=C18SliderClockForLayer(source);
    if (!clock || clock.writing || !NSThread.isMainThread) return;
    C18SliderSelection *selection=objc_getAssociatedObject(clock.slider,&c18SliderSelectionKey);
    if (selection.binding!=clock.binding) return;
    C18SliderNativeClockSync(clock.slider,selection);
    C18PillUpdateSliderFillMask(clock.slider,C18GlassChainInFlight(clock.binding.anchor));
}
static void C18SliderClockAdded(CALayer *source,CAAnimation *animation,NSString *key) {
    C18SliderNativeClock *clock=C18SliderClockForLayer(source);
    if (!clock || clock.writing || !NSThread.isMainThread || !C18SliderAnimationHasGeometry(animation)) return;
    C18SliderSelection *selection=objc_getAssociatedObject(clock.slider,&c18SliderSelectionKey);
    C18GlassBinding *binding=clock.binding;
    if (selection.binding!=binding) return;
    clock.pendingKey=key; clock.deferVisibility=YES;
    C18SliderNativeClockSync(clock.slider,selection);
    clock.pendingKey=nil; clock.deferVisibility=NO;
    clock.writing=YES;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        // A child inherits source.sublayerTransform; this representation is not
        // supported by the inside paint path. Never double-apply it or guess.
        BOOL supported=clock.validGeometry && key.length && !(binding.inside &&
            C18SliderAnimationContainsPath(animation,@"sublayerTransform"));
        BOOL capsule=C18PillSliderShouldBeCapsule(clock.slider);
        if (supported) supported=[binding.glass copyNativeClockAnimation:animation forKey:key fromLayer:source inside:binding.inside capsuleRadius:capsule];
        if (supported) {
            NSMutableDictionary *base=[NSMutableDictionary dictionary];
            C18SliderClockCaptureModel(animation,source,base);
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
            NSLog(@"[CC18 SliderClock] native fallback for unsupported %@ key=%@ kp=%@ add=%d valid=%d",
                  NSStringFromClass(animation.class),key ?: @"<unnamed>",kp,add,(int)clock.validGeometry);
        }
        C18GlassApplyVisibility(binding);
        [CATransaction commit];
    }];
    clock.writing=NO;
    // Observer only finalizes ownership/raster state. It NEVER writes a sampled
    // presentation value to this clock-coupled plate.
    C18SliderSyncGeometry(clock.slider);
}
static void C18SliderClockRemoved(CALayer *source,NSString *key,BOOL all) {
    C18SliderNativeClock *clock=C18SliderClockForLayer(source);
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
    C18SliderClockSourceChanged(source);
}
static IMP c18ClockAddOriginal,c18ClockRemoveOriginal,c18ClockRemoveAllOriginal;
static void C18SliderClockAddHook(CALayer *self,SEL cmd,CAAnimation *animation,NSString *key) {
    // Give a discovered source ONE explicit outer transaction, even when
    // UIKit calls addAnimation outside a surrounding UIView animation block.
    // Unrelated CALayers bypass associated-object locks via lock-free filter.
    BOOL watched=C18ClockLayerMaybeWatched(self) && NSThread.isMainThread;
    BOOL coupled=watched && (C18SliderClockForLayer(self)!=nil || C18FillMaskHasLayerHook(self));
    if (coupled) [CATransaction begin];
    if (c18ClockAddOriginal) ((void(*)(id,SEL,id,id))c18ClockAddOriginal)(self,cmd,animation,key);
    if (watched) {
        C18SliderClockAdded(self,animation,key);
        C18FillMaskLayerAdded(self,animation,key);
    }
    if (coupled) [CATransaction commit];
}
static void C18SliderClockRemoveHook(CALayer *self,SEL cmd,NSString *key) {
    if (c18ClockRemoveOriginal) ((void(*)(id,SEL,id))c18ClockRemoveOriginal)(self,cmd,key);
    if (!C18ClockLayerMaybeWatched(self)) return;
    C18SliderClockRemoved(self,key,NO);
    C18FillMaskLayerRemoved(self,key,NO);
}
static void C18SliderClockRemoveAllHook(CALayer *self,SEL cmd) {
    if (c18ClockRemoveAllOriginal) ((void(*)(id,SEL))c18ClockRemoveAllOriginal)(self,cmd);
    if (!C18ClockLayerMaybeWatched(self)) return;
    C18SliderClockRemoved(self,nil,YES);
    C18FillMaskLayerRemoved(self,nil,YES);
}
static IMP c18ClockBoundsOriginal,c18ClockPositionOriginal,c18ClockAnchorOriginal;
static IMP c18ClockTransformOriginal,c18ClockSublayerOriginal,c18ClockRadiusOriginal;
static IMP c18ClockSpeedOriginal,c18ClockOffsetOriginal,c18ClockBeginOriginal;
#define C18_CLOCK_SETTER(NAME,TYPE,ORIG) \
static void NAME(CALayer *self,SEL cmd,TYPE value) { \
    if (ORIG) ((void(*)(id,SEL,TYPE))ORIG)(self,cmd,value); \
    if (!C18ClockLayerMaybeWatched(self)) return; \
    C18SliderClockSourceChanged(self); \
    C18FillMaskLayerChanged(self); \
}
C18_CLOCK_SETTER(C18SliderClockBounds,CGRect,c18ClockBoundsOriginal)
C18_CLOCK_SETTER(C18SliderClockPosition,CGPoint,c18ClockPositionOriginal)
C18_CLOCK_SETTER(C18SliderClockAnchor,CGPoint,c18ClockAnchorOriginal)
C18_CLOCK_SETTER(C18SliderClockTransform,CATransform3D,c18ClockTransformOriginal)
C18_CLOCK_SETTER(C18SliderClockSublayer,CATransform3D,c18ClockSublayerOriginal)
C18_CLOCK_SETTER(C18SliderClockRadius,CGFloat,c18ClockRadiusOriginal)
C18_CLOCK_SETTER(C18SliderClockSpeed,float,c18ClockSpeedOriginal)
C18_CLOCK_SETTER(C18SliderClockOffset,CFTimeInterval,c18ClockOffsetOriginal)
C18_CLOCK_SETTER(C18SliderClockBegin,CFTimeInterval,c18ClockBeginOriginal)
#undef C18_CLOCK_SETTER
static void C18SliderInstallNativeClock(void) {
    static BOOL installed[12];
    Class cls=CALayer.class;
    struct { const char *name; IMP hook; IMP *original; NSArray<NSString *> *args; } hooks[]={
        {"addAnimation:forKey:",(IMP)C18SliderClockAddHook,&c18ClockAddOriginal,@[@"@",@"@"]},
        {"removeAnimationForKey:",(IMP)C18SliderClockRemoveHook,&c18ClockRemoveOriginal,@[@"@"]},
        {"removeAllAnimations",(IMP)C18SliderClockRemoveAllHook,&c18ClockRemoveAllOriginal,@[]},
        {"setBounds:",(IMP)C18SliderClockBounds,&c18ClockBoundsOriginal,@[@"{CGRect={CGPoint=dd}{CGSize=dd}}"]},
        {"setPosition:",(IMP)C18SliderClockPosition,&c18ClockPositionOriginal,@[@"{CGPoint=dd}"]},
        {"setAnchorPoint:",(IMP)C18SliderClockAnchor,&c18ClockAnchorOriginal,@[@"{CGPoint=dd}"]},
        {"setTransform:",(IMP)C18SliderClockTransform,&c18ClockTransformOriginal,@[@"{CATransform3D=dddddddddddddddd}"]},
        {"setSublayerTransform:",(IMP)C18SliderClockSublayer,&c18ClockSublayerOriginal,@[@"{CATransform3D=dddddddddddddddd}"]},
        {"setCornerRadius:",(IMP)C18SliderClockRadius,&c18ClockRadiusOriginal,@[@"d"]},
        {"setSpeed:",(IMP)C18SliderClockSpeed,&c18ClockSpeedOriginal,@[@"f"]},
        {"setTimeOffset:",(IMP)C18SliderClockOffset,&c18ClockOffsetOriginal,@[@"d"]},
        {"setBeginTime:",(IMP)C18SliderClockBegin,&c18ClockBeginOriginal,@[@"d"]}
    };
    for (NSUInteger i=0;i<12;i++) {
        SEL sel=sel_registerName(hooks[i].name);
        if (!installed[i] && C18HookCanInstall(cls,sel,"v",hooks[i].args)) {
            installed[i]=YES; MSHookMessageEx(cls,sel,hooks[i].hook,hooks[i].original);
        }
    }
    c18SliderNativeClockAvailable=YES;
    for (NSUInteger i=0;i<12;i++) if (!installed[i] || !*hooks[i].original) c18SliderNativeClockAvailable=NO;
}
