// Is a texture created WITHOUT MTLTextureUsagePixelFormatView read correctly through views of another format?
// Renders a pattern through one view, reads it back through another, and compares with the same steps on a
// texture that has the flag. Prints the number of differing bytes (0 = identical) and the view's availability.
#import <Metal/Metal.h>
enum { W = 1024, H = 1024 };
static NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct V { float4 p [[position]]; };\n"
"vertex V vs(uint i [[vertex_id]]) { V o; o.p = float4(float2((i << 1) & 2, i & 2) * 2 - 1, 0.37, 1); return o; }\n"
"float4 pat(float2 p) { float2 u = p / 97; return float4(sin(u.x) * .5 + .5, cos(u.y) * .5 + .5, fract(sin(dot(p, float2(12.9, 78.2))) * 43758.5), .6); }\n"
"fragment float4 ff(V v [[stage_in]]) { return pat(v.p.xy); }\n"
"fragment uint4 fu(V v [[stage_in]]) { return uint4(pat(v.p.xy) * 65535); }\n"
"kernel void rf(texture2d<float> t [[texture(0)]], device float4 *o [[buffer(0)]], uint2 g [[thread_position_in_grid]]) { o[g.y * 1024 + g.x] = t.read(g); }\n"
"kernel void ru(texture2d<uint> t [[texture(0)]], device uint4 *o [[buffer(0)]], uint2 g [[thread_position_in_grid]]) { o[g.y * 1024 + g.x] = t.read(g); }\n";
static id<MTLDevice> dev; static id<MTLCommandQueue> q; static id<MTLLibrary> lib;
static BOOL isuint(MTLPixelFormat f) { return f == MTLPixelFormatRGB10A2Uint || f == MTLPixelFormatR8Uint || f == MTLPixelFormatRGBA32Uint || f == MTLPixelFormatR32Uint || f == MTLPixelFormatRG16Uint || f == MTLPixelFormatRGBA8Uint || f == MTLPixelFormatR16Uint; }

static NSData *run(MTLPixelFormat base, MTLPixelFormat wr, MTLPixelFormat rd, BOOL flag) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:base width:W height:H mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | (flag ? MTLTextureUsagePixelFormatView : 0);
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    id<MTLTexture> w = [t newTextureViewWithPixelFormat:wr], r = [t newTextureViewWithPixelFormat:rd];
    if (!w || !r) return nil;
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [lib newFunctionWithName:@"vs"];
    p.fragmentFunction = [lib newFunctionWithName:isuint(wr) ? @"fu" : @"ff"];
    p.colorAttachments[0].pixelFormat = wr;
    id<MTLCommandBuffer> cb = [q commandBuffer];
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor new];
    rp.colorAttachments[0].texture = w;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
    [e setRenderPipelineState:[dev newRenderPipelineStateWithDescriptor:p error:nil]];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    id<MTLBuffer> out = [dev newBufferWithLength:W * H * 16 options:MTLResourceStorageModeShared];
    id<MTLComputeCommandEncoder> c = [cb computeCommandEncoder];
    [c setComputePipelineState:[dev newComputePipelineStateWithFunction:[lib newFunctionWithName:isuint(rd) ? @"ru" : @"rf"] error:nil]];
    [c setTexture:r atIndex:0];
    [c setBuffer:out offset:0 atIndex:0];
    [c dispatchThreads:MTLSizeMake(W, H, 1) threadsPerThreadgroup:MTLSizeMake(32, 32, 1)];
    [c endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    return [NSData dataWithBytes:out.contents length:W * H * 16];
}
int main(void) { @autoreleasepool {
    dev = MTLCreateSystemDefaultDevice(); q = [dev newCommandQueue];
    NSError *err = nil;
    lib = [dev newLibraryWithSource:src options:nil error:&err];
    if (!lib) { NSLog(@"%@", err); return 1; }
    // The first 8 are generic; the rest are the {base, view} pairs the game really creates (perf.m "V" lines):
    // DXMT allocates typeless textures as the UINT format and renders/samples through UNORM or FLOAT views.
    MTLPixelFormat T[][3] = {
        { MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Unorm_sRGB, MTLPixelFormatRGBA8Unorm }, { MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Unorm_sRGB, MTLPixelFormatRGBA8Unorm_sRGB },
        { MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Unorm_sRGB }, { MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Snorm, MTLPixelFormatRGBA8Snorm },
        { MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Uint }, { MTLPixelFormatR32Uint, MTLPixelFormatR32Float, MTLPixelFormatR32Float },
        { MTLPixelFormatR32Uint, MTLPixelFormatR32Float, MTLPixelFormatR32Uint }, { MTLPixelFormatRG16Uint, MTLPixelFormatRG16Float, MTLPixelFormatRG16Float },
        { MTLPixelFormatRGB10A2Uint, MTLPixelFormatRGB10A2Unorm, MTLPixelFormatRGB10A2Unorm }, { MTLPixelFormatRGB10A2Uint, MTLPixelFormatRGB10A2Unorm, MTLPixelFormatRGB10A2Uint },
        { MTLPixelFormatR8Uint, MTLPixelFormatR8Unorm, MTLPixelFormatR8Unorm }, { MTLPixelFormatR8Uint, MTLPixelFormatR8Unorm, MTLPixelFormatR8Uint },
        { MTLPixelFormatR16Uint, MTLPixelFormatR16Unorm, MTLPixelFormatR16Unorm }, { MTLPixelFormatR16Uint, MTLPixelFormatR16Float, MTLPixelFormatR16Float },
        { MTLPixelFormatRGBA32Uint, MTLPixelFormatRGBA32Float, MTLPixelFormatRGBA32Float }, { MTLPixelFormatRGBA32Uint, MTLPixelFormatRGBA32Float, MTLPixelFormatRGBA32Uint } };
    for (int i = 0; i < (int)(sizeof T / sizeof T[0]); i++) {
        NSData *a = run(T[i][0], T[i][1], T[i][2], YES), *b = run(T[i][0], T[i][1], T[i][2], NO);
        long diff = -1;
        if (a && b) { diff = 0; const uint32_t *x = a.bytes, *y = b.bytes; for (long k = 0; k < (long)a.length / 4; k++) diff += x[k] != y[k]; }
        printf("base f%lu write f%lu read f%lu: %s\n", (unsigned long)T[i][0], (unsigned long)T[i][1], (unsigned long)T[i][2],
               diff < 0 ? "view refused" : diff ? [NSString stringWithFormat:@"%ld components differ", diff].UTF8String : "identical");
    }
} return 0; }
