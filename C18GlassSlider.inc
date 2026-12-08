// Include immediately before C18GlassWalk. YES claims a slider subtree,
// including an unrecognised layout: never let the generic walker mask its fill.
static BOOL C18SliderDarkBase(UIView *v);
static char c18SliderColorLeaseKey;
@interface C18SliderColorLease : NSObject
@property(nonatomic,weak) UIView *anchor;
@property(nonatomic,strong) UIColor *saved;
@property(nonatomic,strong) UIColor *clear;
- (void)restore;
- (void)updateForBinding:(C18GlassBinding *)binding;
@end
@implementation C18SliderColorLease
- (void)restore {
    if (_saved && [_anchor.backgroundColor isEqual:_clear]) _anchor.backgroundColor=_saved;
    _saved=nil;
}
- (void)updateForBinding:(C18GlassBinding *)binding {
    if (!binding.inside || !binding.sliderOwner || binding.anchor!=_anchor ||
        !binding.module || !binding.glass.superview || !binding.glass.ready ||
        !binding.geometrySynchronized) { [self restore]; return; }
    if (C18SliderDarkBase(_anchor)) {
        _saved=_anchor.backgroundColor;
        _anchor.backgroundColor=_clear;
    }
}
- (void)dealloc { [self restore]; }
@end

static void C18SliderUpdateColorLease(C18GlassBinding *binding) {
    C18SliderColorLease *lease=objc_getAssociatedObject(binding,&c18SliderColorLeaseKey);
    [lease updateForBinding:binding];
}

static BOOL C18SliderDarkBase(UIView *v) {
    CGFloat r,g,b,a;
    UIColor *color=[v.backgroundColor resolvedColorWithTraitCollection:v.traitCollection];
    return [color getRed:&r green:&g blue:&b alpha:&a] && a>0.01 &&
        MAX(MAX(r,g),b)<=0.35 && MAX(MAX(r,g),b)-MIN(MIN(r,g),b)<=0.05;
}
static BOOL C18SliderWithin(id v, UIView *root) {
    return [v isKindOfClass:UIView.class] && (v==root || [v isDescendantOfView:root]);
}
static BOOL C18SliderRelated(UIView *a, UIView *b) {
    return b && (C18SliderWithin(a,b) || C18SliderWithin(b,a));
}
static BOOL C18SliderOnTrack(UIView *v, UIView *slider, UIView *fill, UIView *glyph) {
    if (v==slider || !C18SliderWithin(v,slider) || C18SliderRelated(v,fill) ||
        C18SliderRelated(v,glyph)) return NO;
    for (UIView *p=v; p!=slider; p=p.superview) {
        if ([p isKindOfClass:C18GlassView.class] || [p isKindOfClass:UIControl.class] ||
            [p isKindOfClass:UIImageView.class] || [p isKindOfClass:UILabel.class]) return NO;
    }
    return YES;
}

static UIView *C18SliderCurrentBackground(UIView *slider) {
    UIView *fill=C18FiveObject(slider,sel_registerName("valueIndicatorClippingView"));
    UIView *glyph=C18FiveObject(slider,sel_registerName("glyphContainerView"));
    if (!C18SliderWithin(fill,slider) || fill==slider) fill=nil;
    if (!C18SliderWithin(glyph,slider) || glyph==slider) glyph=nil;
    UIView *background=C18FiveObject(slider,sel_registerName("backgroundView"));
    if (!background || background.hidden || !C18SliderOnTrack(background,slider,fill,glyph))
        background=C18GlassIvar(slider,"_backgroundView");
    if (!background || background.hidden || !C18SliderOnTrack(background,slider,fill,glyph))
        background=C18GlassIvar(slider,"_materialView");
    return (background && !background.hidden && C18SliderOnTrack(background,slider,fill,glyph)) ? background : nil;
}

static BOOL C18SliderBackgroundChanged(UIView *slider, C18GlassBinding *binding) {
    UIView *current=C18SliderCurrentBackground(slider);
    // A getter may expose a wrapper around our actual material. Retain that
    // descendant, but never retain material A after an unrelated current B.
    return current && binding.anchor && !C18SliderWithin(binding.anchor,current);
}

