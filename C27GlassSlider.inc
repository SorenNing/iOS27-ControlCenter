// Include immediately before C27GlassWalk. YES claims a slider subtree,
// including an unrecognised layout: never let the generic walker mask its fill.
static BOOL C27SliderDarkBase(UIView *v);
static char c27SliderColorLeaseKey;
@interface C27SliderColorLease : NSObject
@property(nonatomic,weak) UIView *anchor;
@property(nonatomic,strong) UIColor *saved;
@property(nonatomic,strong) UIColor *clear;
- (void)restore;
- (void)updateForBinding:(C27GlassBinding *)binding;
@end
@implementation C27SliderColorLease
- (void)restore {
    if (_saved && [_anchor.backgroundColor isEqual:_clear]) _anchor.backgroundColor=_saved;
    _saved=nil;
}
- (void)updateForBinding:(C27GlassBinding *)binding {
    if (!binding.inside || !binding.sliderOwner || binding.anchor!=_anchor ||
        !binding.module || !binding.glass.superview || !binding.glass.ready ||
        !binding.geometrySynchronized) { [self restore]; return; }
    if (C27SliderDarkBase(_anchor)) {
        _saved=_anchor.backgroundColor;
        _anchor.backgroundColor=_clear;
    }
}
- (void)dealloc { [self restore]; }
@end

static void C27SliderUpdateColorLease(C27GlassBinding *binding) {
    C27SliderColorLease *lease=objc_getAssociatedObject(binding,&c27SliderColorLeaseKey);
    [lease updateForBinding:binding];
}

static BOOL C27SliderDarkBase(UIView *v) {
    CGFloat r,g,b,a;
    UIColor *color=[v.backgroundColor resolvedColorWithTraitCollection:v.traitCollection];
    return [color getRed:&r green:&g blue:&b alpha:&a] && a>0.01 &&
        MAX(MAX(r,g),b)<=0.42 && MAX(MAX(r,g),b)-MIN(MIN(r,g),b)<=0.12;
}
static BOOL C27SliderWithin(id v, UIView *root) {
    return [v isKindOfClass:UIView.class] && (v==root || [v isDescendantOfView:root]);
}
static BOOL C27SliderRelated(UIView *a, UIView *b) {
    return b && (C27SliderWithin(a,b) || C27SliderWithin(b,a));
}
static BOOL C27SliderOnTrack(UIView *v, UIView *slider, UIView *fill, UIView *glyph) {
    if (v==slider || !C27SliderWithin(v,slider) || C27SliderRelated(v,fill) ||
        C27SliderRelated(v,glyph)) return NO;
    for (UIView *p=v; p!=slider; p=p.superview) {
        if ([p isKindOfClass:C27GlassView.class] || [p isKindOfClass:UIControl.class] ||
            [p isKindOfClass:UIImageView.class] || [p isKindOfClass:UILabel.class]) return NO;
    }
    return YES;
}

static UIView *C27SliderCurrentBackground(UIView *slider) {
    UIView *fill=C27FiveObject(slider,sel_registerName("valueIndicatorClippingView"));
    UIView *glyph=C27FiveObject(slider,sel_registerName("glyphContainerView"));
    if (!C27SliderWithin(fill,slider) || fill==slider) fill=nil;
    if (!C27SliderWithin(glyph,slider) || glyph==slider) glyph=nil;
    UIView *background=C27FiveObject(slider,sel_registerName("backgroundView"));
    if (!background || background.hidden || !C27SliderOnTrack(background,slider,fill,glyph))
        background=C27GlassIvar(slider,"_backgroundView");
    if (!background || background.hidden || !C27SliderOnTrack(background,slider,fill,glyph))
        background=C27GlassIvar(slider,"_materialView");
    return (background && !background.hidden && C27SliderOnTrack(background,slider,fill,glyph)) ? background : nil;
}

static BOOL C27SliderBackgroundChanged(UIView *slider, C27GlassBinding *binding) {
    UIView *current=C27SliderCurrentBackground(slider);
    // A getter may expose a wrapper around our actual material. Retain that
    // descendant, but never retain material A after an unrelated current B.
    return current && binding.anchor && !C27SliderWithin(binding.anchor,current);
}

