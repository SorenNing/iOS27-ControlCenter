#!/usr/bin/env python3
"""Production slider transition integration harness (no UIKit/device claims).

Linux: python3 tools/test_slider_transition.py --syntax-only
macOS: python3 tools/test_slider_transition.py
Extracts current production bodies on every invocation. Syntax mode never links
or executes. Runtime uses real QuartzCore conversion and Foundation view doubles;
it does not cover display-link scheduling, UIKit rendering, or lease installation.
"""
import argparse
import os
import platform
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SDK = Path('/opt/theos/sdks/iPhoneOS16.5.sdk')


def definition(text, name):
    """Find a definition, not its forward declaration; balance lexical braces."""
    match = re.search(r'^static\s+[^;{}]+?\b' + re.escape(name) +
                      r'\s*\([^;{}]*\)\s*\{', text, re.M)
    if not match:
        raise ValueError('缺少生产函数定义：' + name)
    tokens = re.finditer(r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|'
                         r"'(?:\\.|[^'\\])*'|[{}]", text[match.end()-1:])
    depth = 0
    for token in tokens:
        if token.group() == '{':
            depth += 1
        elif token.group() == '}':
            depth -= 1
            if not depth:
                end = match.end()-1 + token.end()
                return text[match.start():end]
    raise ValueError('生产函数括号不完整：' + name)


def objc_block(text, kind, name):
    match = re.search(r'@' + kind + r'\s+' + name + r'\b[\s\S]*?@end', text)
    if not match:
        raise ValueError('缺少生产 Objective-C 类型：' + kind + ' ' + name)
    return match.group()


