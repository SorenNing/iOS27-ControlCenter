// Full-capsule (shortSide / 2, circular curve) corner radius for:
// 1) All 1-row (Nx1) and 1-column (1xN) strip modules (buttons, Focus/Uptime,
//    4x1 Connectivity strip, 1-row NowPlaying strip, 4x1 wide C18Tile strips).
//    2x2 / 4x2 multi-row blocks (e.g. large Connectivity / large NowPlaying)
//    and 1x1 circles remain untouched.
// 2) All Brightness/Volume sliders (compact AND expanded, including expanded
//    auxiliary sliders and the native white valueIndicatorClippingView fill).
static inline BOOL C18PillIsStripRatio(CGFloat radius, CGFloat width, CGFloat height) {
    if (!isfinite(radius) || !isfinite(width) || !isfinite(height) || radius <= 0) return NO;
    CGFloat shortSide = MIN(width, height), longSide = MAX(width, height);
    if (shortSide < 2 || shortSide > 110 || longSide < shortSide * 1.25) return NO;
    CGFloat ratio = radius / shortSide;
    return ratio > 0.28 && ratio < 0.44;
}

static inline CGFloat C18PillRadiusForStrip(CGFloat originalRadius, CGFloat width,
                                            CGFloat height, BOOL confirmedStrip) {
    if (!isfinite(originalRadius) || originalRadius <= 0) return originalRadius;
    if (width >= 2 && height >= 2) {
        CGFloat shortSide = MIN(width, height);
        if (confirmedStrip) return shortSide * 0.5;
        if (C18PillIsStripRatio(originalRadius, width, height)) return shortSide * 0.5;
        return originalRadius;
    }
    return confirmedStrip ? originalRadius * (0.5 / 0.35) : originalRadius;
}

