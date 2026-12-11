// Full-capsule (shortSide / 2, circular curve) corner radius for:
// 1) All 1-row (Nx1) and 1-column (1xN) strip modules (buttons, Focus/Uptime,
//    4x1 Connectivity strip, 1-row NowPlaying strip, 4x1 wide C27Tile strips).
//    2x2 / 4x2 multi-row blocks (e.g. large Connectivity / large NowPlaying)
//    and 1x1 circles remain untouched.
// 2) All Brightness/Volume sliders (compact AND expanded, including expanded
//    auxiliary sliders and the native white valueIndicatorClippingView fill).
static inline BOOL C27PillIsStripRatio(CGFloat radius, CGFloat width, CGFloat height) {
    if (!isfinite(radius) || !isfinite(width) || !isfinite(height) || radius <= 0) return NO;
    CGFloat shortSide = MIN(width, height), longSide = MAX(width, height);
    if (shortSide < 2 || shortSide > 110 || longSide < shortSide * 1.25) return NO;
    CGFloat ratio = radius / shortSide;
    return ratio > 0.28 && ratio < 0.44;
}

static inline CGFloat C27PillRadiusForStrip(CGFloat originalRadius, CGFloat width,
                                            CGFloat height, BOOL confirmedStrip) {
    if (!isfinite(originalRadius) || originalRadius <= 0) return originalRadius;
    if (width >= 2 && height >= 2) {
        CGFloat shortSide = MIN(width, height);
        if (confirmedStrip) return shortSide * 0.5;
        if (C27PillIsStripRatio(originalRadius, width, height)) return shortSide * 0.5;
        return originalRadius;
    }
    return confirmedStrip ? originalRadius * (0.5 / 0.35) : originalRadius;
}

// Map both compact and expanded slider radii (native 0.35 * shortSide -> 0.50 * shortSide).
// Handles same-state layout (0.24..0.46), already-capsule idempotency (0.46..0.52),
// and cross-state expand (>0.52) / collapse (<0.24) transitions before bounds update.
static inline CGFloat C27PillRadiusForSlider(CGFloat radius, CGFloat width, CGFloat height) {
    if (!isfinite(radius) || radius <= 0) return radius;
    if (isfinite(width) && isfinite(height) && width >= 2 && height >= 2) {
        CGFloat shortSide = MIN(width, height), longSide = MAX(width, height);
        if (longSide < shortSide * 1.15) return radius;
        CGFloat half = shortSide * 0.5;
        CGFloat ratio = radius / shortSide;
        if (ratio > 0.46 && ratio <= 0.52) return half;
        if (ratio >= 0.24 && ratio <= 0.46) return half;
        // Expanding (ratio > 0.52) or collapsing (ratio < 0.24) while bounds still hold old state.
        return radius * (0.5 / 0.35);
    }
    return radius * (0.5 / 0.35);
}

static BOOL C27PillViewIsExpanded(id view) {
    if (!view) return NO;
    SEL sel = sel_registerName("isExpanded");
    if (!C27HookCanInstall(object_getClass(view), sel, "B", @[])) return NO;
    return ((BOOL(*)(id, SEL))objc_msgSend)(view, sel);
}

static BOOL C27PillModuleSpan(UIView *module, NSInteger *colsOut, NSInteger *rowsOut) {
    if (!C27GlassIs(module, "C27ModuleView")) return NO;
    Class cls = object_getClass(module);
    SEL colsSel = sel_registerName("spanColumns");
    SEL rowsSel = sel_registerName("spanRows");
    if (C27HookCanInstall(cls, colsSel, "q", @[]) && C27HookCanInstall(cls, rowsSel, "q", @[])) {
        NSInteger cols = ((NSInteger(*)(id, SEL))objc_msgSend)(module, colsSel);
        NSInteger rows = ((NSInteger(*)(id, SEL))objc_msgSend)(module, rowsSel);
        if (cols >= 1 && rows >= 1) {
            if (colsOut) *colsOut = cols;
            if (rowsOut) *rowsOut = rows;
            return YES;
        }
    }
    return NO;
}

static BOOL C27PillModuleIsStrip(UIView *module) {
    NSInteger cols = 0, rows = 0;
    if (C27PillModuleSpan(module, &cols, &rows))
        return (cols == 1 && rows >= 2) || (rows == 1 && cols >= 2);
    if (!C27GlassIs(module, "C27ModuleView")) return NO;
    SEL sizeSel = sel_registerName("size");
    if (C27HookCanInstall(object_getClass(module), sizeSel, "q", @[])) {
        NSInteger sz = ((NSInteger(*)(id, SEL))objc_msgSend)(module, sizeSel);
        return sz >= 1 && sz <= 3;
    }
    return NO;
}

// Strict 1-row horizontal strip check (excludes 2x2 / 4x2 large blocks).
static BOOL C27PillModuleIsHorizontalMinStrip(UIView *module, CGRect bounds) {
    if (!C27GlassFiniteRect(bounds)) return NO;
    if (bounds.size.height > 110.0 || bounds.size.width < bounds.size.height * 1.25) return NO;
    if (!module) return YES;
    NSInteger cols = 0, rows = 0;
    if (C27PillModuleSpan(module, &cols, &rows)) return rows == 1 && cols >= 2;
    SEL sizeSel = sel_registerName("size");
    if (C27HookCanInstall(object_getClass(module), sizeSel, "q", @[])) {
        NSInteger sz = ((NSInteger(*)(id, SEL))objc_msgSend)(module, sizeSel);
        return sz == 2 || sz == 3;
    }
    return NO;
}

static UIView *C27PillAncestorModule(UIView *view) {
    for (UIView *p = view; p; p = p.superview)
        if (C27GlassIs(p, "C27ModuleView")) return p;
    return nil;
}

static IMP c27PillModuleRadiusOriginal;
static CGFloat C27PillModuleCornerRadius(UIView *self, SEL cmd) {
    CGFloat r = c27PillModuleRadiusOriginal ? ((CGFloat(*)(id, SEL))c27PillModuleRadiusOriginal)(self, cmd) : 0;
    if (!NSThread.isMainThread) return r;
    BOOL strip = C27PillModuleIsStrip(self);
    CGRect b = self.bounds;
    return C27PillRadiusForStrip(r, b.size.width, b.size.height, strip);
}

static IMP c27PillButtonRadiusOriginal;
static CGFloat C27PillButtonCompactRadius(UIView *self, SEL cmd) {
    CGFloat r = c27PillButtonRadiusOriginal ? ((CGFloat(*)(id, SEL))c27PillButtonRadiusOriginal)(self, cmd) : 0;
    if (!NSThread.isMainThread) return r;
    UIView *module = C27PillAncestorModule(self);
    BOOL strip = module ? C27PillModuleIsStrip(module) : NO;
    CGRect b = self.bounds;
    return C27PillRadiusForStrip(r, b.size.width, b.size.height, strip);
}

static void C27PillApplyConnectivityRadius(UIView *self) {
    if (!NSThread.isMainThread || !C27GlassIs(self, "C27ConnectivityView") || C27PillViewIsExpanded(self)) return;
    UIView *module = C27PillAncestorModule(self);
    if (!C27PillModuleIsHorizontalMinStrip(module, self.bounds)) return;
    UIView *bg = C27GlassIvar(self, "_backgroundMaterial");
    if (![bg isKindOfClass:UIView.class] || !C27GlassFiniteRect(bg.bounds)) return;
    CGFloat pill = MIN(bg.bounds.size.width, bg.bounds.size.height) * 0.5;
    if (bg.layer.cornerCurve == kCACornerCurveCircular && fabs(bg.layer.cornerRadius - pill) <= 0.1) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    bg.layer.cornerCurve = kCACornerCurveCircular;
    if (fabs(bg.layer.cornerRadius - pill) > 0.1) bg.layer.cornerRadius = pill;
    [CATransaction commit];
}