PREFIX = r'''
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "C27HookRuntime.h"
#include "C27SliderGeometry.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

/* Real CALayer geometry/conversion; only presentation/model identities and
 * invalid getter values are injected. No coordinate policy is mocked. */
@interface TestLayer : CALayer
@property(nonatomic,strong) CALayer *testPresentation;
@property(nonatomic,weak) CALayer *testModel;
@property(nonatomic) NSUInteger conversions;
@property(nonatomic) BOOL overrideTransform, overrideSublayer, overrideRadius;
@property(nonatomic) CATransform3D testTransform, testSublayer;
@property(nonatomic) CGFloat testRadius;
@property(nonatomic,strong) NSArray<NSNumber *> *radiusReads;
@property(nonatomic) NSUInteger radiusIndex;
@end
@implementation TestLayer
- (instancetype)presentationLayer { return (TestLayer *)self.testPresentation; }
- (instancetype)modelLayer { return (TestLayer *)(self.testModel ?: self); }
- (CATransform3D)transform { return self.overrideTransform ? self.testTransform : super.transform; }
- (CATransform3D)sublayerTransform { return self.overrideSublayer ? self.testSublayer : super.sublayerTransform; }
- (CGFloat)cornerRadius {
    if (self.radiusReads.count) {
        NSUInteger i=MIN(self.radiusIndex,self.radiusReads.count-1);
        self.radiusIndex++;
        return self.radiusReads[i].doubleValue;
    }
    return self.overrideRadius ? self.testRadius : super.cornerRadius;
}
- (CGPoint)convertPoint:(CGPoint)p fromLayer:(CALayer *)other {
    self.conversions++;
    return [super convertPoint:p fromLayer:other];
}
@end

@interface UIColor : NSObject
@property(nonatomic) CGFloat r,g,b,a;
+ (instancetype)color:(CGFloat)white alpha:(CGFloat)alpha;
+ (instancetype)clearColor;
- (UIColor *)resolvedColorWithTraitCollection:(id)traits;
- (BOOL)getRed:(CGFloat *)r green:(CGFloat *)g blue:(CGFloat *)b alpha:(CGFloat *)a;
@end
@implementation UIColor
+ (instancetype)color:(CGFloat)white alpha:(CGFloat)alpha {
    UIColor *c=[self new]; c.r=c.g=c.b=white; c.a=alpha; return c;
}
+ (instancetype)clearColor { return [self color:0 alpha:0]; }
- (UIColor *)resolvedColorWithTraitCollection:(id)traits { (void)traits; return self; }
- (BOOL)getRed:(CGFloat *)r green:(CGFloat *)g blue:(CGFloat *)b alpha:(CGFloat *)a {
    *r=self.r; *g=self.g; *b=self.b; *a=self.a; return YES;
}
- (BOOL)isEqual:(id)object {
    if (![object isKindOfClass:UIColor.class]) return NO;
    UIColor *c=object; return self.r==c.r && self.g==c.g && self.b==c.b && self.a==c.a;
}
- (NSUInteger)hash { return (NSUInteger)(self.a*1000+self.r*100); }
@end

@interface UIView : NSObject
@property(nonatomic,strong) TestLayer *layer;
@property(nonatomic,weak) UIView *superview;
@property(nonatomic,strong) UIView *window;
@property(nonatomic,strong) NSMutableArray<UIView *> *children;
@property(nonatomic,readonly) NSArray<UIView *> *subviews;
@property(nonatomic) CGRect bounds;
@property(nonatomic) BOOL hidden;
@property(nonatomic,strong) UIColor *backgroundColor;
@property(nonatomic,strong) id traitCollection;
@property(nonatomic) NSUInteger insertions;
- (BOOL)isDescendantOfView:(UIView *)view;
- (void)addSubview:(UIView *)view;
- (void)removeFromSuperview;
- (void)insertSubview:(UIView *)view atIndex:(NSInteger)index;
- (void)insertSubview:(UIView *)view aboveSubview:(UIView *)sibling;
@end
@implementation UIView
- (instancetype)init {
    if ((self=[super init])) { _layer=[TestLayer layer]; _children=[NSMutableArray new]; }
    return self;
}
- (UIView *)window { return _window ?: self.superview.window; }
- (NSArray<UIView *> *)subviews { return [self.children copy]; }
- (CGRect)bounds { return self.layer.bounds; }
- (void)setBounds:(CGRect)b { self.layer.bounds=b; }
- (BOOL)isDescendantOfView:(UIView *)view {
    for (UIView *v=self;v;v=v.superview) if (v==view) return YES;
    return NO;
}
- (void)removeFromSuperview {
    [self.superview.children removeObjectIdenticalTo:self]; self.superview=nil;
    [self.layer removeFromSuperlayer];
}
- (void)addSubview:(UIView *)v { [self insertSubview:v atIndex:(NSInteger)self.children.count]; }
- (void)insertSubview:(UIView *)v atIndex:(NSInteger)i {
    [v removeFromSuperview]; i=MAX(0,MIN(i,(NSInteger)self.children.count));
    [self.children insertObject:v atIndex:(NSUInteger)i]; v.superview=self;
    [self.layer insertSublayer:v.layer atIndex:(unsigned)i]; self.insertions++;
}
- (void)insertSubview:(UIView *)v aboveSubview:(UIView *)sibling {
    [v removeFromSuperview];
    NSUInteger i=[self.children indexOfObjectIdenticalTo:sibling];
    [self insertSubview:v atIndex:i==NSNotFound ? (NSInteger)self.children.count : (NSInteger)i+1];
}
@end
@interface UIControl : UIView
@property(nonatomic) BOOL selected;
@end
@implementation UIControl
@end
@interface CCUIBaseSliderView : UIView
@end
@implementation CCUIBaseSliderView
@end

@interface C27GlassView : UIView
@property(nonatomic) BOOL ready;
@property(nonatomic) CGFloat glassCornerRadius;
@property(nonatomic,copy) void (^readinessChanged)(C27GlassView *);
@property(nonatomic) NSUInteger follows, ends, readyChanges;
- (void)followTransitionBounds:(CGRect)bounds radius:(CGFloat)radius;
- (void)endTransitionGeometry;
- (void)c27SyncBackdropActive;
@end
@implementation C27GlassView
- (void)c27SyncBackdropActive {}
- (void)setReady:(BOOL)value {
    if (_ready==value) return;
    _ready=value; self.readyChanges++;
    if (self.readinessChanged) self.readinessChanged(self);
}
- (void)followTransitionBounds:(CGRect)b radius:(CGFloat)r {
    self.bounds=b; self.glassCornerRadius=r; self.follows++;
    /* Deliberately keep readiness YES, as a cached production raster can. */
}
- (void)endTransitionGeometry { self.ends++; }
@end
@interface TestShell : NSObject { @public UIView *_root; }
@end
@implementation TestShell
@end
static TestShell *testShell;
static id C27FiveLiveShell(void) { return testShell; }
static CGFloat C27PillSliderCapsuleRadius(UIView *s, CGRect b, CGFloat r) { (void)s; (void)b; return r; }
'''

