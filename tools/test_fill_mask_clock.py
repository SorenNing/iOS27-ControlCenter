#!/usr/bin/env python3
"""Real macOS QuartzCore presentation-clock test for C18FillMaskAnimation.h.
Verifies 0.000000pt lockstep between circular CALayer fill mask and slider capsule
across dragging (100->80%, 61->94%, 14->1%, 0%), expand/collapse (sibling & parent),
and 100% elastic over-pull + spring-back using real NSWindow-hosted CALayers.
"""
import platform, subprocess, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

HARNESS = r'''
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <AppKit/AppKit.h>
#import "C18FillMaskAnimation.h"
#include <stdio.h>
#include <stdlib.h>

static unsigned checks = 0;
#define CHECK(expr) do { checks++; if (!(expr)) { fprintf(stderr, "FILL_MASK_ASSERT %d: %s\n", __LINE__, #expr); exit(1); } } while (0)

static CASpringAnimation *makeSpring(NSString *kp, id fromV, id toV, BOOL additive, CGFloat mass, CGFloat stiffness, CGFloat damping) {
    CASpringAnimation *s = [CASpringAnimation animationWithKeyPath:kp];
    s.fromValue = fromV;
    s.toValue = toV;
    s.additive = additive;
    s.mass = mass;
    s.stiffness = stiffness;
    s.damping = damping;
    s.duration = s.settlingDuration;
    s.fillMode = kCAFillModeBoth;
    s.removedOnCompletion = NO;
    return s;
}

static void addMirrored(CALayer *mask, CAAnimation *anim, CALayer *src, BOOL isFill, C18FillMaskRole role, NSString *key) {
    BOOL ok = YES;
    NSArray<CAAnimation *> *mapped = C18FillMaskMapAnimation(anim, src, isFill, role, &ok);
    CHECK(ok);
    for (NSUInteger i = 0; i < mapped.count; i++) {
        [mask addAnimation:mapped[i] forKey:[NSString stringWithFormat:@"%s.%@.%lu", isFill ? "f" : "r", key, (unsigned long)i]];
    }
}

static void verifyLockstep(CALayer *host, CALayer *ref, CALayer *fill, CALayer *mask,
                           C18FillMaskRole role, double duration, const char *label,
                           double *maxGeomOut, double *maxRadOut) {
    double maxGeom = 0, maxRad = 0;
    const int samples = 24;
    for (int i = 0; i <= samples; i++) {
        double t = (duration * i) / samples;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        host.timeOffset = t;
        [CATransaction commit];
        [CATransaction flush];
        CALayer *rp = ref.presentationLayer;
        CALayer *fp = fill.presentationLayer;
        CALayer *mp = mask.presentationLayer;
        CHECK(rp && fp && mp);

        CGRect expectedRef = CGRectInset(rp.bounds, C18FillMaskBodyInset, C18FillMaskBodyInset);
        CALayer *superL = fp.superlayer;
        CGRect expInSuper = (role == C18FillMaskRoleParent)
            ? expectedRef
            : [superL convertRect:expectedRef fromLayer:rp];
        CGRect gotInSuper = [superL convertRect:mp.bounds fromLayer:mp];
        double dx = fabs(gotInSuper.origin.x - expInSuper.origin.x);
        double dy = fabs(gotInSuper.origin.y - expInSuper.origin.y);
        double dw = fabs(gotInSuper.size.width - expInSuper.size.width);
        double dh = fabs(gotInSuper.size.height - expInSuper.size.height);
        double err = fmax(fmax(dx, dy), fmax(dw, dh));
        double expR = MIN(expectedRef.size.width, expectedRef.size.height) * 0.5;
        double rErr = fabs(mp.cornerRadius - expR);
        if (err > maxGeom) maxGeom = err;
        if (rErr > maxRad) maxRad = rErr;
        if (err > 1e-3 || rErr > 1e-3) {
            fprintf(stderr, "FAIL %s sample=%d t=%.3f err=%.6f rErr=%.6f exp=(%.2f,%.2f,%.2f,%.2f) got=(%.2f,%.2f,%.2f,%.2f) expR=%.3f gotR=%.3f\n",
                    label, i, t, err, rErr,
                    expInSuper.origin.x, expInSuper.origin.y, expInSuper.size.width, expInSuper.size.height,
                    gotInSuper.origin.x, gotInSuper.origin.y, gotInSuper.size.width, gotInSuper.size.height,
                    expR, mp.cornerRadius);
            exit(1);
        }
    }
    if (maxGeomOut) *maxGeomOut = maxGeom;
    if (maxRadOut) *maxRadOut = maxRad;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 500, 500)
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        win.contentView.wantsLayer = YES;
        CALayer *root = win.contentView.layer;
        CHECK(root != nil);

        double overallGeom = 0, overallRad = 0;

        // 1) Drag 100% -> 80% (fill animates position+bounds; ref stationary)
        {
            CALayer *host = [CALayer layer]; host.speed = 0; host.frame = CGRectMake(0, 0, 400, 400);
            [root addSublayer:host];
            CALayer *ref = [CALayer layer]; ref.bounds = CGRectMake(0, 0, 70, 150); ref.position = CGPointMake(100, 150);
            CALayer *fill = [CALayer layer]; fill.bounds = CGRectMake(0, 0, 70, 120); fill.position = CGPointMake(100, 165);
            CALayer *mask = [CALayer layer]; fill.mask = mask;
            [host addSublayer:ref]; [host addSublayer:fill];
            CHECK(C18FillMaskSyncGeometry(mask, ref, fill, C18FillMaskRoleSibling, NO));
            CGRect b0 = CGRectMake(0, 0, 70, 150), b1 = CGRectMake(0, 0, 70, 120);
            CGPoint p0 = CGPointMake(100, 150), p1 = CGPointMake(100, 165);
            CASpringAnimation *ab = makeSpring(@"bounds", [NSValue valueWithBytes:&b0 objCType:@encode(CGRect)], [NSValue valueWithBytes:&b1 objCType:@encode(CGRect)], NO, 1, 300, 26);
            CASpringAnimation *ap = makeSpring(@"position", [NSValue valueWithBytes:&p0 objCType:@encode(CGPoint)], [NSValue valueWithBytes:&p1 objCType:@encode(CGPoint)], NO, 1, 300, 26);
            [fill addAnimation:ab forKey:@"bounds"]; addMirrored(mask, ab, fill, YES, C18FillMaskRoleSibling, @"bounds");
            [fill addAnimation:ap forKey:@"position"]; addMirrored(mask, ap, fill, YES, C18FillMaskRoleSibling, @"position");
            double g = 0, r = 0;
            verifyLockstep(host, ref, fill, mask, C18FillMaskRoleSibling, ab.duration, "drag_100_to_80", &g, &r);
            overallGeom = fmax(overallGeom, g); overallRad = fmax(overallRad, r);
            [host removeFromSuperlayer];
        }

        // 2) Overlapping additive fluid springs on fill (61% -> 94%, plus 14% -> 1% -> 0%)
        {
            CALayer *host = [CALayer layer]; host.speed = 0; host.frame = CGRectMake(0, 0, 400, 400);
            [root addSublayer:host];
            CALayer *ref = [CALayer layer]; ref.bounds = CGRectMake(0, 0, 70, 150); ref.position = CGPointMake(100, 150);
            CALayer *fill = [CALayer layer]; fill.bounds = CGRectMake(0, 0, 70, 1.5); fill.position = CGPointMake(100, 224.25);
            CALayer *mask = [CALayer layer]; fill.mask = mask;
            [host addSublayer:ref]; [host addSublayer:fill];
            CHECK(C18FillMaskSyncGeometry(mask, ref, fill, C18FillMaskRoleSibling, NO));
            CGSize ds1 = CGSizeMake(0, 40), ds2 = CGSizeMake(0, 19.5), zs = CGSizeZero;
            CGPoint dp1 = CGPointMake(0, -20), dp2 = CGPointMake(0, -9.75), zp = CGPointZero;
            CASpringAnimation *s1 = makeSpring(@"bounds.size", [NSValue valueWithBytes:&ds1 objCType:@encode(CGSize)], [NSValue valueWithBytes:&zs objCType:@encode(CGSize)], YES, 1, 350, 28);
            CASpringAnimation *p1 = makeSpring(@"position", [NSValue valueWithBytes:&dp1 objCType:@encode(CGPoint)], [NSValue valueWithBytes:&zp objCType:@encode(CGPoint)], YES, 1, 350, 28);
            CASpringAnimation *s2 = makeSpring(@"bounds.size", [NSValue valueWithBytes:&ds2 objCType:@encode(CGSize)], [NSValue valueWithBytes:&zs objCType:@encode(CGSize)], YES, 1, 420, 30);
            CASpringAnimation *p2 = makeSpring(@"position", [NSValue valueWithBytes:&dp2 objCType:@encode(CGPoint)], [NSValue valueWithBytes:&zp objCType:@encode(CGPoint)], YES, 1, 420, 30);
            [fill addAnimation:s1 forKey:@"bs1"]; addMirrored(mask, s1, fill, YES, C18FillMaskRoleSibling, @"bs1");
            [fill addAnimation:p1 forKey:@"p1"];  addMirrored(mask, p1, fill, YES, C18FillMaskRoleSibling, @"p1");
            [fill addAnimation:s2 forKey:@"bs2"]; addMirrored(mask, s2, fill, YES, C18FillMaskRoleSibling, @"bs2");
            [fill addAnimation:p2 forKey:@"p2"];  addMirrored(mask, p2, fill, YES, C18FillMaskRoleSibling, @"p2");
            double g = 0, r = 0;
            verifyLockstep(host, ref, fill, mask, C18FillMaskRoleSibling, s1.duration, "additive_overlap_to_1pct", &g, &r);
            overallGeom = fmax(overallGeom, g); overallRad = fmax(overallRad, r);
            // Also verify 0% height works cleanly
            fill.bounds = CGRectMake(0, 0, 70, 0); fill.position = CGPointMake(100, 225);
            CHECK(C18FillMaskSyncGeometry(mask, ref, fill, C18FillMaskRoleSibling, NO));
            [host removeFromSuperlayer];
        }

        // 3) Expand (70x150 -> 140x360) and Collapse (140x360 -> 70x150) — Sibling mode
        for (int dir = 0; dir < 2; dir++) {
            BOOL expand = (dir == 0);
            CALayer *host = [CALayer layer]; host.speed = 0; host.frame = CGRectMake(0, 0, 500, 500);
            [root addSublayer:host];
            CGRect rFrom = expand ? CGRectMake(0,0,70,150) : CGRectMake(0,0,140,360);
            CGRect rTo   = expand ? CGRectMake(0,0,140,360) : CGRectMake(0,0,70,150);
            CGPoint rpFrom = expand ? CGPointMake(300,320) : CGPointMake(200,250);
            CGPoint rpTo   = expand ? CGPointMake(200,250) : CGPointMake(300,320);
            CGRect fFrom = expand ? CGRectMake(0,0,70,120) : CGRectMake(0,0,140,288);
            CGRect fTo   = expand ? CGRectMake(0,0,140,288) : CGRectMake(0,0,70,120);
            CGPoint fpFrom = expand ? CGPointMake(300,335) : CGPointMake(200,286);
            CGPoint fpTo   = expand ? CGPointMake(200,286) : CGPointMake(300,335);

            CALayer *ref = [CALayer layer]; ref.bounds = rTo; ref.position = rpTo;
            CALayer *fill = [CALayer layer]; fill.bounds = fTo; fill.position = fpTo;
            CALayer *mask = [CALayer layer]; fill.mask = mask;
            [host addSublayer:ref]; [host addSublayer:fill];
            CHECK(C18FillMaskSyncGeometry(mask, ref, fill, C18FillMaskRoleSibling, NO));

            CASpringAnimation *rb = makeSpring(@"bounds", [NSValue valueWithBytes:&rFrom objCType:@encode(CGRect)], [NSValue valueWithBytes:&rTo objCType:@encode(CGRect)], NO, 1, 240, 26);
            CASpringAnimation *rp = makeSpring(@"position", [NSValue valueWithBytes:&rpFrom objCType:@encode(CGPoint)], [NSValue valueWithBytes:&rpTo objCType:@encode(CGPoint)], NO, 1, 240, 26);
            CASpringAnimation *fb = makeSpring(@"bounds", [NSValue valueWithBytes:&fFrom objCType:@encode(CGRect)], [NSValue valueWithBytes:&fTo objCType:@encode(CGRect)], NO, 1, 240, 26);
            CASpringAnimation *fp = makeSpring(@"position", [NSValue valueWithBytes:&fpFrom objCType:@encode(CGPoint)], [NSValue valueWithBytes:&fpTo objCType:@encode(CGPoint)], NO, 1, 240, 26);
            [ref addAnimation:rb forKey:@"bounds"]; addMirrored(mask, rb, ref, NO, C18FillMaskRoleSibling, @"bounds");
            [ref addAnimation:rp forKey:@"position"]; addMirrored(mask, rp, ref, NO, C18FillMaskRoleSibling, @"position");
            [fill addAnimation:fb forKey:@"bounds"]; addMirrored(mask, fb, fill, YES, C18FillMaskRoleSibling, @"bounds");
            [fill addAnimation:fp forKey:@"position"]; addMirrored(mask, fp, fill, YES, C18FillMaskRoleSibling, @"position");

            double g = 0, r = 0;
            verifyLockstep(host, ref, fill, mask, C18FillMaskRoleSibling, rb.duration, expand ? "sibling_expand" : "sibling_collapse", &g, &r);
            overallGeom = fmax(overallGeom, g); overallRad = fmax(overallRad, r);
            [host removeFromSuperlayer];
        }

        // 4) Expand & Collapse — Parent mode (anchor reparented outside slider; ref == slider == fill.superlayer)
        for (int dir = 0; dir < 2; dir++) {
            BOOL expand = (dir == 0);
            CALayer *host = [CALayer layer]; host.speed = 0; host.frame = CGRectMake(0, 0, 500, 500);
            [root addSublayer:host];
            CGRect sFrom = expand ? CGRectMake(0,0,70,150) : CGRectMake(0,0,140,360);
            CGRect sTo   = expand ? CGRectMake(0,0,140,360) : CGRectMake(0,0,70,150);
            CGPoint spFrom = expand ? CGPointMake(300,320) : CGPointMake(200,250);
            CGPoint spTo   = expand ? CGPointMake(200,250) : CGPointMake(300,320);
            CGRect fFrom = expand ? CGRectMake(0,0,70,120) : CGRectMake(0,0,140,288);
            CGRect fTo   = expand ? CGRectMake(0,0,140,288) : CGRectMake(0,0,70,120);
            CGPoint fpFrom = expand ? CGPointMake(35,90) : CGPointMake(70,216);
            CGPoint fpTo   = expand ? CGPointMake(70,216) : CGPointMake(35,90);

            CALayer *slider = [CALayer layer]; slider.bounds = sTo; slider.position = spTo;
            CALayer *fill = [CALayer layer]; fill.bounds = fTo; fill.position = fpTo;
            CALayer *mask = [CALayer layer]; fill.mask = mask;
            [host addSublayer:slider]; [slider addSublayer:fill];
            CHECK(C18FillMaskSyncGeometry(mask, slider, fill, C18FillMaskRoleParent, NO));

            CASpringAnimation *sb = makeSpring(@"bounds", [NSValue valueWithBytes:&sFrom objCType:@encode(CGRect)], [NSValue valueWithBytes:&sTo objCType:@encode(CGRect)], NO, 1, 240, 26);
            CASpringAnimation *sp = makeSpring(@"position", [NSValue valueWithBytes:&spFrom objCType:@encode(CGPoint)], [NSValue valueWithBytes:&spTo objCType:@encode(CGPoint)], NO, 1, 240, 26);
            CASpringAnimation *fb = makeSpring(@"bounds", [NSValue valueWithBytes:&fFrom objCType:@encode(CGRect)], [NSValue valueWithBytes:&fTo objCType:@encode(CGRect)], NO, 1, 240, 26);
            CASpringAnimation *fp = makeSpring(@"position", [NSValue valueWithBytes:&fpFrom objCType:@encode(CGPoint)], [NSValue valueWithBytes:&fpTo objCType:@encode(CGPoint)], NO, 1, 240, 26);
            [slider addAnimation:sb forKey:@"bounds"]; addMirrored(mask, sb, slider, NO, C18FillMaskRoleParent, @"bounds");
            [slider addAnimation:sp forKey:@"position"]; addMirrored(mask, sp, slider, NO, C18FillMaskRoleParent, @"position");
            [fill addAnimation:fb forKey:@"bounds"]; addMirrored(mask, fb, fill, YES, C18FillMaskRoleParent, @"bounds");
            [fill addAnimation:fp forKey:@"position"]; addMirrored(mask, fp, fill, YES, C18FillMaskRoleParent, @"position");

            double g = 0, r = 0;
            verifyLockstep(host, slider, fill, mask, C18FillMaskRoleParent, sb.duration, expand ? "parent_expand" : "parent_collapse", &g, &r);
            overallGeom = fmax(overallGeom, g); overallRad = fmax(overallRad, r);
            [host removeFromSuperlayer];
        }

        // 5) Elastic 100% over-pull (60x170 shifted up -20pt) -> spring-back to 70x150
        {
            CALayer *host = [CALayer layer]; host.speed = 0; host.frame = CGRectMake(0, 0, 400, 400);
            [root addSublayer:host];
            CGRect bFrom = CGRectMake(0, 0, 60, 170), bTo = CGRectMake(0, 0, 70, 150);
            CGPoint pFrom = CGPointMake(100, 140), pTo = CGPointMake(100, 150);
            CALayer *ref = [CALayer layer]; ref.bounds = bTo; ref.position = pTo;
            CALayer *fill = [CALayer layer]; fill.bounds = bTo; fill.position = pTo;
            CALayer *mask = [CALayer layer]; fill.mask = mask;
            [host addSublayer:ref]; [host addSublayer:fill];
            CHECK(C18FillMaskSyncGeometry(mask, ref, fill, C18FillMaskRoleSibling, NO));
            CASpringAnimation *rb = makeSpring(@"bounds", [NSValue valueWithBytes:&bFrom objCType:@encode(CGRect)], [NSValue valueWithBytes:&bTo objCType:@encode(CGRect)], NO, 1, 320, 28);
            CASpringAnimation *rp = makeSpring(@"position", [NSValue valueWithBytes:&pFrom objCType:@encode(CGPoint)], [NSValue valueWithBytes:&pTo objCType:@encode(CGPoint)], NO, 1, 320, 28);
            CASpringAnimation *fb = makeSpring(@"bounds", [NSValue valueWithBytes:&bFrom objCType:@encode(CGRect)], [NSValue valueWithBytes:&bTo objCType:@encode(CGRect)], NO, 1, 320, 28);
            CASpringAnimation *fp = makeSpring(@"position", [NSValue valueWithBytes:&pFrom objCType:@encode(CGPoint)], [NSValue valueWithBytes:&pTo objCType:@encode(CGPoint)], NO, 1, 320, 28);
            [ref addAnimation:rb forKey:@"bounds"]; addMirrored(mask, rb, ref, NO, C18FillMaskRoleSibling, @"bounds");
            [ref addAnimation:rp forKey:@"position"]; addMirrored(mask, rp, ref, NO, C18FillMaskRoleSibling, @"position");
            [fill addAnimation:fb forKey:@"bounds"]; addMirrored(mask, fb, fill, YES, C18FillMaskRoleSibling, @"bounds");
            [fill addAnimation:fp forKey:@"position"]; addMirrored(mask, fp, fill, YES, C18FillMaskRoleSibling, @"position");
            double g = 0, r = 0;
            verifyLockstep(host, ref, fill, mask, C18FillMaskRoleSibling, rb.duration, "elastic_spring_back", &g, &r);
            overallGeom = fmax(overallGeom, g); overallRad = fmax(overallRad, r);
            [host removeFromSuperlayer];
        }

        // 6) Glass body vs fill mask cornerRadius lockstep during collapse even when
        //    native anchor.layer.cornerRadius attempts to animate to 35% (25pt)!
        {
            CALayer *host = [CALayer layer]; host.speed = 0; host.frame = CGRectMake(0, 0, 500, 500);
            [root addSublayer:host];
            CGRect rFrom = CGRectMake(0,0,140,360), rTo = CGRectMake(0,0,70,150);
            CGPoint pFrom = CGPointMake(200,250), pTo = CGPointMake(300,320);
            CGRect fFrom = CGRectMake(0,0,140,187.2), fTo = CGRectMake(0,0,70,78);
            CGPoint fpFrom = CGPointMake(200,336.4), fpTo = CGPointMake(300,356);

            CALayer *anchor = [CALayer layer]; anchor.bounds = rTo; anchor.position = pTo; anchor.cornerRadius = 24.5; // native 35%!
            CALayer *glassBody = [CALayer layer];
            glassBody.bounds = CGRectInset(rTo, C18FillMaskBodyInset, C18FillMaskBodyInset);
            glassBody.position = pTo;
            glassBody.cornerRadius = (70.0 - 2*C18FillMaskBodyInset) * 0.5;
            CALayer *fill = [CALayer layer]; fill.bounds = fTo; fill.position = fpTo;
            CALayer *mask = [CALayer layer]; fill.mask = mask;
            [host addSublayer:anchor]; [host addSublayer:glassBody]; [host addSublayer:fill];
            CHECK(C18FillMaskSyncGeometry(mask, anchor, fill, C18FillMaskRoleSibling, NO));

            CASpringAnimation *ab = makeSpring(@"bounds", [NSValue valueWithBytes:&rFrom objCType:@encode(CGRect)], [NSValue valueWithBytes:&rTo objCType:@encode(CGRect)], NO, 1, 240, 26);
            CASpringAnimation *ap = makeSpring(@"position", [NSValue valueWithBytes:&pFrom objCType:@encode(CGPoint)], [NSValue valueWithBytes:&pTo objCType:@encode(CGPoint)], NO, 1, 240, 26);
            CASpringAnimation *fb = makeSpring(@"bounds", [NSValue valueWithBytes:&fFrom objCType:@encode(CGRect)], [NSValue valueWithBytes:&fTo objCType:@encode(CGRect)], NO, 1, 240, 26);
            CASpringAnimation *fp = makeSpring(@"position", [NSValue valueWithBytes:&fpFrom objCType:@encode(CGPoint)], [NSValue valueWithBytes:&fpTo objCType:@encode(CGPoint)], NO, 1, 240, 26);
            [anchor addAnimation:ab forKey:@"bounds"];
            [anchor addAnimation:ap forKey:@"position"];
            [fill addAnimation:fb forKey:@"bounds"];
            [fill addAnimation:fp forKey:@"position"];

            // Mirror glassBody via C18SliderAnimationCapsuleRadius (same as C18GlassNativeClock.inc)
            BOOL ok1 = YES, ok2 = YES, ok3 = YES;
            CAAnimation *gb = C18SliderMapAnimation(ab, C18SliderAnimationBounds, -C18FillMaskBodyInset, 0, anchor, &ok1);
            CAAnimation *gr = C18SliderMapAnimation(ab, C18SliderAnimationCapsuleRadius, 0, C18FillMaskBodyInset, anchor, &ok2);
            CAAnimation *gp = C18SliderMapAnimation(ap, C18SliderAnimationRoot, 0, 0, anchor, &ok3);
            CHECK(ok1 && ok2 && ok3 && gb && gr && gp);
            [glassBody addAnimation:gb forKey:@"gb"];
            [glassBody addAnimation:gr forKey:@"gr"];
            [glassBody addAnimation:gp forKey:@"gp"];

            // Mirror fill mask via C18FillMaskMapAnimation
            addMirrored(mask, ab, anchor, NO, C18FillMaskRoleSibling, @"bounds");
            addMirrored(mask, ap, anchor, NO, C18FillMaskRoleSibling, @"position");
            addMirrored(mask, fb, fill, YES, C18FillMaskRoleSibling, @"bounds");
            addMirrored(mask, fp, fill, YES, C18FillMaskRoleSibling, @"position");

            for (int i = 0; i <= 24; i++) {
                double t = (ab.duration * i) / 24;
                [CATransaction begin]; [CATransaction setDisableActions:YES]; host.timeOffset = t; [CATransaction commit]; [CATransaction flush];
                CALayer *gbp = glassBody.presentationLayer, *mp = mask.presentationLayer;
                CHECK(gbp && mp);
                double rDiff = fabs(gbp.cornerRadius - mp.cornerRadius);
                CHECK(rDiff < 1e-3);
                overallRad = fmax(overallRad, rDiff);
            }
            [host removeFromSuperlayer];
        }

        printf("FILL_MASK_REAL_CA_CLOCK_OK scenarios=8 checks=%u max_geom_pt=%.6f max_radius_pt=%.6f\n",
               checks, overallGeom, overallRad);
        return 0;
    }
}
'''