// Do not rely on an un-seen binding being detached by the shell sweep: that
// sweep deliberately preserves live anchors during native reparenting.
@interface C18SliderSelection : NSObject
@property(nonatomic,weak) C18GlassBinding *binding;
@property(nonatomic,weak) C18SliderColorLease *colorLease;
@property(nonatomic) BOOL followingGeometry;
@property(nonatomic) NSUInteger settledFrames;
@end
@implementation C18SliderSelection
@end
static char c18SliderSelectionKey;
static NSHashTable<UIView *> *c18SliderAnimating;
static CADisplayLink *c18SliderLink;
static NSUInteger c18SliderGeneration;
static CFTimeInterval c18SliderDeadline;
static CFTimeInterval c18SliderArmUntil;
static BOOL C18SliderAlignLayer(UIView *slider, C18SliderSelection *selection, BOOL livePresentation);
static BOOL C18SliderNativeClockSync(UIView *slider, C18SliderSelection *selection);
static void C18SliderFinishNativeClock(UIView *slider, C18SliderSelection *selection);
static void C18SliderAdoptNativeClock(UIView *slider, C18SliderSelection *selection);

static void C18SliderStopObserving(void) {
    [c18SliderLink invalidate]; c18SliderLink=nil;
    for (UIView *slider in c18SliderAnimating.allObjects) {
        C18SliderSelection *selection=objc_getAssociatedObject(slider,&c18SliderSelectionKey);
        if (selection.binding.sliderOwner!=slider) continue;
        if (selection.binding.sliderClock) {
            C18SliderFinishNativeClock(slider,selection);
            continue;
        }
        C18SliderAlignLayer(slider,selection,NO);
        if (selection.followingGeometry) {
            [selection.binding.glass endTransitionGeometry];
            selection.followingGeometry=NO;
        }
    }
    [c18SliderAnimating removeAllObjects];
}

static BOOL C18SliderCanFollowAnchor(UIView *slider, UIView *anchor) {
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    return root && slider && anchor && slider.window && slider.window==anchor.window &&
        [slider isDescendantOfView:root] && [anchor isDescendantOfView:root];
}

static BOOL C18SliderOwnsReparentedBinding(C18GlassBinding *binding, UIView *root) {
    UIView *slider=binding.sliderOwner;
    UIView *anchor=binding.anchor;
    C18SliderSelection *selection=slider ? objc_getAssociatedObject(slider,&c18SliderSelectionKey) : nil;
    if (!binding || binding.inside || !root || binding.shellRoot!=root || !binding.module ||
        !slider || !anchor || selection.binding!=binding || objc_getAssociatedObject(anchor,&bindingKey)!=binding ||
        !C18SliderCanFollowAnchor(slider,anchor) || !C18GlassSliderMaterial(anchor) ||
        !C18GlassDedicatedMaterial(anchor) || anchor.interactions.count ||
        C18SliderBackgroundChanged(slider,binding)) return NO;
    UIView *fill=C18FiveObject(slider,sel_registerName("valueIndicatorClippingView"));
    UIView *glyph=C18FiveObject(slider,sel_registerName("glyphContainerView"));
    if (![fill isKindOfClass:UIView.class]) fill=nil;
    if (![glyph isKindOfClass:UIView.class]) glyph=nil;
    return !C18SliderRelated(anchor,fill) && !C18SliderRelated(anchor,glyph);
}

// During expand/collapse Control Center can reparent the native slider's
// backdrop independently of its slider host. Move our sibling overlay with
// that backdrop before sampling its presentation geometry, or it remains as
// a stale compact-state plate behind the expanded control.
static BOOL C18SliderRehomeGlass(C18GlassBinding *binding, UIView *anchor) {
    C18GlassView *glass=binding.glass;
    if (!glass || !anchor) return NO;
    UIView *host=binding.inside ? anchor : anchor.superview;
    if (!host) return NO;
    if (glass.superview!=host) {
        if (binding.inside) [host insertSubview:glass atIndex:0];
        else [host insertSubview:glass aboveSubview:anchor];
    } else if (!binding.inside) {
        NSArray *views=host.subviews;
        NSUInteger i=[views indexOfObjectIdenticalTo:anchor];
        if (i!=NSNotFound && (i+1>=views.count || views[i+1]!=glass))
            [host insertSubview:glass aboveSubview:anchor];
    }
    return glass.superview==host;
}

static BOOL C18SliderAffineFinite(CATransform3D transform) {
    if (!CATransform3DIsAffine(transform)) return NO;
    CGAffineTransform t=CATransform3DGetAffineTransform(transform);
    return isfinite(t.a) && isfinite(t.b) && isfinite(t.c) &&
        isfinite(t.d) && isfinite(t.tx) && isfinite(t.ty);
}

static CALayer *C18SliderLayerRoot(CALayer *layer) {
    for (CALayer *p=layer; p.superlayer; p=p.superlayer) layer=p.superlayer;
    return layer;
}