TESTS = r'''
static unsigned checks, scenarios;
#define CHECK(x) do { checks++; if (!(x)) { \
    fprintf(stderr,"断言失败 %s:%d: %s\n",__func__,__LINE__,#x); exit(1); } } while (0)
static void pointNear(CGPoint a, CGPoint b) { CHECK(hypot(a.x-b.x,a.y-b.y)<1e-7); }
static CATransform3D affine(CGFloat a,CGFloat b,CGFloat c,CGFloat d,CGFloat x,CGFloat y) {
    return CATransform3DMakeAffineTransform(CGAffineTransformMake(a,b,c,d,x,y));
}
static TestLayer *copyLayer(CALayer *model) {
    TestLayer *p=[TestLayer layer]; p.testModel=model;
    p.bounds=model.bounds; p.position=model.position; p.anchorPoint=model.anchorPoint;
    p.transform=model.transform; p.sublayerTransform=model.sublayerTransform;
    p.cornerRadius=model.cornerRadius; return p;
}
@interface Fixture : NSObject
@property(nonatomic,strong) UIView *root,*window,*module,*slider,*host,*oldHost,*anchor;
@property(nonatomic,strong) C27GlassView *glass;
@property(nonatomic,strong) C27GlassBinding *binding;
@property(nonatomic,strong) C27SliderSelection *selection;
@property(nonatomic,strong) C27SliderColorLease *lease;
@property(nonatomic,strong) UIColor *nativeColor;
@property(nonatomic,strong) TestLayer *pRoot,*pOld,*pTarget,*pSource;
@property(nonatomic) NSUInteger callbacks;
@end
@implementation Fixture
@end
static Fixture *fixture(BOOL inside) {
    Fixture *f=[Fixture new];
    f.root=[UIView new]; f.window=[UIView new]; f.root.window=f.window;
    f.module=[UIView new]; f.slider=[CCUIBaseSliderView new];
    f.host=[UIView new]; f.oldHost=[UIView new]; f.anchor=[UIView new];
    [f.root addSubview:f.module]; [f.module addSubview:f.slider];
    [f.module addSubview:f.host]; [f.module addSubview:f.oldHost]; [f.host addSubview:f.anchor];
    f.anchor.bounds=CGRectMake(19,-23,83,247);
    f.anchor.layer.anchorPoint=CGPointMake(.23,.71); f.anchor.layer.position=CGPointMake(120,170);
    f.anchor.layer.transform=affine(.83,.52,-.27,1.12,7,-9); f.anchor.layer.cornerRadius=21;
    f.nativeColor=[UIColor color:.13 alpha:1]; f.anchor.backgroundColor=f.nativeColor;
    f.glass=[C27GlassView new]; f.glass.ready=YES;
    if (inside) [f.anchor addSubview:f.glass]; else [f.host addSubview:f.glass];
    f.binding=[C27GlassBinding new]; f.binding.anchor=f.anchor; f.binding.module=f.module;
    f.binding.shellRoot=f.root; f.binding.sliderOwner=f.slider; f.binding.glass=f.glass;
    f.binding.inside=inside; f.binding.replace=!inside; f.binding.sliderTrack=YES;
    f.selection=[C27SliderSelection new]; f.selection.binding=f.binding;
    if (inside) {
        f.lease=[C27SliderColorLease new]; f.lease.anchor=f.anchor; f.lease.clear=UIColor.clearColor;
        f.selection.colorLease=f.lease;
        objc_setAssociatedObject(f.binding,&c27SliderColorLeaseKey,f.lease,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        C27SliderColorLease *lease=f.lease;
        f.binding.restoreOwnedAppearance=^{ [lease restore]; };
    }
    __weak Fixture *weak=f;
    f.glass.readinessChanged=^(C27GlassView *glass) { (void)glass; weak.callbacks++; };
    testShell=[TestShell new]; testShell->_root=f.root;
    CHECK(C27SliderAlignLayer(f.slider,f.selection,NO));
    CHECK(f.binding.geometrySynchronized && !f.glass.hidden && f.glass.ready);
    return f;
}
/* Model anchor has already moved; its presentation remains in the old branch. */
static void crossParent(Fixture *f) {
    [f.oldHost addSubview:f.glass];
    f.pRoot=[TestLayer layer]; f.pOld=[TestLayer layer]; f.pTarget=copyLayer(f.host.layer);
    f.pSource=copyLayer(f.anchor.layer);
    f.pSource.bounds=CGRectMake(31,-17,157,391); f.pSource.cornerRadius=32;
    f.pOld.bounds=CGRectMake(-5,17,430,650); f.pOld.position=CGPointMake(120,-50);
    f.pOld.transform=affine(.91,.24,-.18,1.1,13,-8);
    f.pOld.sublayerTransform=affine(1.17,.08,.13,.84,11,6);
    f.pTarget.bounds=CGRectMake(-29,13,500,710); f.pTarget.position=CGPointMake(-40,90);
    f.pTarget.transform=affine(1.2,-.31,.22,.79,-16,25);
    [f.pRoot addSublayer:f.pOld]; [f.pRoot addSublayer:f.pTarget]; [f.pOld addSublayer:f.pSource];
    f.anchor.layer.testPresentation=f.pSource; f.host.layer.testPresentation=f.pTarget;
}
/* Duplicate the sampled geometry only, then let real QuartzCore independently
 * compare all four corners. No local implementation of the affine fit. */
static void reconstruct(CALayer *source,TestLayer *target,CGRect b,CGFloat r,
                        CGPoint a,CGPoint p,CATransform3D t) {
    CALayer *probe=[CALayer layer]; probe.bounds=b; probe.cornerRadius=r;
    probe.anchorPoint=a; probe.position=p; probe.transform=t; [target addSublayer:probe];
    CGPoint corners[]={CGPointMake(CGRectGetMinX(b),CGRectGetMinY(b)),
        CGPointMake(CGRectGetMaxX(b),CGRectGetMinY(b)),
        CGPointMake(CGRectGetMinX(b),CGRectGetMaxY(b)),
        CGPointMake(CGRectGetMaxX(b),CGRectGetMaxY(b))};
    for (unsigned i=0;i<4;i++)
        pointNear([target convertPoint:corners[i] fromLayer:source],
                  [target convertPoint:corners[i] fromLayer:probe]);
    [probe removeFromSuperlayer];
}
static BOOL sample(Fixture *f,BOOL live) {
    return C27SliderSampleGeometry(f.anchor,f.host,live,NULL,NULL,NULL,NULL,NULL);
}
static void invalid(Fixture *f,BOOL live) {
    UIView *parent=f.glass.superview;
    NSUInteger writes=f.host.insertions+f.anchor.insertions+f.oldHost.insertions;
    NSUInteger follows=f.glass.follows,readyChanges=f.glass.readyChanges;
    CGRect b=f.glass.bounds; CATransform3D t=f.glass.layer.transform;
    CHECK(!C27SliderAlignLayer(f.slider,f.selection,live));
    CHECK(!f.binding.geometrySynchronized && f.glass.hidden && f.glass.ready);
    CHECK(f.glass.superview==parent);
    CHECK(writes==f.host.insertions+f.anchor.insertions+f.oldHost.insertions);
    CHECK(f.glass.follows==follows && f.glass.readyChanges==readyChanges && !f.callbacks);
    CHECK(CGRectEqualToRect(b,f.glass.bounds) && CATransform3DEqualToTransform(t,f.glass.layer.transform));
    CHECK(!f.binding.ownsMask && !f.anchor.layer.mask);
    if (f.binding.inside) CHECK([f.anchor.backgroundColor isEqual:f.nativeColor] && !f.lease.saved);
}
static void sameParent(void) {
    for (unsigned variant=0;variant<3;variant++) {
        Fixture *f=fixture(NO); scenarios++;
        f.host.layer.sublayerTransform=affine(1.4,.1,-.2,.8,17,-11);
        TestLayer *source=f.anchor.layer,*target=f.host.layer;
        if (variant) {
            f.pOld=copyLayer(f.host.layer); f.pSource=copyLayer(f.anchor.layer);
            f.pTarget=variant==1 ? f.pOld : copyLayer(f.host.layer);
            [f.pOld addSublayer:f.pSource]; source=f.pSource; target=f.pTarget;
            f.anchor.layer.testPresentation=source; f.host.layer.testPresentation=target;
            CHECK(source.superlayer!=f.host.layer);
            CHECK([source.superlayer modelLayer]==f.host.layer);
            CHECK((source.superlayer==target)==(variant==1));
        }
        CGRect b; CGFloat r; CGPoint a,p; CATransform3D t;
        NSUInteger conversions=target.conversions;
        CHECK(C27SliderSampleGeometry(f.anchor,f.host,YES,&b,&r,&a,&p,&t));
        CHECK(target.conversions==conversions);
        CHECK(CGRectEqualToRect(b,source.bounds) && r==source.cornerRadius);
        pointNear(a,source.anchorPoint); pointNear(p,source.position);
        CHECK(CATransform3DEqualToTransform(t,source.transform));
        CHECK(C27SliderAlignLayer(f.slider,f.selection,YES));
        CHECK(f.binding.geometrySynchronized && !f.glass.hidden);
        pointNear(f.glass.layer.position,source.position);
        CHECK(CATransform3DEqualToTransform(f.glass.layer.transform,source.transform));
        CHECK(target.conversions==conversions);
    }
}
static void crossParentReconstruction(void) {
    Fixture *f=fixture(NO); crossParent(f); scenarios++;
    CGRect b; CGFloat r; CGPoint a,p; CATransform3D t;
    CHECK(f.pSource.superlayer!=f.pTarget && [f.pSource.superlayer modelLayer]!=f.host.layer);
    CHECK(C27SliderSampleGeometry(f.anchor,f.host,YES,&b,&r,&a,&p,&t));
    CHECK(f.pTarget.conversions==4 && CGRectEqualToRect(b,f.pSource.bounds));
    CHECK(b.origin.x!=0 && b.origin.y!=0);
    reconstruct(f.pSource,f.pTarget,b,r,a,p,t);
    CHECK(C27SliderAlignLayer(f.slider,f.selection,YES));
    CHECK(f.glass.superview==f.host && f.binding.geometrySynchronized && !f.glass.hidden);
    CHECK(f.selection.followingGeometry);
    reconstruct(f.pSource,f.pTarget,f.glass.bounds,f.glass.glassCornerRadius,
                f.glass.layer.anchorPoint,f.glass.layer.position,f.glass.layer.transform);
}
''' 