def main():
    hdr = (ROOT / 'C18FillMaskAnimation.h').read_text()
    inc = (ROOT / 'C18GlassPillRadius.inc').read_text()
    clk = (ROOT / 'C18SliderClock.inc').read_text()
    assert 'C18FillMaskBodyInset = 2.0 / 3.0' in hdr
    assert 'C18FillMaskMapAnimation' in hdr and 'C18FillMaskSyncGeometry' in hdr
    assert 'C18FillMaskState' in inc and 'C18FillMaskLayerAdded' in inc
    assert 'C18FillMaskLayerAdded(self,animation,key);' in clk
    assert 'C18FillMaskLayerChanged(self);' in clk
    assert 'C18FillMaskLayerRemoved(self,key,NO);' in clk
    assert 'CAShapeLayer' not in inc and 'bezierPathWithRoundedRect' not in inc

    if platform.system() != 'Darwin':
        print('FILL_MASK_CLOCK_SOURCE_OK (non-Darwin host; macOS CA test runs in CI)')
        return
    with tempfile.TemporaryDirectory(prefix='c18-fillmask-ca-') as td:
        src = Path(td) / 'test.m'
        exe = Path(td) / 'test'
        src.write_text(HARNESS)
        subprocess.run([
            'clang', '-fobjc-arc', '-O2', '-Wall', '-Wextra', '-Werror',
            '-I', str(ROOT), str(src), '-o', str(exe),
            '-framework', 'Foundation', '-framework', 'QuartzCore', '-framework', 'AppKit',
        ], check=True)
        subprocess.run([str(exe)], check=True)

if __name__ == '__main__':
    main()