static BOOL C18SliderSampleGeometry(UIView *anchor, UIView *host, BOOL livePresentation,
                                   CGRect *boundsOut, CGFloat *radiusOut,
                                   CGPoint *anchorOut, CGPoint *positionOut,
                                   CATransform3D *transformOut) {
    CALayer *source=anchor.layer, *target=host.layer;
    if (livePresentation) {
        CALayer *sourcePresentation=anchor.layer.presentationLayer;
        CALayer *targetPresentation=host.layer.presentationLayer;
        // Do not mix a presentation tree with a model tree. During a reparent
        // CoreAnimation may briefly expose only one side; fail closed and retry.
        if ((sourcePresentation==nil)!=(targetPresentation==nil)) return NO;
        if (sourcePresentation) { source=sourcePresentation; target=targetPresentation; }
    }
    if (!source || !target) return NO;
    CGRect bounds=source.bounds;
    CGFloat radius=source.cornerRadius>0 ? source.cornerRadius : C18GlassNativeRadius(anchor);
    if (!C18GlassFiniteRect(bounds) || !C18SliderAffineFinite(source.transform) ||
        !isfinite(source.cornerRadius) || !isfinite(radius) || radius<0 ||
        !isfinite(source.anchorPoint.x) || !isfinite(source.anchorPoint.y) ||
        !isfinite(source.position.x) || !isfinite(source.position.y)) return NO;
    if (source.superlayer==target || [source.superlayer modelLayer]==host.layer) {
        // Siblings already share the parent's pre-sublayerTransform space.
        // convertPoint here would bake that transform in and apply it twice.
        if (boundsOut) *boundsOut=bounds;
        if (radiusOut) *radiusOut=radius;
        if (anchorOut) *anchorOut=source.anchorPoint;
        if (positionOut) *positionOut=source.position;
        if (transformOut) *transformOut=source.transform;
        return YES;
    }
    if (C18SliderLayerRoot(source)!=C18SliderLayerRoot(target) ||
        !CATransform3DEqualToTransform(target.sublayerTransform,CATransform3DIdentity)) return NO;
    // Cross-parent conversion is allowed only in one affine presentation tree.
    // Unknown 3D or destination sublayer transforms fall back to native paint.
    for (CALayer *p=source; p; p=p.superlayer)
        if (!C18SliderAffineFinite(p.transform) || !C18SliderAffineFinite(p.sublayerTransform)) return NO;
    for (CALayer *p=target; p; p=p.superlayer)
        if (!C18SliderAffineFinite(p.transform) || !C18SliderAffineFinite(p.sublayerTransform)) return NO;
    CGPoint p0=[target convertPoint:CGPointMake(CGRectGetMinX(bounds),CGRectGetMinY(bounds)) fromLayer:source];
    CGPoint p1=[target convertPoint:CGPointMake(CGRectGetMaxX(bounds),CGRectGetMinY(bounds)) fromLayer:source];
    CGPoint p2=[target convertPoint:CGPointMake(CGRectGetMinX(bounds),CGRectGetMaxY(bounds)) fromLayer:source];
    CGPoint p3=[target convertPoint:CGPointMake(CGRectGetMaxX(bounds),CGRectGetMaxY(bounds)) fromLayer:source];
    C18SliderAffine affine; C18SliderPoint position;
    if (!C18SliderFitAffine((C18SliderPoint){p0.x,p0.y},(C18SliderPoint){p1.x,p1.y},
                            (C18SliderPoint){p2.x,p2.y},(C18SliderPoint){p3.x,p3.y},
                            (C18SliderSize){bounds.size.width,bounds.size.height},
                            (C18SliderPoint){source.anchorPoint.x,source.anchorPoint.y},
                            &affine,&position)) return NO;
    if (boundsOut) *boundsOut=bounds;
    if (radiusOut) *radiusOut=radius;
    if (anchorOut) *anchorOut=source.anchorPoint;
    if (positionOut) *positionOut=CGPointMake(position.x,position.y);
    if (transformOut) *transformOut=CATransform3DMakeAffineTransform(
        CGAffineTransformMake(affine.a,affine.b,affine.c,affine.d,0,0));
    return YES;
}

#include "C18SliderClock.inc"

