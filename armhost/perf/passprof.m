// Per-pass GPU profiler, injected with DYLD_INSERT_LIBRARIES (append to CARROTS_SHIM).
// CARROTS_PASSPROF=<file>; one frame in CARROTS_PASSPROF_EVERY (default 30) is sampled with
// MTLCounterSampleBuffer stage-boundary timestamps. Tab-separated lines:
//   E frame cb enc kind vs_us ve_us fs_us fe_us draws instances verts psos attachments
//   B frame cb gpu_start_s gpu_end_s      command buffer of a sampled frame
//   F frame t_s                           a frame was presented (CACurrentMediaTime)
//   S pso ms t_s vs fs formats depth samples a2c blend     pipeline created (ms = blocking create time)
//   L ms t_s bytes                        library created
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static FILE *out;
static int every = 30;
static _Atomic int frame, cbseq;
static id<MTLCounterSet> tsset;
static char kBuf, kPass;

#define MAXE 96
@interface PPass : NSObject { @public NSMutableString *desc; const char *kind; int idx; long draws, inst, verts; NSMutableArray *psos; } @end
@implementation PPass
- (void)dealloc { [desc release]; [psos release]; [super dealloc]; }
@end
@interface PBuf : NSObject { @public id<MTLCounterSampleBuffer> sb; int n, frame, cb; NSMutableArray *passes; } @end
@implementation PBuf
- (void)dealloc { [sb release]; [passes release]; [super dealloc]; }
@end

static IMP swap(Class c, SEL sel, id block) {
    Method m = class_getInstanceMethod(c, sel);
    if (!m) { fprintf(stderr, "[passprof] no %s\n", sel_getName(sel)); return NULL; }
    IMP o = method_getImplementation(m);
    class_replaceMethod(c, sel, imp_implementationWithBlock(block), method_getTypeEncoding(m));
    return o;
}

static void dump(PBuf *b, id<MTLCommandBuffer> done) {
    NSData *data = [b->sb resolveCounterRange:NSMakeRange(0, b->n * 4)];
    const MTLCounterResultTimestamp *t = data.bytes;
    if (!t) return;
    flockfile(out);
    fprintf(out, "B\t%d\t%d\t%.6f\t%.6f\n", b->frame, b->cb, done.GPUStartTime, done.GPUEndTime);
    for (PPass *p in b->passes) {
        fprintf(out, "E\t%d\t%d\t%d\t%s", b->frame, b->cb, p->idx, p->kind);
        for (int k = 0; k < 4; k++) {
            uint64_t v = t[p->idx * 4 + k].timestamp;
            fprintf(out, "\t%.1f", v == MTLCounterErrorValue || !v ? -1.0 : v / 1000.0);
        }
        fprintf(out, "\t%ld\t%ld\t%ld\t%s\t%s\n", p->draws, p->inst, p->verts,
                p->psos.count ? [[p->psos componentsJoinedByString:@","] UTF8String] : "-", p->desc.UTF8String);
    }
    fflush(out);
    funlockfile(out);
}

static PBuf *buf_for(id<MTLCommandBuffer> cb) {
    PBuf *b = objc_getAssociatedObject(cb, &kBuf);
    if (b) return b->n < MAXE ? b : nil;
    if (!tsset || frame % every) return nil;
    MTLCounterSampleBufferDescriptor *d = [MTLCounterSampleBufferDescriptor new];
    d.counterSet = tsset;
    d.storageMode = MTLStorageModeShared;
    d.sampleCount = MAXE * 4;
    NSError *e = nil;
    id sb = [cb.device newCounterSampleBufferWithDescriptor:d error:&e];
    [d release];
    if (!sb) { fprintf(stderr, "[passprof] sample buffer: %s\n", e.localizedDescription.UTF8String); return nil; }
    b = [PBuf new];
    b->sb = sb;
    b->frame = frame;
    b->cb = cbseq++;
    b->passes = [NSMutableArray new];
    objc_setAssociatedObject(cb, &kBuf, b, OBJC_ASSOCIATION_RETAIN);
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) { dump(b, done); }];
    [b release];
    return b;
}