// Do not rely on an un-seen binding being detached by the shell sweep: that
// sweep deliberately preserves live anchors during native reparenting.
@interface C27SliderSelection : NSObject
@property(nonatomic,weak) C27GlassBinding *binding;
@property(nonatomic,weak) C27SliderColorLease *colorLease;
@property(nonatomic) BOOL followingGeometry;
@property(nonatomic) NSUInteger settledFrames;
@end
@implementation C27SliderSelection
@end
static char c27SliderSelectionKey;
static NSHashTable<UIView *> *c27SliderAnimating;
static CADisplayLink *c27SliderLink;
static NSUInteger c27SliderGeneration;
static CFTimeInterval c27SliderDeadline;
static CFTimeInterval c27SliderArmUntil;
static BOOL C27SliderAlignLayer(UIView *slider, C27SliderSelection *selection, BOOL livePresentation);
static BOOL C27SliderNativeClockSync(UIView *slider, C27SliderSelection *selection);
static void C27SliderFinishNativeClock(UIView *slider, C27SliderSelection *selection);
static void C27SliderAdoptNativeClock(UIView *slider, C27SliderSelection *selection);

static void C27SliderStopObserving(void) {
    [c27SliderLink invalidate]; c27SliderLink=nil;
    for (UIView *slider in c27SliderAnimating.allObjects) {
        C27SliderSelection *selection=objc_getAssociatedObject(slider,&c27SliderSelectionKey);
        if (selection.binding.sliderOwner!=slider) continue;
        if (selection.binding.sliderClock) {
            C27SliderFinishNativeClock(slider,selection);
            continue;
        }
        C27SliderAlignLayer(slider,selection,NO);
        if (selection.followingGeometry) {
            [selection.binding.glass endTransitionGeometry];
            selection.followingGeometry=NO;
        }
    }
    [c27SliderAnimating removeAllObjects];
}

static BOOL C27SliderCanFollowAnchor(UIView *slider, UIView *anchor) {
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    return root && slider && anchor && slider.window && slider.window==anchor.window &&
        [slider isDescendantOfView:root] && [anchor isDescendantOfView:root];
}

static BOOL C27SliderOwnsReparentedBinding(C27GlassBinding *binding, UIView *root) {
    UIView *slider=binding.sliderOwner;
    UIView *anchor=binding.anchor;
    C27SliderSelection *selection=slider ? objc_getAssociatedObject(slider,&c27SliderSelectionKey) : nil;
    if (!binding || binding.inside || !root || binding.shellRoot!=root || !binding.module ||
        !slider || !anchor || selection.binding!=binding || objc_getAssociatedObject(anchor,&bindingKey)!=binding ||
        !C27SliderCanFollowAnchor(slider,anchor) || !C27GlassSliderMaterial(anchor) ||
        !C27GlassDedicatedMaterial(anchor) || anchor.interactions.count ||
        C27SliderBackgroundChanged(slider,binding)) return NO;
    UIView *fill=C27FiveObject(slider,sel_registerName("valueIndicatorClippingView"));
    UIView *glyph=C27FiveObject(slider,sel_registerName("glyphContainerView"));
    if (![fill isKindOfClass:UIView.class]) fill=nil;
    if (![glyph isKindOfClass:UIView.class]) glyph=nil;
    return !C27SliderRelated(anchor,fill) && !C27SliderRelated(anchor,glyph);
}