static BOOL C18SliderAlignLayer(UIView *slider, C18SliderSelection *selection, BOOL livePresentation) {
    C18GlassBinding *binding=selection.binding;
    if (!binding) return NO;
    C18GlassView *glass=binding.glass;
    UIView *anchor=binding.anchor;
    CATransform3D transform=CATransform3DIdentity;
    CGRect bounds=CGRectZero; CGFloat radius=0; CGPoint anchorPoint=CGPointMake(0.5,0.5),position=CGPointZero;
    UIView *host=binding.inside ? anchor : anchor.superview;

    // Validate before hierarchy writes, then publish hide/restore or the new
    // complete sample in one disabled-actions transaction. Do not toggle the
    // native color lease on every successful animation frame.
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    binding.geometrySynchronized=NO;
    BOOL valid=glass && binding.module && binding.sliderOwner==slider &&
        C18SliderCanFollowAnchor(slider,anchor) && host;
    if (valid && binding.inside) {
        CALayer *sample=livePresentation ? (anchor.layer.presentationLayer ?: anchor.layer) : anchor.layer;
        bounds=sample.bounds; radius=sample.cornerRadius>0 ? sample.cornerRadius : C18GlassNativeRadius(anchor);
        // The background belongs to the host itself, but a child replacement
        // also inherits its sublayerTransform. Reject rather than double it.
        valid=C18GlassFiniteRect(bounds) && isfinite(radius) && radius>=0 &&
            CATransform3DEqualToTransform(sample.sublayerTransform,CATransform3DIdentity) &&
            CATransform3DEqualToTransform(anchor.layer.sublayerTransform,CATransform3DIdentity);
    } else if (valid) {
        valid=C18SliderSampleGeometry(anchor,host,livePresentation,&bounds,&radius,&anchorPoint,&position,&transform);
    }
    // Only mutate the hierarchy after a complete sample in the destination
    // parent's coordinate space has been validated.
    if (valid) valid=C18SliderRehomeGlass(binding,anchor);
    if (valid) {
        CGRect geometry=binding.inside ? (CGRect){CGPointZero,bounds.size} : bounds;
        radius=C18PillSliderCapsuleRadius(slider,geometry,radius);
        if (livePresentation) {
            if (!CGRectEqualToRect(glass.bounds,geometry) || fabs(glass.glassCornerRadius-radius)>=0.01 || !glass.ready) {
                selection.followingGeometry=YES;
                [glass followTransitionBounds:geometry radius:radius];
            }
        } else if (selection.followingGeometry || !CGRectEqualToRect(glass.bounds,geometry) ||
                   fabs(glass.glassCornerRadius-radius)>=0.01 || !glass.ready) {
            [glass followTransitionBounds:geometry radius:radius];
            [glass endTransitionGeometry];
        }
        if (binding.inside) {
            // Child already inherits the anchor transform; never apply it twice.
            glass.layer.transform=CATransform3DIdentity;
            glass.layer.anchorPoint=CGPointMake(0.5,0.5);
            glass.layer.position=CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds));
        } else {
            glass.layer.anchorPoint=anchorPoint;
            glass.layer.position=position;
            glass.layer.transform=transform;
        }
        binding.geometrySynchronized=YES;
    }
    C18GlassApplyVisibility(binding);
    [CATransaction commit];
    return valid;
}

@interface C18SliderSpringObserver : NSObject
- (void)tick:(CADisplayLink *)link;
@end
@implementation C18SliderSpringObserver
- (void)tick:(CADisplayLink *)link {
    if (link!=c18SliderLink) return;
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    if (!root || c18SliderGeneration!=C18FivePresentationGeneration() || CACurrentMediaTime()>c18SliderDeadline) {
        C18SliderStopObserving();
        return;
    }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (UIView *slider in c18SliderAnimating.allObjects) {
        C18SliderSelection *selection=objc_getAssociatedObject(slider,&c18SliderSelectionKey);
        if (selection.binding && selection.binding.sliderOwner!=slider) {
            selection.binding=nil;
            [c18SliderAnimating removeObject:slider];
            continue;
        }
        UIView *anchor=selection.binding.anchor;
        if (!slider.window || ![slider isDescendantOfView:root] || !anchor) {
            if (selection.binding.sliderClock) C18SliderFinishNativeClock(slider,selection);
            else C18SliderAlignLayer(slider,selection,NO);
            [selection.binding.glass endTransitionGeometry];
            selection.followingGeometry=NO;
            [c18SliderAnimating removeObject:slider];
            continue;
        }
        BOOL moving=CACurrentMediaTime()<c18SliderArmUntil || C18GlassChainInFlight(anchor) ||
            C18FillMaskNeedsPresentation(slider);
        selection.settledFrames=C18GlassSettledFrames((unsigned)selection.settledFrames,YES,moving);
        if (selection.binding.sliderClock) {
            if (selection.settledFrames>=2) {
                C18SliderFinishNativeClock(slider,selection);
                C18PillUpdateSliderFillMask(slider,NO);
                [c18SliderAnimating removeObject:slider];
            } else {
                C18SliderNativeClock *clock=selection.binding.sliderClock;
                if (clock.blockedKeys.count || clock.blockedUnnamed || !selection.binding.geometrySynchronized) {
                    C18SliderNativeClockSync(slider,selection);
                }
                if (C18FillMaskNeedsPresentation(slider)) C18PillUpdateSliderFillMask(slider,YES);
            }
            continue;
        }
        if (selection.settledFrames>=2) {
            C18SliderAlignLayer(slider,selection,NO);
            C18PillUpdateSliderFillMask(slider,NO);
            [selection.binding.glass endTransitionGeometry];
            selection.followingGeometry=NO;
            [c18SliderAnimating removeObject:slider];
            continue;
        }
        C18SliderAlignLayer(slider,selection,YES);
        C18PillUpdateSliderFillMask(slider,YES);
    }
    [CATransaction commit];
    if (!c18SliderAnimating.count) C18SliderStopObserving();
}
@end