static PPass *pass(PBuf *b, const char *kind) {
    PPass *p = [PPass new];
    p->kind = kind;
    p->idx = b->n++;
    p->desc = [NSMutableString new];
    p->psos = [NSMutableArray new];
    [b->passes addObject:p];
    [p release];
    return p;
}
static PPass *pass_of(id e) { return objc_getAssociatedObject(e, &kPass); }

static void att(NSMutableString *s, const char *n, MTLRenderPassAttachmentDescriptor *a) {
    id<MTLTexture> t = a.texture;
    if (!t) return;
    static const char *L[] = { "dc", "load", "clear" }, *S[] = { "dc", "store", "resolve", "store+resolve", "?", "?" };
    [s appendFormat:@"%s:%p/%lux%lu/f%lu/x%lu/l%lu.%lu/u%lx/sm%lu %s-%s; ", n, t, t.width, t.height,
        (unsigned long)t.pixelFormat, t.sampleCount, a.level, a.slice, (unsigned long)t.usage,
        (unsigned long)t.storageMode, L[a.loadAction], S[a.storeAction]];
}

static void count(id e, long vc, long ic) {
    PPass *p = pass_of(e);
    if (!p) return;
    p->draws++;
    p->inst += ic;
    p->verts += vc * ic;
}

static void hook_encoder(Class c) {
    static IMP sp, d1, d2, d3, d4;
    sp = swap(c, @selector(setRenderPipelineState:), ^(id e, id ps) {
        PPass *p = pass_of(e);
        if (p) [p->psos addObject:[NSString stringWithFormat:@"%p", ps]];
        ((void (*)(id, SEL, id))sp)(e, @selector(setRenderPipelineState:), ps);
    });
    SEL s1 = @selector(drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:);
    d1 = swap(c, s1, ^(id e, NSUInteger t, NSUInteger s, NSUInteger n, NSUInteger i, NSUInteger b) {
        count(e, n, i);
        ((void (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger, NSUInteger, NSUInteger))d1)(e, s1, t, s, n, i, b);
    });
    SEL s2 = @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:);
    d2 = swap(c, s2, ^(id e, NSUInteger t, NSUInteger n, NSUInteger it, id ib, NSUInteger o, NSUInteger i, NSInteger bv, NSUInteger bi) {
        count(e, n, i);
        ((void (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger, id, NSUInteger, NSUInteger, NSInteger, NSUInteger))d2)(e, s2, t, n, it, ib, o, i, bv, bi);
    });
    SEL s3 = @selector(drawPrimitives:indirectBuffer:indirectBufferOffset:);
    d3 = swap(c, s3, ^(id e, NSUInteger t, id b, NSUInteger o) {
        count(e, 0, 0);
        ((void (*)(id, SEL, NSUInteger, id, NSUInteger))d3)(e, s3, t, b, o);
    });
    SEL s4 = @selector(drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:indirectBufferOffset:);
    d4 = swap(c, s4, ^(id e, NSUInteger t, NSUInteger it, id ib, NSUInteger io, id b, NSUInteger o) {
        count(e, 0, 0);
        ((void (*)(id, SEL, NSUInteger, NSUInteger, id, NSUInteger, id, NSUInteger))d4)(e, s4, t, it, ib, io, b, o);
    });
}

