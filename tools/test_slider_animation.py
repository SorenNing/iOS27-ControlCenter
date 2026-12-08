#!/usr/bin/env python3
"""Execute production animation mapping on macOS; Alpine --syntax-only does not run it."""
from pathlib import Path
import argparse,platform,subprocess,tempfile
ROOT=Path(__file__).resolve().parents[1]
CODE=r'''
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include "C18SliderAnimation.h"
#include <assert.h>
#include <stdio.h>
static unsigned checks;
#define CHECK(x) do {checks++;if(!(x)){fprintf(stderr,"animation assertion line %d: %s\n",__LINE__,#x);return 1;}}while(0)
static id rect(CGRect r){return [NSValue valueWithBytes:&r objCType:@encode(CGRect)];}
static CGFloat component(id v,NSString *key,unsigned i){CGFloat a[4]={0};assert(C18SliderAnimationRead(v,key,a));return a[i];}
static int near(CGFloat a,CGFloat b){return fabs(a-b)<1e-8;}
int main(void){@autoreleasepool{
 CALayer *n=[CALayer layer];n.bounds=CGRectMake(7,-11,120,260);n.cornerRadius=24;
 CABasicAnimation *a=[CABasicAnimation animationWithKeyPath:@"bounds"];
 a.fromValue=rect(CGRectMake(3,-4,60,140));a.toValue=rect(n.bounds);
 a.duration=.83;a.beginTime=123;a.speed=.75;a.timeOffset=.12;a.fillMode=kCAFillModeBoth;a.repeatCount=2;
 a.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
 BOOL ok=NO;CABasicAnimation *root=(id)C18SliderMapAnimation(a,C18SliderAnimationRoot,0,0,n,&ok);
 CHECK(ok && root!=a && [root.keyPath isEqual:@"bounds"] && root.beginTime==a.beginTime && root.duration==a.duration);
 CHECK(root.speed==a.speed && root.timeOffset==a.timeOffset && root.repeatCount==2 && root.timingFunction==a.timingFunction);
 CHECK(!root.delegate && [root.fromValue isEqual:a.fromValue]);
 CABasicAnimation *size=(id)C18SliderMapAnimation(a,C18SliderAnimationBounds,2,0,n,&ok);
 CHECK(ok && size.additive && [size.keyPath isEqual:@"bounds"]);
 CHECK(near(component(size.fromValue,@"bounds",0),0) && near(component(size.fromValue,@"bounds",2),-60));
 CHECK(near(component(size.fromValue,@"bounds",3),-120) && near(component(size.toValue,@"bounds",2),0));
 CABasicAnimation *center=(id)C18SliderMapAnimation(a,C18SliderAnimationCenter,0,0,n,&ok);
 CHECK(ok && center.additive && [center.keyPath isEqual:@"position"]);
 CGPoint p;[center.fromValue getValue:&p size:sizeof p];CHECK(near(p.x,-34)&&near(p.y,-53));
 CABasicAnimation *zero=(id)C18SliderMapAnimation(a,C18SliderAnimationZeroCenter,0,0,n,&ok);
 [zero.fromValue getValue:&p size:sizeof p];CHECK(ok&&near(p.x,-30)&&near(p.y,-60));
 CASpringAnimation *spring=[CASpringAnimation animationWithKeyPath:@"bounds.size.width"];
 spring.fromValue=@60;spring.toValue=@120;spring.mass=1.3;spring.stiffness=211;spring.damping=18;spring.initialVelocity=.2;spring.duration=.8;
 CASpringAnimation *sc=(id)C18SliderMapAnimation(spring,C18SliderAnimationCenter,0,0,n,&ok);
 CHECK(ok&&[sc isKindOfClass:CASpringAnimation.class]&&[sc.keyPath isEqual:@"position.x"]);
 CHECK(sc.mass==spring.mass&&sc.stiffness==211&&sc.damping==18&&sc.initialVelocity==.2);
 CHECK(sc.additive&&near([sc.fromValue doubleValue],-30)&&near([sc.toValue doubleValue],0));
 // Separate width and origin animations remain ADDITIVE components of center.
 CABasicAnimation *origin=[CABasicAnimation animationWithKeyPath:@"bounds.origin.x"];origin.fromValue=@3;origin.toValue=@7;
 CABasicAnimation *oc=(id)C18SliderMapAnimation(origin,C18SliderAnimationCenter,0,0,n,&ok);
 CHECK(ok&&oc.additive&&near([oc.fromValue doubleValue],-4));
 CHECK(!C18SliderMapAnimation(origin,C18SliderAnimationBounds,0,0,n,&ok)&&ok);
 CHECK(!C18SliderMapAnimation(origin,C18SliderAnimationZeroCenter,0,0,n,&ok)&&ok);
 spring.additive=YES;spring.fromValue=@(-60);spring.toValue=@0;
 sc=(id)C18SliderMapAnimation(spring,C18SliderAnimationCenter,0,0,n,&ok);
 CHECK(ok&&near([sc.fromValue doubleValue],-30));
 CABasicAnimation *by=[CABasicAnimation animationWithKeyPath:@"bounds.size.height"];by.fromValue=@140;by.byValue=@120;
 CABasicAnimation *bc=(id)C18SliderMapAnimation(by,C18SliderAnimationBounds,17,0,n,&ok);
 CHECK(ok&&near([bc.fromValue doubleValue],-120)&&near([bc.toValue doubleValue],0)&&!bc.byValue);
 CABasicAnimation *pos=[CABasicAnimation animationWithKeyPath:@"position.x"];pos.fromValue=@(-9);pos.toValue=@0;pos.additive=YES;
 CAAnimationGroup *g=[CAAnimationGroup animation];g.animations=@[a,pos];g.duration=2;g.beginTime=42;g.speed=.6;g.timeOffset=.1;
 CAAnimationGroup *gg=(id)C18SliderMapAnimation(g,C18SliderAnimationBounds,2,0,n,&ok);
 CHECK(ok&&gg.animations.count==1&&gg.duration==2&&gg.beginTime==42&&gg.speed==g.speed&&gg.timeOffset==g.timeOffset);
 CHECK(((CABasicAnimation *)g.animations[0]).additive==NO&&a.byValue==nil&&[a.fromValue isEqual:rect(CGRectMake(3,-4,60,140))]);
 CAKeyframeAnimation *k=[CAKeyframeAnimation animationWithKeyPath:@"bounds.size.width"];k.values=@[@60,@90,@120];k.keyTimes=@[@0,@.3,@1];k.duration=.5;
 CAKeyframeAnimation *kc=(id)C18SliderMapAnimation(k,C18SliderAnimationCenter,0,0,n,&ok);
 CHECK((ok&&kc.additive&&[kc.values isEqual:@[@(-30),@(-15),@0]]&&[kc.keyTimes isEqual:k.keyTimes]));
 k.calculationMode=kCAAnimationPaced;CHECK(!C18SliderMapAnimation(k,C18SliderAnimationCenter,0,0,n,&ok)&&!ok);
 k.calculationMode=kCAAnimationLinear;k.values=@[@60,@(NAN)];CHECK(!C18SliderMapAnimation(k,C18SliderAnimationCenter,0,0,n,&ok)&&!ok);
 CABasicAnimation *r=[CABasicAnimation animationWithKeyPath:@"cornerRadius"];r.fromValue=@12;r.toValue=@24;
 CABasicAnimation *rc=(id)C18SliderMapAnimation(r,C18SliderAnimationRadius,0,2.0/3,n,&ok);
 CHECK(ok&&rc.additive&&near([rc.fromValue doubleValue],-12));
 r.fromValue=@0;CHECK(!C18SliderMapAnimation(r,C18SliderAnimationRadius,0,2.0/3,n,&ok)&&!ok);
 // Real CC18 expand/collapse spring parameters with >2x cornerRadius span must succeed.
 n.cornerRadius=52.5;
 CASpringAnimation *rexp=[CASpringAnimation animationWithKeyPath:@"cornerRadius"];
 rexp.fromValue=@22;rexp.toValue=@52.5;rexp.mass=1;rexp.stiffness=471.9377;rexp.damping=36.931;rexp.duration=.4;
 CASpringAnimation *rexpm=(id)C18SliderMapAnimation(rexp,C18SliderAnimationRadius,0,2.0/3,n,&ok);
 CHECK(ok&&rexpm&&rexpm.additive&&near([rexpm.fromValue doubleValue],-30.5)&&near([rexpm.toValue doubleValue],0));
 n.cornerRadius=22;
 CASpringAnimation *rcol=[CASpringAnimation animationWithKeyPath:@"cornerRadius"];
 rcol.fromValue=@52.5;rcol.toValue=@22;rcol.mass=1;rcol.stiffness=695.9668;rcol.damping=52.7624;rcol.duration=.35;
 CASpringAnimation *rcolm=(id)C18SliderMapAnimation(rcol,C18SliderAnimationRadius,0,2.0/3,n,&ok);
 CHECK(ok&&rcolm&&rcolm.additive&&near([rcolm.fromValue doubleValue],30.5)&&near([rcolm.toValue doubleValue],0));
 // Non-additive CC18 spring with omitted toValue (UIKit non-additive reads native model).
 n.cornerRadius=52.5;
 CASpringAnimation *rexpNil=[CASpringAnimation animationWithKeyPath:@"cornerRadius"];
 rexpNil.fromValue=@22;rexpNil.toValue=nil;rexpNil.mass=1;rexpNil.stiffness=471.9377;rexpNil.damping=36.931;rexpNil.duration=.4;
 CASpringAnimation *rexpNilm=(id)C18SliderMapAnimation(rexpNil,C18SliderAnimationRadius,0,2.0/3,n,&ok);
 CHECK(ok&&rexpNilm&&rexpNilm.additive&&near([rexpNilm.fromValue doubleValue],-30.5)&&near([rexpNilm.toValue doubleValue],0));
 // Additive CC18 spring with explicit zero target succeeds; omitted additive endpoint fails closed.
 n.cornerRadius=22;
 rcol.additive=YES;rcol.fromValue=@30.5;rcol.toValue=@0;rcol.byValue=nil;
 rcolm=(id)C18SliderMapAnimation(rcol,C18SliderAnimationRadius,0,2.0/3,n,&ok);
 CHECK(ok&&rcolm&&rcolm.additive&&near([rcolm.fromValue doubleValue],30.5)&&near([rcolm.toValue doubleValue],0));
 rcol.toValue=nil;
 CHECK(!C18SliderMapAnimation(rcol,C18SliderAnimationRadius,0,2.0/3,n,&ok)&&!ok);
 // Overdamped collapse spring must succeed.
 CASpringAnimation *rover=[CASpringAnimation animationWithKeyPath:@"cornerRadius"];
 rover.fromValue=@52.5;rover.toValue=@22;rover.mass=1;rover.stiffness=400;rover.damping=60;rover.duration=.4;
 CHECK(C18SliderMapAnimation(rover,C18SliderAnimationRadius,0,2.0/3,n,&ok)&&ok);
 // Wildly underdamped spring that genuinely undershoots below inset must still fail closed.
 n.cornerRadius=2;
 CASpringAnimation *rund=[CASpringAnimation animationWithKeyPath:@"cornerRadius"];
 rund.fromValue=@52.5;rund.toValue=@2;rund.mass=1;rund.stiffness=100;rund.damping=1;rund.duration=1;
 CHECK(!C18SliderMapAnimation(rund,C18SliderAnimationRadius,0,2.0/3,n,&ok)&&!ok);
 // Cumulative radius animation stays rejected.
 rcol.additive=NO;rcol.fromValue=@52.5;rcol.toValue=@22;rcol.cumulative=YES;n.cornerRadius=22;
 CHECK(!C18SliderMapAnimation(rcol,C18SliderAnimationRadius,0,2.0/3,n,&ok)&&!ok);
 // Additive UIKit bounds.size spring with explicit zero target succeeds; nil target rejected.
 CASpringAnimation *asize=[CASpringAnimation animationWithKeyPath:@"bounds.size"];
 CGSize dsz=CGSizeMake(-80,-210), zsz=CGSizeMake(0,0);
 asize.additive=YES;asize.fromValue=[NSValue valueWithBytes:&dsz objCType:@encode(CGSize)];
 asize.toValue=[NSValue valueWithBytes:&zsz objCType:@encode(CGSize)];
 asize.mass=1;asize.stiffness=471.9377;asize.damping=36.931;asize.duration=.4;
 CASpringAnimation *asizem=(id)C18SliderMapAnimation(asize,C18SliderAnimationBounds,0,0,n,&ok);
 CHECK(ok&&asizem&&asizem.additive&&near(component(asizem.fromValue,@"bounds.size",0),-80)&&near(component(asizem.fromValue,@"bounds.size",1),-210)&&near(component(asizem.toValue,@"bounds.size",0),0)&&near(component(asizem.toValue,@"bounds.size",1),0));
 CASpringAnimation *asizec=(id)C18SliderMapAnimation(asize,C18SliderAnimationCenter,0,0,n,&ok);
 CHECK(ok&&asizec&&asizec.additive);
 [asizec.fromValue getValue:&p size:sizeof p];CHECK(near(p.x,-40)&&near(p.y,-105));
 [asizec.toValue getValue:&p size:sizeof p];CHECK(near(p.x,0)&&near(p.y,0));
 asize.toValue=nil;
 CHECK(!C18SliderMapAnimation(asize,C18SliderAnimationBounds,0,0,n,&ok)&&!ok);
 // Near-equal baseline comparison tolerance.
 CHECK(C18SliderValuesNearEqual(@52.5,@(52.5+1e-5),@"cornerRadius"));
 CHECK(!C18SliderValuesNearEqual(@52.5,@(52.5+1e-2),@"cornerRadius"));
 printf("SLIDER_NATIVE_ANIMATION_MAP_OK %u assertions (Foundation/QuartzCore, not device)\n",checks);
}return 0;}
'''
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--syntax-only',action='store_true');a=p.parse_args()
 if not a.syntax_only and platform.system()!='Darwin':p.error('runtime needs macOS; use --syntax-only')
 with tempfile.TemporaryDirectory(prefix='slider_animation_') as tmp:
  src=Path(tmp)/'map.m';src.write_text(CODE);common=['-fobjc-arc','-fblocks','-Wall','-Wextra','-Werror','-I',str(ROOT)]
  if a.syntax_only:
   for arch in ('arm64','arm64e'):subprocess.run(['clang','-fsyntax-only',*common,'-isysroot','/opt/theos/sdks/iPhoneOS16.5.sdk','-target',arch+'-apple-ios15.0',str(src)],check=True)
   print('SLIDER_NATIVE_ANIMATION_MAP_DUAL_SYNTAX_OK (not execution)')
  else:
   exe=Path(tmp)/'test';subprocess.run(['xcrun','--sdk','macosx','clang',*common,'-O2','-framework','Foundation','-framework','QuartzCore',str(src),'-o',str(exe)],check=True);subprocess.run([str(exe)],check=True)
if __name__=='__main__':main()