static void C18SliderSyncGeometry(UIView *slider) {
    if (!NSThread.isMainThread || !slider.window) return;
    C18SliderSelection *selection=objc_getAssociatedObject(slider,&c18SliderSelectionKey);
    C18GlassBinding *binding=selection.binding;
    UIView *anchor=binding.anchor;
    if (!binding || binding.sliderOwner!=slider || !anchor || !binding.glass.superview) return;
    C18SliderAdoptNativeClock(slider,selection);
    BOOL coupled=(binding.sliderClock!=nil);
    NSUInteger generation=C18FivePresentationGeneration();
    if (!generation) return;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        BOOL animating=CACurrentMediaTime()<c18SliderArmUntil || C18GlassChainInFlight(anchor) ||
            C18FillMaskNeedsPresentation(slider) || [c18SliderAnimating containsObject:slider];
        if (animating) {
            if (c18SliderLink && c18SliderGeneration!=generation) C18SliderStopObserving();
            if (!c18SliderAnimating) c18SliderAnimating=[NSHashTable weakObjectsHashTable];
            if (![c18SliderAnimating containsObject:slider]) selection.settledFrames=0;
            [c18SliderAnimating addObject:slider];
            c18SliderGeneration=generation;
            c18SliderDeadline=CACurrentMediaTime()+3.0;
            if (!c18SliderLink) {
                c18SliderLink=[CADisplayLink displayLinkWithTarget:[C18SliderSpringObserver new] selector:@selector(tick:)];
                [c18SliderLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
            }
#if TARGET_OS_IPHONE && defined(UIKIT_EXTERN)
            if (@available(iOS 15.0, *)) {
                BOOL needsHighRate=!coupled || C18FillMaskNeedsPresentation(slider);
                if (!needsHighRate) {
                    for (UIView *other in c18SliderAnimating.allObjects) {
                        C18SliderSelection *os=objc_getAssociatedObject(other,&c18SliderSelectionKey);
                        if (!os.binding.sliderClock || C18FillMaskNeedsPresentation(other)) {
                            needsHighRate=YES; break;
                        }
                    }
                }
                CAFrameRateRange range=needsHighRate ? CAFrameRateRangeDefault : CAFrameRateRangeMake(15, 30, 20);
                if (c18SliderLink.preferredFrameRateRange.preferred!=range.preferred)
                    c18SliderLink.preferredFrameRateRange=range;
            }
#endif
            if (coupled) C18SliderNativeClockSync(slider,selection);
            else C18SliderAlignLayer(slider,selection,YES);
            C18PillUpdateSliderFillMask(slider,YES);
        } else {
            if (coupled) C18SliderFinishNativeClock(slider,selection);
            else C18SliderAlignLayer(slider,selection,NO);
            C18PillUpdateSliderFillMask(slider,NO);
            if (selection.followingGeometry) {
                [binding.glass endTransitionGeometry];
                selection.followingGeometry=NO;
                [c18SliderAnimating removeObject:slider];
                if (!c18SliderAnimating.count && c18SliderLink) C18SliderStopObserving();
            }
        }
        [CATransaction commit];
    }];
}

static void C18SliderAdoptBinding(UIView *slider, C18SliderSelection *selection, C18GlassBinding *binding) {
    UIView *previous=binding.sliderOwner;
    if (previous && previous!=slider) {
        C18SliderSelection *oldSelection=objc_getAssociatedObject(previous,&c18SliderSelectionKey);
        if (oldSelection.binding==binding) oldSelection.binding=nil;
        [c18SliderAnimating removeObject:previous];
    }
    selection.binding=binding;
    binding.sliderOwner=slider;
}