static void C27PillApplyNowPlayingRadius(UIView *self) {
    if (!NSThread.isMainThread || !C27GlassIs(self, "C27NowPlayingView") || C27PillViewIsExpanded(self)) return;
    UIView *module = C27PillAncestorModule(self);
    if (!C27PillModuleIsHorizontalMinStrip(module, self.bounds)) return;
    UIView *mat = C27GlassIvar(self, "_material");
    UIView *glow = C27GlassIvar(self, "_glowClip");
    CGRect refBounds = ([mat isKindOfClass:UIView.class] && C27GlassFiniteRect(mat.bounds)) ? mat.bounds : self.bounds;
    if (!C27GlassFiniteRect(refBounds)) return;
    CGFloat pill = MIN(refBounds.size.width, refBounds.size.height) * 0.5;
    BOOL needMat = [mat isKindOfClass:UIView.class] &&
        (mat.layer.cornerCurve != kCACornerCurveCircular || fabs(mat.layer.cornerRadius - pill) > 0.1);
    BOOL needGlow = [glow isKindOfClass:UIView.class] &&
        (glow.layer.cornerCurve != kCACornerCurveCircular || fabs(glow.layer.cornerRadius - pill) > 0.1);
    if (!needMat && !needGlow) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (needMat) {
        mat.layer.cornerCurve = kCACornerCurveCircular;
        if (fabs(mat.layer.cornerRadius - pill) > 0.1) mat.layer.cornerRadius = pill;
    }
    if (needGlow) {
        glow.layer.cornerCurve = kCACornerCurveCircular;
        if (fabs(glow.layer.cornerRadius - pill) > 0.1) glow.layer.cornerRadius = pill;
    }
    [CATransaction commit];
}

static void C27PillApplyFocusRadius(UIView *self) {
    if (!NSThread.isMainThread || !C27GlassIs(self, "C27FocusView") || C27PillViewIsExpanded(self)) return;
    CGRect b = self.bounds;
    if (b.size.width < 2 || b.size.height < 2) return;
    UIView *module = C27PillAncestorModule(self);
    UIView *bg = C27GlassIvar(self, "_background");
    BOOL strip = (module && C27PillModuleIsStrip(module)) ||
        (bg && C27PillIsStripRatio(bg.layer.cornerRadius, b.size.width, b.size.height));
    if (!strip) return;
    CGFloat pill = MIN(b.size.width, b.size.height) * 0.5;
    UIView *tile = C27GlassIvar(self, "_tile");
    SEL setR = sel_registerName("setCornerRadius:");
    SEL getR = sel_registerName("cornerRadius");
    if (tile && C27HookCanInstall(object_getClass(tile), setR, "v", @[@"d"])) {
        BOOL needTile = YES;
        if (C27HookCanInstall(object_getClass(tile), getR, "d", @[])) {
            CGFloat cur = ((CGFloat(*)(id, SEL))objc_msgSend)(tile, getR);
            needTile = fabs(cur - pill) > 0.1;
        } else {
            needTile = fabs(tile.layer.cornerRadius - pill) > 0.1;
        }
        if (needTile) {
            ((void(*)(id, SEL, CGFloat))objc_msgSend)(tile, setR, pill);
            [tile setNeedsLayout];
        }
    }
    if (bg) {
        if (bg.layer.cornerCurve != kCACornerCurveCircular) bg.layer.cornerCurve = kCACornerCurveCircular;
        if (fabs(bg.layer.cornerRadius - pill) > 0.1) bg.layer.cornerRadius = pill;
    }
}

static IMP c27PillFocusRadiusOriginal;
static void C27PillFocusUpdateRadius(UIView *self, SEL cmd) {
    if (c27PillFocusRadiusOriginal) ((void(*)(id, SEL))c27PillFocusRadiusOriginal)(self, cmd);
    C27PillApplyFocusRadius(self);
}

static void C27PillPrepareTile(UIView *tile) {
    if (!NSThread.isMainThread || !C27GlassIs(tile, "C27Tile")) return;
    Class cls = object_getClass(tile);
    SEL wideSel = sel_registerName("wide");
    SEL setR = sel_registerName("setCornerRadius:");
    if (!C27HookCanInstall(cls, wideSel, "B", @[]) ||
        !C27HookCanInstall(cls, setR, "v", @[@"d"])) return;
    if (!((BOOL(*)(id, SEL))objc_msgSend)(tile, wideSel)) return;
    CGRect b = tile.bounds;
    if (b.size.width < 2 || b.size.height < 2) return;
    if (MAX(b.size.width, b.size.height) < MIN(b.size.width, b.size.height) * 1.25) return;
    ((void(*)(id, SEL, CGFloat))objc_msgSend)(tile, setR, MIN(b.size.width, b.size.height) * 0.5);
}

static BOOL c27PillSettingSliderRadius;
static IMP c27PillSliderRadiusOriginal;
static IMP c27PillMRUSliderRadiusOriginal;

static BOOL C27PillSliderInCC27(UIView *slider) {
    if (!slider) return NO;
    UIView *root = C27GlassIvar(C27FiveLiveShell(), "_root");
    for (UIView *p = slider.superview; p; p = p.superview) {
        if (p == root || C27GlassIs(p, "C27BrightnessView") || C27GlassIs(p, "C27VolumeView")) return YES;
    }
    return NO;
}

static BOOL C27PillSliderShouldBeCapsule(UIView *slider) {
    if (!C27PillSliderInCC27(slider)) return NO;
    UIView *module = C27PillAncestorModule(slider);
    if (module && !C27PillModuleIsStrip(module)) return NO;
    CGRect b = slider.bounds;
    if (b.size.width >= 2 && b.size.height >= 2) {
        CGFloat shortSide = MIN(b.size.width, b.size.height), longSide = MAX(b.size.width, b.size.height);
        if (longSide < shortSide * 1.15) return NO;
    }
    return YES;
}

static CGFloat C27PillSliderCapsuleRadius(UIView *slider, CGRect bounds, CGFloat nativeRadius) {
    if (slider && C27PillSliderShouldBeCapsule(slider) &&
        C27GlassFiniteRect(bounds) &&
        MAX(bounds.size.width, bounds.size.height) >= MIN(bounds.size.width, bounds.size.height) * 1.15) {
        return MIN(bounds.size.width, bounds.size.height) * 0.5;
    }
    return nativeRadius;
}

static char c27PillFillMaskKey;
static char c27FillMaskLayerStatesKey;

@interface C27FillMaskState : NSObject
@property(nonatomic,strong) CALayer *maskLayer;
@property(nonatomic,weak) UIView *slider;
@property(nonatomic,weak) UIView *fill;
@property(nonatomic,weak) CALayer *fillLayer;
@property(nonatomic,weak) CALayer *anchorLayer;
@property(nonatomic,weak) CALayer *parentLayer;
@property(nonatomic,weak) CALayer *activeRefLayer;
@property(nonatomic) C27FillMaskRole activeRole;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSArray<NSString *> *> *fillKeys;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSArray<NSString *> *> *refKeys;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSDictionary *> *fillBaselines;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSDictionary *> *refBaselines;
@property(nonatomic,strong) NSMutableSet<NSString *> *blockedFillKeys;
@property(nonatomic,strong) NSMutableSet<NSString *> *blockedRefKeys;
@property(nonatomic) BOOL blockedUnnamedFill;
@property(nonatomic) BOOL blockedUnnamedRef;
@property(nonatomic) BOOL writing;
@property(nonatomic,strong) NSMutableSet<NSNumber *> *watchedPtrs;
@end
@implementation C27FillMaskState
- (void)dealloc {
    for (NSNumber *n in _watchedPtrs) C27ClockWatchRemovePtr((uintptr_t)n.unsignedLongLongValue);
    [_watchedPtrs removeAllObjects];
}
@end

