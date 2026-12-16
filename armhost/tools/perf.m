// Frame instrumentation injected next to the shim by testrun.sh. CARROTS_PERF=<file>, one line per event:
//   P <cpu_s> <presented_s>   one presented frame (presented_s = when it reached the display, 0 if dropped)
//   C <gpu_start_s> <gpu_end_s>   one command buffer's GPU interval
//   V <texture_format> <view_format> <has_PixelFormatView>   a view that reinterprets the pixel format
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <dlfcn.h>
#include <pthread.h>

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

// CARROTS_SAMPLE="<start_s> <secs> <file>": 1 kHz program counter samples of the busiest thread of the game, written as
// "<pc - image slide>" lines, to be named with the linker map (CARROTS_MAP=1 native/relink.py). sample(1) takes ~25 Hz here.
static void *sampler(void *arg) {
    double start, secs; char path[1024]; if (sscanf(getenv("CARROTS_SAMPLE"), "%lf %lf %1023s", &start, &secs, path) != 3) return 0;
    usleep((useconds_t)(start * 1e6));
    thread_act_array_t th; mach_msg_type_number_t n = 0; if (task_threads(mach_task_self(), &th, &n)) return 0;
    thread_t me = pthread_mach_thread_np(pthread_self()), busy = 0; double *t0 = calloc(n, sizeof *t0), best = 0;
    for (int pass = 0; pass < 2; pass++) {   // the CPU time each thread used over half a second
        for (unsigned i = 0; i < n; i++) { thread_basic_info_data_t b; mach_msg_type_number_t c = THREAD_BASIC_INFO_COUNT;
            if (thread_info(th[i], THREAD_BASIC_INFO, (thread_info_t)&b, &c)) continue;
            double t = b.user_time.seconds + b.system_time.seconds + (b.user_time.microseconds + b.system_time.microseconds) * 1e-6;
            if (!pass) t0[i] = t; else if (th[i] != me && t - t0[i] > best) { best = t - t0[i]; busy = th[i]; } }
        if (!pass) usleep(500000);
    }
    long want = (long)(secs * 1000), got = 0; uint64_t *pc = malloc(want * 16); intptr_t slide = 0; uint32_t main_ix = 0; for (uint32_t k = 0; k < _dyld_image_count(); k++) if (_dyld_get_image_header(k)->filetype == MH_EXECUTE) { slide = _dyld_get_image_vmaddr_slide(k); main_ix = k; }
    for (long i = 0; i < want && busy; i++) {   // nothing that could take a lock while the thread is stopped
        if (!thread_suspend(busy)) { arm_thread_state64_t st; mach_msg_type_number_t c = ARM_THREAD_STATE64_COUNT;
            if (!thread_get_state(busy, ARM_THREAD_STATE64, (thread_state_t)&st, &c)) { pc[2 * got] = arm_thread_state64_get_pc(st); pc[2 * got + 1] = arm_thread_state64_get_lr(st); got++; }
            thread_resume(busy); }
        usleep(1000);
    }
    FILE *f = fopen(path, "w"); if (!f) return 0; fprintf(f, "busy %.3f of 0.5 s, slide %lx, %ld samples\n", best, (long)slide, got);
    for (long i = 0; i < got; i++) { Dl_info d; uint64_t a = pc[2 * i], l = pc[2 * i + 1];   // other images are named here
        if (dladdr((void *)a, &d) && d.dli_fbase != _dyld_get_image_header(main_ix)) fprintf(f, "S %s %llx\n", d.dli_sname ? d.dli_sname : "?", (unsigned long long)(l - slide));
        else fprintf(f, "%llx %llx\n", (unsigned long long)(a - slide), (unsigned long long)(l - slide)); }
    fclose(f); return 0;
}

__attribute__((constructor)) static void install(void) {
    if (getenv("CARROTS_SAMPLE") && !strcmp(getprogname(), "Carrots")) { pthread_t t; pthread_create(&t, 0, sampler, 0); pthread_detach(t); }
    const char *path = getenv("CARROTS_PERF");
    if (!path || !(out = fopen(path, "a"))) return;
    static IMP next;
    next = swap([CAMetalLayer class], @selector(nextDrawable), ^id(CAMetalLayer *layer) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ hook_commands(layer.device); });
        return ((id (*)(id, SEL))next)(layer, @selector(nextDrawable));
    });
}