static void hook_cb(Class cls) {
    static IMP r, c, bl, pr, pra;
    r = swap(cls, @selector(renderCommandEncoderWithDescriptor:), ^id(id cb, MTLRenderPassDescriptor *d) {
        PBuf *b = buf_for(cb);
        PPass *p = nil;
        if (b) {
            p = pass(b, "render");
            MTLRenderPassSampleBufferAttachmentDescriptor *s = d.sampleBufferAttachments[0];
            s.sampleBuffer = b->sb;
            s.startOfVertexSampleIndex = p->idx * 4;
            s.endOfVertexSampleIndex = p->idx * 4 + 1;
            s.startOfFragmentSampleIndex = p->idx * 4 + 2;
            s.endOfFragmentSampleIndex = p->idx * 4 + 3;
            for (int i = 0; i < 8; i++) {
                char n[8];
                snprintf(n, sizeof n, "c%d", i);
                att(p->desc, n, d.colorAttachments[i]);
            }
            att(p->desc, "d", d.depthAttachment);
            att(p->desc, "s", d.stencilAttachment);
            if (d.renderTargetArrayLength > 1) [p->desc appendFormat:@"arr%lu ", d.renderTargetArrayLength];
        }
        id e = ((id (*)(id, SEL, id))r)(cb, @selector(renderCommandEncoderWithDescriptor:), d);
        static dispatch_once_t once;
        dispatch_once(&once, ^{ hook_encoder(object_getClass(e)); });
        if (p) objc_setAssociatedObject(e, &kPass, p, OBJC_ASSOCIATION_RETAIN);
        return e;
    });
    c = swap(cls, @selector(computeCommandEncoderWithDispatchType:), ^id(id<MTLCommandBuffer> cb, MTLDispatchType t) {
        PBuf *b = buf_for(cb);
        if (!b) return ((id (*)(id, SEL, MTLDispatchType))c)(cb, @selector(computeCommandEncoderWithDispatchType:), t);
        PPass *p = pass(b, "compute");
        MTLComputePassDescriptor *d = [MTLComputePassDescriptor computePassDescriptor];
        d.dispatchType = t;
        d.sampleBufferAttachments[0].sampleBuffer = b->sb;
        d.sampleBufferAttachments[0].startOfEncoderSampleIndex = p->idx * 4 + 2;
        d.sampleBufferAttachments[0].endOfEncoderSampleIndex = p->idx * 4 + 3;
        id e = [cb computeCommandEncoderWithDescriptor:d];
        static dispatch_once_t once;
        static IMP sp;
        dispatch_once(&once, ^{
            sp = swap(object_getClass(e), @selector(setComputePipelineState:), ^(id en, id ps) {
                PPass *q = pass_of(en);
                if (q) { q->draws++; [q->psos addObject:[NSString stringWithFormat:@"%p", ps]]; }
                ((void (*)(id, SEL, id))sp)(en, @selector(setComputePipelineState:), ps);
            });
        });
        objc_setAssociatedObject(e, &kPass, p, OBJC_ASSOCIATION_RETAIN);
        return e;
    });
    bl = swap(cls, @selector(blitCommandEncoder), ^id(id<MTLCommandBuffer> cb) {
        PBuf *b = buf_for(cb);
        if (!b) return ((id (*)(id, SEL))bl)(cb, @selector(blitCommandEncoder));
        PPass *p = pass(b, "blit");
        MTLBlitPassDescriptor *d = [MTLBlitPassDescriptor blitPassDescriptor];
        d.sampleBufferAttachments[0].sampleBuffer = b->sb;
        d.sampleBufferAttachments[0].startOfEncoderSampleIndex = p->idx * 4 + 2;
        d.sampleBufferAttachments[0].endOfEncoderSampleIndex = p->idx * 4 + 3;
        id e = [cb blitCommandEncoderWithDescriptor:d];
        static dispatch_once_t once;
        static IMP t2t;
        dispatch_once(&once, ^{
            SEL s1 = @selector(copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:);
            t2t = swap(object_getClass(e), s1, ^(id en, id<MTLTexture> s, NSUInteger a, NSUInteger l, MTLOrigin o, MTLSize z,
                                                 id<MTLTexture> dt, NSUInteger da, NSUInteger dl, MTLOrigin dor) {
                PPass *q = pass_of(en);
                if (q) {
                    q->draws++;
                    [q->desc appendFormat:@"t2t %p->%p %lux%lu f%lu x%lu; ", s, dt, z.width, z.height, (unsigned long)s.pixelFormat, s.sampleCount];
                }
                ((void (*)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin))t2t)(
                    en, s1, s, a, l, o, z, dt, da, dl, dor);
            });
        });
        objc_setAssociatedObject(e, &kPass, p, OBJC_ASSOCIATION_RETAIN);
        return e;
    });
    void (^shown)(void) = [^{ int f = frame++; fprintf(out, "F\t%d\t%.6f\n", f, CACurrentMediaTime()); } copy];
    pr = swap(cls, @selector(presentDrawable:), ^(id cb, id d) {
        ((void (*)(id, SEL, id))pr)(cb, @selector(presentDrawable:), d);
        shown();
    });
    pra = swap(cls, @selector(presentDrawable:afterMinimumDuration:), ^(id cb, id d, double s) {
        ((void (*)(id, SEL, id, double))pra)(cb, @selector(presentDrawable:afterMinimumDuration:), d, s);
        shown();
    });
}

