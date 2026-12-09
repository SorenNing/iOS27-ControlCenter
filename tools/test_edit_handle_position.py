#!/usr/bin/env python3
"""Verify native C27ResizeHandle position is preserved verbatim without center override."""
from pathlib import Path
import os, subprocess, tempfile

r = Path(__file__).resolve().parents[1]
host = (r / "C27GlassHost.m").read_text()
impl = (r / "C27GlassEditHandle.inc").read_text()

assert '#include "C27GlassEditHandle.inc"' in host
assert "C27GlassRestoreAllEditHandles();" in host
assert "C27GlassRestoreEditHandle(module);" in impl
# Native handle center must never be overwritten by glass alignment.
for forbidden in (
    "handle.center=state.appliedCenter",
    "handle.frame=",
    "handle.bounds=",
    "handle.transform=",
    "removeFromSuperview",
    "addGestureRecognizer",
    "userInteractionEnabled=",
    "setHidden:",
    "CADisplayLink",
):
    assert forbidden not in impl, forbidden
assert "_tintLayer" not in (r / "C27GlassView.m").read_text()

# Retain pure math header sanity check.
c = r'''
#include "C27EditHandleMath.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
 double x,y; unsigned n=0;
 for (int scale=1;scale<=4;scale++) for (int gap=0;gap<=250;gap++)
 for (int inset=-20;inset<=20;inset+=5) {
  double bx=360*scale,by=740*scale,px=bx,py=(740-gap)*scale;
  double nx=bx+inset*scale,ny=by+inset*scale;
  assert(C27EditHandleCenter(nx,ny,bx,by,px,py,&x,&y));
  assert(x==nx && y-py==ny-by);n++;
 }
 assert(!C27EditHandleCenter(NAN,1,2,3,4,5,&x,&y));
 assert(!C27EditHandleCenter(1,1,INFINITY,3,4,5,&x,&y));
 assert(!C27EditHandleCenter(1,1,2,3,4,5,0,&y));
 printf("EDIT_HANDLE_NATIVE_POSITION_PRESERVED_OK %u cases\n",n);
}
'''
with tempfile.TemporaryDirectory() as d:
    p = Path(d)
    (p / "test.c").write_text(c)
    subprocess.run(
        [os.environ.get("CC", "cc"), "-std=c99", "-O2", "-Wall", "-Wextra", "-Werror", "-I", str(r), str(p / "test.c"), "-lm", "-o", str(p / "test")],
        check=True,
    )
    subprocess.run([str(p / "test")], check=True)
print("EDIT_HANDLE_NATIVE_POSITION_GUARDS_OK")