static void C18SliderTrack(UIView *slider, UIView *scope, NSMutableSet<UIView *> *seen) {
    if (!C18GlassVisibleInModule(slider,scope)) return;
    UIView *fill=C18FiveObject(slider,sel_registerName("valueIndicatorClippingView"));
    UIView *glyph=C18FiveObject(slider,sel_registerName("glyphContainerView"));
    if (!C18SliderWithin(fill,slider) || fill==slider) fill=nil;
    if (!C18SliderWithin(glyph,slider) || glyph==slider) glyph=nil;
    UIView *bg=C18SliderCurrentBackground(slider);
    BOOL explicitBG=(bg!=nil);
    C18SliderSelection *selection=objc_getAssociatedObject(slider,&c18SliderSelectionKey);
    C18GlassBinding *old=selection.binding;
    // A native material can be reused by another slider. Drop a stale local
    // selection without detaching the new owner's live binding.
    if (old && old.sliderOwner!=slider) {
        selection.binding=nil;
        [c18SliderAnimating removeObject:slider];
        old=nil;
    }
    // A live, already-owned material can move out of the slider subtree.
    // Do not let discovery detach that binding before the geometry follower
    // has moved its sibling overlay to the material's new parent.
    BOOL backgroundChanged=C18SliderBackgroundChanged(slider,old);
    if (!C18SliderWithin(old.anchor,slider) && !backgroundChanged &&
        C18SliderOwnsReparentedBinding(old,C18GlassIvar(C18FiveLiveShell(),"_root"))) {
        C18SliderSyncGeometry(slider);
        [seen addObject:old.anchor];
        C18GlassApplyVisibility(old);
        return;
    }
    UIView *anchor=nil;
    // Retain the previously identified track across transient layout/elastic frames.
    if (old && !old.inside && C18SliderWithin(old.anchor,slider) &&
        !backgroundChanged && !C18SliderRelated(old.anchor,fill) && !C18SliderRelated(old.anchor,glyph) &&
        C18GlassDedicatedMaterial(old.anchor)) anchor=old.anchor;
    // Legacy restyle inserts the named material below the slider's content;
    // the factory variant can live under a native layout wrapper instead.
    // When a trustworthy current B replaces A, search only B's subtree.
    // Otherwise the still-live old A can be rediscovered immediately.
    UIView *discoveryRoot=backgroundChanged ? bg : slider;
    NSMutableArray<UIView *> *todo=[NSMutableArray arrayWithObject:discoveryRoot];
    NSUInteger budget=96;
    BOOL ambiguous=NO;
    if (!anchor) while (todo.count && budget && !ambiguous) {
        UIView *p=todo.lastObject; [todo removeLastObject];
        for (UIView *v in p.subviews) {
            if (!budget) break;
            --budget;
            if ((v.hidden && v!=old.anchor) || v==fill || v==glyph || [v isKindOfClass:C18GlassView.class]) continue;
            if (C18GlassIsMaterial(v)) {
                if (C18GlassSliderMaterial(v) && C18SliderOnTrack(v,slider,fill,glyph) &&
                    C18GlassDedicatedMaterial(v) && !v.interactions.count) {
                    if (anchor) { ambiguous=YES; break; }
                    anchor=v;
                }
            } else if (![v isKindOfClass:UIControl.class] &&
                       ![v isKindOfClass:UIImageView.class] && ![v isKindOfClass:UILabel.class] &&
                       !v.isAccessibilityElement) [todo addObject:v];
        }
    }
    if (ambiguous || !budget) anchor=nil;
    if (!anchor && explicitBG && C18GlassDedicatedMaterial(bg) && !bg.interactions.count) anchor=bg;
    BOOL inside=NO;
    if (!anchor && !ambiguous && budget) {
        // No geometry-only fallback. Accept a confirmed background getter's
        // plain color, or the adopted slider's own color with separate fill.
        UIView *base=(explicitBG && bg.class==UIView.class) ? bg : (fill ? slider : nil);
        C18SliderColorLease *lease=selection.colorLease;
        if (base && (C18SliderDarkBase(base) || (lease.anchor==base && lease.saved &&
            [base.backgroundColor isEqual:lease.clear]))) { anchor=base; inside=YES; }
    }
    if (old && (old.anchor!=anchor || old.inside!=inside)) C18GlassDetach(old);
    if (!anchor) return;
    C18GlassBind(anchor,scope,!inside,inside,anchor.layer.cornerRadius,seen);
    C18GlassBinding *binding=objc_getAssociatedObject(anchor,&bindingKey);
    if (!binding || ![seen containsObject:anchor]) return;
    if (!selection) {
        selection=[C18SliderSelection new];
        objc_setAssociatedObject(slider,&c18SliderSelectionKey,selection,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    C18SliderAdoptBinding(slider,selection,binding);
    // On iOS 16 legacy sliders (e.g. MRUContinuousSliderView), a second native
    // MTMaterialView (_backgroundView or _materialView) can coexist alongside
    // CC18's ControlCenterModuleBackground. Reversibly suppress any unmasked
    // duplicate track material so its 35% native corners never bleed behind glass.
    UIView *extraCandidates[3]={
        C18FiveObject(slider,sel_registerName("backgroundView")),
        C18GlassIvar(slider,"_backgroundView"),
        C18GlassIvar(slider,"_materialView")
    };
    for (NSUInteger i=0;i<3;i++) {
        UIView *extra=extraCandidates[i];
        if (!extra || extra==anchor || !C18SliderOnTrack(extra,slider,fill,glyph)) continue;
        if (C18SliderRelated(extra,anchor)) continue;
        if (C18GlassDedicatedMaterial(extra) && !extra.interactions.count) {
            C18GlassSuppressSurface(extra,binding.glass.ready);
        }
    }
    // Always sample newly bound/reparented tracks. Animation keys may not exist
    // yet inside UIView's animation block, and may live on a parent rotor.
    C18SliderSyncGeometry(slider);
    if (!inside) return;
    // The glass is below all native subviews. Never clear a slider layer's
    // mask, contents, filters or opacity. Release only the color we own.
    C18SliderColorLease *lease=objc_getAssociatedObject(binding,&c18SliderColorLeaseKey);
    if (!lease) {
        lease=[C18SliderColorLease new]; lease.anchor=anchor; lease.clear=UIColor.clearColor;
        objc_setAssociatedObject(binding,&c18SliderColorLeaseKey,lease,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // Detach restores synchronously even if readiness stays YES forever.
        // The normal readiness callback and every geometry alignment both pass
        // through ApplyVisibility, including invalid -> valid without an event.
        binding.restoreOwnedAppearance=^{ [lease restore]; };
    }
    selection.colorLease=lease;
    if (anchor.subviews.firstObject!=binding.glass) [anchor sendSubviewToBack:binding.glass];
    C18SliderUpdateColorLease(binding);
}

static BOOL C18GlassVisitSlider(UIView *view,UIView *scope,NSMutableSet<UIView *> *seen) {
    if (C18GlassIs(view,"C18BrightnessView")) {
        UIView *slider=C18GlassIvar(view,"_slider");
        if (slider!=view && C18SliderWithin(slider,view)) C18SliderTrack(slider,scope,seen);
    } else if (C18GlassIs(view,"C18VolumeView")) {
        UIView *volume=C18GlassIvar(view,"_volumeView");
        id sliders=C18FiveObject(view,sel_registerName("_sliders"));
        if (C18SliderWithin(volume,view) && [sliders isKindOfClass:NSArray.class])
            for (UIView *slider in sliders) if (C18SliderWithin(slider,volume)) C18SliderTrack(slider,scope,seen);
        UIView *primary=C18FiveObject(volume,sel_registerName("primarySlider"));
        if (C18SliderWithin(primary,volume)) C18SliderTrack(primary,scope,seen);
    } else if (view==scope && (C18GlassSliderView(view) || C18GlassIs(view,"MRUContinuousSliderView"))) {
        C18SliderTrack(view,scope,seen);
    } else return NO;
    return YES;
}

static void C18SliderRefreshOwner(UIView *owner) {
    if (!NSThread.isMainThread || !owner.window) return;
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    if (!root || ![owner isDescendantOfView:root]) return;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        NSMutableSet<UIView *> *seen=[NSMutableSet set];
        C18GlassVisitSlider(owner,owner,seen);
        [CATransaction commit];
    }];
}

static BOOL C18SliderObservedAnchor(UIView *anchor) {
    for (UIView *slider in c18SliderAnimating.allObjects) {
        C18SliderSelection *s=objc_getAssociatedObject(slider,&c18SliderSelectionKey);
        if (s.binding.anchor==anchor) return YES;
    }
    return NO;
}

static BOOL C18SliderRetainReparentedBinding(C18GlassBinding *binding, UIView *root) {
    if (!C18SliderOwnsReparentedBinding(binding,root)) return NO;
    // Ownership survives the settled frame; the display link does not.
    // SyncGeometry uses model geometry at rest and only arms a bounded
    // presentation follower when there is an actual native transition.
    C18SliderSyncGeometry(binding.sliderOwner);
    C18GlassApplyVisibility(binding);
    return YES;
}

static void C18SliderBeginShellTransition(id shell,id module) {
    if (!NSThread.isMainThread || shell!=C18FiveLiveShell()) return;
    UIView *owner=C18FiveObject(module,sel_registerName("contentView"));
    if (!C18GlassIs(owner,"C18BrightnessView") && !C18GlassIs(owner,"C18VolumeView")) return;
    // Cover transaction commit and the native's first layout turn; no visual
    // delay is added. The display link samples from the start, before keys exist.
    c18SliderArmUntil=CACurrentMediaTime()+0.12;
    C18SliderRefreshOwner(owner);
}

static IMP c18SliderLayoutOriginal[5];
static IMP c18SliderFluidOriginal[5];
static IMP c18SliderElasticOriginal[5];

static void C18SliderSyncHook(UIView *slider) {
    if (!NSThread.isMainThread || !slider.window) return;
    UIView *root=C18GlassIvar(C18FiveLiveShell(),"_root");
    if (!root || ![slider isDescendantOfView:root]) return;
    C18PillSyncSliderView(slider);
    C18SliderSelection *selection=objc_getAssociatedObject(slider,&c18SliderSelectionKey);
    if (!selection.binding || selection.binding.sliderOwner!=slider ||
        C18SliderBackgroundChanged(slider,selection.binding)) {
        UIView *owner=slider.superview;
        while (owner && !C18GlassIs(owner,"C18BrightnessView") && !C18GlassIs(owner,"C18VolumeView")) owner=owner.superview;
        C18SliderRefreshOwner(owner ?: slider);
        C18PillSyncSliderView(slider);
        return;
    }
    C18SliderSyncGeometry(slider);
}

#define C18_SLIDER_CLASS_HOOKS(I) \
static void C18SliderLayout##I(id self, SEL cmd) { \
    if (c18SliderLayoutOriginal[I]) ((void(*)(id,SEL))c18SliderLayoutOriginal[I])(self,cmd); \
    C18SliderSyncHook(self); \
} \
static void C18SliderFluid##I(id self, SEL cmd, id update) { \
    if (c18SliderFluidOriginal[I]) ((void(*)(id,SEL,id))c18SliderFluidOriginal[I])(self,cmd,update); \
    C18SliderSyncHook(self); \
} \
static void C18SliderElastic##I(id self, SEL cmd) { \
    if (c18SliderElasticOriginal[I]) ((void(*)(id,SEL))c18SliderElasticOriginal[I])(self,cmd); \
    C18SliderSyncHook(self); \
}
C18_SLIDER_CLASS_HOOKS(0)
C18_SLIDER_CLASS_HOOKS(1)
C18_SLIDER_CLASS_HOOKS(2)
C18_SLIDER_CLASS_HOOKS(3)
C18_SLIDER_CLASS_HOOKS(4)
#undef C18_SLIDER_CLASS_HOOKS