TESTS += r'''
static void refusedRehome(void) {
    Fixture *f=fixture(NO); crossParent(f); scenarios++;
    f.pTarget.sublayerTransform=affine(1.2,0,0,.9,8,0);
    CHECK(!sample(f,YES) && !f.pTarget.conversions);
    invalid(f,YES); CHECK(!f.pTarget.conversions && f.glass.superview==f.oldHost);
}
static void partialPresentation(void) {
    for (unsigned side=0;side<2;side++) {
        Fixture *f=fixture(NO); scenarios++; [f.oldHost addSubview:f.glass];
        if (side==0) f.anchor.layer.testPresentation=copyLayer(f.anchor.layer);
        else f.host.layer.testPresentation=copyLayer(f.host.layer);
        CHECK(!sample(f,YES)); invalid(f,YES);
    }
}
static void insideColorRecovery(void) {
    /* Test both the model and sampled sublayerTransform independently. */
    for (unsigned variant=0;variant<3;variant++) {
        Fixture *f=fixture(YES); scenarios++;
        NSUInteger follows=f.glass.follows,changes=f.glass.readyChanges;
        CHECK([f.anchor.backgroundColor isEqual:f.lease.clear] && f.lease.saved==f.nativeColor);
        CHECK(CATransform3DEqualToTransform(f.glass.layer.transform,CATransform3DIdentity));
        pointNear(f.glass.layer.position,CGPointMake(CGRectGetMidX(f.anchor.bounds),CGRectGetMidY(f.anchor.bounds)));
        CHECK(CGPointEqualToPoint(f.glass.bounds.origin,CGPointZero));
        if (variant) {
            f.pSource=copyLayer(f.anchor.layer); f.anchor.layer.testPresentation=f.pSource;
        }
        if (variant!=2) f.anchor.layer.sublayerTransform=affine(1.1,0,0,.9,0,0);
        else f.pSource.sublayerTransform=affine(1.1,0,0,.9,0,0);
        invalid(f,variant!=0);
        C27SliderUpdateColorLease(f.binding); CHECK(!f.lease.saved);
        f.anchor.layer.sublayerTransform=CATransform3DIdentity;
        if (f.pSource) f.pSource.sublayerTransform=CATransform3DIdentity;
        CHECK(C27SliderAlignLayer(f.slider,f.selection,variant!=0));
        CHECK(f.binding.geometrySynchronized && !f.glass.hidden && f.glass.ready);
        CHECK([f.anchor.backgroundColor isEqual:f.lease.clear] && f.lease.saved==f.nativeColor);
        CHECK(f.glass.follows==follows && f.glass.readyChanges==changes && !f.callbacks);
        /* Restore must not overwrite a newer native color it does not own. */
        UIColor *replacement=[UIColor color:.18 alpha:1];
        f.anchor.backgroundColor=replacement; [f.lease restore];
        CHECK(f.anchor.backgroundColor==replacement && !f.lease.saved);
        f.binding.restoreOwnedAppearance(); CHECK(f.anchor.backgroundColor==replacement);
    }
}
static void finiteValues(void) {
    CHECK(C27SliderAffineFinite(affine(1,.2,.1,.9,4,-3)));
    CATransform3D perspective=CATransform3DIdentity; perspective.m34=.01;
    CHECK(!C27SliderAffineFinite(perspective));
    for (unsigned field=0;field<6;field++) {
        Fixture *f=fixture(NO); scenarios++;
        CATransform3D t=CATransform3DIdentity;
        CGFloat *components[]={&t.m11,&t.m12,&t.m21,&t.m22,&t.m41,&t.m42};
        *components[field]=NAN; CHECK(!C27SliderAffineFinite(t));
        f.anchor.layer.overrideTransform=YES; f.anchor.layer.testTransform=t;
        CHECK(!sample(f,NO)); invalid(f,NO);
        *components[field]=INFINITY; CHECK(!C27SliderAffineFinite(t));
    }
    for (unsigned part=0;part<3;part++) {
        Fixture *f=fixture(NO); crossParent(f); scenarios++;
        CATransform3D bad=CATransform3DIdentity; bad.m41=NAN;
        if (part==0) { f.pOld.overrideTransform=YES; f.pOld.testTransform=bad; }
        if (part==1) { f.pOld.overrideSublayer=YES; f.pOld.testSublayer=bad; }
        if (part==2) { f.pTarget.overrideTransform=YES; f.pTarget.testTransform=bad; }
        CHECK(!sample(f,YES)); invalid(f,YES); CHECK(!f.pTarget.conversions);
    }
    Fixture *f=fixture(NO); scenarios++;
    f.anchor.layer.overrideRadius=YES; f.anchor.layer.testRadius=NAN;
    CHECK(!sample(f,NO)); invalid(f,NO);
    /* Exercise actual NativeRadius too: its two model getter reads resolve
     * 12 -> NaN, while the presentation corner radius remains zero. This is
     * deterministic fault injection, not a replacement radius policy. */
    for (unsigned mode=0;mode<3;mode++) {
        f=fixture(mode==2); scenarios++;
        if (mode==1) crossParent(f);
        else {
            f.pSource=copyLayer(f.anchor.layer); f.pOld=copyLayer(f.host.layer);
            [f.pOld addSublayer:f.pSource];
            f.anchor.layer.testPresentation=f.pSource;
            f.host.layer.testPresentation=f.pOld;
        }
        f.pSource.cornerRadius=0;
        f.anchor.layer.radiusReads=@[@12,@(NAN)]; f.anchor.layer.radiusIndex=0;
        if (mode!=2) {
            CHECK(!sample(f,YES)); CHECK(f.anchor.layer.radiusIndex==2);
            f.anchor.layer.radiusIndex=0;
        }
        invalid(f,YES); CHECK(f.anchor.layer.radiusIndex==2);
    }
}
static void missingModule(void) {
    for (unsigned inside=0;inside<2;inside++) {
        Fixture *f=fixture(inside!=0); scenarios++;
        UIView *module=f.module; f.binding.module=nil;
        invalid(f,NO); f.binding.module=module;
        CHECK(C27SliderAlignLayer(f.slider,f.selection,NO));
        CHECK(f.binding.geometrySynchronized && !f.glass.hidden && f.glass.ready);
        if (inside) CHECK([f.anchor.backgroundColor isEqual:f.lease.clear] && f.lease.saved==f.nativeColor);
        else CHECK(f.binding.ownsMask && f.anchor.layer.mask==f.binding.blank);
    }
}
int main(void) { @autoreleasepool {
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    sameParent(); crossParentReconstruction(); refusedRehome(); partialPresentation();
    insideColorRecovery(); finiteValues(); missingModule();
    [CATransaction commit];
    printf("SLIDER_TRANSITION_RUNTIME_OK：%u 个断言、%u 个场景；真实 QuartzCore，非 UIKit/设备动画\n",checks,scenarios);
} return 0; }
'''