static void hook_device(id<MTLDevice> dev) {
    for (id<MTLCounterSet> s in dev.counterSets)
        if ([s.name isEqualToString:MTLCommonCounterSetTimestamp]) tsset = [s retain];
    Class c = object_getClass(dev);
    static IMP rp, cp, lib;
    SEL s1 = @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:);
    rp = swap(c, s1, ^id(id d, MTLRenderPipelineDescriptor *desc, NSUInteger o, void *r, NSError **e) {
        double t = CACurrentMediaTime();
        id ps = ((id (*)(id, SEL, id, NSUInteger, void *, NSError **))rp)(d, s1, desc, o, r, e);
        double ms = (CACurrentMediaTime() - t) * 1000;
        fprintf(out, "S\t%p\t%.2f\t%.6f\t%s\t%s\t%lu,%lu,%lu\td%lu\tx%lu\ta2c%d\tbl%d\n", ps, ms, t,
                desc.vertexFunction.name.UTF8String ?: "-", desc.fragmentFunction.name.UTF8String ?: "-",
                (unsigned long)desc.colorAttachments[0].pixelFormat, (unsigned long)desc.colorAttachments[1].pixelFormat,
                (unsigned long)desc.colorAttachments[2].pixelFormat, (unsigned long)desc.depthAttachmentPixelFormat,
                desc.rasterSampleCount, desc.alphaToCoverageEnabled, desc.colorAttachments[0].blendingEnabled);
        return ps;
    });
    SEL s2 = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:);
    cp = swap(c, s2, ^id(id d, MTLComputePipelineDescriptor *desc, NSUInteger o, void *r, NSError **e) {
        double t = CACurrentMediaTime();
        id ps = ((id (*)(id, SEL, id, NSUInteger, void *, NSError **))cp)(d, s2, desc, o, r, e);
        fprintf(out, "S\t%p\t%.2f\t%.6f\tcs:%s\n", ps, (CACurrentMediaTime() - t) * 1000, t, desc.computeFunction.name.UTF8String ?: "-");
        return ps;
    });
    SEL s3 = @selector(newLibraryWithData:error:);
    lib = swap(c, s3, ^id(id d, dispatch_data_t data, NSError **e) {
        double t = CACurrentMediaTime();
        id l = ((id (*)(id, SEL, id, NSError **))lib)(d, s3, data, e);
        fprintf(out, "L\t%.2f\t%.6f\t%zu\n", (CACurrentMediaTime() - t) * 1000, t, dispatch_data_get_size(data));
        return l;
    });
}

__attribute__((constructor)) static void install(void) {
    const char *path = getenv("CARROTS_PASSPROF");
    if (!path) return;
    const char *n = getenv("CARROTS_PASSPROF_EVERY");
    if (n && atoi(n) > 0) every = atoi(n);
    // Hook everything when the game's device makes its queue: pipelines are created before the first frame.
    static IMP nq;
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    SEL s = @selector(newCommandQueueWithMaxCommandBufferCount:);
    nq = swap(object_getClass(dev), s, ^id(id d, NSUInteger max) {
        static dispatch_once_t once, after;
        dispatch_once(&once, ^{ out = fopen(path, "a"); hook_device(d); });
        id q = ((id (*)(id, SEL, NSUInteger))nq)(d, s, max);
        dispatch_once(&after, ^{ hook_cb(object_getClass([q commandBuffer])); });
        return q;
    });
}
