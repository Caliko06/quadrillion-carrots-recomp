// Frame instrumentation injected next to the shim by testrun.sh. CARROTS_PERF=<file>, one line per event:
//   P <cpu_s> <presented_s>   one presented frame (presented_s = when it reached the display, 0 if dropped)
//   C <gpu_start_s> <gpu_end_s>   one command buffer's GPU interval
//   V <texture_format> <view_format> <has_PixelFormatView>   a view that reinterprets the pixel format
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static FILE *out;

static void timed(id<MTLCommandBuffer> cb) {
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        fprintf(out, "C %.6f %.6f\n", done.GPUStartTime, done.GPUEndTime);
    }];
}

static void presented(id<MTLDrawable> d) {
    double cpu = CACurrentMediaTime();
    [d addPresentedHandler:^(id<MTLDrawable> shown) {
        fprintf(out, "P %.6f %.6f\n", cpu, shown.presentedTime);
        fflush(out);
    }];
}

static IMP swap(Class c, SEL sel, id block) {
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return NULL;
    IMP original = method_getImplementation(m);
    class_replaceMethod(c, sel, imp_implementationWithBlock(block), method_getTypeEncoding(m));
    return original;
}

static void view(id<MTLTexture> t, MTLPixelFormat f) {
    if (f != t.pixelFormat)
        fprintf(out, "V %lu %lu %d\n", (unsigned long)t.pixelFormat, (unsigned long)f,
                (t.usage & MTLTextureUsagePixelFormatView) != 0);
}

static void hook_views(id<MTLDevice> dev) {
    id<MTLTexture> t = [dev newTextureWithDescriptor:[MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO]];
    Class cls = object_getClass(t);
    [t release];
    static IMP plain, ranged, swizzled;
    plain = swap(cls, @selector(newTextureViewWithPixelFormat:), ^id(id<MTLTexture> x, MTLPixelFormat f) {
        view(x, f);
        return ((id (*)(id, SEL, MTLPixelFormat))plain)(x, @selector(newTextureViewWithPixelFormat:), f); });
    ranged = swap(cls, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:),
        ^id(id<MTLTexture> x, MTLPixelFormat f, MTLTextureType ty, NSRange l, NSRange s) {
        view(x, f);
        return ((id (*)(id, SEL, MTLPixelFormat, MTLTextureType, NSRange, NSRange))ranged)(
            x, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:), f, ty, l, s); });
    swizzled = swap(cls, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:),
        ^id(id<MTLTexture> x, MTLPixelFormat f, MTLTextureType ty, NSRange l, NSRange s, MTLTextureSwizzleChannels z) {
        view(x, f);
        return ((id (*)(id, SEL, MTLPixelFormat, MTLTextureType, NSRange, NSRange, MTLTextureSwizzleChannels))swizzled)(
            x, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:), f, ty, l, s, z); });
}

// Only the process that renders installs the command buffer hooks, so the others stay untouched.
static void hook_commands(id<MTLDevice> dev) {
    id<MTLCommandQueue> q = [dev newCommandQueue];
    Class cls = object_getClass([q commandBuffer]);
    static IMP commit, present, present_after, present_at;
    commit = swap(cls, @selector(commit), ^(id cb) { timed(cb); ((void (*)(id, SEL))commit)(cb, @selector(commit)); });
    present = swap(cls, @selector(presentDrawable:), ^(id cb, id d) {
        presented(d); ((void (*)(id, SEL, id))present)(cb, @selector(presentDrawable:), d); });
    present_after = swap(cls, @selector(presentDrawable:afterMinimumDuration:), ^(id cb, id d, double s) {
        presented(d); ((void (*)(id, SEL, id, double))present_after)(cb, @selector(presentDrawable:afterMinimumDuration:), d, s); });
    present_at = swap(cls, @selector(presentDrawable:atTime:), ^(id cb, id d, double t) {
        presented(d); ((void (*)(id, SEL, id, double))present_at)(cb, @selector(presentDrawable:atTime:), d, t); });
    [q release];
    hook_views(dev);
}

__attribute__((constructor)) static void install(void) {
    const char *path = getenv("CARROTS_PERF");
    if (!path || !(out = fopen(path, "a"))) return;
    static IMP next;
    next = swap([CAMetalLayer class], @selector(nextDrawable), ^id(CAMetalLayer *layer) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ hook_commands(layer.device); });
        return ((id (*)(id, SEL))next)(layer, @selector(nextDrawable));
    });
}