static void C18GlassInstallSliders(void) {
    C18SliderInstallNativeClock();
    static BOOL installed[5][3];
    const char *classes[5]={
        "CCUIBaseSliderView","CCUIContinuousSliderView","MRUContinuousSliderView",
        "CCUISteppedSliderView","MediaControlsVolumeSliderView"
    };
    const IMP layoutHooks[5]={(IMP)C18SliderLayout0,(IMP)C18SliderLayout1,(IMP)C18SliderLayout2,(IMP)C18SliderLayout3,(IMP)C18SliderLayout4};
    const IMP fluidHooks[5]={(IMP)C18SliderFluid0,(IMP)C18SliderFluid1,(IMP)C18SliderFluid2,(IMP)C18SliderFluid3,(IMP)C18SliderFluid4};
    const IMP elasticHooks[5]={(IMP)C18SliderElastic0,(IMP)C18SliderElastic1,(IMP)C18SliderElastic2,(IMP)C18SliderElastic3,(IMP)C18SliderElastic4};
    SEL layoutSel=@selector(layoutSubviews);
    SEL fluidSel=sel_registerName("_handleFluidSliderInteractionUpdate:");
    SEL elasticSel=sel_registerName("layoutElasticContentViews");
    for (NSUInteger i=0;i<5;i++) {
        Class cls=objc_getClass(classes[i]);
        if (!cls) continue;
        Class sup=class_getSuperclass(cls);
        if (!installed[i][0] && C18HookCanInstall(cls,layoutSel,"v",@[]) &&
            (!sup || class_getInstanceMethod(cls,layoutSel)!=class_getInstanceMethod(sup,layoutSel))) {
            installed[i][0]=YES;
            MSHookMessageEx(cls,layoutSel,layoutHooks[i],&c18SliderLayoutOriginal[i]);
        }
        if (!installed[i][1] && C18HookCanInstall(cls,fluidSel,"v",@[@"@"]) &&
            (!sup || class_getInstanceMethod(cls,fluidSel)!=class_getInstanceMethod(sup,fluidSel))) {
            installed[i][1]=YES;
            MSHookMessageEx(cls,fluidSel,fluidHooks[i],&c18SliderFluidOriginal[i]);
        }
        if (!installed[i][2] && C18HookCanInstall(cls,elasticSel,"v",@[]) &&
            (!sup || class_getInstanceMethod(cls,elasticSel)!=class_getInstanceMethod(sup,elasticSel))) {
            installed[i][2]=YES;
            MSHookMessageEx(cls,elasticSel,elasticHooks[i],&c18SliderElasticOriginal[i]);
        }
    }
}
