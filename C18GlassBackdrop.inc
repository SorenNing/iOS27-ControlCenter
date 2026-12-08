// Redirect CC18's fullscreen backdrop recipe from @"modulesBackground" (which
// collides with iOS CoreMaterial.framework's built-in global cache) to separate
// light/dark unique recipes inside CC18's Materials.bundle:
// - Light mode: @"c18LightBackdrop" (blurRadius 12, colorMatrix 0.38x)
// - Dark mode:  @"c18DarkBackdrop"  (blurRadius 12, colorMatrix 0.30x)
// Zero overlay/tint view; uses native MTMaterialView weighting and live switches
// on light/dark appearance changes without respring.
static NSString *const kC18LightBackdropRecipe = @"c18LightBackdrop";
static NSString *const kC18DarkBackdropRecipe = @"c18DarkBackdrop";
static IMP c18MaterialRecipeOriginal;
static char c18BackdropFailedTargetKey;
static __weak UIView *c18BackdropVerifiedView;
static NSString *c18BackdropVerifiedTarget;

static NSString *C18BackdropRecipeName(UIView *bg) {
    if (!bg) return nil;
    SEL sel = sel_registerName("recipeName");
    id name = C18FiveObject(bg, sel);
    if ([name isKindOfClass:NSString.class]) return name;
    name = C18FiveObject(bg.layer, sel);
    if ([name isKindOfClass:NSString.class]) return name;
    name = C18GlassIvar(bg, "_recipeName");
    if ([name isKindOfClass:NSString.class]) return name;
    name = C18GlassIvar(bg.layer, "_recipeName");
    return [name isKindOfClass:NSString.class] ? name : nil;
}

static NSString *C18GlassTargetBackdropRecipe(UIView *view) {
    UIUserInterfaceStyle style = view ? view.traitCollection.userInterfaceStyle : UIUserInterfaceStyleUnspecified;
    if (style == UIUserInterfaceStyleUnspecified)
        style = UITraitCollection.currentTraitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified)
        style = UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    return style == UIUserInterfaceStyleDark ? kC18DarkBackdropRecipe : kC18LightBackdropRecipe;
}

static id C18BackdropMaterialFactoryHook(id self, SEL cmd, NSString *recipe, NSBundle *bundle,
                                         NSUInteger options, CGFloat weighting, id scaleAdjustment) {
    NSString *effective = recipe;
    if ([recipe isKindOfClass:NSString.class] && [recipe isEqualToString:@"modulesBackground"] &&
        [bundle isKindOfClass:NSBundle.class] &&
        [bundle.bundlePath hasSuffix:@"/ControlCenter18/Materials.bundle"]) {
        NSString *target = C18GlassTargetBackdropRecipe(nil);
        if ([bundle pathForResource:target ofType:@"materialrecipe"].length) effective = target;
    }
    if (!c18MaterialRecipeOriginal) return nil;
    return ((id(*)(id, SEL, id, id, NSUInteger, CGFloat, id))c18MaterialRecipeOriginal)(
        self, cmd, effective, bundle, options, weighting, scaleAdjustment);
}

static void C18GlassInstallBackdropRecipe(void) {
    static BOOL installed;
    if (installed) return;
    Class cls = objc_getClass("MTMaterialView");
    Class meta = cls ? object_getClass(cls) : Nil;
    SEL sel = sel_registerName("materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:");
    if (meta && (C18HookCanInstall(meta, sel, "@", @[@"@", @"@", @"Q", @"d", @"@?"]) ||
                 C18HookCanInstall(meta, sel, "@", @[@"@", @"@", @"Q", @"d", @"@"]))) {
        installed = YES;
        MSHookMessageEx(meta, sel, (IMP)C18BackdropMaterialFactoryHook, &c18MaterialRecipeOriginal);
    }
}

// Keep C18Shell._background matched to the live Light/Dark appearance (both on
// initial attach if pre-created before our hook, and on live Dark Mode toggles).
static void C18GlassEnsureShellBackdrop(id shell) {
    if (!NSThread.isMainThread || !shell) return;
    Ivar bgIvar = class_getInstanceVariable(object_getClass(shell), "_background");
    const char *bgType = bgIvar ? ivar_getTypeEncoding(bgIvar) : NULL;
    if (!bgIvar || !bgType || bgType[0] != '@' || bgType[1] == '?') return;
    UIView *bg = object_getIvar(shell, bgIvar);
    if (!bg || !C18GlassIsMaterial(bg)) return;
    UIView *root = C18GlassIvar(shell, "_root");
    NSString *target = C18GlassTargetBackdropRecipe(root ?: bg);

    if (bg == c18BackdropVerifiedView && [target isEqualToString:c18BackdropVerifiedTarget]) return;

    NSString *curName = C18BackdropRecipeName(bg);
    if ([curName isEqualToString:target]) {
        c18BackdropVerifiedView = bg;
        c18BackdropVerifiedTarget = target;
        return;
    }

    NSString *failed = objc_getAssociatedObject(bg, &c18BackdropFailedTargetKey);
    if ([failed isEqualToString:target]) return;

    UIView *superview = bg.superview;
    if (!superview) return;

    UIView *fresh = C18FiveNativeMaterial(target);
    if (!fresh || !C18GlassIsMaterial(fresh)) {
        objc_setAssociatedObject(bg, &c18BackdropFailedTargetKey, target, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return;
    }
    NSString *freshName = C18BackdropRecipeName(fresh);
    if (![freshName isEqualToString:target]) {
        objc_setAssociatedObject(bg, &c18BackdropFailedTargetKey, target, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return;
    }

    fresh.frame = bg.frame;
    fresh.autoresizingMask = bg.autoresizingMask;
    fresh.hidden = bg.hidden;
    fresh.alpha = bg.alpha;
    fresh.userInteractionEnabled = bg.userInteractionEnabled;

    id groupBase = C18FiveObject(bg, sel_registerName("groupNameBase"));
    SEL setGroup = sel_registerName("setGroupNameBase:");
    if ([groupBase isKindOfClass:NSString.class] &&
        C18HookCanInstall(object_getClass(fresh), setGroup, "v", @[@"@"])) {
        ((void(*)(id, SEL, id))objc_msgSend)(fresh, setGroup, groupBase);
    }

    SEL getZoom = sel_registerName("isZoomEnabled");
    SEL setZoom = sel_registerName("setZoomEnabled:");
    if (C18HookCanInstall(object_getClass(bg), getZoom, "B", @[]) &&
        C18HookCanInstall(object_getClass(fresh), setZoom, "v", @[@"B"])) {
        BOOL z = ((BOOL(*)(id, SEL))objc_msgSend)(bg, getZoom);
        ((void(*)(id, SEL, BOOL))objc_msgSend)(fresh, setZoom, z);
    }

    SEL getWeight = sel_registerName("weighting");
    SEL setWeight = sel_registerName("setWeighting:");
    if (C18HookCanInstall(object_getClass(bg), getWeight, "d", @[]) &&
        C18HookCanInstall(object_getClass(fresh), setWeight, "v", @[@"d"])) {
        CGFloat w = ((CGFloat(*)(id, SEL))objc_msgSend)(bg, getWeight);
        ((void(*)(id, SEL, CGFloat))objc_msgSend)(fresh, setWeight, w);
    }

    [superview insertSubview:fresh aboveSubview:bg];
    [bg removeFromSuperview];
    object_setIvarWithStrongDefault(shell, bgIvar, fresh);
    c18BackdropVerifiedView = fresh;
    c18BackdropVerifiedTarget = target;
}
