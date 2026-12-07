#!/usr/bin/env python3
"""Real macOS Metal GPU test: compiles CC27GlassShader.metal and validates all 27.3 styles/shapes/tiers."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]

HARNESS_MM = r'''
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <vector>

struct CC27Float2 { float x, y; };
struct __attribute__((aligned(16))) CC27Float4 { float x, y, z, w; };
struct CC27GlassUniforms {
    CC27Float2 resolution;
    CC27Float2 outputResolution;
    float radiusPx, bezelWidthPx, glassThickness, refractionScale;
    float dispersionStrength, microBlurPx, lumaBoost, saturationBoost;
    float rimGlowStrength, rimShadeStrength, backdropZoom;
    float shapeKind, styleKind, isDark, opacity, pad0;
    CC27Float4 tintColor;
};

static double avgLuma(const std::vector<uint8_t> &px, int w, int x0, int y0, int x1, int y1) {
    double sum = 0.0;
    int cnt = 0;
    for (int y = y0; y < y1; ++y) {
        for (int x = x0; x < x1; ++x) {
            size_t i = (size_t)(y * w + x) * 4;
            double b = px[i + 0] / 255.0;
            double g = px[i + 1] / 255.0;
            double r = px[i + 2] / 255.0;
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b;
            ++cnt;
        }
    }
    return cnt ? (sum / cnt) : 0.0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "Missing shader path\n"); return 2; }
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) { fprintf(stderr, "No Metal GPU device available\n"); return 1; }
        NSError *err = nil;
        NSString *src = [NSString stringWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]
                                                  encoding:NSUTF8StringEncoding error:&err];
        if (!src) { fprintf(stderr, "Shader read failed\n"); return 1; }
        id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
        if (!lib) { fprintf(stderr, "Metal compile failed: %s\n", err.localizedDescription.UTF8String); return 1; }
        id<MTLFunction> vtx = [lib newFunctionWithName:@"cc27GlassVertex"];
        id<MTLFunction> frg = [lib newFunctionWithName:@"cc27GlassFragment"];
        MTLRenderPipelineDescriptor *pdesc = [MTLRenderPipelineDescriptor new];
        pdesc.vertexFunction = vtx;
        pdesc.fragmentFunction = frg;
        pdesc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        id<MTLRenderPipelineState> pipe = [dev newRenderPipelineStateWithDescriptor:pdesc error:&err];
        if (!pipe) { fprintf(stderr, "Pipeline failed: %s\n", err.localizedDescription.UTF8String); return 1; }

        const int W = 256, H = 256;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModeShared;

        id<MTLCommandQueue> q = [dev newCommandQueue];
        int cases = 0;

        // Test 3 backdrops: colorful gradient, pure black (dark floor check), pure white (legibility cap check)
        for (int bgMode = 0; bgMode < 3; ++bgMode) {
            std::vector<uint8_t> inPx(W * H * 4);
            for (int y = 0; y < H; ++y) {
                for (int x = 0; x < W; ++x) {
                    size_t i = (size_t)(y * W + x) * 4;
                    if (bgMode == 0) {
                        inPx[i+0] = (uint8_t)((x * 255) / W);
                        inPx[i+1] = (uint8_t)((y * 255) / H);
                        inPx[i+2] = (uint8_t)(200 - (x * 160) / W);
                        inPx[i+3] = 255;
                    } else if (bgMode == 1) {
                        inPx[i+0] = 0; inPx[i+1] = 0; inPx[i+2] = 0; inPx[i+3] = 255;
                    } else {
                        inPx[i+0] = 255; inPx[i+1] = 255; inPx[i+2] = 255; inPx[i+3] = 255;
                    }
                }
            }
            id<MTLTexture> srcTex = [dev newTextureWithDescriptor:td];
            id<MTLTexture> dstTex = [dev newTextureWithDescriptor:td];
            [srcTex replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:inPx.data() bytesPerRow:W * 4];

            for (int style = 0; style < 4; ++style) {
                for (int shape = 0; shape < 2; ++shape) {
                    for (int dark = 0; dark < 2; ++dark) {
                        CC27GlassUniforms u{};
                        u.resolution = {(float)W, (float)H};
                        u.outputResolution = {(float)W, (float)H};
                        u.radiusPx = 48.0f;
                        u.bezelWidthPx = 28.0f;
                        u.glassThickness = 20.0f;
                        u.refractionScale = (style == 1) ? 2.15f : 1.85f;
                        u.dispersionStrength = (style == 1) ? 1.15f : 0.95f;
                        u.microBlurPx = (style == 1) ? 0.0f : 2.0f;
                        u.lumaBoost = 0.52f;
                        u.saturationBoost = dark ? 1.16f : 1.12f;
                        u.rimGlowStrength = 1.05f;
                        u.rimShadeStrength = 1.00f;
                        u.backdropZoom = 1.02f;
                        u.shapeKind = (float)shape;
                        u.styleKind = (float)style;
                        u.isDark = (float)dark;
                        u.opacity = 1.0f;
                        u.tintColor = dark ? CC27Float4{0.12f, 0.13f, 0.17f, 0.14f}
                                           : CC27Float4{0.96f, 0.97f, 1.00f, 0.11f};

                        id<MTLCommandBuffer> cb = [q commandBuffer];
                        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                        rp.colorAttachments[0].texture = dstTex;
                        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
                        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
                        [enc setRenderPipelineState:pipe];
                        [enc setFragmentTexture:srcTex atIndex:0];
                        [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
                        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                        [enc endEncoding];
                        [cb commit];
                        [cb waitUntilCompleted];
                        if (cb.status != MTLCommandBufferStatusCompleted) {
                            fprintf(stderr, "GPU command buffer failed!\n");
                            return 1;
                        }

                        std::vector<uint8_t> outPx(W * H * 4);
                        [dstTex getBytes:outPx.data() bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
                        double center = avgLuma(outPx, W, 96, 96, 160, 160);
                        if (bgMode == 1 && dark == 1) {
                            // Dark floor check: tile must not crush to 0 on pure black wallpaper
                            if (center < 0.03) {
                                fprintf(stderr, "Dark floor crush detected: center=%.4f\n", center);
                                return 1;
                            }
                        }
                        if (bgMode == 2 && dark == 1) {
                            // White cap legibility check on dark mode
                            if (center > 0.85) {
                                fprintf(stderr, "White cap exceeded in dark mode: center=%.4f\n", center);
                                return 1;
                            }
                        }
                        ++cases;
                    }
                }
            }
        }
        printf("METAL_GLASS_GPU_OK cases=%d device=%s\n", cases, dev.name.UTF8String);
        return 0;
    }
}
'''


def main() -> int:
    if sys.platform != "darwin":
        print("SKIP: macOS Metal GPU test runs on macos-latest CI")
        return 0
    with tempfile.TemporaryDirectory(prefix="cc27-metal-test-") as tmp:
        src = Path(tmp) / "harness.mm"
        exe = Path(tmp) / "harness"
        src.write_text(HARNESS_MM)
        subprocess.run([
            "clang++", "-std=c++17", "-fobjc-arc",
            "-framework", "Foundation", "-framework", "Metal",
            str(src), "-o", str(exe),
        ], check=True)
        subprocess.run([str(exe), str(ROOT / "backboard/CC27GlassShader.metal")], check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