static UIView *C27PillSliderFillView(UIView *slider) {
    if (!slider) return nil;
    UIView *fill = C27FiveObject(slider, sel_registerName("valueIndicatorClippingView"));
    if (![fill isKindOfClass:UIView.class]) fill = C27GlassIvar(slider, "_valueIndicatorClippingView");
    return [fill isKindOfClass:UIView.class] ? fill : nil;
}

static UIView *C27PillSliderReferenceView(UIView *slider) {
    if (!slider) return nil;
    C27SliderSelection *selection = objc_getAssociatedObject(slider, &c27SliderSelectionKey);
    UIView *anchor = (selection.binding && selection.binding.sliderOwner == slider) ? selection.binding.anchor : nil;
    if ([anchor isKindOfClass:UIView.class] && anchor.window == slider.window && C27GlassFiniteRect(anchor.bounds))
        return anchor;
    UIView *bg = C27SliderCurrentBackground(slider);
    if ([bg isKindOfClass:UIView.class] && bg.window == slider.window && C27GlassFiniteRect(bg.bounds))
        return bg;
    return slider;
}

static void C27FillMaskRegisterLayer(CALayer *layer, C27FillMaskState *state) {
    if (!layer || !state) return;
    NSHashTable<C27FillMaskState *> *table = objc_getAssociatedObject(layer, &c27FillMaskLayerStatesKey);
    if (!table) {
        table = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(layer, &c27FillMaskLayerStatesKey, table, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSNumber *key = @((unsigned long long)(uintptr_t)(__bridge void *)layer);
    if (!state.watchedPtrs) state.watchedPtrs = [NSMutableSet set];
    if (![table containsObject:state]) {
        [table addObject:state];
    }
    if (![state.watchedPtrs containsObject:key]) {
        [state.watchedPtrs addObject:key];
        C27ClockWatchAdd(layer);
    }
}

static void C27FillMaskUnregisterLayer(CALayer *layer, C27FillMaskState *state) {
    if (!layer || !state) return;
    NSHashTable<C27FillMaskState *> *table = objc_getAssociatedObject(layer, &c27FillMaskLayerStatesKey);
    [table removeObject:state];
    NSNumber *key = @((unsigned long long)(uintptr_t)(__bridge void *)layer);
    if ([state.watchedPtrs containsObject:key]) {
        [state.watchedPtrs removeObject:key];
        C27ClockWatchRemove(layer);
    }
}

static void C27FillMaskRemoveMappedKey(CALayer *mask,
                                       NSMutableDictionary<NSString *, NSArray<NSString *> *> *dict,
                                       NSMutableDictionary<NSString *, NSDictionary *> *baselines,
                                       NSString *key) {
    if (!key.length) return;
    NSArray<NSString *> *installed = dict[key];
    for (NSString *mk in installed) [mask removeAnimationForKey:mk];
    [dict removeObjectForKey:key];
    [baselines removeObjectForKey:key];
}

static void C27FillMaskRemoveAllMapped(CALayer *mask,
                                       NSMutableDictionary<NSString *, NSArray<NSString *> *> *dict,
                                       NSMutableDictionary<NSString *, NSDictionary *> *baselines) {
    for (NSArray<NSString *> *installed in dict.allValues) {
        for (NSString *mk in installed) [mask removeAnimationForKey:mk];
    }
    [dict removeAllObjects];
    [baselines removeAllObjects];
}

static void C27FillMaskClearFillCornerRadius(CALayer *fillLayer) {
    if (!fillLayer) return;
    NSArray<NSString *> *keys = fillLayer.animationKeys;
    for (NSString *k in keys) {
        CAAnimation *a = [fillLayer animationForKey:k];
        if ([k isEqualToString:@"cornerRadius"] ||
            ([a isKindOfClass:CAPropertyAnimation.class] &&
             [((CAPropertyAnimation *)a).keyPath isEqualToString:@"cornerRadius"])) {
            [fillLayer removeAnimationForKey:k];
        }
    }
    if (fillLayer.cornerRadius != 0) fillLayer.cornerRadius = 0;
}

static void C27FillMaskCaptureBaseline(CAAnimation *anim, CALayer *source, NSMutableDictionary *out) {
    if ([anim isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation *child in ((CAAnimationGroup *)anim).animations)
            C27FillMaskCaptureBaseline(child, source, out);
    } else if ([anim isKindOfClass:CAPropertyAnimation.class]) {
        CAPropertyAnimation *p = (CAPropertyAnimation *)anim;
        if (!p.additive && C27FillAnimDims(p.keyPath) && ![p.keyPath isEqual:@"cornerRadius"]) {
            id val = [source valueForKeyPath:p.keyPath];
            if (val) out[p.keyPath] = val;
        }
    }
}

static BOOL C27FillMaskBaselineDrifted(CALayer *source, NSDictionary *base) {
    for (NSString *path in base) {
        id cur = [source valueForKeyPath:path];
        id exp = base[path];
        if (cur == exp) continue;
        NSUInteger dims = C27FillAnimDims(path);
        CGFloat va[4] = {0}, vb[4] = {0};
        if (dims && C27FillAnimRead(cur, path, va) && C27FillAnimRead(exp, path, vb)) {
            for (NSUInteger i = 0; i < dims; i++) if (fabs(va[i] - vb[i]) > 1e-4) return YES;
        } else if (![cur isEqual:exp]) {
            return YES;
        }
    }
    return NO;
}

static BOOL C27FillMaskClockCompatible(CALayer *refLayer, CALayer *fillLayer) {
    if (!c27SliderNativeClockAvailable || !refLayer || !fillLayer) return NO;
    if (!CATransform3DIsIdentity(refLayer.transform) || !CATransform3DIsIdentity(fillLayer.transform)) return NO;
    if (!CATransform3DIsIdentity(refLayer.sublayerTransform) || !CATransform3DIsIdentity(fillLayer.sublayerTransform)) return NO;
    return fabs(refLayer.speed - fillLayer.speed) <= 1e-6 &&
           fabs(refLayer.timeOffset - fillLayer.timeOffset) <= 1e-6 &&
           fabs(refLayer.beginTime - fillLayer.beginTime) <= 1e-6;
}

static void C27FillMaskPruneStateKeys(C27FillMaskState *state) {
    if (!state) return;
    NSSet<NSString *> *fCur = [NSSet setWithArray:state.fillLayer.animationKeys ?: @[]];
    for (NSString *k in state.blockedFillKeys.allObjects)
        if (![fCur containsObject:k]) [state.blockedFillKeys removeObject:k];
    for (NSString *k in state.fillKeys.allKeys)
        if (![fCur containsObject:k])
            C27FillMaskRemoveMappedKey(state.maskLayer, state.fillKeys, state.fillBaselines, k);
    if (!C27SliderClockHasGeometry(state.fillLayer)) state.blockedUnnamedFill = NO;

    NSSet<NSString *> *rCur = [NSSet setWithArray:state.activeRefLayer.animationKeys ?: @[]];
    for (NSString *k in state.blockedRefKeys.allObjects)
        if (![rCur containsObject:k]) [state.blockedRefKeys removeObject:k];
    for (NSString *k in state.refKeys.allKeys)
        if (![rCur containsObject:k])
            C27FillMaskRemoveMappedKey(state.maskLayer, state.refKeys, state.refBaselines, k);
    if (!C27SliderClockHasGeometry(state.activeRefLayer)) state.blockedUnnamedRef = NO;
}

static BOOL C27FillMaskResolveRef(C27FillMaskState *state) {
    if (!state || !state.slider || !state.fill || !state.fillLayer) return NO;
    UIView *anchorView = C27PillSliderReferenceView(state.slider);
    CALayer *anchorLayer = (anchorView && anchorView != state.slider) ? anchorView.layer : nil;
    CALayer *parentLayer = state.fill.superview.layer;
    if (anchorLayer != state.anchorLayer) {
        if (state.anchorLayer && state.anchorLayer != state.fillLayer && state.anchorLayer != state.parentLayer)
            C27FillMaskUnregisterLayer(state.anchorLayer, state);
        state.anchorLayer = anchorLayer;
        if (anchorLayer) C27FillMaskRegisterLayer(anchorLayer, state);
    }
    if (parentLayer != state.parentLayer) {
        if (state.parentLayer && state.parentLayer != state.fillLayer && state.parentLayer != state.anchorLayer)
            C27FillMaskUnregisterLayer(state.parentLayer, state);
        state.parentLayer = parentLayer;
        if (parentLayer) C27FillMaskRegisterLayer(parentLayer, state);
    }

    CALayer *targetRef = nil;
    C27FillMaskRole targetRole = C27FillMaskRoleSibling;
    if (anchorLayer && anchorLayer.superlayer == state.fillLayer.superlayer) {
        targetRef = anchorLayer;
        targetRole = C27FillMaskRoleSibling;
    } else if (parentLayer && parentLayer == state.fillLayer.superlayer) {
        targetRef = parentLayer;
        targetRole = C27FillMaskRoleParent;
    } else if (anchorLayer && C27FillMaskLayerRoot(anchorLayer) == C27FillMaskLayerRoot(state.fillLayer)) {
        targetRef = anchorLayer;
        targetRole = C27FillMaskRoleSibling;
    } else {
        return NO;
    }

    if (targetRef != state.activeRefLayer || targetRole != state.activeRole) {
        C27FillMaskRemoveAllMapped(state.maskLayer, state.refKeys, state.refBaselines);
        [state.blockedRefKeys removeAllObjects];
        state.blockedUnnamedRef = NO;
        state.activeRefLayer = targetRef;
        state.activeRole = targetRole;
        for (NSString *k in targetRef.animationKeys) {
            CAAnimation *a = [targetRef animationForKey:k];
            if (C27GlassGeometryAnimation(a)) {
                BOOL ok = YES;
                NSArray *m = C27FillMaskMapAnimation(a, targetRef, NO, targetRole, &ok);
                if (!ok || m.count) [state.blockedRefKeys addObject:k];
            }
        }
    }
    return state.activeRefLayer != nil;
}

static BOOL C27FillMaskStateNeedsFallback(C27FillMaskState *state) {
    if (!state || !state.fillLayer || !state.activeRefLayer) return NO;
    C27FillMaskPruneStateKeys(state);
    if (state.blockedFillKeys.count || state.blockedRefKeys.count ||
        state.blockedUnnamedFill || state.blockedUnnamedRef) return YES;
    BOOL hasActive = C27SliderClockHasGeometry(state.fillLayer) || C27SliderClockHasGeometry(state.activeRefLayer);
    if (hasActive && !C27FillMaskClockCompatible(state.activeRefLayer, state.fillLayer)) return YES;
    for (NSString *k in state.fillKeys) {
        NSDictionary *base = state.fillBaselines[k];
        if (base.count && C27FillMaskBaselineDrifted(state.fillLayer, base)) return YES;
    }
    for (NSString *k in state.refKeys) {
        NSDictionary *base = state.refBaselines[k];
        if (base.count && C27FillMaskBaselineDrifted(state.activeRefLayer, base)) return YES;
    }
    // Check if an unmirrored geometry animation slipped onto either layer.
    for (NSString *k in state.fillLayer.animationKeys) {
        CAAnimation *a = [state.fillLayer animationForKey:k];
        if (!state.fillKeys[k] && C27GlassGeometryAnimation(a)) {
            BOOL ok = YES;
            NSArray *m = C27FillMaskMapAnimation(a, state.fillLayer, YES, state.activeRole, &ok);
            if (!ok || m.count) return YES;
        }
    }
    for (NSString *k in state.activeRefLayer.animationKeys) {
        CAAnimation *a = [state.activeRefLayer animationForKey:k];
        if (!state.refKeys[k] && C27GlassGeometryAnimation(a)) {
            BOOL ok = YES;
            NSArray *m = C27FillMaskMapAnimation(a, state.activeRefLayer, NO, state.activeRole, &ok);
            if (!ok || m.count) return YES;
        }
    }
    return NO;
}

static void C27FillMaskApplyMaskModel(C27FillMaskState *state, BOOL usePresentation) {
    if (!state || state.writing || !state.fill || !state.fillLayer || !state.activeRefLayer) return;
    state.writing = YES;
    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (usePresentation) {
            C27FillMaskRemoveAllMapped(state.maskLayer, state.fillKeys, state.fillBaselines);
            C27FillMaskRemoveAllMapped(state.maskLayer, state.refKeys, state.refBaselines);
        }
        if (C27FillMaskSyncGeometry(state.maskLayer, state.activeRefLayer, state.fillLayer,
                                    state.activeRole, usePresentation)) {
            C27FillMaskClearFillCornerRadius(state.fillLayer);
            if (!state.fillLayer.mask || state.fillLayer.mask == state.maskLayer)
                state.fillLayer.mask = state.maskLayer;
        }
        [CATransaction commit];
    }];
    state.writing = NO;
}

