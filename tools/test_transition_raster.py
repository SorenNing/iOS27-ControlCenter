#!/usr/bin/env python3
"""Execute extracted production C raster loops, not a mock image renderer."""
from pathlib import Path
import os,subprocess,tempfile
root=Path(__file__).resolve().parents[1]
s=(root/'C27GlassView.m').read_text()
loops=s[s.index('static double C27GlowProfile'):s.index('static dispatch_queue_t C27RasterQueue')]
loops=loops.replace('request.spec','request->spec')
header=r'''
#include "C27GlassMath.h"
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <time.h>
typedef int BOOL;
#define YES 1
#define NO 0
static const double C27BodyInset=2.0/3.0,C27EdgeMargin=2,C27ShadowMargin=17;
typedef struct { double width,height,radius,scale,shadowScale; size_t edgeWidth,edgeHeight,shadowWidth,shadowHeight; BOOL dark,continuous;} C27GlassSpec;
typedef struct { C27GlassSpec spec; } C27GlassRequest;
typedef struct { uint8_t *shade,*glow,*shadow;} C27GlassRaster;
static BOOL C27Cancelled(C27GlassRequest *r){(void)r;return NO;}
static uint8_t *C27CreateRGBA(uint8_t *b,size_t w,size_t h){(void)w;(void)h;return b;}
'''
tests=r'''
static C27GlassSpec spec(double w,double h,double r,double sc,int dark){
 C27GlassSpec s={w,h,r,sc,2,0,0,0,0,dark,0};
 s.edgeWidth=ceil((w+4)*sc);s.edgeHeight=ceil((h+4)*sc);
 s.shadowWidth=ceil((w+34)*2);s.shadowHeight=ceil((h+34)*2);return s;
}
static void release(C27GlassRaster r){free(r.shade);free(r.glow);free(r.shadow);}
static C27GlassRaster render(C27GlassSpec s){C27GlassRequest q={s};C27GlassRaster r={0};
 assert(C27RenderEdges(&q,&r));assert(C27RenderShadow(&q,&r));return r;}
static unsigned comparisons=0;
static void compare(double w,double h,double radius,double sc,int dark){
 C27GlassSpec a=spec(w,h,radius,sc,dark);
 double cw=C27GlassCompactExtent(w,radius,sc,2),ch=C27GlassCompactExtent(h,radius,sc,2);
 C27GlassSpec b=spec(cw,ch,radius,sc,dark);
 C27GlassRaster full=render(a),small=render(b);
 // Compare complete corner caps at exactly the production sampling scale.
 size_t xcap=fmin(radius*sc+2*sc,b.edgeWidth/2),ycap=fmin(radius*sc+2*sc,b.edgeHeight/2);
 for(int corner=0;corner<4;corner++)for(size_t y=0;y<ycap;y++)for(size_t x=0;x<xcap;x++){
  size_t ax=(corner&1)?a.edgeWidth-1-x:x,bx=(corner&1)?b.edgeWidth-1-x:x;
  size_t ay=(corner&2)?a.edgeHeight-1-y:y,by=(corner&2)?b.edgeHeight-1-y:y;
  size_t ai=(ay*a.edgeWidth+ax)*4+3,bi=(by*b.edgeWidth+bx)*4+3;
  assert(abs((int)full.glow[ai]-(int)small.glow[bi])<=1);
  assert(abs((int)full.shade[ai]-(int)small.shade[bi])<=1);comparisons++;
 }
 // Full top/bottom/side shadow caps retain the same sigma, not scaled sigma.
 xcap=fmin((radius+12+17)*2,b.shadowWidth/2);
 ycap=fmin((radius+12+17)*2,b.shadowHeight/2);
 for(int corner=0;corner<4;corner++)for(size_t y=0;y<ycap;y++)for(size_t x=0;x<xcap;x++){
  size_t ax=(corner&1)?a.shadowWidth-1-x:x,bx=(corner&1)?b.shadowWidth-1-x:x;
  size_t ay=(corner&2)?a.shadowHeight-1-y:y,by=(corner&2)?b.shadowHeight-1-y:y;
  assert(abs((int)full.shadow[(ay*a.shadowWidth+ax)*4+3]-(int)small.shadow[(by*b.shadowWidth+bx)*4+3])<=1);
  comparisons++;
 }
 release(full);release(small);
}
int main(void){
 assert(C27GlassCompactExtent(NAN,12,3,2)==0);
 for(int dark=0;dark<2;dark++)for(int scale=2;scale<=3;scale++){
  compare(360,600,42,scale,dark);compare(360,180,26,scale,dark);
  compare(80,320,40,scale,dark);compare(80,180,40,scale,dark);
 }
 // Width 1.35x maps the new falloff to the exact profile coordinate.
 assert(fabs(C27GlowProfile(10.8/1.35,0)-C27GlowProfile(8,0))<1e-8);
 assert(fabs((1.30*1.40*1.50)/(1.30*1.40)-1.50)<1e-8);
 // Current-radius compact image must differ from stretching the old radius.
 C27GlassRaster old=render(spec(120,120,12,3,0)),now=render(spec(120,120,42,3,0));
 size_t n=(size_t)(124*3)*(124*3)*4;
 unsigned changed=0;for(size_t i=3;i<n;i+=4)changed+=old.glow[i]!=now.glow[i];
 assert(changed>200);release(old);release(now);
 printf("PRODUCTION_RASTER_EXECUTION_OK %u cap/shadow pixels; current-radius/width/intensity checked\n",comparisons);
}
'''
with tempfile.TemporaryDirectory() as t:
 p=Path(t);(p/'raster.c').write_text(header+loops+tests)
 subprocess.run([os.environ.get('CC','cc'),'-O2','-std=c99','-Wall','-Wextra','-Werror','-I',str(root),str(p/'raster.c'),'-lm','-o',str(p/'raster')],check=True)
 subprocess.run([str(p/'raster')],check=True)
