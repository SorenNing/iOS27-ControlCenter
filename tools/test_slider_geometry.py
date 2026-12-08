#!/usr/bin/env python3
"""Compile and execute the same affine-fit helper used by the slider follower."""
import subprocess,tempfile
from pathlib import Path
root=Path(__file__).resolve().parents[1]
source=r'''
#include "C18SliderGeometry.h"
#include <assert.h>
static C18SliderPoint map(C18SliderPoint p,C18SliderPoint origin,
                          C18SliderAffine t,C18SliderPoint pos,
                          C18SliderSize s,C18SliderPoint anchor){
 double x=p.x-origin.x-(anchor.x*s.width),y=p.y-origin.y-(anchor.y*s.height);
 return (C18SliderPoint){pos.x+t.a*x+t.c*y,pos.y+t.b*x+t.d*y};
}
static void near(C18SliderPoint a,C18SliderPoint b){assert(hypot(a.x-b.x,a.y-b.y)<1e-7);}
int main(void){
 const C18SliderSize s={80,240}; const C18SliderPoint anchor={.5,.5};
 const C18SliderPoint p0={-37,121},p1={-37,281},p2={-517,121},p3={-517,281};
 C18SliderAffine t; C18SliderPoint pos;
 assert(C18SliderFitAffine(p0,p1,p2,p3,s,anchor,&t,&pos));
 near(map((C18SliderPoint){0,0},(C18SliderPoint){0,0},t,pos,s,anchor),p0);
 near(map((C18SliderPoint){80,0},(C18SliderPoint){0,0},t,pos,s,anchor),p1);
 near(map((C18SliderPoint){0,240},(C18SliderPoint){0,0},t,pos,s,anchor),p2);
 near(map((C18SliderPoint){80,240},(C18SliderPoint){0,0},t,pos,s,anchor),p3);
 /* Nonzero local bounds origin: fitting uses layer-local dimensions only. */
 C18SliderPoint o={19,-23};
 C18SliderPoint q0={o.x+10,o.y+20},q1={q0.x+100,q0.y+25};
 C18SliderPoint q2={q0.x-15,q0.y+60},q3={q1.x-15,q1.y+60};
 assert(C18SliderFitAffine(q0,q1,q2,q3,(C18SliderSize){100,60},(C18SliderPoint){.25,.75},&t,&pos));
 near(map(o,o,t,pos,(C18SliderSize){100,60},(C18SliderPoint){.25,.75}),q0);
 near(map((C18SliderPoint){o.x+100,o.y},o,t,pos,(C18SliderSize){100,60},(C18SliderPoint){.25,.75}),q1);
 near(map((C18SliderPoint){o.x,o.y+60},o,t,pos,(C18SliderSize){100,60},(C18SliderPoint){.25,.75}),q2);
 near(map((C18SliderPoint){o.x+100,o.y+60},o,t,pos,(C18SliderSize){100,60},(C18SliderPoint){.25,.75}),q3);
 C18SliderPoint bad=q3;bad.x+=4;
 assert(!C18SliderFitAffine(q0,q1,q2,bad,(C18SliderSize){100,60},anchor,&t,&pos));
 assert(!C18SliderFitAffine(q0,q1,q2,q3,(C18SliderSize){0,60},anchor,&t,&pos));
 bad=q0;bad.x=NAN;
 assert(!C18SliderFitAffine(bad,q1,q2,q3,(C18SliderSize){100,60},anchor,&t,&pos));
 return 0;
}
'''
with tempfile.TemporaryDirectory() as d:
 p=Path(d);src=p/'fit.c';exe=p/'fit';src.write_text(source)
 subprocess.run(['clang','-std=c11','-Wall','-Wextra','-Werror','-I',str(root),str(src),'-lm','-o',str(exe)],check=True)
 subprocess.run([str(exe)],check=True)
print('SLIDER_PRESENTATION_PARENT_AFFINE_OK rotation/nonuniform-scale/shear/invalid-sample')