static C27FillMaskState *C27FillMaskEnsureState(UIView *slider) {
    if (!NSThread.isMainThread || !slider) return nil;
    if (!C27GlassSliderView(slider) && !C27GlassIs(slider, "MRUContinuousSliderView")) return nil;
    if (!C27PillSliderShouldBeCapsule(slider)) return nil;
    UIView *fill = C27PillSliderFillView(slider);
    if (!fill) return nil;

    C27FillMaskState *state = objc_getAssociatedObject(fill, &c27PillFillMaskKey);
    if (!state) {
        state = [C27FillMaskState new];
        CALayer *mask = [CALayer layer];
        mask.backgroundColor = UIColor.blackColor.CGColor;
        mask.cornerCurve = kCACornerCurveCircular;
        mask.anchorPoint = CGPointMake(0.5, 0.5);
        mask.actions = @{
            @"bounds": NSNull.null,
            @"position": NSNull.null,
            @"cornerRadius": NSNull.null,
            @"anchorPoint": NSNull.null,
            @"transform": NSNull.null,
        };
        state.maskLayer = mask;
        state.slider = slider;
        state.fill = fill;
        state.fillLayer = fill.layer;
        state.fillKeys = [NSMutableDictionary dictionary];
        state.refKeys = [NSMutableDictionary dictionary];
        state.fillBaselines = [NSMutableDictionary dictionary];
        state.refBaselines = [NSMutableDictionary dictionary];
        state.blockedFillKeys = [NSMutableSet set];
        state.blockedRefKeys = [NSMutableSet set];
        objc_setAssociatedObject(fill, &c27PillFillMaskKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        C27FillMaskRegisterLayer(fill.layer, state);
        for (NSString *k in fill.layer.animationKeys) {
            CAAnimation *a = [fill.layer animationForKey:k];
            if (C27GlassGeometryAnimation(a)) {
                BOOL ok = YES;
                NSArray *m = C27FillMaskMapAnimation(a, fill.layer, YES, C27FillMaskRoleSibling, &ok);
                if (!ok || m.count) [state.blockedFillKeys addObject:k];
            }
        }
    } else {
        state.slider = slider;
        state.fill = fill;
        if (state.fillLayer != fill.layer) {
            C27FillMaskUnregisterLayer(state.fillLayer, state);
            state.fillLayer = fill.layer;
            C27FillMaskRegisterLayer(fill.layer, state);
        }
    }
    if (!C27FillMaskResolveRef(state)) return nil;
    return state;
}

static BOOL C27FillMaskHasLayerHook(CALayer *layer) {
    if (!layer) return NO;
    NSHashTable<C27FillMaskState *> *table = objc_getAssociatedObject(layer, &c27FillMaskLayerStatesKey);
    return table.count > 0;
}

static void C27FillMaskLayerChanged(CALayer *layer) {
    if (!layer || !NSThread.isMainThread) return;
    NSHashTable<C27FillMaskState *> *table = objc_getAssociatedObject(layer, &c27FillMaskLayerStatesKey);
    if (!table.count) return;
    for (C27FillMaskState *state in table.allObjects) {
        if (!state || state.writing || !state.slider || !state.fill) continue;
        if (!C27FillMaskResolveRef(state)) continue;
        if (layer != state.fillLayer && layer != state.activeRefLayer) continue;
        // During a UIKit animation block, setPosition:/setBounds: fires BEFORE
        // addAnimation:forKey:. Keep existing mirrored animations intact unless
        // an unsupported/pre-existing blocked key already forced fallback.
        BOOL blocked = state.blockedFillKeys.count || state.blockedRefKeys.count ||
                       state.blockedUnnamedFill || state.blockedUnnamedRef;
        C27FillMaskApplyMaskModel(state, blocked);
    }
}

static void C27FillMaskLayerAdded(CALayer *layer, CAAnimation *animation, NSString *key) {
    if (!layer || !animation || !NSThread.isMainThread || !C27SliderAnimationHasGeometry(animation)) return;
    NSHashTable<C27FillMaskState *> *table = objc_getAssociatedObject(layer, &c27FillMaskLayerStatesKey);
    if (!table.count) return;
    for (C27FillMaskState *state in table.allObjects) {
        if (!state || state.writing || !state.slider || !state.fill) continue;
        if (!C27FillMaskResolveRef(state)) continue;
        BOOL isFill = (layer == state.fillLayer);
        BOOL isRef = (layer == state.activeRefLayer);
        if (!isFill && !isRef) continue;

        NSMutableDictionary<NSString *, NSArray<NSString *> *> *keyDict = isFill ? state.fillKeys : state.refKeys;
        NSMutableDictionary<NSString *, NSDictionary *> *baseDict = isFill ? state.fillBaselines : state.refBaselines;
        NSMutableSet<NSString *> *blocked = isFill ? state.blockedFillKeys : state.blockedRefKeys;

        BOOL supported = C27FillMaskClockCompatible(state.activeRefLayer, state.fillLayer) && key.length > 0;
        NSArray<CAAnimation *> *mapped = supported
            ? C27FillMaskMapAnimation(animation, layer, isFill, state.activeRole, &supported)
            : @[];

        state.writing = YES;
        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            C27FillMaskSyncGeometry(state.maskLayer, state.activeRefLayer, state.fillLayer,
                                    state.activeRole, NO);
            C27FillMaskClearFillCornerRadius(state.fillLayer);
            if (!state.fillLayer.mask || state.fillLayer.mask == state.maskLayer)
                state.fillLayer.mask = state.maskLayer;
            if (supported) {
                C27FillMaskRemoveMappedKey(state.maskLayer, keyDict, baseDict, key);
                if (mapped.count) {
                    NSString *prefix = isFill ? @"c27.fm.f." : @"c27.fm.r.";
                    NSMutableArray<NSString *> *installed = [NSMutableArray arrayWithCapacity:mapped.count];
                    for (NSUInteger i = 0; i < mapped.count; i++) {
                        NSString *mk = [NSString stringWithFormat:@"%@%@.%lu", prefix, key, (unsigned long)i];
                        [state.maskLayer addAnimation:mapped[i] forKey:mk];
                        [installed addObject:mk];
                    }
                    keyDict[key] = installed;
                    NSMutableDictionary *base = [NSMutableDictionary dictionary];
                    C27FillMaskCaptureBaseline(animation, layer, base);
                    if (base.count) baseDict[key] = base;
                }
                [blocked removeObject:key];
            } else {
                if (key.length) {
                    C27FillMaskRemoveMappedKey(state.maskLayer, keyDict, baseDict, key);
                    [blocked addObject:key];
                } else {
                    if (isFill) state.blockedUnnamedFill = YES;
                    else state.blockedUnnamedRef = YES;
                }
                C27FillMaskRemoveAllMapped(state.maskLayer, state.fillKeys, state.fillBaselines);
                C27FillMaskRemoveAllMapped(state.maskLayer, state.refKeys, state.refBaselines);
                C27FillMaskSyncGeometry(state.maskLayer, state.activeRefLayer, state.fillLayer,
                                        state.activeRole, YES);
            }
            [CATransaction commit];
        }];
        state.writing = NO;
        if (!supported) C27SliderSyncGeometry(state.slider);
    }
}