def production_source():
    host = (ROOT / 'C27GlassHost.m').read_text()
    slider = (ROOT / 'C27GlassSlider.inc').read_text()
    host_names = ('C27GlassFiniteRect', 'C27GlassIs', 'C27GlassIvar',
                  'C27GlassSliderView', 'C27GlassNativeRadius',
                  'C27GlassSetBackdropPaused', 'C27GlassRestoreMask',
                  'C27GlassApplyVisibility')
    slider_names = ('C27SliderDarkBase', 'C27SliderUpdateColorLease',
                    'C27SliderCanFollowAnchor', 'C27SliderRehomeGlass',
                    'C27SliderAffineFinite', 'C27SliderLayerRoot',
                    'C27SliderSampleGeometry', 'C27SliderAlignLayer')
    definitions = [(name, definition(host, name), 'C27GlassHost.m', host)
                   for name in host_names]
    definitions += [(name, definition(slider, name), 'C27GlassSlider.inc', slider)
                    for name in slider_names]
    # Forward declarations preserve production signatures, avoiding source-order
    # dependencies between real Host visibility and real Slider color helpers.
    prototypes = '\n'.join(body[:body.index('{')].rstrip() + ';'
                           for _, body, _, _ in definitions)
    classes = objc_block(host, 'interface', 'C27GlassBinding')
    classes += '\n@implementation C27GlassBinding\n@end\n'
    classes += objc_block(slider, 'interface', 'C27SliderColorLease')
    classes += '\n' + objc_block(slider, 'interface', 'C27SliderSelection')
    classes += '\n' + objc_block(slider, 'implementation', 'C27SliderSelection')
    keys = '\nstatic char c27SliderColorLeaseKey;\n'
    lease = objc_block(slider, 'implementation', 'C27SliderColorLease')
    if 'updateForBinding:' not in lease:
        raise ValueError('生产颜色租约缺少 updateForBinding:，拒绝用测试策略代替')
    bodies = []
    for _, body, path, text in definitions:
        line = text[:text.index(body)].count('\n') + 1
        bodies.append(f'\n#line {line} "{path}"\n' + body)
    return (PREFIX + classes + keys + prototypes + '\n' + lease +
            '\n'.join(bodies) + '\n#line 1 "slider_transition_cases.m"\n' + TESTS)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--syntax-only', action='store_true',
                        help='仅用本地 iPhoneOS16.5 SDK 检查 arm64/arm64e，不链接或执行')
    args = parser.parse_args()
    if not args.syntax_only and platform.system() != 'Darwin':
        parser.error('运行时测试需要 macOS Foundation + QuartzCore；本机请使用 --syntax-only')
    clang = shutil.which(os.environ.get('CC', 'clang'))
    if not clang:
        parser.error('未找到 clang；本工具不会安装依赖')
    if args.syntax_only and not SDK.is_dir():
        parser.error('缺少本地 SDK：' + str(SDK))
    source = production_source()
    common = ['-fobjc-arc', '-fblocks', '-Wall', '-Wextra', '-Werror', '-I', str(ROOT)]
    with tempfile.TemporaryDirectory(prefix='slider_transition_') as directory:
        work = Path(directory)
        translation_unit = work / 'slider_transition.m'
        translation_unit.write_text(source)
        if args.syntax_only:
            for arch in ('arm64', 'arm64e'):
                subprocess.run([clang, '-fsyntax-only', *common, '-isysroot', str(SDK),
                                '-target', arch+'-apple-ios15.0', str(translation_unit)], check=True)
                print(f'{arch}：当前生产函数抽取通过语法检查（未执行）', flush=True)
            print('SLIDER_TRANSITION_DUAL_SYNTAX_OK：arm64/arm64e；未链接、未执行运行时测试')
        else:
            executable = work / 'slider_transition'
            subprocess.run(['xcrun', '--sdk', 'macosx', 'clang', *common, '-O2',
                            '-framework', 'Foundation', '-framework', 'QuartzCore',
                            '-framework', 'CoreGraphics',
                            str(translation_unit), '-o', str(executable)], check=True)
            subprocess.run([str(executable)], check=True)


if __name__ == '__main__':
    main()
