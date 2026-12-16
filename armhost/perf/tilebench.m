// Standalone Metal microbenchmark: what 3840x2160 attachment choices cost on this GPU.
// clang -O2 -fobjc-arc -framework Metal -framework Foundation -o tilebench tilebench.m && ./tilebench
#import <Metal/Metal.h>

enum { W = 3840, H = 2160, N = 40 };
static id<MTLDevice> dev;
static id<MTLCommandQueue> q;
static id<MTLLibrary> lib;

static NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\n"
"struct V { float4 p [[position]]; };\n"
"vertex V vs(uint i [[vertex_id]]) { V o; o.p = float4(float2((i << 1) & 2, i & 2) * 2 - 1, 0, 1); return o; }\n"
"fragment float4 fill(V v [[stage_in]]) { float2 u = v.p.xy / 600; return float4(sin(u.x) * .5 + .5, cos(u.y) * .5 + .5, fract(u.x * .2), 1); }\n"
"fragment float4 copy(V v [[stage_in]], texture2d<float> t [[texture(0)]]) { return t.read(uint2(v.p.xy)) * .99; }\n";

static id<MTLTexture> tex(MTLPixelFormat f, BOOL view) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:W height:H mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | (view ? MTLTextureUsagePixelFormatView : 0);
    return [dev newTextureWithDescriptor:d];
}

static id<MTLRenderPipelineState> pso(NSString *fs, MTLPixelFormat f, BOOL depth) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:@"vs"];
    d.fragmentFunction = [lib newFunctionWithName:fs];
    d.colorAttachments[0].pixelFormat = f;
    if (depth) d.depthAttachmentPixelFormat = d.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    NSError *e = nil;
    id p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
    if (!p) { NSLog(@"%@", e); exit(1); }
    return p;
}

static void encode(id<MTLCommandBuffer> cb, id<MTLTexture> dst, id<MTLTexture> from, id<MTLRenderPipelineState> p,
                   MTLLoadAction load, id<MTLTexture> depth) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
    d.colorAttachments[0].texture = dst;
    d.colorAttachments[0].loadAction = load;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (depth) {
        d.depthAttachment.texture = d.stencilAttachment.texture = depth;
        d.depthAttachment.loadAction = d.stencilAttachment.loadAction = MTLLoadActionLoad;
        d.depthAttachment.storeAction = d.stencilAttachment.storeAction = MTLStoreActionStore;
    }
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:d];
    [e setRenderPipelineState:p];
    if (from) [e setFragmentTexture:from atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

static double bench(MTLPixelFormat f, BOOL view, MTLLoadAction load, BOOL depth) {
    id<MTLTexture> a = tex(f, view), b = tex(f, view), z = depth ? tex(MTLPixelFormatDepth32Float_Stencil8, YES) : nil;
    id fill = pso(@"fill", f, NO), copy = pso(@"copy", f, depth);
    double best = 1e9;
    for (int r = 0; r < 6; r++) {
        id<MTLCommandBuffer> c0 = [q commandBuffer];
        encode(c0, a, nil, fill, MTLLoadActionDontCare, nil);
        encode(c0, b, nil, fill, MTLLoadActionDontCare, nil);
        [c0 commit];
        id<MTLCommandBuffer> cb = [q commandBuffer];
        for (int i = 0; i < N; i++) encode(cb, i & 1 ? a : b, i & 1 ? b : a, copy, load, z);
        [cb commit];
        [cb waitUntilCompleted];
        best = MIN(best, (cb.GPUEndTime - cb.GPUStartTime) * 1000 / N);
    }
    return best;
}

int main(void) {
    @autoreleasepool {
        dev = MTLCreateSystemDefaultDevice();
        q = [dev newCommandQueue];
        NSError *e = nil;
        lib = [dev newLibraryWithSource:src options:nil error:&e];
        if (!lib) { NSLog(@"%@", e); return 1; }
        struct { const char *name; MTLPixelFormat f; } F[] = {
            { "RGBA8", MTLPixelFormatRGBA8Unorm }, { "RGBA8_sRGB", MTLPixelFormatRGBA8Unorm_sRGB },
            { "RG11B10F", MTLPixelFormatRG11B10Float }, { "R32F", MTLPixelFormatR32Float } };
        printf("%s, ms per fullscreen 4K copy pass (best of 6)\n", dev.name.UTF8String);
        printf("%-11s %10s %10s %10s %10s %12s\n", "format", "view+load", "view+dc", "load", "dontcare", "load+depth");
        for (int i = 0; i < 4; i++)
            printf("%-11s %10.3f %10.3f %10.3f %10.3f %12.3f\n", F[i].name,
                   bench(F[i].f, YES, MTLLoadActionLoad, NO), bench(F[i].f, YES, MTLLoadActionDontCare, NO),
                   bench(F[i].f, NO, MTLLoadActionLoad, NO), bench(F[i].f, NO, MTLLoadActionDontCare, NO),
                   bench(F[i].f, YES, MTLLoadActionLoad, YES));
    }
    return 0;
}