static void C27FillMaskLayerRemoved(CALayer *layer, NSString *key, BOOL all) {
    if (!layer || !NSThread.isMainThread) return;
    NSHashTable<C27FillMaskState *> *table = objc_getAssociatedObject(layer, &c27FillMaskLayerStatesKey);
    if (!table.count) return;
    for (C27FillMaskState *state in table.allObjects) {
        if (!state || state.writing || !state.slider || !state.fill) continue;
        BOOL isFill = (layer == state.fillLayer);
        BOOL isRef = (layer == state.activeRefLayer);
        if (!isFill && !isRef) continue;
        state.writing = YES;
        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if (all) {
                if (isFill) {
                    C27FillMaskRemoveAllMapped(state.maskLayer, state.fillKeys, state.fillBaselines);
                    [state.blockedFillKeys removeAllObjects];
                    state.blockedUnnamedFill = NO;
                } else {
                    C27FillMaskRemoveAllMapped(state.maskLayer, state.refKeys, state.refBaselines);
                    [state.blockedRefKeys removeAllObjects];
                    state.blockedUnnamedRef = NO;
                }
            } else if (key.length) {
                if (isFill) {
                    C27FillMaskRemoveMappedKey(state.maskLayer, state.fillKeys, state.fillBaselines, key);
                    [state.blockedFillKeys removeObject:key];
                } else {
                    C27FillMaskRemoveMappedKey(state.maskLayer, state.refKeys, state.refBaselines, key);
                    [state.blockedRefKeys removeObject:key];
                }
            }
            [CATransaction commit];
        }];
        state.writing = NO;
        if (C27FillMaskResolveRef(state)) {
            BOOL stillInFlight = C27GlassLayerInFlight(state.fillLayer) ||
                                 C27GlassLayerInFlight(state.activeRefLayer);
            BOOL fallback = C27FillMaskStateNeedsFallback(state);
            if (fallback || !stillInFlight) {
                C27FillMaskApplyMaskModel(state, fallback || stillInFlight);
            }
        }
    }
}