// Map both compact and expanded slider radii (native 0.35 * shortSide -> 0.50 * shortSide).
// Handles same-state layout (0.24..0.46), already-capsule idempotency (0.46..0.52),
// and cross-state expand (>0.52) / collapse (<0.24) transitions before bounds update.
static inline CGFloat C18PillRadiusForSlider(CGFloat radius, CGFloat width, CGFloat height) {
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

static BOOL C18PillViewIsExpanded(id view) {
    if (!view) return NO;
    SEL sel = sel_registerName("isExpanded");
    if (!C18HookCanInstall(object_getClass(view), sel, "B", @[])) return NO;
    return ((BOOL(*)(id, SEL))objc_msgSend)(view, sel);
}

static BOOL C18PillModuleSpan(UIView *module, NSInteger *colsOut, NSInteger *rowsOut) {
    if (!C18GlassIs(module, "C18ModuleView")) return NO;
    Class cls = object_getClass(module);
    SEL colsSel = sel_registerName("spanColumns");
    SEL rowsSel = sel_registerName("spanRows");
    if (C18HookCanInstall(cls, colsSel, "q", @[]) && C18HookCanInstall(cls, rowsSel, "q", @[])) {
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

static BOOL C18PillModuleIsStrip(UIView *module) {
    NSInteger cols = 0, rows = 0;
    if (C18PillModuleSpan(module, &cols, &rows))
        return (cols == 1 && rows >= 2) || (rows == 1 && cols >= 2);
    if (!C18GlassIs(module, "C18ModuleView")) return NO;
    SEL sizeSel = sel_registerName("size");
    if (C18HookCanInstall(object_getClass(module), sizeSel, "q", @[])) {
        NSInteger sz = ((NSInteger(*)(id, SEL))objc_msgSend)(module, sizeSel);
        return sz >= 1 && sz <= 3;
    }
    return NO;
}

// Strict 1-row horizontal strip check (excludes 2x2 / 4x2 large blocks).
static BOOL C18PillModuleIsHorizontalMinStrip(UIView *module, CGRect bounds) {
    if (!C18GlassFiniteRect(bounds)) return NO;
    if (bounds.size.height > 110.0 || bounds.size.width < bounds.size.height * 1.25) return NO;
    if (!module) return YES;
    NSInteger cols = 0, rows = 0;
    if (C18PillModuleSpan(module, &cols, &rows)) return rows == 1 && cols >= 2;
    SEL sizeSel = sel_registerName("size");
    if (C18HookCanInstall(object_getClass(module), sizeSel, "q", @[])) {
        NSInteger sz = ((NSInteger(*)(id, SEL))objc_msgSend)(module, sizeSel);
        return sz == 2 || sz == 3;
    }
    return NO;
}

static UIView *C18PillAncestorModule(UIView *view) {
    for (UIView *p = view; p; p = p.superview)
        if (C18GlassIs(p, "C18ModuleView")) return p;
    return nil;
}

static IMP c18PillModuleRadiusOriginal;
static CGFloat C18PillModuleCornerRadius(UIView *self, SEL cmd) {
    CGFloat r = c18PillModuleRadiusOriginal ? ((CGFloat(*)(id, SEL))c18PillModuleRadiusOriginal)(self, cmd) : 0;
    if (!NSThread.isMainThread) return r;
    BOOL strip = C18PillModuleIsStrip(self);
    CGRect b = self.bounds;
    return C18PillRadiusForStrip(r, b.size.width, b.size.height, strip);
}

static IMP c18PillButtonRadiusOriginal;
static CGFloat C18PillButtonCompactRadius(UIView *self, SEL cmd) {
    CGFloat r = c18PillButtonRadiusOriginal ? ((CGFloat(*)(id, SEL))c18PillButtonRadiusOriginal)(self, cmd) : 0;
    if (!NSThread.isMainThread) return r;
    UIView *module = C18PillAncestorModule(self);
    BOOL strip = module ? C18PillModuleIsStrip(module) : NO;
    CGRect b = self.bounds;
    return C18PillRadiusForStrip(r, b.size.width, b.size.height, strip);
}

static void C18PillApplyConnectivityRadius(UIView *self) {
    if (!NSThread.isMainThread || !C18GlassIs(self, "C18ConnectivityView") || C18PillViewIsExpanded(self)) return;
    UIView *module = C18PillAncestorModule(self);
    if (!C18PillModuleIsHorizontalMinStrip(module, self.bounds)) return;
    UIView *bg = C18GlassIvar(self, "_backgroundMaterial");
    if (![bg isKindOfClass:UIView.class] || !C18GlassFiniteRect(bg.bounds)) return;
    CGFloat pill = MIN(bg.bounds.size.width, bg.bounds.size.height) * 0.5;
    if (bg.layer.cornerCurve == kCACornerCurveCircular && fabs(bg.layer.cornerRadius - pill) <= 0.1) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    bg.layer.cornerCurve = kCACornerCurveCircular;
    if (fabs(bg.layer.cornerRadius - pill) > 0.1) bg.layer.cornerRadius = pill;
    [CATransaction commit];
}

static void C18PillApplyNowPlayingRadius(UIView *self) {
    if (!NSThread.isMainThread || !C18GlassIs(self, "C18NowPlayingView") || C18PillViewIsExpanded(self)) return;
    UIView *module = C18PillAncestorModule(self);
    if (!C18PillModuleIsHorizontalMinStrip(module, self.bounds)) return;
    UIView *mat = C18GlassIvar(self, "_material");
    UIView *glow = C18GlassIvar(self, "_glowClip");
    CGRect refBounds = ([mat isKindOfClass:UIView.class] && C18GlassFiniteRect(mat.bounds)) ? mat.bounds : self.bounds;
    if (!C18GlassFiniteRect(refBounds)) return;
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

static void C18PillApplyFocusRadius(UIView *self) {
    if (!NSThread.isMainThread || !C18GlassIs(self, "C18FocusView") || C18PillViewIsExpanded(self)) return;
    CGRect b = self.bounds;
    if (b.size.width < 2 || b.size.height < 2) return;
    UIView *module = C18PillAncestorModule(self);
    UIView *bg = C18GlassIvar(self, "_background");
    BOOL strip = (module && C18PillModuleIsStrip(module)) ||
        (bg && C18PillIsStripRatio(bg.layer.cornerRadius, b.size.width, b.size.height));
    if (!strip) return;
    CGFloat pill = MIN(b.size.width, b.size.height) * 0.5;
    UIView *tile = C18GlassIvar(self, "_tile");
    SEL setR = sel_registerName("setCornerRadius:");
    SEL getR = sel_registerName("cornerRadius");
    if (tile && C18HookCanInstall(object_getClass(tile), setR, "v", @[@"d"])) {
        BOOL needTile = YES;
        if (C18HookCanInstall(object_getClass(tile), getR, "d", @[])) {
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

static IMP c18PillFocusRadiusOriginal;
static void C18PillFocusUpdateRadius(UIView *self, SEL cmd) {
    if (c18PillFocusRadiusOriginal) ((void(*)(id, SEL))c18PillFocusRadiusOriginal)(self, cmd);
    C18PillApplyFocusRadius(self);
}

static void C18PillPrepareTile(UIView *tile) {
    if (!NSThread.isMainThread || !C18GlassIs(tile, "C18Tile")) return;
    Class cls = object_getClass(tile);
    SEL wideSel = sel_registerName("wide");
    SEL setR = sel_registerName("setCornerRadius:");
    if (!C18HookCanInstall(cls, wideSel, "B", @[]) ||
        !C18HookCanInstall(cls, setR, "v", @[@"d"])) return;
    if (!((BOOL(*)(id, SEL))objc_msgSend)(tile, wideSel)) return;
    CGRect b = tile.bounds;
    if (b.size.width < 2 || b.size.height < 2) return;
    if (MAX(b.size.width, b.size.height) < MIN(b.size.width, b.size.height) * 1.25) return;
    ((void(*)(id, SEL, CGFloat))objc_msgSend)(tile, setR, MIN(b.size.width, b.size.height) * 0.5);
}

static BOOL c18PillSettingSliderRadius;
static IMP c18PillSliderRadiusOriginal;
static IMP c18PillMRUSliderRadiusOriginal;

static BOOL C18PillSliderInCC18(UIView *slider) {
    if (!slider) return NO;
    UIView *root = C18GlassIvar(C18FiveLiveShell(), "_root");
    for (UIView *p = slider.superview; p; p = p.superview) {
        if (p == root || C18GlassIs(p, "C18BrightnessView") || C18GlassIs(p, "C18VolumeView")) return YES;
    }
    return NO;
}

static BOOL C18PillSliderShouldBeCapsule(UIView *slider) {
    if (!C18PillSliderInCC18(slider)) return NO;
    UIView *module = C18PillAncestorModule(slider);
    if (module && !C18PillModuleIsStrip(module)) return NO;
    CGRect b = slider.bounds;
    if (b.size.width >= 2 && b.size.height >= 2) {
        CGFloat shortSide = MIN(b.size.width, b.size.height), longSide = MAX(b.size.width, b.size.height);
        if (longSide < shortSide * 1.15) return NO;
    }
    return YES;
}

static CGFloat C18PillSliderCapsuleRadius(UIView *slider, CGRect bounds, CGFloat nativeRadius) {
    if (slider && C18PillSliderShouldBeCapsule(slider) &&
        C18GlassFiniteRect(bounds) &&
        MAX(bounds.size.width, bounds.size.height) >= MIN(bounds.size.width, bounds.size.height) * 1.15) {
        return MIN(bounds.size.width, bounds.size.height) * 0.5;
    }
    return nativeRadius;
}

static char c18PillFillMaskKey;
static char c18FillMaskLayerStatesKey;

@interface C18FillMaskState : NSObject
@property(nonatomic,strong) CALayer *maskLayer;
@property(nonatomic,weak) UIView *slider;
@property(nonatomic,weak) UIView *fill;
@property(nonatomic,weak) CALayer *fillLayer;
@property(nonatomic,weak) CALayer *anchorLayer;
@property(nonatomic,weak) CALayer *parentLayer;
@property(nonatomic,weak) CALayer *activeRefLayer;
@property(nonatomic) C18FillMaskRole activeRole;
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
@implementation C18FillMaskState
- (void)dealloc {
    for (NSNumber *n in _watchedPtrs) C18ClockWatchRemovePtr((uintptr_t)n.unsignedLongLongValue);
    [_watchedPtrs removeAllObjects];
}
@end

static UIView *C18PillSliderFillView(UIView *slider) {
    if (!slider) return nil;
    UIView *fill = C18FiveObject(slider, sel_registerName("valueIndicatorClippingView"));
    if (![fill isKindOfClass:UIView.class]) fill = C18GlassIvar(slider, "_valueIndicatorClippingView");
    return [fill isKindOfClass:UIView.class] ? fill : nil;
}

static UIView *C18PillSliderReferenceView(UIView *slider) {
    if (!slider) return nil;
    C18SliderSelection *selection = objc_getAssociatedObject(slider, &c18SliderSelectionKey);
    UIView *anchor = (selection.binding && selection.binding.sliderOwner == slider) ? selection.binding.anchor : nil;
    if ([anchor isKindOfClass:UIView.class] && anchor.window == slider.window && C18GlassFiniteRect(anchor.bounds))
        return anchor;
    UIView *bg = C18SliderCurrentBackground(slider);
    if ([bg isKindOfClass:UIView.class] && bg.window == slider.window && C18GlassFiniteRect(bg.bounds))
        return bg;
    return slider;
}

static void C18FillMaskRegisterLayer(CALayer *layer, C18FillMaskState *state) {
    if (!layer || !state) return;
    NSHashTable<C18FillMaskState *> *table = objc_getAssociatedObject(layer, &c18FillMaskLayerStatesKey);
    if (!table) {
        table = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(layer, &c18FillMaskLayerStatesKey, table, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSNumber *key = @((unsigned long long)(uintptr_t)(__bridge void *)layer);
    if (!state.watchedPtrs) state.watchedPtrs = [NSMutableSet set];
    if (![table containsObject:state]) {
        [table addObject:state];
    }
    if (![state.watchedPtrs containsObject:key]) {
        [state.watchedPtrs addObject:key];
        C18ClockWatchAdd(layer);
    }
}

static void C18FillMaskUnregisterLayer(CALayer *layer, C18FillMaskState *state) {
    if (!layer || !state) return;
    NSHashTable<C18FillMaskState *> *table = objc_getAssociatedObject(layer, &c18FillMaskLayerStatesKey);
    [table removeObject:state];
    NSNumber *key = @((unsigned long long)(uintptr_t)(__bridge void *)layer);
    if ([state.watchedPtrs containsObject:key]) {
        [state.watchedPtrs removeObject:key];
        C18ClockWatchRemove(layer);
    }
}

static void C18FillMaskRemoveMappedKey(CALayer *mask,
                                       NSMutableDictionary<NSString *, NSArray<NSString *> *> *dict,
                                       NSMutableDictionary<NSString *, NSDictionary *> *baselines,
                                       NSString *key) {
    if (!key.length) return;
    NSArray<NSString *> *installed = dict[key];
    for (NSString *mk in installed) [mask removeAnimationForKey:mk];
    [dict removeObjectForKey:key];
    [baselines removeObjectForKey:key];
}

static void C18FillMaskRemoveAllMapped(CALayer *mask,
                                       NSMutableDictionary<NSString *, NSArray<NSString *> *> *dict,
                                       NSMutableDictionary<NSString *, NSDictionary *> *baselines) {
    for (NSArray<NSString *> *installed in dict.allValues) {
        for (NSString *mk in installed) [mask removeAnimationForKey:mk];
    }
    [dict removeAllObjects];
    [baselines removeAllObjects];
}

static void C18FillMaskCaptureBaseline(CAAnimation *anim, CALayer *source, NSMutableDictionary *out) {
    if ([anim isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation *child in ((CAAnimationGroup *)anim).animations)
            C18FillMaskCaptureBaseline(child, source, out);
    } else if ([anim isKindOfClass:CAPropertyAnimation.class]) {
        CAPropertyAnimation *p = (CAPropertyAnimation *)anim;
        if (!p.additive && C18FillAnimDims(p.keyPath)) {
            id val = [source valueForKeyPath:p.keyPath];
            if (val) out[p.keyPath] = val;
        }
    }
}

static BOOL C18FillMaskBaselineDrifted(CALayer *source, NSDictionary *base) {
    for (NSString *path in base) {
        id cur = [source valueForKeyPath:path];
        id exp = base[path];
        if (cur == exp) continue;
        NSUInteger dims = C18FillAnimDims(path);
        CGFloat va[4] = {0}, vb[4] = {0};
        if (dims && C18FillAnimRead(cur, path, va) && C18FillAnimRead(exp, path, vb)) {
            for (NSUInteger i = 0; i < dims; i++) if (fabs(va[i] - vb[i]) > 1e-4) return YES;
        } else if (![cur isEqual:exp]) {
            return YES;
        }
    }
    return NO;
}

static BOOL C18FillMaskClockCompatible(CALayer *refLayer, CALayer *fillLayer) {
    if (!c18SliderNativeClockAvailable || !refLayer || !fillLayer) return NO;
    if (!CATransform3DIsIdentity(refLayer.transform) || !CATransform3DIsIdentity(fillLayer.transform)) return NO;
    if (!CATransform3DIsIdentity(refLayer.sublayerTransform) || !CATransform3DIsIdentity(fillLayer.sublayerTransform)) return NO;
    return fabs(refLayer.speed - fillLayer.speed) <= 1e-6 &&
           fabs(refLayer.timeOffset - fillLayer.timeOffset) <= 1e-6 &&
           fabs(refLayer.beginTime - fillLayer.beginTime) <= 1e-6;
}

static void C18FillMaskPruneStateKeys(C18FillMaskState *state) {
    if (!state) return;
    NSSet<NSString *> *fCur = [NSSet setWithArray:state.fillLayer.animationKeys ?: @[]];
    for (NSString *k in state.blockedFillKeys.allObjects)
        if (![fCur containsObject:k]) [state.blockedFillKeys removeObject:k];
    for (NSString *k in state.fillKeys.allKeys)
        if (![fCur containsObject:k])
            C18FillMaskRemoveMappedKey(state.maskLayer, state.fillKeys, state.fillBaselines, k);
    if (!C18SliderClockHasGeometry(state.fillLayer)) state.blockedUnnamedFill = NO;

    NSSet<NSString *> *rCur = [NSSet setWithArray:state.activeRefLayer.animationKeys ?: @[]];
    for (NSString *k in state.blockedRefKeys.allObjects)
        if (![rCur containsObject:k]) [state.blockedRefKeys removeObject:k];
    for (NSString *k in state.refKeys.allKeys)
        if (![rCur containsObject:k])
            C18FillMaskRemoveMappedKey(state.maskLayer, state.refKeys, state.refBaselines, k);
    if (!C18SliderClockHasGeometry(state.activeRefLayer)) state.blockedUnnamedRef = NO;
}

static BOOL C18FillMaskResolveRef(C18FillMaskState *state) {
    if (!state || !state.slider || !state.fill || !state.fillLayer) return NO;
    UIView *anchorView = C18PillSliderReferenceView(state.slider);
    CALayer *anchorLayer = (anchorView && anchorView != state.slider) ? anchorView.layer : nil;
    CALayer *parentLayer = state.fill.superview.layer;
    if (anchorLayer != state.anchorLayer) {
        if (state.anchorLayer && state.anchorLayer != state.fillLayer && state.anchorLayer != state.parentLayer)
            C18FillMaskUnregisterLayer(state.anchorLayer, state);
        state.anchorLayer = anchorLayer;
        if (anchorLayer) C18FillMaskRegisterLayer(anchorLayer, state);
    }
    if (parentLayer != state.parentLayer) {
        if (state.parentLayer && state.parentLayer != state.fillLayer && state.parentLayer != state.anchorLayer)
            C18FillMaskUnregisterLayer(state.parentLayer, state);
        state.parentLayer = parentLayer;
        if (parentLayer) C18FillMaskRegisterLayer(parentLayer, state);
    }

    CALayer *targetRef = nil;
    C18FillMaskRole targetRole = C18FillMaskRoleSibling;
    if (anchorLayer && anchorLayer.superlayer == state.fillLayer.superlayer) {
        targetRef = anchorLayer;
        targetRole = C18FillMaskRoleSibling;
    } else if (parentLayer && parentLayer == state.fillLayer.superlayer) {
        targetRef = parentLayer;
        targetRole = C18FillMaskRoleParent;
    } else if (anchorLayer && C18FillMaskLayerRoot(anchorLayer) == C18FillMaskLayerRoot(state.fillLayer)) {
        targetRef = anchorLayer;
        targetRole = C18FillMaskRoleSibling;
    } else {
        return NO;
    }

    if (targetRef != state.activeRefLayer || targetRole != state.activeRole) {
        C18FillMaskRemoveAllMapped(state.maskLayer, state.refKeys, state.refBaselines);
        [state.blockedRefKeys removeAllObjects];
        state.blockedUnnamedRef = NO;
        state.activeRefLayer = targetRef;
        state.activeRole = targetRole;
        for (NSString *k in targetRef.animationKeys) {
            if (C18GlassGeometryAnimation([targetRef animationForKey:k])) {
                [state.blockedRefKeys addObject:k];
            }
        }
    }
    return state.activeRefLayer != nil;
}

static BOOL C18FillMaskStateNeedsFallback(C18FillMaskState *state) {
    if (!state || !state.fillLayer || !state.activeRefLayer) return NO;
    C18FillMaskPruneStateKeys(state);
    if (state.blockedFillKeys.count || state.blockedRefKeys.count ||
        state.blockedUnnamedFill || state.blockedUnnamedRef) return YES;
    BOOL hasActive = C18SliderClockHasGeometry(state.fillLayer) || C18SliderClockHasGeometry(state.activeRefLayer);
    if (hasActive && !C18FillMaskClockCompatible(state.activeRefLayer, state.fillLayer)) return YES;
    for (NSString *k in state.fillKeys) {
        NSDictionary *base = state.fillBaselines[k];
        if (base.count && C18FillMaskBaselineDrifted(state.fillLayer, base)) return YES;
    }
    for (NSString *k in state.refKeys) {
        NSDictionary *base = state.refBaselines[k];
        if (base.count && C18FillMaskBaselineDrifted(state.activeRefLayer, base)) return YES;
    }
    // Check if an unmirrored geometry animation slipped onto either layer.
    for (NSString *k in state.fillLayer.animationKeys) {
        CAAnimation *a = [state.fillLayer animationForKey:k];
        if (!state.fillKeys[k] && C18GlassGeometryAnimation(a)) {
            BOOL ok = YES;
            NSArray *m = C18FillMaskMapAnimation(a, state.fillLayer, YES, state.activeRole, &ok);
            if (!ok || m.count) return YES;
        }
    }
    for (NSString *k in state.activeRefLayer.animationKeys) {
        CAAnimation *a = [state.activeRefLayer animationForKey:k];
        if (!state.refKeys[k] && C18GlassGeometryAnimation(a)) {
            BOOL ok = YES;
            NSArray *m = C18FillMaskMapAnimation(a, state.activeRefLayer, NO, state.activeRole, &ok);
            if (!ok || m.count) return YES;
        }
    }
    return NO;
}

static void C18FillMaskApplyMaskModel(C18FillMaskState *state, BOOL usePresentation) {
    if (!state || state.writing || !state.fill || !state.fillLayer || !state.activeRefLayer) return;
    state.writing = YES;
    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (usePresentation) {
            C18FillMaskRemoveAllMapped(state.maskLayer, state.fillKeys, state.fillBaselines);
            C18FillMaskRemoveAllMapped(state.maskLayer, state.refKeys, state.refBaselines);
        }
        if (C18FillMaskSyncGeometry(state.maskLayer, state.activeRefLayer, state.fillLayer,
                                    state.activeRole, usePresentation)) {
            if (state.fillLayer.cornerRadius != 0) state.fillLayer.cornerRadius = 0;
            if (!state.fillLayer.mask || state.fillLayer.mask == state.maskLayer)
                state.fillLayer.mask = state.maskLayer;
        }
        [CATransaction commit];
    }];
    state.writing = NO;
}

static C18FillMaskState *C18FillMaskEnsureState(UIView *slider) {
    if (!NSThread.isMainThread || !slider) return nil;
    if (!C18GlassSliderView(slider) && !C18GlassIs(slider, "MRUContinuousSliderView")) return nil;
    if (!C18PillSliderShouldBeCapsule(slider)) return nil;
    UIView *fill = C18PillSliderFillView(slider);
    if (!fill) return nil;

    C18FillMaskState *state = objc_getAssociatedObject(fill, &c18PillFillMaskKey);
    if (!state) {
        state = [C18FillMaskState new];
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
        objc_setAssociatedObject(fill, &c18PillFillMaskKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        C18FillMaskRegisterLayer(fill.layer, state);
        for (NSString *k in fill.layer.animationKeys) {
            if (C18GlassGeometryAnimation([fill.layer animationForKey:k])) {
                [state.blockedFillKeys addObject:k];
            }
        }
    } else {
        state.slider = slider;
        state.fill = fill;
        if (state.fillLayer != fill.layer) {
            C18FillMaskUnregisterLayer(state.fillLayer, state);
            state.fillLayer = fill.layer;
            C18FillMaskRegisterLayer(fill.layer, state);
        }
    }
    if (!C18FillMaskResolveRef(state)) return nil;
    return state;
}

static BOOL C18FillMaskHasLayerHook(CALayer *layer) {
    if (!layer) return NO;
    NSHashTable<C18FillMaskState *> *table = objc_getAssociatedObject(layer, &c18FillMaskLayerStatesKey);
    return table.count > 0;
}

static void C18FillMaskLayerChanged(CALayer *layer) {
    if (!layer || !NSThread.isMainThread) return;
    NSHashTable<C18FillMaskState *> *table = objc_getAssociatedObject(layer, &c18FillMaskLayerStatesKey);
    if (!table.count) return;
    for (C18FillMaskState *state in table.allObjects) {
        if (!state || state.writing || !state.slider || !state.fill) continue;
        if (!C18FillMaskResolveRef(state)) continue;
        if (layer != state.fillLayer && layer != state.activeRefLayer) continue;
        // During a UIKit animation block, setPosition:/setBounds: fires BEFORE
        // addAnimation:forKey:. Keep existing mirrored animations intact unless
        // an unsupported/pre-existing blocked key already forced fallback.
        BOOL blocked = state.blockedFillKeys.count || state.blockedRefKeys.count ||
                       state.blockedUnnamedFill || state.blockedUnnamedRef;
        C18FillMaskApplyMaskModel(state, blocked);
    }
}

static void C18FillMaskLayerAdded(CALayer *layer, CAAnimation *animation, NSString *key) {
    if (!layer || !animation || !NSThread.isMainThread || !C18SliderAnimationHasGeometry(animation)) return;
    NSHashTable<C18FillMaskState *> *table = objc_getAssociatedObject(layer, &c18FillMaskLayerStatesKey);
    if (!table.count) return;
    for (C18FillMaskState *state in table.allObjects) {
        if (!state || state.writing || !state.slider || !state.fill) continue;
        if (!C18FillMaskResolveRef(state)) continue;
        BOOL isFill = (layer == state.fillLayer);
        BOOL isRef = (layer == state.activeRefLayer);
        if (!isFill && !isRef) continue;

        NSMutableDictionary<NSString *, NSArray<NSString *> *> *keyDict = isFill ? state.fillKeys : state.refKeys;
        NSMutableDictionary<NSString *, NSDictionary *> *baseDict = isFill ? state.fillBaselines : state.refBaselines;
        NSMutableSet<NSString *> *blocked = isFill ? state.blockedFillKeys : state.blockedRefKeys;

        BOOL supported = C18FillMaskClockCompatible(state.activeRefLayer, state.fillLayer) && key.length > 0;
        NSArray<CAAnimation *> *mapped = supported
            ? C18FillMaskMapAnimation(animation, layer, isFill, state.activeRole, &supported)
            : @[];

        state.writing = YES;
        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            C18FillMaskSyncGeometry(state.maskLayer, state.activeRefLayer, state.fillLayer,
                                    state.activeRole, NO);
            if (state.fillLayer.cornerRadius != 0) state.fillLayer.cornerRadius = 0;
            if (!state.fillLayer.mask || state.fillLayer.mask == state.maskLayer)
                state.fillLayer.mask = state.maskLayer;
            if (supported) {
                C18FillMaskRemoveMappedKey(state.maskLayer, keyDict, baseDict, key);
                if (mapped.count) {
                    NSString *prefix = isFill ? @"c18.fm.f." : @"c18.fm.r.";
                    NSMutableArray<NSString *> *installed = [NSMutableArray arrayWithCapacity:mapped.count];
                    for (NSUInteger i = 0; i < mapped.count; i++) {
                        NSString *mk = [NSString stringWithFormat:@"%@%@.%lu", prefix, key, (unsigned long)i];
                        [state.maskLayer addAnimation:mapped[i] forKey:mk];
                        [installed addObject:mk];
                    }
                    keyDict[key] = installed;
                    NSMutableDictionary *base = [NSMutableDictionary dictionary];
                    C18FillMaskCaptureBaseline(animation, layer, base);
                    if (base.count) baseDict[key] = base;
                }
                [blocked removeObject:key];
            } else {
                if (key.length) {
                    C18FillMaskRemoveMappedKey(state.maskLayer, keyDict, baseDict, key);
                    [blocked addObject:key];
                } else {
                    if (isFill) state.blockedUnnamedFill = YES;
                    else state.blockedUnnamedRef = YES;
                }
                C18FillMaskRemoveAllMapped(state.maskLayer, state.fillKeys, state.fillBaselines);
                C18FillMaskRemoveAllMapped(state.maskLayer, state.refKeys, state.refBaselines);
                C18FillMaskSyncGeometry(state.maskLayer, state.activeRefLayer, state.fillLayer,
                                        state.activeRole, YES);
            }
            [CATransaction commit];
        }];
        state.writing = NO;
        if (!supported) C18SliderSyncGeometry(state.slider);
    }
}

static void C18FillMaskLayerRemoved(CALayer *layer, NSString *key, BOOL all) {
    if (!layer || !NSThread.isMainThread) return;
    NSHashTable<C18FillMaskState *> *table = objc_getAssociatedObject(layer, &c18FillMaskLayerStatesKey);
    if (!table.count) return;
    for (C18FillMaskState *state in table.allObjects) {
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
                    C18FillMaskRemoveAllMapped(state.maskLayer, state.fillKeys, state.fillBaselines);
                    [state.blockedFillKeys removeAllObjects];
                    state.blockedUnnamedFill = NO;
                } else {
                    C18FillMaskRemoveAllMapped(state.maskLayer, state.refKeys, state.refBaselines);
                    [state.blockedRefKeys removeAllObjects];
                    state.blockedUnnamedRef = NO;
                }
            } else if (key.length) {
                if (isFill) {
                    C18FillMaskRemoveMappedKey(state.maskLayer, state.fillKeys, state.fillBaselines, key);
                    [state.blockedFillKeys removeObject:key];
                } else {
                    C18FillMaskRemoveMappedKey(state.maskLayer, state.refKeys, state.refBaselines, key);
                    [state.blockedRefKeys removeObject:key];
                }
            }
            [CATransaction commit];
        }];
        state.writing = NO;
        if (C18FillMaskResolveRef(state)) {
            BOOL fallback = C18FillMaskStateNeedsFallback(state);
            C18FillMaskApplyMaskModel(state, fallback);
        }
    }
}

static BOOL C18FillMaskNeedsPresentation(UIView *slider) {
    if (!slider) return NO;
    UIView *fill = C18PillSliderFillView(slider);
    if (!fill) return NO;
    C18FillMaskState *state = objc_getAssociatedObject(fill, &c18PillFillMaskKey);
    if (!state) return NO;
    if (!C18FillMaskResolveRef(state)) return NO;
    return C18FillMaskStateNeedsFallback(state);
}

// Clip the dynamic-height native white fill (valueIndicatorClippingView) using a
// plain circular CALayer mask driven on CoreAnimation's native clock (zero phase
// lag during dragging, tapping, expand/collapse, and elastic over-pull).
static void C18PillUpdateSliderFillMask(UIView *slider, BOOL usePresentation) {
    C18FillMaskState *state = C18FillMaskEnsureState(slider);
    if (!state) return;
    BOOL fallback = C18FillMaskStateNeedsFallback(state);
    if (fallback) {
        C18FillMaskApplyMaskModel(state, usePresentation);
    } else if (!state.fillKeys.count && !state.refKeys.count) {
        C18FillMaskApplyMaskModel(state, NO);
    } else {
        // Native CA clock animations are actively driving maskLayer at 120Hz;
        // never overwrite with stale presentationLayer samples.
        if (state.fillLayer.cornerRadius != 0 ||
            (!state.fillLayer.mask && state.maskLayer)) {
            [UIView performWithoutAnimation:^{
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                if (state.fillLayer.cornerRadius != 0) state.fillLayer.cornerRadius = 0;
                if (!state.fillLayer.mask || state.fillLayer.mask == state.maskLayer)
                    state.fillLayer.mask = state.maskLayer;
                [CATransaction commit];
            }];
        }
    }
}

static BOOL C18PillSliderIsAnimating(UIView *slider, UIView *refView, UIView *fill) {
    return C18GlassChainInFlight(slider) ||
           (refView && refView != slider && C18GlassChainInFlight(refView)) ||
           (fill && fill != slider && C18GlassChainInFlight(fill));
}

static char c18PillStepMaskKey;

// Clip CCUISteppedSliderView's discrete step segments (_stepBackgroundViews,
// e.g. expanded Flashlight bottom "off" and top lit segments) to the exact
// inset 50% circular capsule matching C18GlassView, without setting
// clipsToBounds on the slider itself (preserving glass rim & outer shadow).
static void C18PillUpdateSteppedSliderMasks(UIView *slider) {
    if (!NSThread.isMainThread || !C18GlassIs(slider, "CCUISteppedSliderView")) return;
    if (!C18PillSliderShouldBeCapsule(slider)) return;
    UIView *refView = C18PillSliderReferenceView(slider);
    if (!refView || !C18GlassFiniteRect(refView.bounds)) refView = slider;
    CGRect refBounds = refView.bounds;
    if (!C18GlassFiniteRect(refBounds)) return;
    CGFloat shortSide = MIN(refBounds.size.width, refBounds.size.height);
    CGFloat longSide = MAX(refBounds.size.width, refBounds.size.height);
    if (longSide < shortSide * 1.15) return;
    const CGFloat bodyInset = 2.0 / 3.0;
    CGRect insetRef = CGRectInset(refBounds, bodyInset, bodyInset);
    if (!C18GlassFiniteRect(insetRef)) insetRef = refBounds;
    CGFloat insetPill = MIN(insetRef.size.width, insetRef.size.height) * 0.5;
    CGFloat fullPill = shortSide * 0.5;

    id stepsObj = C18GlassIvar(slider, "_stepBackgroundViews");
    if (![stepsObj isKindOfClass:NSArray.class])
        stepsObj = C18FiveObject(slider, sel_registerName("stepBackgroundViews"));
    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if ([stepsObj isKindOfClass:NSArray.class]) {
            for (UIView *step in (NSArray *)stepsObj) {
                if (![step isKindOfClass:UIView.class] || ![step isDescendantOfView:slider] ||
                    !C18GlassFiniteRect(step.bounds)) continue;
                CGRect capInStep = [step convertRect:insetRef fromView:refView];
                if (!C18GlassFiniteRect(capInStep)) continue;
                CALayer *mask = objc_getAssociatedObject(step, &c18PillStepMaskKey);
                if (!mask) {
                    mask = [CALayer layer];
                    mask.backgroundColor = UIColor.blackColor.CGColor;
                    mask.cornerCurve = kCACornerCurveCircular;
                    mask.actions = @{
                        @"bounds": NSNull.null, @"position": NSNull.null,
                        @"cornerRadius": NSNull.null, @"frame": NSNull.null
                    };
                    objc_setAssociatedObject(step, &c18PillStepMaskKey, mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (step.layer.cornerRadius != 0) step.layer.cornerRadius = 0;
                if (!CGRectEqualToRect(mask.frame, capInStep)) mask.frame = capInStep;
                if (fabs(mask.cornerRadius - insetPill) > 0.01) mask.cornerRadius = insetPill;
                if (mask.cornerCurve != kCACornerCurveCircular) mask.cornerCurve = kCACornerCurveCircular;
                if (!step.layer.mask || step.layer.mask == mask) step.layer.mask = mask;
            }
        }
        // Also upgrade any full-height clipping container inside the stepped slider
        // (excluding C18GlassView so outer rim/shadow stay unclipped).
        for (UIView *sub in slider.subviews) {
            if ([sub isKindOfClass:C18GlassView.class] || !C18GlassFiniteRect(sub.bounds)) continue;
            if (sub.layer.cornerRadius > 0 &&
                fabs(sub.bounds.size.width - refBounds.size.width) <= 2.0 &&
                fabs(sub.bounds.size.height - refBounds.size.height) <= 2.0) {
                sub.layer.cornerCurve = kCACornerCurveCircular;
                if (fabs(sub.layer.cornerRadius - fullPill) > 0.25) sub.layer.cornerRadius = fullPill;
            }
        }
        [CATransaction commit];
    }];
}

// Keep background layer & anchor material circular; clip white fill strictly via native CA mask.
static void C18PillApplySliderFillRadiusWithState(UIView *slider, CGFloat radius,
                                                  BOOL withoutAnimation, int knownAnimating) {
    if (!slider || !isfinite(radius) || radius <= 0) return;
    void (^applyTrack)(UIView *) = ^(UIView *v) {
        if (![v isKindOfClass:UIView.class]) return;
        if (v.layer.cornerCurve != kCACornerCurveCircular) v.layer.cornerCurve = kCACornerCurveCircular;
        if (![v.layer animationForKey:@"cornerRadius"] && C18GlassFiniteRect(v.bounds)) {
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
        UIView *bg = C18SliderCurrentBackground(slider);
        applyTrack(bg);
        UIView *ref = C18PillSliderReferenceView(slider);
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
        UIView *refView = C18PillSliderReferenceView(slider);
        UIView *fill = C18PillSliderFillView(slider);
        animating = C18PillSliderIsAnimating(slider, refView, fill);
    }
    C18PillUpdateSliderFillMask(slider, animating);
    if (C18GlassIs(slider, "CCUISteppedSliderView")) C18PillUpdateSteppedSliderMasks(slider);
}

static void C18PillApplySliderFillRadius(UIView *slider, CGFloat radius, BOOL withoutAnimation) {
    C18PillApplySliderFillRadiusWithState(slider, radius, withoutAnimation, -1);
}

static IMP c18PillSteppedSliderRadiusOriginal;
static IMP c18PillMediaVolSliderRadiusOriginal;

static void C18PillSetSliderRadiusCommon(UIView *self, SEL cmd, CGFloat radius, IMP original) {
    CGFloat out = radius;
    BOOL capsule = NO;
    if (NSThread.isMainThread && !c18PillSettingSliderRadius && isfinite(radius) && radius > 0) {
        if (C18PillSliderShouldBeCapsule(self)) {
            CGRect b = self.bounds;
            out = C18PillRadiusForSlider(radius, b.size.width, b.size.height);
            capsule = YES;
        }
    }
    if (original) ((void(*)(id, SEL, CGFloat))original)(self, cmd, out);
    if (capsule) C18PillApplySliderFillRadius(self, out, NO);
}

static void C18PillSetSliderRadius(UIView *self, SEL cmd, CGFloat radius) {
    C18PillSetSliderRadiusCommon(self, cmd, radius, c18PillSliderRadiusOriginal);
}

static void C18PillSetMRUSliderRadius(UIView *self, SEL cmd, CGFloat radius) {
    C18PillSetSliderRadiusCommon(self, cmd, radius, c18PillMRUSliderRadiusOriginal);
}

static void C18PillSetSteppedSliderRadius(UIView *self, SEL cmd, CGFloat radius) {
    C18PillSetSliderRadiusCommon(self, cmd, radius, c18PillSteppedSliderRadiusOriginal);
}

static void C18PillSetMediaVolSliderRadius(UIView *self, SEL cmd, CGFloat radius) {
    C18PillSetSliderRadiusCommon(self, cmd, radius, c18PillMediaVolSliderRadiusOriginal);
}

static void C18PillSyncSliderView(UIView *slider) {
    if (!NSThread.isMainThread || !slider) return;
    if (!C18GlassSliderView(slider) && !C18GlassIs(slider, "MRUContinuousSliderView")) return;
    if (!C18PillSliderShouldBeCapsule(slider)) return;
    CGRect b = slider.bounds;
    if (b.size.width < 2 || b.size.height < 2) return;
    CGFloat shortSide = MIN(b.size.width, b.size.height), longSide = MAX(b.size.width, b.size.height);
    if (longSide < shortSide * 1.15) return;
    CGFloat pill = shortSide * 0.5;
    Class cls = object_getClass(slider);
    SEL getR = sel_registerName("continuousSliderCornerRadius");
    SEL setR = sel_registerName("setContinuousSliderCornerRadius:");
    UIView *refView = C18PillSliderReferenceView(slider);
    UIView *fill = C18PillSliderFillView(slider);
    BOOL animating = C18PillSliderIsAnimating(slider, refView, fill);
    if (!animating && C18HookCanInstall(cls, getR, "d", @[]) && C18HookCanInstall(cls, setR, "v", @[@"d"])) {
        CGFloat cur = ((CGFloat(*)(id, SEL))objc_msgSend)(slider, getR);
        if (fabs(cur - pill) > 0.25) {
            [UIView performWithoutAnimation:^{
                c18PillSettingSliderRadius = YES;
                ((void(*)(id, SEL, CGFloat))objc_msgSend)(slider, setR, pill);
                c18PillSettingSliderRadius = NO;
            }];
        }
    }
    if (!animating) C18PillApplySliderFillRadiusWithState(slider, pill, YES, 0);
    else {
        C18PillUpdateSliderFillMask(slider, YES);
        if (C18GlassIs(slider, "CCUISteppedSliderView")) C18PillUpdateSteppedSliderMasks(slider);
    }
}

static void C18PillSyncSliders(UIView *owner) {
    if (!NSThread.isMainThread || !owner) return;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:owner];
    NSUInteger budget = 64;
    while (queue.count && budget--) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (C18GlassSliderView(v) || C18GlassIs(v, "MRUContinuousSliderView")) {
            C18PillSyncSliderView(v);
            continue;
        }
        for (UIView *sub in v.subviews) [queue addObject:sub];
    }
    if (C18GlassIs(owner, "C18BrightnessView")) {
        C18PillSyncSliderView(C18GlassIvar(owner, "_slider"));
        id bgvc = C18GlassIvar(owner, "_background");
        if ([bgvc isKindOfClass:UIViewController.class] && [(UIViewController *)bgvc isViewLoaded]) {
            UIView *bgView = [(UIViewController *)bgvc view];
            if (bgView && bgView != owner) {
                NSMutableArray<UIView *> *bq = [NSMutableArray arrayWithObject:bgView];
                NSUInteger bbudget = 64;
                while (bq.count && bbudget--) {
                    UIView *v = bq.firstObject;
                    [bq removeObjectAtIndex:0];
                    if (C18GlassSliderView(v) || C18GlassIs(v, "MRUContinuousSliderView")) {
                        C18PillSyncSliderView(v);
                        continue;
                    }
                    for (UIView *sub in v.subviews) [bq addObject:sub];
                }
            }
        }
    } else if (C18GlassIs(owner, "C18VolumeView")) {
        id sliders = C18FiveObject(owner, sel_registerName("_sliders"));
        if ([sliders isKindOfClass:NSArray.class])
            for (UIView *s in sliders) C18PillSyncSliderView(s);
        UIView *vol = C18GlassIvar(owner, "_volumeView");
        C18PillSyncSliderView(C18FiveObject(vol, sel_registerName("primarySlider")));
    }
}

static void C18GlassInstallPillRadius(void) {
    static BOOL installed[7];
    Class modCls = objc_getClass("C18ModuleView");
    SEL modSel = sel_registerName("_cornerRadius");
    if (!installed[0] && C18HookCanInstall(modCls, modSel, "d", @[])) {
        installed[0] = YES;
        MSHookMessageEx(modCls, modSel, (IMP)C18PillModuleCornerRadius, &c18PillModuleRadiusOriginal);
    }
    Class btnCls = objc_getClass("C18ButtonModuleView");
    SEL btnSel = sel_registerName("compactRadius");
    if (!installed[1] && C18HookCanInstall(btnCls, btnSel, "d", @[])) {
        installed[1] = YES;
        MSHookMessageEx(btnCls, btnSel, (IMP)C18PillButtonCompactRadius, &c18PillButtonRadiusOriginal);
    }
    Class focCls = objc_getClass("C18FocusView");
    SEL focSel = sel_registerName("_updateBackgroundRadius");
    if (!installed[2] && C18HookCanInstall(focCls, focSel, "v", @[])) {
        installed[2] = YES;
        MSHookMessageEx(focCls, focSel, (IMP)C18PillFocusUpdateRadius, &c18PillFocusRadiusOriginal);
    }
    Class sldCls = objc_getClass("CCUIContinuousSliderView") ?: objc_getClass("CCUIBaseSliderView");
    SEL sldSel = sel_registerName("setContinuousSliderCornerRadius:");
    Method baseM = sldCls ? class_getInstanceMethod(sldCls, sldSel) : NULL;
    if (!installed[3] && C18HookCanInstall(sldCls, sldSel, "v", @[@"d"])) {
        installed[3] = YES;
        MSHookMessageEx(sldCls, sldSel, (IMP)C18PillSetSliderRadius, &c18PillSliderRadiusOriginal);
    }
    Class mruCls = objc_getClass("MRUContinuousSliderView");
    Method mruM = mruCls ? class_getInstanceMethod(mruCls, sldSel) : NULL;
    if (!installed[4] && mruCls && mruCls != sldCls && mruM && mruM != baseM &&
        C18HookCanInstall(mruCls, sldSel, "v", @[@"d"])) {
        installed[4] = YES;
        MSHookMessageEx(mruCls, sldSel, (IMP)C18PillSetMRUSliderRadius, &c18PillMRUSliderRadiusOriginal);
    }
    Class stepCls = objc_getClass("CCUISteppedSliderView");
    Method stepM = stepCls ? class_getInstanceMethod(stepCls, sldSel) : NULL;
    if (!installed[5] && stepCls && stepCls != sldCls && stepM && stepM != baseM && stepM != mruM &&
        C18HookCanInstall(stepCls, sldSel, "v", @[@"d"])) {
        installed[5] = YES;
        MSHookMessageEx(stepCls, sldSel, (IMP)C18PillSetSteppedSliderRadius, &c18PillSteppedSliderRadiusOriginal);
    }
    Class mvCls = objc_getClass("MediaControlsVolumeSliderView");
    Method mvM = mvCls ? class_getInstanceMethod(mvCls, sldSel) : NULL;
    if (!installed[6] && mvCls && mvCls != sldCls && mvM && mvM != baseM && mvM != mruM && mvM != stepM &&
        C18HookCanInstall(mvCls, sldSel, "v", @[@"d"])) {
        installed[6] = YES;
        MSHookMessageEx(mvCls, sldSel, (IMP)C18PillSetMediaVolSliderRadius, &c18PillMediaVolSliderRadiusOriginal);
    }
}
