#!/usr/bin/env python3
"""Real macOS CA presentation-clock test for Route A live GPU glass layers.
Uses production C27GlassNativeClock.inc and extracted production c27LayoutBody:.
Actual NSWindow-hosted CALayers, controlled parent media time, and a discrete
one-sample-late negative control. A missing compositor is a FAIL.
"""
import argparse, platform, re, subprocess, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def extract(text, signature):
    start = text.index(signature)
    b = text.index('{', start)
    depth = 0
    for t in re.finditer(r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|[{}]', text[b:]):
        if t[0] == '{':
            depth += 1
        if t[0] == '}':
            depth -= 1
            if not depth:
                return text[start:b + t.end()]
    raise ValueError(signature)


PREFIX = r'''
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#endif
#import "C27SliderAnimation.h"
#import "C27GlassMath.h"
#include <stdio.h>
#include <stdlib.h>
static unsigned checks;
#define CHECK(...) do { checks++;if(!(__VA_ARGS__)) {fprintf(stderr,"CLOCK_ASSERT %d: %s\n",__LINE__,#__VA_ARGS__);exit(1);} }while(0)
static const CGFloat C27BodyInset=2.0/3.0;
static BOOL C27ConfigureMaterialBackdrop(CALayer *layer, NSUInteger maxDepth) { (void)layer; (void)maxDepth; return YES; }
static void C27SetBackdropLayersEnabled(CALayer *layer, BOOL enabled, NSUInteger maxDepth) { (void)layer; (void)enabled; (void)maxDepth; }
@interface TestPlate : NSObject
@property(nonatomic,strong) CALayer *layer;
@property(nonatomic,strong) CALayer *backdropSublayer;
@property(nonatomic) CGRect frame;
@property(nonatomic) BOOL hidden;
@end
@implementation TestPlate
- (instancetype)init {
 if((self=[super init])){
  _layer=[CALayer layer];
  _layer.actions=@{@"bounds":NSNull.null,@"position":NSNull.null,@"hidden":NSNull.null,@"cornerRadius":NSNull.null};
  _backdropSublayer=[CALayer layer];
  _backdropSublayer.actions=@{@"bounds":NSNull.null,@"position":NSNull.null,@"hidden":NSNull.null};
  [_layer addSublayer:_backdropSublayer];
 }return self;
}
- (CGRect)frame{return _layer.frame;}
- (void)setFrame:(CGRect)r{
 _layer.frame=r;
 _backdropSublayer.frame=CGRectMake(0,0,r.size.width,r.size.height);
}
- (BOOL)hidden{return _layer.hidden;}
- (void)setHidden:(BOOL)v{_layer.hidden=v;}
@end
@interface C27GlassView : NSObject {
 TestPlate *_material;
 CALayer *_neutralTintLayer,*_warmTintLayer,*_outerRimLayer,*_highlightGroupLayer,*_innerGlowLayer,*_topHighlightLayer;
 CAGradientLayer *_highlightMask;
 NSMutableSet<NSString *> *_nativeClockKeys;
 NSHashTable<CALayer *> *_nativeClockSublayers;
 BOOL _materialConfigured;
}
@property(nonatomic,strong) CALayer *layer;
@property(nonatomic,strong) NSObject *window;
@property(nonatomic) BOOL ready;
@property(nonatomic) BOOL hidden;
@property(nonatomic) CGFloat alpha;
@property(nonatomic) CGFloat glassCornerRadius;
@property(nonatomic) CGRect bounds;
- (void)c27ApplyThemeColors:(BOOL)dark;
- (void)c27LayoutBody:(CGRect)body radius:(CGFloat)radius continuous:(BOOL)continuous dark:(BOOL)dark;
- (void)followTransitionBounds:(CGRect)b radius:(CGFloat)r;
- (BOOL)prepareNativeClockBounds:(CGRect)b radius:(CGFloat)r;
- (BOOL)copyNativeClockAnimation:(CAAnimation *)a forKey:(NSString *)key fromLayer:(CALayer *)source inside:(BOOL)inside;
- (void)removeNativeClockAnimationForKey:(NSString *)key;
- (void)removeAllNativeClockAnimations;
- (NSArray<CALayer *> *)paintLayers;
- (NSArray<CALayer *> *)highlightSublayers;
- (CALayer *)highlightMaskLayer;
- (CALayer *)materialBackdropSublayer;
@end
@implementation C27GlassView
- (instancetype)init {
 if((self=[super init])){
  NSDictionary *actions=@{@"bounds":NSNull.null,@"position":NSNull.null,@"cornerRadius":NSNull.null,@"hidden":NSNull.null};
  _layer=[CALayer layer];_material=[TestPlate new];_window=[NSObject new];_ready=YES;_alpha=1.0;
  _neutralTintLayer=[CALayer layer];_warmTintLayer=[CALayer layer];
  _outerRimLayer=[CALayer layer];_highlightGroupLayer=[CALayer layer];
  _innerGlowLayer=[CALayer layer];_topHighlightLayer=[CALayer layer];
  _highlightMask=[CAGradientLayer layer];
  for(CALayer *l in self.paintLayers){l.actions=actions;[_layer addSublayer:l];}
  for(CALayer *l in self.highlightSublayers){l.actions=actions;[_highlightGroupLayer addSublayer:l];}
  _highlightMask.actions=actions;
  _highlightGroupLayer.mask=_highlightMask;
 }return self;
}
- (void)c27ApplyThemeColors:(BOOL)dark { (void)dark; }
- (NSArray<CALayer *> *)paintLayers{return @[_material.layer,_neutralTintLayer,_warmTintLayer,_outerRimLayer,_highlightGroupLayer];}
- (NSArray<CALayer *> *)highlightSublayers{return @[_innerGlowLayer,_topHighlightLayer];}
- (CALayer *)highlightMaskLayer{return _highlightMask;}
- (CALayer *)materialBackdropSublayer{return _material.backdropSublayer;}
- (CGRect)bounds{return self.layer.bounds;}
- (void)setBounds:(CGRect)b{self.layer.bounds=b;}
- (void)followTransitionBounds:(CGRect)b radius:(CGFloat)r{
 self.layer.bounds=b;self.glassCornerRadius=r;
 CGRect body=CGRectMake(b.origin.x+C27BodyInset,b.origin.y+C27BodyInset,b.size.width-2*C27BodyInset,b.size.height-2*C27BodyInset);
 [self c27LayoutBody:body radius:r continuous:NO dark:NO];
}
'''

MAIN = r'''
@end
static void pump(double seconds) {
 NSDate *end=[NSDate dateWithTimeIntervalSinceNow:seconds];
 do { [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.004]]; } while([end timeIntervalSinceNow]>0);
}
static CGFloat error(CGRect a,CGRect b){return fmax(fmax(fabs(a.origin.x-b.origin.x),fabs(a.origin.y-b.origin.y)),fmax(fabs(a.size.width-b.size.width),fabs(a.size.height-b.size.height)));}
static id rect(CGRect r){return [NSValue valueWithBytes:&r objCType:@encode(CGRect)];}
int main(void){@autoreleasepool{
#if !TARGET_OS_OSX
 fprintf(stderr,"runtime requires macOS WindowServer\n");return 2;
#else
 [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
 NSWindow *win=[[NSWindow alloc]initWithContentRect:NSMakeRect(20,20,800,800) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
 win.releasedWhenClosed=NO;NSView *view=[[NSView alloc]initWithFrame:NSMakeRect(0,0,800,800)];
 CALayer *root=[CALayer layer];root.frame=CGRectMake(0,0,800,800);root.speed=0;root.timeOffset=0;
 view.layer=root;view.wantsLayer=YES;win.contentView=view;[win orderFront:nil];
 CALayer *native=[CALayer layer],*legacy=[CALayer layer];C27GlassView *glass=[C27GlassView new];
 for(unsigned scenario=0;scenario<2;scenario++) {
  CGRect from=scenario ? CGRectMake(7,-11,120,260) : CGRectMake(3,-4,60,140);
  CGRect to=scenario ? CGRectMake(3,-4,60,140) : CGRectMake(7,-11,120,260);
  CGFloat startY=scenario ? 350 : 300,endY=scenario ? 300 : 350;
  [CATransaction begin];[CATransaction setDisableActions:YES];root.timeOffset=0;
  [root addSublayer:native];[root addSublayer:glass.layer];[root addSublayer:legacy];
  native.bounds=to;native.position=CGPointMake(300,endY);native.cornerRadius=24;
  native.speed=.75;native.beginTime=.05;native.timeOffset=.02;
  glass.layer.speed=native.speed;glass.layer.beginTime=native.beginTime;glass.layer.timeOffset=native.timeOffset;
  glass.layer.anchorPoint=native.anchorPoint;glass.layer.position=native.position;
  CHECK([glass prepareNativeClockBounds:native.bounds radius:24]);
  legacy.bounds=from;legacy.position=CGPointMake(300,startY);
  CABasicAnimation *size=[CABasicAnimation animationWithKeyPath:@"bounds"];
  size.fromValue=rect(from);size.toValue=rect(native.bounds);size.duration=.9;
  size.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
  CASpringAnimation *pos=[CASpringAnimation animationWithKeyPath:@"position.y"];
  pos.fromValue=@(startY);pos.toValue=@(endY);pos.mass=1;pos.stiffness=170;pos.damping=22;pos.duration=.9;
  CAAnimationGroup *group=[CAAnimationGroup animation];group.animations=@[size,pos];group.duration=.9;group.beginTime=.1;
  group.fillMode=kCAFillModeBoth;group.removedOnCompletion=NO;
  [native addAnimation:group forKey:@"native.geometry"];
  CHECK([glass copyNativeClockAnimation:group forKey:@"native.geometry" fromLayer:native inside:NO]);
  [CATransaction commit];[CATransaction flush];pump(.08);
  unsigned samples=0,motion=0,negative=0;CGRect previous=legacy.bounds;CGPoint previousPosition=legacy.position;
  CGFloat maximum=0,lagMaximum=0;
  for(unsigned i=0;i<32;i++){
   [CATransaction begin];[CATransaction setDisableActions:YES];
   root.timeOffset=.15+i*.035;
   legacy.bounds=previous;legacy.position=previousPosition;
   [CATransaction commit];[CATransaction flush];pump(.035);
   CALayer *n=native.presentationLayer,*g=glass.layer.presentationLayer,*l=legacy.presentationLayer;
   CHECK(n&&g&&l);samples++;
   CGFloat e=error(n.bounds,g.bounds)+fabs(n.position.x-g.position.x)+fabs(n.position.y-g.position.y);
   maximum=fmax(maximum,e);CHECK(e<.12);
   if(error(n.bounds,native.bounds)>.5)motion++;
   CGFloat lag=error(n.bounds,l.bounds)+fabs(n.position.y-l.position.y);lagMaximum=fmax(lagMaximum,lag);if(lag>.5)negative++;
   for(NSUInteger k=0;k<glass.paintLayers.count;k++){
    CALayer *p=glass.paintLayers[k].presentationLayer;CHECK(p);
    CHECK(fabs(p.bounds.size.width-(n.bounds.size.width-2*C27BodyInset))<.12);
    CHECK(fabs(p.bounds.size.height-(n.bounds.size.height-2*C27BodyInset))<.12);
    CHECK(fabs(p.position.x-CGRectGetMidX(n.bounds))<.12);
    CHECK(fabs(p.position.y-CGRectGetMidY(n.bounds))<.12);
   }
   CALayer *mat=glass.paintLayers[0].presentationLayer;
   CALayer *sub=glass.materialBackdropSublayer.presentationLayer;
   CALayer *hmask=glass.highlightMaskLayer.presentationLayer;
   CHECK(sub&&mat&&hmask);
   for(CALayer *local in @[sub,hmask,glass.highlightSublayers[0].presentationLayer,glass.highlightSublayers[1].presentationLayer]){
    CHECK(local);
    CHECK(fabs(local.bounds.size.width-mat.bounds.size.width)<.12);
    CHECK(fabs(local.bounds.size.height-mat.bounds.size.height)<.12);
    CHECK(fabs(local.position.x-CGRectGetMidX(mat.bounds))<.12);
    CHECK(fabs(local.position.y-CGRectGetMidY(mat.bounds))<.12);
   }
   previous=n.bounds;previousPosition=n.position;
  }
  CHECK(samples>=24&&motion>=12&&negative>=8&&lagMaximum>1);
  [CATransaction begin];[CATransaction setDisableActions:YES];
  [native removeAnimationForKey:@"native.geometry"];[glass removeNativeClockAnimationForKey:@"native.geometry"];
  [CATransaction commit];[CATransaction flush];pump(.06);
  CHECK(glass.layer.animationKeys.count==0);
  for(CALayer *p in glass.paintLayers)CHECK(p.animationKeys.count==0);
  for(CALayer *p in glass.highlightSublayers)CHECK(p.animationKeys.count==0);
  CHECK(glass.highlightMaskLayer.animationKeys.count==0);
  CHECK(glass.materialBackdropSublayer.animationKeys.count==0);
  printf("SLIDER_REAL_CA_CLOCK_OK direction=%s samples=%u assertions=%u maximum_error_pt=%.6f legacy_lag_pt=%.6f motion=%u negative_witnesses=%u (Route A macOS CA)\n",scenario ? "collapse" : "expand",samples,checks,(double)maximum,(double)lagMaximum,motion,negative);
 }
 // Real CC27 spring expand/collapse: additive bounds.size + >2x cornerRadius spring + highlight rims + mask + backdrop sublayer.
 for(unsigned cc=0;cc<2;cc++) {
  BOOL collapse=(cc==1);
  CGRect from=collapse ? CGRectMake(0,0,150,360) : CGRectMake(0,0,70,150);
  CGRect to=collapse ? CGRectMake(0,0,70,150) : CGRectMake(0,0,150,360);
  CGFloat rFrom=collapse ? 52.5 : 22.0, rTo=collapse ? 22.0 : 52.5;
  CGFloat yFrom=collapse ? 360 : 300, yTo=collapse ? 300 : 360;
  CGFloat dur=collapse ? .35 : .40, stiff=collapse ? 695.9668 : 471.9377, damp=collapse ? 52.7624 : 36.931;
  [CATransaction begin];[CATransaction setDisableActions:YES];root.timeOffset=0;
  native.speed=1;native.beginTime=0;native.timeOffset=0;
  native.bounds=to;native.position=CGPointMake(300,yTo);native.cornerRadius=rTo;
  glass.layer.speed=1;glass.layer.beginTime=0;glass.layer.timeOffset=0;
  glass.layer.anchorPoint=native.anchorPoint;glass.layer.position=native.position;
  CHECK([glass prepareNativeClockBounds:native.bounds radius:rTo]);
  CASpringAnimation *bsz=[CASpringAnimation animationWithKeyPath:@"bounds.size"];
  CGSize dsz=CGSizeMake(from.size.width-to.size.width,from.size.height-to.size.height), zsz=CGSizeMake(0,0);
  bsz.additive=YES;bsz.fromValue=[NSValue valueWithBytes:&dsz objCType:@encode(CGSize)];
  bsz.toValue=[NSValue valueWithBytes:&zsz objCType:@encode(CGSize)];
  bsz.mass=1;bsz.stiffness=stiff;bsz.damping=damp;bsz.duration=dur;bsz.beginTime=.1;bsz.fillMode=kCAFillModeBoth;bsz.removedOnCompletion=NO;
  CASpringAnimation *pos=[CASpringAnimation animationWithKeyPath:@"position.y"];
  pos.additive=YES;pos.fromValue=@(yFrom-yTo);pos.toValue=@0;
  pos.mass=1;pos.stiffness=stiff;pos.damping=damp;pos.duration=dur;pos.beginTime=.1;pos.fillMode=kCAFillModeBoth;pos.removedOnCompletion=NO;
  CASpringAnimation *cr=[CASpringAnimation animationWithKeyPath:@"cornerRadius"];
  cr.fromValue=@(rFrom);cr.toValue=nil;
  cr.mass=1;cr.stiffness=stiff;cr.damping=damp;cr.duration=dur;cr.beginTime=.1;cr.fillMode=kCAFillModeBoth;cr.removedOnCompletion=NO;
  [native addAnimation:bsz forKey:@"bounds.size"];
  CHECK([glass copyNativeClockAnimation:bsz forKey:@"bounds.size" fromLayer:native inside:NO]);
  [native addAnimation:pos forKey:@"position"];
  CHECK([glass copyNativeClockAnimation:pos forKey:@"position" fromLayer:native inside:NO]);
  [native addAnimation:cr forKey:@"cornerRadius"];
  CHECK([glass copyNativeClockAnimation:cr forKey:@"cornerRadius" fromLayer:native inside:NO]);
  [CATransaction commit];[CATransaction flush];pump(.06);
  unsigned samples=0,motion=0,rMotion=0;CGFloat maxErr=0,maxRErr=0;
  for(unsigned i=0;i<24;i++){
   [CATransaction begin];[CATransaction setDisableActions:YES];root.timeOffset=.11+i*.016;[CATransaction commit];
   [CATransaction flush];pump(.025);
   CALayer *n=native.presentationLayer,*g=glass.layer.presentationLayer;CHECK(n&&g);samples++;
   CGFloat e=error(n.bounds,g.bounds)+fabs(n.position.x-g.position.x)+fabs(n.position.y-g.position.y);
   maxErr=fmax(maxErr,e);CHECK(e<.12);
   if(error(n.bounds,native.bounds)>.5)motion++;
   if(fabs(n.cornerRadius-rTo)>.5)rMotion++;
   for(NSUInteger k=0;k<glass.paintLayers.count;k++){
    CALayer *p=glass.paintLayers[k].presentationLayer;CHECK(p);
    CHECK(fabs(p.bounds.size.width-(n.bounds.size.width-2*C27BodyInset))<.12);
    CHECK(fabs(p.bounds.size.height-(n.bounds.size.height-2*C27BodyInset))<.12);
    CHECK(fabs(p.position.x-CGRectGetMidX(n.bounds))<.12);
    CHECK(fabs(p.position.y-CGRectGetMidY(n.bounds))<.12);
    if(k<4){
     CGFloat re=fabs(p.cornerRadius-(n.cornerRadius-C27BodyInset));
     maxRErr=fmax(maxRErr,re);CHECK(re<.12);
    }
   }
   CALayer *mat=glass.paintLayers[0].presentationLayer;
   CALayer *sub=glass.materialBackdropSublayer.presentationLayer;
   CALayer *hmask=glass.highlightMaskLayer.presentationLayer;
   CHECK(sub&&mat&&hmask);
   for(CALayer *rim in glass.highlightSublayers){
    CALayer *rp=rim.presentationLayer;CHECK(rp);
    CHECK(fabs(rp.bounds.size.width-mat.bounds.size.width)<.12);
    CHECK(fabs(rp.bounds.size.height-mat.bounds.size.height)<.12);
    CGFloat re=fabs(rp.cornerRadius-(n.cornerRadius-C27BodyInset));
    maxRErr=fmax(maxRErr,re);CHECK(re<.12);
   }
   CHECK(fabs(hmask.bounds.size.width-mat.bounds.size.width)<.12);
   CHECK(fabs(hmask.bounds.size.height-mat.bounds.size.height)<.12);
   CHECK(fabs(sub.bounds.size.width-mat.bounds.size.width)<.12);
   CHECK(fabs(sub.bounds.size.height-mat.bounds.size.height)<.12);
  }
  CHECK(samples>=20&&motion>=6&&rMotion>=6);
  [CATransaction begin];[CATransaction setDisableActions:YES];
  [native removeAllAnimations];[glass removeAllNativeClockAnimations];
  [CATransaction commit];[CATransaction flush];pump(.05);
  CHECK(glass.layer.animationKeys.count==0);
  for(CALayer *p in glass.paintLayers)CHECK(p.animationKeys.count==0);
  for(CALayer *p in glass.highlightSublayers)CHECK(p.animationKeys.count==0);
  CHECK(glass.highlightMaskLayer.animationKeys.count==0);
  CHECK(glass.materialBackdropSublayer.animationKeys.count==0);
  printf("SLIDER_REAL_CA_CC27_SPRING_OK direction=%s samples=%u assertions=%u max_geom_pt=%.6f max_radius_pt=%.6f motion=%u radius_motion=%u\n",collapse ? "collapse" : "expand",samples,checks,(double)maxErr,(double)maxRErr,motion,rMotion);
 }
 [win orderOut:nil];return 0;
#endif
}}
'''


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--syntax-only', action='store_true')
    a = p.parse_args()
    if not a.syntax_only and platform.system() != 'Darwin':
        p.error('requires macOS WindowServer; no silent skip')
    source = (ROOT / 'C27GlassView.m').read_text()
    methods = extract(source, '- (void)c27LayoutBody:(CGRect)body radius:(CGFloat)radius continuous:(BOOL)continuous dark:(BOOL)dark {')
    code = PREFIX + methods + '\n#include "C27GlassNativeClock.inc"\n' + MAIN
    if a.syntax_only:
        code = code.replace('#if !TARGET_OS_OSX\n fprintf(stderr,"runtime requires macOS WindowServer\\n");return 2;\n#else', '')
        start = code.index(' [NSApplication sharedApplication]')
        end = code.index(' CALayer *native=', start)
        code = code[:start] + ' CALayer *root=[CALayer layer];root.speed=0;root.timeOffset=0;\n' + code[end:]
        code = code.replace(' [win orderOut:nil];return 0;\n#endif', ' return 0;')
    with tempfile.TemporaryDirectory(prefix='slider_ca_clock_') as tmp:
        src = Path(tmp) / 'clock.m'
        src.write_text(code)
        common = ['-fobjc-arc', '-fblocks', '-Wall', '-Wextra', '-Werror', '-I', str(ROOT)]
        if a.syntax_only:
            for arch in ('arm64', 'arm64e'):
                subprocess.run(['clang', '-fsyntax-only', *common, '-isysroot', '/opt/theos/sdks/iPhoneOS16.5.sdk', '-target', arch + '-apple-ios15.0', str(src)], check=True)
            print('SLIDER_REAL_CA_CLOCK_DUAL_SYNTAX_OK (no runtime execution)')
        else:
            exe = Path(tmp) / 'clock'
            subprocess.run(['xcrun', '--sdk', 'macosx', 'clang', *common, '-O2', '-framework', 'Foundation', '-framework', 'QuartzCore', '-framework', 'AppKit', str(src), '-o', str(exe)], check=True)
            subprocess.run([str(exe)], check=True, timeout=90)


if __name__ == '__main__':
    main()