static BOOL C27FillMaskNeedsPresentation(UIView *slider) {
    if (!slider) return NO;
    UIView *fill = C27PillSliderFillView(slider);
    if (!fill) return NO;
    C27FillMaskState *state = objc_getAssociatedObject(fill, &c27PillFillMaskKey);
    if (!state) return NO;
    if (!C27FillMaskResolveRef(state)) return NO;
    return C27FillMaskStateNeedsFallback(state);
}

// Clip the dynamic-height native white fill (valueIndicatorClippingView) using a
// plain circular CALayer mask driven on CoreAnimation's native clock (zero phase
// lag during dragging, tapping, expand/collapse, and elastic over-pull).
static void C27PillUpdateSliderFillMask(UIView *slider, BOOL usePresentation) {
    C27FillMaskState *state = C27FillMaskEnsureState(slider);
    if (!state) return;
    BOOL fallback = C27FillMaskStateNeedsFallback(state);
    if (fallback) {
        C27FillMaskApplyMaskModel(state, usePresentation);
    } else if (!state.fillKeys.count && !state.refKeys.count) {
        C27FillMaskApplyMaskModel(state, NO);
    } else {
        // Native CA clock animations are actively driving maskLayer at 120Hz;
        // never overwrite with stale presentationLayer samples.
        if (state.fillLayer.cornerRadius != 0 ||
            [state.fillLayer animationForKey:@"cornerRadius"] != nil ||
            (!state.fillLayer.mask && state.maskLayer)) {
            state.writing = YES;
            [UIView performWithoutAnimation:^{
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                C27FillMaskClearFillCornerRadius(state.fillLayer);
                if (!state.fillLayer.mask || state.fillLayer.mask == state.maskLayer)
                    state.fillLayer.mask = state.maskLayer;
                [CATransaction commit];
            }];
            state.writing = NO;
        }
    }
}

static BOOL C27PillSliderIsAnimating(UIView *slider, UIView *refView, UIView *fill) {
    return C27GlassChainInFlight(slider) ||
           (refView && refView != slider && C27GlassChainInFlight(refView)) ||
           (fill && fill != slider && C27GlassChainInFlight(fill));
}

static char c27PillStepMaskKey;

static inline BOOL C27PillFiniteLineRect(CGRect r) {
    return isfinite(r.origin.x) && isfinite(r.origin.y) &&
           isfinite(r.size.width) && isfinite(r.size.height) &&
           r.size.width >= 2.0 && r.size.height > 0.0;
}

// Clip CCUISteppedSliderView's discrete step segments (_stepBackgroundViews)
// and thin horizontal step dividers (_separatorViews, e.g. Timer & Text Size
// top/bottom hairlines that are 0.33pt-1.0pt tall) to the exact inset 50%
// circular capsule matching C27GlassView, without setting clipsToBounds on
// the slider itself (preserving glass rim & outer shadow).
static void C27PillUpdateSteppedSliderMasks(UIView *slider, BOOL usePresentation) {
    if (!NSThread.isMainThread || !C27GlassIs(slider, "CCUISteppedSliderView")) return;
    if (!C27PillSliderShouldBeCapsule(slider)) return;
    UIView *refView = C27PillSliderReferenceView(slider);
    if (!refView || !C27GlassFiniteRect(refView.bounds)) refView = slider;
    CALayer *refLayer = usePresentation ? refView.layer.presentationLayer : refView.layer;
    // Before CoreAnimation commits the first presentation sample during an
    // expand/collapse transition, never overwrite live masks with the already-
    // jumped destination model bounds (which would slice stepped segments into
    // detached rounded half-moons).
    if (usePresentation && !refLayer) return;
    CGRect refBounds = refLayer.bounds;
    if (!C27GlassFiniteRect(refBounds)) return;
    CGFloat shortSide = MIN(refBounds.size.width, refBounds.size.height);
    CGFloat longSide = MAX(refBounds.size.width, refBounds.size.height);
    if (longSide < shortSide * 1.15) return;
    const CGFloat bodyInset = 2.0 / 3.0;
    CGRect insetRef = CGRectInset(refBounds, bodyInset, bodyInset);
    if (!C27GlassFiniteRect(insetRef)) insetRef = refBounds;
    CGFloat insetPill = MIN(insetRef.size.width, insetRef.size.height) * 0.5;
    CGFloat fullPill = shortSide * 0.5;

    id stepsObj = C27GlassIvar(slider, "_stepBackgroundViews");
    if (![stepsObj isKindOfClass:NSArray.class])
        stepsObj = C27FiveObject(slider, sel_registerName("stepBackgroundViews"));
    id sepsObj = C27GlassIvar(slider, "_separatorViews");
    if (![sepsObj isKindOfClass:NSArray.class])
        sepsObj = C27FiveObject(slider, sel_registerName("separatorViews"));
    UIView *fillView = C27PillSliderFillView(slider);
    UIView *glyphView = C27FiveObject(slider, sel_registerName("glyphContainerView"));

    void (^applyLayerCapsuleMask)(CALayer *, BOOL) = ^(CALayer *targetLayer, BOOL clearCornerRadius) {
        if (!targetLayer) return;
        CALayer *sampleTarget = usePresentation ? targetLayer.presentationLayer : targetLayer;
        if (!sampleTarget || !C27PillFiniteLineRect(sampleTarget.bounds)) return;
        CGRect capInTarget = [sampleTarget convertRect:insetRef fromLayer:refLayer];
        if (!C27GlassFiniteRect(capInTarget)) return;
        CALayer *mask = objc_getAssociatedObject(targetLayer, &c27PillStepMaskKey);
        if (!mask) {
            mask = [CALayer layer];
            mask.backgroundColor = UIColor.blackColor.CGColor;
            mask.cornerCurve = kCACornerCurveCircular;
            mask.actions = @{
                @"bounds": NSNull.null, @"position": NSNull.null,
                @"cornerRadius": NSNull.null, @"frame": NSNull.null
            };
            objc_setAssociatedObject(targetLayer, &c27PillStepMaskKey, mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (clearCornerRadius && targetLayer.cornerRadius != 0) targetLayer.cornerRadius = 0;
        if (!CGRectEqualToRect(mask.frame, capInTarget)) mask.frame = capInTarget;
        if (fabs(mask.cornerRadius - insetPill) > 0.01) mask.cornerRadius = insetPill;
        if (mask.cornerCurve != kCACornerCurveCircular) mask.cornerCurve = kCACornerCurveCircular;
        if (!targetLayer.mask || targetLayer.mask == mask) targetLayer.mask = mask;
    };

    void (^applyCapsuleMask)(UIView *, BOOL) = ^(UIView *target, BOOL clearCornerRadius) {
        if (![target isKindOfClass:UIView.class] || ![target isDescendantOfView:slider] ||
            [target isKindOfClass:C27GlassView.class]) return;
        applyLayerCapsuleMask(target.layer, clearCornerRadius);
    };

    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if ([stepsObj isKindOfClass:NSArray.class]) {
            for (UIView *step in (NSArray *)stepsObj) {
                applyCapsuleMask(step, YES);
            }
        }
        if ([sepsObj isKindOfClass:NSArray.class]) {
            for (UIView *sep in (NSArray *)sepsObj) {
                applyCapsuleMask(sep, NO);
            }
        }
        // Traverse up to 3 levels inside the stepped slider to mask every thin
        // horizontal divider view/layer (Timer & Text Size hairlines are 0.33-1pt
        // tall) and upgrade full-height clipping wrappers, excluding C27GlassView.
        NSMutableArray<UIView *> *queue = [NSMutableArray array];
        NSMutableArray<NSNumber *> *depths = [NSMutableArray array];
        for (UIView *sub in slider.subviews) {
            [queue addObject:sub];
            [depths addObject:@1];
        }
        NSUInteger budget = 128;
        while (queue.count && budget--) {
            UIView *node = queue.firstObject; [queue removeObjectAtIndex:0];
            NSUInteger depth = depths.firstObject.unsignedIntegerValue; [depths removeObjectAtIndex:0];
            if ([node isKindOfClass:C27GlassView.class] || node == refView ||
                node == fillView || node == glyphView) continue;
            CALayer *nodeSample = usePresentation ? (node.layer.presentationLayer ?: node.layer) : node.layer;
            if (C27PillFiniteLineRect(nodeSample.bounds)) {
                CGFloat sw = nodeSample.bounds.size.width, sh = nodeSample.bounds.size.height;
                if (sh > 0.0 && sh <= 6.0 && sw >= refBounds.size.width * 0.50 &&
                    ![node isKindOfClass:UILabel.class] && ![node isKindOfClass:UIImageView.class]) {
                    applyCapsuleMask(node, NO);
                    continue;
                }
                if (!usePresentation && depth == 1 && node.layer.cornerRadius > 0 &&
                    fabs(sw - refBounds.size.width) <= 2.0 &&
                    fabs(sh - refBounds.size.height) <= 2.0) {
                    node.layer.cornerCurve = kCACornerCurveCircular;
                    if (fabs(node.layer.cornerRadius - fullPill) > 0.25) node.layer.cornerRadius = fullPill;
                }
            }
            // Mask pure CALayer hairlines owned directly by this container.
            for (CALayer *sublayer in node.layer.sublayers) {
                if (sublayer.delegate && [sublayer.delegate isKindOfClass:UIView.class]) continue;
                CALayer *subSample = usePresentation ? (sublayer.presentationLayer ?: sublayer) : sublayer;
                if (!C27PillFiniteLineRect(subSample.bounds)) continue;
                CGFloat lw = subSample.bounds.size.width, lh = subSample.bounds.size.height;
                if (lh > 0.0 && lh <= 6.0 && lw >= refBounds.size.width * 0.50) {
                    applyLayerCapsuleMask(sublayer, NO);
                }
            }
            if (depth < 3) {
                for (UIView *child in node.subviews) {
                    [queue addObject:child];
                    [depths addObject:@(depth + 1)];
                }
            }
        }
        for (CALayer *sublayer in slider.layer.sublayers) {
            if (sublayer.delegate && [sublayer.delegate isKindOfClass:UIView.class]) continue;
            CALayer *subSample = usePresentation ? (sublayer.presentationLayer ?: sublayer) : sublayer;
            if (!C27PillFiniteLineRect(subSample.bounds)) continue;
            CGFloat lw = subSample.bounds.size.width, lh = subSample.bounds.size.height;
            if (lh > 0.0 && lh <= 6.0 && lw >= refBounds.size.width * 0.50) {
                applyLayerCapsuleMask(sublayer, NO);
            }
        }
        [CATransaction commit];
    }];
}