// During expand/collapse Control Center can reparent the native slider's
// backdrop independently of its slider host. Move our sibling overlay with
// that backdrop before sampling its presentation geometry, or it remains as
// a stale compact-state plate behind the expanded control.
static BOOL C27SliderRehomeGlass(C27GlassBinding *binding, UIView *anchor) {
    C27GlassView *glass=binding.glass;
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

static BOOL C27SliderAffineFinite(CATransform3D transform) {
    if (!CATransform3DIsAffine(transform)) return NO;
    CGAffineTransform t=CATransform3DGetAffineTransform(transform);
    return isfinite(t.a) && isfinite(t.b) && isfinite(t.c) &&
        isfinite(t.d) && isfinite(t.tx) && isfinite(t.ty);
}

static CALayer *C27SliderLayerRoot(CALayer *layer) {
    for (CALayer *p=layer; p.superlayer; p=p.superlayer) layer=p.superlayer;
    return layer;
}

static BOOL C27SliderSampleGeometry(UIView *anchor, UIView *host, BOOL livePresentation,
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
    CGFloat radius=source.cornerRadius>0 ? source.cornerRadius : C27GlassNativeRadius(anchor);
    if (!C27GlassFiniteRect(bounds) || !C27SliderAffineFinite(source.transform) ||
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
    if (C27SliderLayerRoot(source)!=C27SliderLayerRoot(target) ||
        !CATransform3DEqualToTransform(target.sublayerTransform,CATransform3DIdentity)) return NO;
    // Cross-parent conversion is allowed only in one affine presentation tree.
    // Unknown 3D or destination sublayer transforms fall back to native paint.
    for (CALayer *p=source; p; p=p.superlayer)
        if (!C27SliderAffineFinite(p.transform) || !C27SliderAffineFinite(p.sublayerTransform)) return NO;
    for (CALayer *p=target; p; p=p.superlayer)
        if (!C27SliderAffineFinite(p.transform) || !C27SliderAffineFinite(p.sublayerTransform)) return NO;
    CGPoint p0=[target convertPoint:CGPointMake(CGRectGetMinX(bounds),CGRectGetMinY(bounds)) fromLayer:source];
    CGPoint p1=[target convertPoint:CGPointMake(CGRectGetMaxX(bounds),CGRectGetMinY(bounds)) fromLayer:source];
    CGPoint p2=[target convertPoint:CGPointMake(CGRectGetMinX(bounds),CGRectGetMaxY(bounds)) fromLayer:source];
    CGPoint p3=[target convertPoint:CGPointMake(CGRectGetMaxX(bounds),CGRectGetMaxY(bounds)) fromLayer:source];
    C27SliderAffine affine; C27SliderPoint position;
    if (!C27SliderFitAffine((C27SliderPoint){p0.x,p0.y},(C27SliderPoint){p1.x,p1.y},
                            (C27SliderPoint){p2.x,p2.y},(C27SliderPoint){p3.x,p3.y},
                            (C27SliderSize){bounds.size.width,bounds.size.height},
                            (C27SliderPoint){source.anchorPoint.x,source.anchorPoint.y},
                            &affine,&position)) return NO;
    if (boundsOut) *boundsOut=bounds;
    if (radiusOut) *radiusOut=radius;
    if (anchorOut) *anchorOut=source.anchorPoint;
    if (positionOut) *positionOut=CGPointMake(position.x,position.y);
    if (transformOut) *transformOut=CATransform3DMakeAffineTransform(
        CGAffineTransformMake(affine.a,affine.b,affine.c,affine.d,0,0));
    return YES;
}

#include "C27SliderClock.inc"

static BOOL C27SliderAlignLayer(UIView *slider, C27SliderSelection *selection, BOOL livePresentation) {
    C27GlassBinding *binding=selection.binding;
    if (!binding) return NO;
    C27GlassView *glass=binding.glass;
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
        C27SliderCanFollowAnchor(slider,anchor) && host;
    if (valid && binding.inside) {
        CALayer *sample=livePresentation ? (anchor.layer.presentationLayer ?: anchor.layer) : anchor.layer;
        bounds=sample.bounds; radius=sample.cornerRadius>0 ? sample.cornerRadius : C27GlassNativeRadius(anchor);
        // The background belongs to the host itself, but a child replacement
        // also inherits its sublayerTransform. Reject rather than double it.
        valid=C27GlassFiniteRect(bounds) && isfinite(radius) && radius>=0 &&
            CATransform3DEqualToTransform(sample.sublayerTransform,CATransform3DIdentity) &&
            CATransform3DEqualToTransform(anchor.layer.sublayerTransform,CATransform3DIdentity);
    } else if (valid) {
        valid=C27SliderSampleGeometry(anchor,host,livePresentation,&bounds,&radius,&anchorPoint,&position,&transform);
    }
    // Only mutate the hierarchy after a complete sample in the destination
    // parent's coordinate space has been validated.
    if (valid) valid=C27SliderRehomeGlass(binding,anchor);
    if (valid) {
        CGRect geometry=binding.inside ? (CGRect){CGPointZero,bounds.size} : bounds;
        radius=C27PillSliderCapsuleRadius(slider,geometry,radius);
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
    C27GlassApplyVisibility(binding);
    [CATransaction commit];
    return valid;
}

@interface C27SliderSpringObserver : NSObject
- (void)tick:(CADisplayLink *)link;
@end
@implementation C27SliderSpringObserver
- (void)tick:(CADisplayLink *)link {
    if (link!=c27SliderLink) return;
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    if (!root || c27SliderGeneration!=C27FivePresentationGeneration() || CACurrentMediaTime()>c27SliderDeadline) {
        C27SliderStopObserving();
        return;
    }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (UIView *slider in c27SliderAnimating.allObjects) {
        C27SliderSelection *selection=objc_getAssociatedObject(slider,&c27SliderSelectionKey);
        if (selection.binding && selection.binding.sliderOwner!=slider) {
            selection.binding=nil;
            [c27SliderAnimating removeObject:slider];
            continue;
        }
        UIView *anchor=selection.binding.anchor;
        if (!slider.window || ![slider isDescendantOfView:root] || !anchor) {
            if (selection.binding.sliderClock) C27SliderFinishNativeClock(slider,selection);
            else C27SliderAlignLayer(slider,selection,NO);
            [selection.binding.glass endTransitionGeometry];
            selection.followingGeometry=NO;
            [c27SliderAnimating removeObject:slider];
            continue;
        }
        BOOL moving=CACurrentMediaTime()<c27SliderArmUntil || C27GlassChainInFlight(anchor) ||
            C27FillMaskNeedsPresentation(slider);
        selection.settledFrames=C27GlassSettledFrames((unsigned)selection.settledFrames,YES,moving);
        if (selection.binding.sliderClock) {
            if (selection.settledFrames>=2) {
                C27SliderFinishNativeClock(slider,selection);
                C27PillUpdateSliderFillMask(slider,NO);
                if (C27GlassIs(slider,"CCUISteppedSliderView")) C27PillUpdateSteppedSliderMasks(slider,NO);
                [c27SliderAnimating removeObject:slider];
            } else {
                C27SliderNativeClock *clock=selection.binding.sliderClock;
                if (clock.blockedKeys.count || clock.blockedUnnamed || !selection.binding.geometrySynchronized) {
                    C27SliderNativeClockSync(slider,selection);
                }
                if (C27FillMaskNeedsPresentation(slider)) C27PillUpdateSliderFillMask(slider,YES);
                if (C27GlassIs(slider,"CCUISteppedSliderView")) C27PillUpdateSteppedSliderMasks(slider,YES);
            }
            continue;
        }
        if (selection.settledFrames>=2) {
            C27SliderAlignLayer(slider,selection,NO);
            C27PillUpdateSliderFillMask(slider,NO);
            if (C27GlassIs(slider,"CCUISteppedSliderView")) C27PillUpdateSteppedSliderMasks(slider,NO);
            [selection.binding.glass endTransitionGeometry];
            selection.followingGeometry=NO;
            [c27SliderAnimating removeObject:slider];
            continue;
        }
        C27SliderAlignLayer(slider,selection,YES);
        C27PillUpdateSliderFillMask(slider,YES);
        if (C27GlassIs(slider,"CCUISteppedSliderView")) C27PillUpdateSteppedSliderMasks(slider,YES);
    }
    [CATransaction commit];
    if (!c27SliderAnimating.count) C27SliderStopObserving();
}
@end

static void C27SliderSyncGeometry(UIView *slider) {
    if (!NSThread.isMainThread || !slider.window) return;
    C27SliderSelection *selection=objc_getAssociatedObject(slider,&c27SliderSelectionKey);
    C27GlassBinding *binding=selection.binding;
    UIView *anchor=binding.anchor;
    if (!binding || binding.sliderOwner!=slider || !anchor || !binding.glass.superview) return;
    C27SliderAdoptNativeClock(slider,selection);
    BOOL coupled=(binding.sliderClock!=nil);
    NSUInteger generation=C27FivePresentationGeneration();
    if (!generation) return;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        BOOL animating=CACurrentMediaTime()<c27SliderArmUntil || C27GlassChainInFlight(anchor) ||
            C27FillMaskNeedsPresentation(slider) || [c27SliderAnimating containsObject:slider];
        if (animating) {
            if (c27SliderLink && c27SliderGeneration!=generation) C27SliderStopObserving();
            if (!c27SliderAnimating) c27SliderAnimating=[NSHashTable weakObjectsHashTable];
            if (![c27SliderAnimating containsObject:slider]) selection.settledFrames=0;
            [c27SliderAnimating addObject:slider];
            c27SliderGeneration=generation;
            c27SliderDeadline=CACurrentMediaTime()+3.0;
            if (!c27SliderLink) {
                c27SliderLink=[CADisplayLink displayLinkWithTarget:[C27SliderSpringObserver new] selector:@selector(tick:)];
                [c27SliderLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
            }
#if TARGET_OS_IPHONE && defined(UIKIT_EXTERN)
            if (@available(iOS 15.0, *)) {
                BOOL needsHighRate=!coupled || C27FillMaskNeedsPresentation(slider) || C27GlassIs(slider,"CCUISteppedSliderView");
                if (!needsHighRate) {
                    for (UIView *other in c27SliderAnimating.allObjects) {
                        C27SliderSelection *os=objc_getAssociatedObject(other,&c27SliderSelectionKey);
                        if (!os.binding.sliderClock || C27FillMaskNeedsPresentation(other) || C27GlassIs(other,"CCUISteppedSliderView")) {
                            needsHighRate=YES; break;
                        }
                    }
                }
                CAFrameRateRange range=needsHighRate ? CAFrameRateRangeMake(60, 120, 120) : CAFrameRateRangeMake(15, 30, 20);
                if (c27SliderLink.preferredFrameRateRange.preferred!=range.preferred)
                    c27SliderLink.preferredFrameRateRange=range;
            }
#endif
            if (coupled) C27SliderNativeClockSync(slider,selection);
            else C27SliderAlignLayer(slider,selection,YES);
            C27PillUpdateSliderFillMask(slider,YES);
            if (C27GlassIs(slider,"CCUISteppedSliderView")) C27PillUpdateSteppedSliderMasks(slider,YES);
        } else {
            if (coupled) C27SliderFinishNativeClock(slider,selection);
            else C27SliderAlignLayer(slider,selection,NO);
            C27PillUpdateSliderFillMask(slider,NO);
            if (C27GlassIs(slider,"CCUISteppedSliderView")) C27PillUpdateSteppedSliderMasks(slider,NO);
            if (selection.followingGeometry) {
                [binding.glass endTransitionGeometry];
                selection.followingGeometry=NO;
                [c27SliderAnimating removeObject:slider];
                if (!c27SliderAnimating.count && c27SliderLink) C27SliderStopObserving();
            }
        }
        [CATransaction commit];
    }];
}

static void C27SliderAdoptBinding(UIView *slider, C27SliderSelection *selection, C27GlassBinding *binding) {
    UIView *previous=binding.sliderOwner;
    if (previous && previous!=slider) {
        C27SliderSelection *oldSelection=objc_getAssociatedObject(previous,&c27SliderSelectionKey);
        if (oldSelection.binding==binding) oldSelection.binding=nil;
        [c27SliderAnimating removeObject:previous];
    }
    selection.binding=binding;
    binding.sliderOwner=slider;
}

static void C27SliderTrack(UIView *slider, UIView *scope, NSMutableSet<UIView *> *seen) {
    if (!C27GlassVisibleInModule(slider,scope)) return;
    UIView *fill=C27FiveObject(slider,sel_registerName("valueIndicatorClippingView"));
    UIView *glyph=C27FiveObject(slider,sel_registerName("glyphContainerView"));
    if (!C27SliderWithin(fill,slider) || fill==slider) fill=nil;
    if (!C27SliderWithin(glyph,slider) || glyph==slider) glyph=nil;
    UIView *bg=C27SliderCurrentBackground(slider);
    BOOL explicitBG=(bg!=nil);
    C27SliderSelection *selection=objc_getAssociatedObject(slider,&c27SliderSelectionKey);
    C27GlassBinding *old=selection.binding;
    // A native material can be reused by another slider. Drop a stale local
    // selection without detaching the new owner's live binding.
    if (old && old.sliderOwner!=slider) {
        selection.binding=nil;
        [c27SliderAnimating removeObject:slider];
        old=nil;
    }
    // A live, already-owned material can move out of the slider subtree.
    // Do not let discovery detach that binding before the geometry follower
    // has moved its sibling overlay to the material's new parent.
    BOOL backgroundChanged=C27SliderBackgroundChanged(slider,old);
    if (!C27SliderWithin(old.anchor,slider) && !backgroundChanged &&
        C27SliderOwnsReparentedBinding(old,C27GlassIvar(C27FiveLiveShell(),"_root"))) {
        C27SliderSyncGeometry(slider);
        [seen addObject:old.anchor];
        C27GlassApplyVisibility(old);
        return;
    }
    UIView *anchor=nil;
    // Retain the previously identified track across transient layout/elastic frames.
    if (old && !old.inside && C27SliderWithin(old.anchor,slider) &&
        !backgroundChanged && !C27SliderRelated(old.anchor,fill) && !C27SliderRelated(old.anchor,glyph) &&
        C27GlassDedicatedMaterial(old.anchor)) anchor=old.anchor;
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
            if ((v.hidden && v!=old.anchor) || v==fill || v==glyph || [v isKindOfClass:C27GlassView.class]) continue;
            if (C27GlassIsMaterial(v)) {
                if (C27GlassSliderMaterial(v) && C27SliderOnTrack(v,slider,fill,glyph) &&
                    C27GlassDedicatedMaterial(v) && !v.interactions.count) {
                    if (anchor) { ambiguous=YES; break; }
                    anchor=v;
                }
            } else if (![v isKindOfClass:UIControl.class] &&
                       ![v isKindOfClass:UIImageView.class] && ![v isKindOfClass:UILabel.class] &&
                       !v.isAccessibilityElement) [todo addObject:v];
        }
    }
    if (ambiguous || !budget) anchor=nil;
    if (!anchor && explicitBG && C27GlassDedicatedMaterial(bg) && !bg.interactions.count) anchor=bg;
    BOOL inside=NO;
    if (!anchor && !ambiguous && budget) {
        // No geometry-only fallback. Accept a confirmed background getter's
        // plain color, or the adopted slider's own color with separate fill.
        UIView *base=(explicitBG && bg.class==UIView.class) ? bg : (fill ? slider : nil);
        C27SliderColorLease *lease=selection.colorLease;
        if (base && (C27SliderDarkBase(base) || (lease.anchor==base && lease.saved &&
            [base.backgroundColor isEqual:lease.clear]))) { anchor=base; inside=YES; }
    }
    if (old && (old.anchor!=anchor || old.inside!=inside)) C27GlassDetach(old);
    if (!anchor) return;
    C27GlassBind(anchor,scope,!inside,inside,anchor.layer.cornerRadius,seen);
    C27GlassBinding *binding=objc_getAssociatedObject(anchor,&bindingKey);
    if (!binding || ![seen containsObject:anchor]) return;
    if (!selection) {
        selection=[C27SliderSelection new];
        objc_setAssociatedObject(slider,&c27SliderSelectionKey,selection,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    C27SliderAdoptBinding(slider,selection,binding);
    // On iOS 16 legacy sliders (e.g. MRUContinuousSliderView), a second native
    // MTMaterialView (_backgroundView or _materialView) can coexist alongside
    // CC27's ControlCenterModuleBackground. Reversibly suppress any unmasked
    // duplicate track material so its 35% native corners never bleed behind glass.
    UIView *extraCandidates[3]={
        C27FiveObject(slider,sel_registerName("backgroundView")),
        C27GlassIvar(slider,"_backgroundView"),
        C27GlassIvar(slider,"_materialView")
    };
    for (NSUInteger i=0;i<3;i++) {
        UIView *extra=extraCandidates[i];
        if (!extra || extra==anchor || !C27SliderOnTrack(extra,slider,fill,glyph)) continue;
        if (C27SliderRelated(extra,anchor)) continue;
        if (C27GlassDedicatedMaterial(extra) && !extra.interactions.count) {
            C27GlassSuppressSurface(extra,binding.glass.ready);
        }
    }
    // Always sample newly bound/reparented tracks. Animation keys may not exist
    // yet inside UIView's animation block, and may live on a parent rotor.
    C27SliderSyncGeometry(slider);
    if (!inside) return;
    // The glass is below all native subviews. Never clear a slider layer's
    // mask, contents, filters or opacity. Release only the color we own.
    C27SliderColorLease *lease=objc_getAssociatedObject(binding,&c27SliderColorLeaseKey);
    if (!lease) {
        lease=[C27SliderColorLease new]; lease.anchor=anchor; lease.clear=UIColor.clearColor;
        objc_setAssociatedObject(binding,&c27SliderColorLeaseKey,lease,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // Detach restores synchronously even if readiness stays YES forever.
        // The normal readiness callback and every geometry alignment both pass
        // through ApplyVisibility, including invalid -> valid without an event.
        binding.restoreOwnedAppearance=^{ [lease restore]; };
    }
    selection.colorLease=lease;
    if (anchor.subviews.firstObject!=binding.glass) [anchor sendSubviewToBack:binding.glass];
    C27SliderUpdateColorLease(binding);
}

static BOOL C27GlassVisitSlider(UIView *view,UIView *scope,NSMutableSet<UIView *> *seen) {
    if (C27GlassIs(view,"C27BrightnessView")) {
        UIView *slider=C27GlassIvar(view,"_slider");
        if (slider!=view && C27SliderWithin(slider,view)) C27SliderTrack(slider,scope,seen);
    } else if (C27GlassIs(view,"C27VolumeView")) {
        UIView *volume=C27GlassIvar(view,"_volumeView");
        id sliders=C27FiveObject(view,sel_registerName("_sliders"));
        if (C27SliderWithin(volume,view) && [sliders isKindOfClass:NSArray.class])
            for (UIView *slider in sliders) if (C27SliderWithin(slider,volume)) C27SliderTrack(slider,scope,seen);
        UIView *primary=C27FiveObject(volume,sel_registerName("primarySlider"));
        if (C27SliderWithin(primary,volume)) C27SliderTrack(primary,scope,seen);
    } else if (view==scope && (C27GlassSliderView(view) || C27GlassIs(view,"MRUContinuousSliderView"))) {
        C27SliderTrack(view,scope,seen);
    } else return NO;
    return YES;
}

static void C27SliderRefreshOwner(UIView *owner) {
    if (!NSThread.isMainThread || !owner.window) return;
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    if (!root || ![owner isDescendantOfView:root]) return;
    [UIView performWithoutAnimation:^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        NSMutableSet<UIView *> *seen=[NSMutableSet set];
        C27GlassVisitSlider(owner,owner,seen);
        [CATransaction commit];
    }];
}

static BOOL C27SliderObservedAnchor(UIView *anchor) {
    for (UIView *slider in c27SliderAnimating.allObjects) {
        C27SliderSelection *s=objc_getAssociatedObject(slider,&c27SliderSelectionKey);
        if (s.binding.anchor==anchor) return YES;
    }
    return NO;
}

static BOOL C27SliderRetainReparentedBinding(C27GlassBinding *binding, UIView *root) {
    if (!C27SliderOwnsReparentedBinding(binding,root)) return NO;
    // Ownership survives the settled frame; the display link does not.
    // SyncGeometry uses model geometry at rest and only arms a bounded
    // presentation follower when there is an actual native transition.
    C27SliderSyncGeometry(binding.sliderOwner);
    C27GlassApplyVisibility(binding);
    return YES;
}

static void C27SliderBeginShellTransition(id shell,id module) {
    if (!NSThread.isMainThread || shell!=C27FiveLiveShell()) return;
    UIView *owner=C27FiveObject(module,sel_registerName("contentView"));
    if (!C27GlassIs(owner,"C27BrightnessView") && !C27GlassIs(owner,"C27VolumeView")) return;
    // Cover transaction commit and the native's first layout turn; no visual
    // delay is added. The display link samples from the start, before keys exist.
    c27SliderArmUntil=CACurrentMediaTime()+0.12;
    C27SliderRefreshOwner(owner);
}

static IMP c27SliderLayoutOriginal[5];
static IMP c27SliderFluidOriginal[5];
static IMP c27SliderElasticOriginal[5];

static void C27SliderSyncHook(UIView *slider) {
    if (!NSThread.isMainThread || !slider.window) return;
    UIView *root=C27GlassIvar(C27FiveLiveShell(),"_root");
    if (!root || ![slider isDescendantOfView:root]) return;
    C27PillSyncSliderView(slider);
    C27SliderSelection *selection=objc_getAssociatedObject(slider,&c27SliderSelectionKey);
    if (!selection.binding || selection.binding.sliderOwner!=slider ||
        C27SliderBackgroundChanged(slider,selection.binding)) {
        UIView *owner=slider.superview;
        while (owner && !C27GlassIs(owner,"C27BrightnessView") && !C27GlassIs(owner,"C27VolumeView")) owner=owner.superview;
        C27SliderRefreshOwner(owner ?: slider);
        C27PillSyncSliderView(slider);
        return;
    }
    C27SliderSyncGeometry(slider);
}

#define C27_SLIDER_CLASS_HOOKS(I) \
static void C27SliderLayout##I(id self, SEL cmd) { \
    if (c27SliderLayoutOriginal[I]) ((void(*)(id,SEL))c27SliderLayoutOriginal[I])(self,cmd); \
    C27SliderSyncHook(self); \
} \
static void C27SliderFluid##I(id self, SEL cmd, id update) { \
    if (c27SliderFluidOriginal[I]) ((void(*)(id,SEL,id))c27SliderFluidOriginal[I])(self,cmd,update); \
    C27SliderSyncHook(self); \
} \
static void C27SliderElastic##I(id self, SEL cmd) { \
    if (c27SliderElasticOriginal[I]) ((void(*)(id,SEL))c27SliderElasticOriginal[I])(self,cmd); \
    C27SliderSyncHook(self); \
}
C27_SLIDER_CLASS_HOOKS(0)
C27_SLIDER_CLASS_HOOKS(1)
C27_SLIDER_CLASS_HOOKS(2)
C27_SLIDER_CLASS_HOOKS(3)
C27_SLIDER_CLASS_HOOKS(4)
#undef C27_SLIDER_CLASS_HOOKS

