// Redirect CC27's fullscreen backdrop recipe from @"modulesBackground" (which
// collides with iOS CoreMaterial.framework's built-in global cache) to separate
// light/dark unique recipes inside CC27's Materials.bundle:
// - Light mode: @"c27LightBackdrop" (blurRadius 12, colorMatrix 0.38x)
// - Dark mode:  @"c27DarkBackdrop"  (blurRadius 12, colorMatrix 0.30x)
// Zero overlay/tint view; uses native MTMaterialView weighting and live switches
// on light/dark appearance changes without respring.
static NSString *const kC27LightBackdropRecipe = @"c27LightBackdrop";
static NSString *const kC27DarkBackdropRecipe = @"c27DarkBackdrop";
static IMP c27MaterialRecipeOriginal;
static char c27BackdropFailedTargetKey;
static __weak UIView *c27BackdropVerifiedView;
static NSString *c27BackdropVerifiedTarget;

static NSString *C27BackdropRecipeName(UIView *bg) {
    if (!bg) return nil;
    SEL sel = sel_registerName("recipeName");
    id name = C27FiveObject(bg, sel);
    if ([name isKindOfClass:NSString.class]) return name;
    name = C27FiveObject(bg.layer, sel);
    if ([name isKindOfClass:NSString.class]) return name;
    name = C27GlassIvar(bg, "_recipeName");
    if ([name isKindOfClass:NSString.class]) return name;
    name = C27GlassIvar(bg.layer, "_recipeName");
    return [name isKindOfClass:NSString.class] ? name : nil;
}

static NSString *C27GlassTargetBackdropRecipe(UIView *view) {
    UIUserInterfaceStyle style = view ? view.traitCollection.userInterfaceStyle : UIUserInterfaceStyleUnspecified;
    if (style == UIUserInterfaceStyleUnspecified)
        style = UITraitCollection.currentTraitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified)
        style = UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    return style == UIUserInterfaceStyleDark ? kC27DarkBackdropRecipe : kC27LightBackdropRecipe;
}

static id C27BackdropMaterialFactoryHook(id self, SEL cmd, NSString *recipe, NSBundle *bundle,
                                         NSUInteger options, CGFloat weighting, id scaleAdjustment) {
    NSString *effective = recipe;
    if ([recipe isKindOfClass:NSString.class] && [recipe isEqualToString:@"modulesBackground"] &&
        [bundle isKindOfClass:NSBundle.class] &&
        [bundle.bundlePath hasSuffix:@"/ControlCenter27/Materials.bundle"]) {
        NSString *target = C27GlassTargetBackdropRecipe(nil);
        if ([bundle pathForResource:target ofType:@"materialrecipe"].length) effective = target;
    }
    if (!c27MaterialRecipeOriginal) return nil;
    return ((id(*)(id, SEL, id, id, NSUInteger, CGFloat, id))c27MaterialRecipeOriginal)(
        self, cmd, effective, bundle, options, weighting, scaleAdjustment);
}

static void C27GlassInstallBackdropRecipe(void) {
    static BOOL installed;
    if (installed) return;
    Class cls = objc_getClass("MTMaterialView");
    Class meta = cls ? object_getClass(cls) : Nil;
    SEL sel = sel_registerName("materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:");
    if (meta && (C27HookCanInstall(meta, sel, "@", @[@"@", @"@", @"Q", @"d", @"@?"]) ||
                 C27HookCanInstall(meta, sel, "@", @[@"@", @"@", @"Q", @"d", @"@"]))) {
        installed = YES;
        MSHookMessageEx(meta, sel, (IMP)C27BackdropMaterialFactoryHook, &c27MaterialRecipeOriginal);
    }
}

// Keep C27Shell._background matched to the live Light/Dark appearance (both on
// initial attach if pre-created before our hook, and on live Dark Mode toggles).
static void C27GlassEnsureShellBackdrop(id shell) {
    if (!NSThread.isMainThread || !shell) return;
    Ivar bgIvar = class_getInstanceVariable(object_getClass(shell), "_background");
    const char *bgType = bgIvar ? ivar_getTypeEncoding(bgIvar) : NULL;
    if (!bgIvar || !bgType || bgType[0] != '@' || bgType[1] == '?') return;
    UIView *bg = object_getIvar(shell, bgIvar);
    if (!bg || !C27GlassIsMaterial(bg)) return;
    UIView *root = C27GlassIvar(shell, "_root");
    NSString *target = C27GlassTargetBackdropRecipe(root ?: bg);

    if (bg == c27BackdropVerifiedView && [target isEqualToString:c27BackdropVerifiedTarget]) return;

    NSString *curName = C27BackdropRecipeName(bg);
    if ([curName isEqualToString:target]) {
        c27BackdropVerifiedView = bg;
        c27BackdropVerifiedTarget = target;
        return;
    }

    NSString *failed = objc_getAssociatedObject(bg, &c27BackdropFailedTargetKey);
    if ([failed isEqualToString:target]) return;

    UIView *superview = bg.superview;
    if (!superview) return;

    UIView *fresh = C27FiveNativeMaterial(target);
    if (!fresh || !C27GlassIsMaterial(fresh)) {
        objc_setAssociatedObject(bg, &c27BackdropFailedTargetKey, target, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return;
    }
    NSString *freshName = C27BackdropRecipeName(fresh);
    if (![freshName isEqualToString:target]) {
        objc_setAssociatedObject(bg, &c27BackdropFailedTargetKey, target, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return;
    }

    fresh.frame = bg.frame;
    fresh.autoresizingMask = bg.autoresizingMask;
    fresh.hidden = bg.hidden;
    fresh.alpha = bg.alpha;
    fresh.userInteractionEnabled = bg.userInteractionEnabled;

    id groupBase = C27FiveObject(bg, sel_registerName("groupNameBase"));
    SEL setGroup = sel_registerName("setGroupNameBase:");
    if ([groupBase isKindOfClass:NSString.class] &&
        C27HookCanInstall(object_getClass(fresh), setGroup, "v", @[@"@"])) {
        ((void(*)(id, SEL, id))objc_msgSend)(fresh, setGroup, groupBase);
    }

    SEL getZoom = sel_registerName("isZoomEnabled");
    SEL setZoom = sel_registerName("setZoomEnabled:");
    if (C27HookCanInstall(object_getClass(bg), getZoom, "B", @[]) &&
        C27HookCanInstall(object_getClass(fresh), setZoom, "v", @[@"B"])) {
        BOOL z = ((BOOL(*)(id, SEL))objc_msgSend)(bg, getZoom);
        ((void(*)(id, SEL, BOOL))objc_msgSend)(fresh, setZoom, z);
    }

    SEL getWeight = sel_registerName("weighting");
    SEL setWeight = sel_registerName("setWeighting:");
    if (C27HookCanInstall(object_getClass(bg), getWeight, "d", @[]) &&
        C27HookCanInstall(object_getClass(fresh), setWeight, "v", @[@"d"])) {
        CGFloat w = ((CGFloat(*)(id, SEL))objc_msgSend)(bg, getWeight);
        ((void(*)(id, SEL, CGFloat))objc_msgSend)(fresh, setWeight, w);
    }

    [superview insertSubview:fresh aboveSubview:bg];
    [bg removeFromSuperview];
    object_setIvarWithStrongDefault(shell, bgIvar, fresh);
    c27BackdropVerifiedView = fresh;
    c27BackdropVerifiedTarget = target;
}