// Keep background layer & anchor material circular; clip white fill strictly via native CA mask.
static void C27PillApplySliderFillRadiusWithState(UIView *slider, CGFloat radius,
                                                  BOOL withoutAnimation, int knownAnimating) {
    if (!slider || !isfinite(radius) || radius <= 0) return;
    void (^applyTrack)(UIView *) = ^(UIView *v) {
        if (![v isKindOfClass:UIView.class]) return;
        if (v.layer.cornerCurve != kCACornerCurveCircular) v.layer.cornerCurve = kCACornerCurveCircular;
        if (![v.layer animationForKey:@"cornerRadius"] && C27GlassFiniteRect(v.bounds)) {
            CGFloat vMax = MIN(v.bounds.size.width, v.bounds.size.height) * 0.5;
            CGFloat vR = (vMax > 0 && radius > vMax && ![v.layer animationForKey:@"bounds"]) ? vMax : radius;
            if (fabs(v.layer.cornerRadius - vR) > 0.25) v.layer.cornerRadius = vR;
        }
    };
    void (^apply)(void) = ^{
        if (slider.layer.cornerCurve != kCACornerCurveCircular)
            slider.layer.cornerCurve = kCACornerCurveCircular;
        if (slider.layer.cornerRadius > 0 && ![slider.layer animationForKey:@"cornerRadius"] &&
            fabs(slider.layer.cornerRadius - radius) > 0.25) {
            slider.layer.cornerRadius = radius;
        }
        UIView *bg = C27SliderCurrentBackground(slider);
        applyTrack(bg);
        UIView *ref = C27PillSliderReferenceView(slider);
        if (ref && ref != slider && ref != bg) applyTrack(ref);
    };
    if (withoutAnimation) {
        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            apply();
            [CATransaction commit];
        }];
    } else {
        apply();
    }
    BOOL animating;
    if (knownAnimating >= 0) {
        animating = (knownAnimating != 0);
    } else {
        UIView *refView = C27PillSliderReferenceView(slider);
        UIView *fill = C27PillSliderFillView(slider);
        animating = C27PillSliderIsAnimating(slider, refView, fill);
    }
    C27PillUpdateSliderFillMask(slider, animating);
    if (C27GlassIs(slider, "CCUISteppedSliderView")) C27PillUpdateSteppedSliderMasks(slider, animating);
}

static void C27PillApplySliderFillRadius(UIView *slider, CGFloat radius, BOOL withoutAnimation) {
    C27PillApplySliderFillRadiusWithState(slider, radius, withoutAnimation, -1);
}

static IMP c27PillSteppedSliderRadiusOriginal;
static IMP c27PillMediaVolSliderRadiusOriginal;

static void C27PillSetSliderRadiusCommon(UIView *self, SEL cmd, CGFloat radius, IMP original) {
    CGFloat out = radius;
    BOOL capsule = NO;
    if (NSThread.isMainThread && !c27PillSettingSliderRadius && isfinite(radius) && radius > 0) {
        if (C27PillSliderShouldBeCapsule(self)) {
            CGRect b = self.bounds;
            out = C27PillRadiusForSlider(radius, b.size.width, b.size.height);
            capsule = YES;
        }
    }
    if (original) ((void(*)(id, SEL, CGFloat))original)(self, cmd, out);
    if (capsule) C27PillApplySliderFillRadius(self, out, NO);
}

static void C27PillSetSliderRadius(UIView *self, SEL cmd, CGFloat radius) {
    C27PillSetSliderRadiusCommon(self, cmd, radius, c27PillSliderRadiusOriginal);
}

static void C27PillSetMRUSliderRadius(UIView *self, SEL cmd, CGFloat radius) {
    C27PillSetSliderRadiusCommon(self, cmd, radius, c27PillMRUSliderRadiusOriginal);
}

static void C27PillSetSteppedSliderRadius(UIView *self, SEL cmd, CGFloat radius) {
    C27PillSetSliderRadiusCommon(self, cmd, radius, c27PillSteppedSliderRadiusOriginal);
}

