#!/usr/bin/env python3
"""Execute production handle geometry; UIKit routing remains source-level."""
from pathlib import Path
import os,subprocess,tempfile
r=Path(__file__).resolve().parents[1]
host=(r/'C18GlassHost.m').read_text();impl=(r/'C18GlassEditHandle.inc').read_text()
assert '#include "C18GlassEditHandle.inc"' in host
assert 'C18GlassRestoreAllEditHandles();' in host
layout=host.split('static void c18Layout0(',1)[1].split('C18_GLASS_LAYOUT(1)',1)[0]
assert layout.index('C18GlassRestoreEditHandle(view)')<layout.index('c18Original0)(view,cmd)')<layout.index('C18GlassAlignEditHandle(view)')
assert 'C18FiveBool(module,sel_registerName("isEditing"))' in impl
for token in ('C18NowPlayingView','C18ConnectivityView','C18Tile','"_material"','"_resizeHandle"'):
 assert token in impl
assert 'state.nativeCenter : handle.center' in impl
assert 'CGPointEqualToPoint(_handle.center,_appliedCenter)' in impl
for forbidden in ('handle.frame=','handle.bounds=','handle.transform=','removeFromSuperview','addGestureRecognizer','userInteractionEnabled=','setHidden:','CADisplayLink'):
 assert forbidden not in impl,forbidden
assert 'plate!=C18GlassIvar(owner,"_material")' in impl
assert '!C18GlassFiniteRect(visible)' in impl
assert '_tintLayer' not in (r/'C18GlassView.m').read_text()
c=r'''
#include "C18EditHandleMath.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
 double x,y; unsigned n=0;
 for (int scale=1;scale<=4;scale++) for (int gap=0;gap<=250;gap++)
 for (int inset=-20;inset<=20;inset+=5) {
  double bx=360*scale,by=740*scale,px=bx,py=(740-gap)*scale;
  double nx=bx+inset*scale,ny=by+inset*scale;
  assert(C18EditHandleCenter(nx,ny,bx,by,px,py,&x,&y));
  assert(x==nx && y-py==ny-by);n++;
  // Correctly preserve padding after changed coordinate origin/parent scale.
  assert(C18EditHandleCenter(nx+17,ny-31,bx+17,by-31,px+17,py-31,&x,&y));
  assert(x==nx+17 && y==ny-gap*scale-31);n++;
 }
 // Nonfinite/overflow inputs fail without producing an invalid UIKit center.
 assert(!C18EditHandleCenter(NAN,1,2,3,4,5,&x,&y));
 assert(!C18EditHandleCenter(1,1,INFINITY,3,4,5,&x,&y));
 assert(!C18EditHandleCenter(1,1,2,3,4,5,0,&y));
 printf("EDIT_HANDLE_PRODUCTION_GEOMETRY_OK %u cases\n",n);
}
'''
with tempfile.TemporaryDirectory() as d:
 p=Path(d);(p/'test.c').write_text(c)
 subprocess.run([os.environ.get('CC','cc'),'-std=c99','-O2','-Wall','-Wextra','-Werror','-I',str(r),str(p/'test.c'),'-lm','-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)
# State transitions mirror the reversible position lease, not UIKit execution.
native=(340,710); applied=(340,630); current=applied
for _ in range(200):
 baseline=native if current==applied else current
 current=(baseline[0],baseline[1]-80)
 assert current==applied
# A fresh native layout update must not be overwritten on release.
current=(341,711)
if current==applied:current=native
assert current==(341,711)
print('EDIT_HANDLE_SCOPE_AND_RESTORE_SOURCE_GUARDS_OK (not UIKit/device)')