static void C27GlassInstallSliders(void) {
    C27SliderInstallNativeClock();
    static BOOL installed[5][3];
    const char *classes[5]={
        "CCUIBaseSliderView","CCUIContinuousSliderView","MRUContinuousSliderView",
        "CCUISteppedSliderView","MediaControlsVolumeSliderView"
    };
    const IMP layoutHooks[5]={(IMP)C27SliderLayout0,(IMP)C27SliderLayout1,(IMP)C27SliderLayout2,(IMP)C27SliderLayout3,(IMP)C27SliderLayout4};
    const IMP fluidHooks[5]={(IMP)C27SliderFluid0,(IMP)C27SliderFluid1,(IMP)C27SliderFluid2,(IMP)C27SliderFluid3,(IMP)C27SliderFluid4};
    const IMP elasticHooks[5]={(IMP)C27SliderElastic0,(IMP)C27SliderElastic1,(IMP)C27SliderElastic2,(IMP)C27SliderElastic3,(IMP)C27SliderElastic4};
    SEL layoutSel=@selector(layoutSubviews);
    SEL fluidSel=sel_registerName("_handleFluidSliderInteractionUpdate:");
    SEL elasticSel=sel_registerName("layoutElasticContentViews");
    for (NSUInteger i=0;i<5;i++) {
        Class cls=objc_getClass(classes[i]);
        if (!cls) continue;
        Class sup=class_getSuperclass(cls);
        if (!installed[i][0] && C27HookCanInstall(cls,layoutSel,"v",@[]) &&
            (!sup || class_getInstanceMethod(cls,layoutSel)!=class_getInstanceMethod(sup,layoutSel))) {
            installed[i][0]=YES;
            MSHookMessageEx(cls,layoutSel,layoutHooks[i],&c27SliderLayoutOriginal[i]);
        }
        if (!installed[i][1] && C27HookCanInstall(cls,fluidSel,"v",@[@"@"]) &&
            (!sup || class_getInstanceMethod(cls,fluidSel)!=class_getInstanceMethod(sup,fluidSel))) {
            installed[i][1]=YES;
            MSHookMessageEx(cls,fluidSel,fluidHooks[i],&c27SliderFluidOriginal[i]);
        }
        if (!installed[i][2] && C27HookCanInstall(cls,elasticSel,"v",@[]) &&
            (!sup || class_getInstanceMethod(cls,elasticSel)!=class_getInstanceMethod(sup,elasticSel))) {
            installed[i][2]=YES;
            MSHookMessageEx(cls,elasticSel,elasticHooks[i],&c27SliderElasticOriginal[i]);
        }
    }
}