static void C27PillSetMediaVolSliderRadius(UIView *self, SEL cmd, CGFloat radius) {
    C27PillSetSliderRadiusCommon(self, cmd, radius, c27PillMediaVolSliderRadiusOriginal);
}

static void C27PillSyncSliderView(UIView *slider) {
    if (!NSThread.isMainThread || !slider) return;
    if (!C27GlassSliderView(slider) && !C27GlassIs(slider, "MRUContinuousSliderView")) return;
    if (!C27PillSliderShouldBeCapsule(slider)) return;
    CGRect b = slider.bounds;
    if (b.size.width < 2 || b.size.height < 2) return;
    CGFloat shortSide = MIN(b.size.width, b.size.height), longSide = MAX(b.size.width, b.size.height);
    if (longSide < shortSide * 1.15) return;
    CGFloat pill = shortSide * 0.5;
    Class cls = object_getClass(slider);
    SEL getR = sel_registerName("continuousSliderCornerRadius");
    SEL setR = sel_registerName("setContinuousSliderCornerRadius:");
    UIView *refView = C27PillSliderReferenceView(slider);
    UIView *fill = C27PillSliderFillView(slider);
    BOOL animating = C27PillSliderIsAnimating(slider, refView, fill);
    if (!animating && C27HookCanInstall(cls, getR, "d", @[]) && C27HookCanInstall(cls, setR, "v", @[@"d"])) {
        CGFloat cur = ((CGFloat(*)(id, SEL))objc_msgSend)(slider, getR);
        if (fabs(cur - pill) > 0.25) {
            [UIView performWithoutAnimation:^{
                c27PillSettingSliderRadius = YES;
                ((void(*)(id, SEL, CGFloat))objc_msgSend)(slider, setR, pill);
                c27PillSettingSliderRadius = NO;
            }];
        }
    }
    if (!animating) C27PillApplySliderFillRadiusWithState(slider, pill, YES, 0);
    else {
        C27PillUpdateSliderFillMask(slider, YES);
        if (C27GlassIs(slider, "CCUISteppedSliderView")) C27PillUpdateSteppedSliderMasks(slider, YES);
    }
}

static void C27PillSyncSliders(UIView *owner) {
    if (!NSThread.isMainThread || !owner) return;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:owner];
    NSUInteger budget = 64;
    while (queue.count && budget--) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (C27GlassSliderView(v) || C27GlassIs(v, "MRUContinuousSliderView")) {
            C27PillSyncSliderView(v);
            continue;
        }
        for (UIView *sub in v.subviews) [queue addObject:sub];
    }
    if (C27GlassIs(owner, "C27BrightnessView")) {
        C27PillSyncSliderView(C27GlassIvar(owner, "_slider"));
        id bgvc = C27GlassIvar(owner, "_background");
        if ([bgvc isKindOfClass:UIViewController.class] && [(UIViewController *)bgvc isViewLoaded]) {
            UIView *bgView = [(UIViewController *)bgvc view];
            if (bgView && bgView != owner) {
                NSMutableArray<UIView *> *bq = [NSMutableArray arrayWithObject:bgView];
                NSUInteger bbudget = 64;
                while (bq.count && bbudget--) {
                    UIView *v = bq.firstObject;
                    [bq removeObjectAtIndex:0];
                    if (C27GlassSliderView(v) || C27GlassIs(v, "MRUContinuousSliderView")) {
                        C27PillSyncSliderView(v);
                        continue;
                    }
                    for (UIView *sub in v.subviews) [bq addObject:sub];
                }
            }
        }
    } else if (C27GlassIs(owner, "C27VolumeView")) {
        id sliders = C27FiveObject(owner, sel_registerName("_sliders"));
        if ([sliders isKindOfClass:NSArray.class])
            for (UIView *s in sliders) C27PillSyncSliderView(s);
        UIView *vol = C27GlassIvar(owner, "_volumeView");
        C27PillSyncSliderView(C27FiveObject(vol, sel_registerName("primarySlider")));
    }
}

static void C27GlassInstallPillRadius(void) {
    static BOOL installed[7];
    Class modCls = objc_getClass("C27ModuleView");
    SEL modSel = sel_registerName("_cornerRadius");
    if (!installed[0] && C27HookCanInstall(modCls, modSel, "d", @[])) {
        installed[0] = YES;
        MSHookMessageEx(modCls, modSel, (IMP)C27PillModuleCornerRadius, &c27PillModuleRadiusOriginal);
    }
    Class btnCls = objc_getClass("C27ButtonModuleView");
    SEL btnSel = sel_registerName("compactRadius");
    if (!installed[1] && C27HookCanInstall(btnCls, btnSel, "d", @[])) {
        installed[1] = YES;
        MSHookMessageEx(btnCls, btnSel, (IMP)C27PillButtonCompactRadius, &c27PillButtonRadiusOriginal);
    }
    Class focCls = objc_getClass("C27FocusView");
    SEL focSel = sel_registerName("_updateBackgroundRadius");
    if (!installed[2] && C27HookCanInstall(focCls, focSel, "v", @[])) {
        installed[2] = YES;
        MSHookMessageEx(focCls, focSel, (IMP)C27PillFocusUpdateRadius, &c27PillFocusRadiusOriginal);
    }
    Class sldCls = objc_getClass("CCUIContinuousSliderView") ?: objc_getClass("CCUIBaseSliderView");
    SEL sldSel = sel_registerName("setContinuousSliderCornerRadius:");
    Method baseM = sldCls ? class_getInstanceMethod(sldCls, sldSel) : NULL;
    if (!installed[3] && C27HookCanInstall(sldCls, sldSel, "v", @[@"d"])) {
        installed[3] = YES;
        MSHookMessageEx(sldCls, sldSel, (IMP)C27PillSetSliderRadius, &c27PillSliderRadiusOriginal);
    }
    Class mruCls = objc_getClass("MRUContinuousSliderView");
    Method mruM = mruCls ? class_getInstanceMethod(mruCls, sldSel) : NULL;
    if (!installed[4] && mruCls && mruCls != sldCls && mruM && mruM != baseM &&
        C27HookCanInstall(mruCls, sldSel, "v", @[@"d"])) {
        installed[4] = YES;
        MSHookMessageEx(mruCls, sldSel, (IMP)C27PillSetMRUSliderRadius, &c27PillMRUSliderRadiusOriginal);
    }
    Class stepCls = objc_getClass("CCUISteppedSliderView");
    Method stepM = stepCls ? class_getInstanceMethod(stepCls, sldSel) : NULL;
    if (!installed[5] && stepCls && stepCls != sldCls && stepM && stepM != baseM && stepM != mruM &&
        C27HookCanInstall(stepCls, sldSel, "v", @[@"d"])) {
        installed[5] = YES;
        MSHookMessageEx(stepCls, sldSel, (IMP)C27PillSetSteppedSliderRadius, &c27PillSteppedSliderRadiusOriginal);
    }
    Class mvCls = objc_getClass("MediaControlsVolumeSliderView");
    Method mvM = mvCls ? class_getInstanceMethod(mvCls, sldSel) : NULL;
    if (!installed[6] && mvCls && mvCls != sldCls && mvM && mvM != baseM && mvM != mruM && mvM != stepM &&
        C27HookCanInstall(mvCls, sldSel, "v", @[@"d"])) {
        installed[6] = YES;
        MSHookMessageEx(mvCls, sldSel, (IMP)C27PillSetMediaVolSliderRadius, &c27PillMediaVolSliderRadiusOriginal);
    }
}
