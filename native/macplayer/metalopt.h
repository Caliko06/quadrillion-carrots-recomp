// Metal GPU optimizations for Apple Silicon (M4 & M1):
//  1. Promote MTLStorageModeShared RenderTarget textures -> MTLStorageModePrivate (proven -32% GPU frame / 6x pass 003
//     in lab rtpriv; restores lossless framebuffer compression and eliminates CPU coherency overhead).
//     Includes a crash-proof blit-staging fallback if Unity ever calls getBytes:/replaceRegion: on a promoted RT.
//  2. Generalized opaque depth-only fragment shader elimination (replaces 3 hardcoded hashes with exact MSL safety check:
//     no discard_fragment, no [[depth(, no [[sample_mask, no atomic_, no .write(, no device writes).
//  3. Far-cascade shadow optimization (zfar, default cascades 2 & 3 = 0b1100, opt-out MAC_NOZFAR=1): swaps alpha-tested
//     foliage shadow pipelines to depth-only on distant cascades where canopy silhouettes are sub-texel.
//  4. Pass 000 transient 2048x2048 D32S8 -> MTLStorageModeMemoryless (saves ~32 MB VRAM + 2K D32S8 DRAM writeback/frame,
//     opt-out MAC_NOMEMORYLESS=1).
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <stdatomic.h>

static char kOptDepthSafe, kOptZFarPSO, kOptPromotedPrivate, kOptShadowEnc, kOptMemlessEnc;
static _Atomic int depth_nil_psos, zfar_psos, zfar_hits, zfar_swaps, private_rts, private_rt_fallbacks, memless_swaps;
static id<MTLDevice> opt_dev;
static id<MTLCommandQueue> opt_blit_q;
static id<MTLTexture> opt_memless_d32s8;
static int opt_zfar_mask = 0xC;   // cascades 2 & 3 by default (far shadows)
static os_unfair_lock opt_zfar_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary *opt_zfar_cache;
static dispatch_queue_t opt_zfar_q;

@interface OptShadowState : NSObject { @public int cas, nvp; double lx, ly; id req; } @end
@implementation OptShadowState @end

// Fast single-pass UTF-8 structural check: only inspects fragment shaders, rejects side effects / discard / depth / mask.
static BOOL opaque_shadow(NSString *src) {
    if (!src) return NO;
    const char *s = src.UTF8String;
    if (!s || !strstr(s, "fragment ")) return NO;
    if (strstr(s, "discard_fragment")) return NO;
    if (strstr(s, "[[depth(")) return NO;
    if (strstr(s, "[[sample_mask")) return NO;
    if (strstr(s, "atomic_")) return NO;
    if (strstr(s, ".write(")) return NO;
    if (strstr(s, "device ")) return NO;
    return YES;
}

#define OPT_HOOK(cls, sel_, ret, args, ...) do { \
    SEL _s = @selector(sel_); Method _m = class_getInstanceMethod((cls), _s); \
    if (_m) { static ret (*old)args; old = (void *)method_getImplementation(_m); \
        class_replaceMethod((cls), _s, imp_implementationWithBlock((__VA_ARGS__)), method_getTypeEncoding(_m)); } \
} while (0)

static NSUInteger opt_bpp(MTLPixelFormat pf) {
    switch (pf) {
        case MTLPixelFormatR8Unorm: case MTLPixelFormatR8Snorm: case MTLPixelFormatR8Uint: case MTLPixelFormatR8Sint: case MTLPixelFormatA8Unorm: return 1;
        case MTLPixelFormatR16Unorm: case MTLPixelFormatR16Snorm: case MTLPixelFormatR16Uint: case MTLPixelFormatR16Sint: case MTLPixelFormatR16Float:
        case MTLPixelFormatRG8Unorm: case MTLPixelFormatRG8Snorm: case MTLPixelFormatRG8Uint: case MTLPixelFormatRG8Sint: return 2;
        case MTLPixelFormatRGBA16Unorm: case MTLPixelFormatRGBA16Snorm: case MTLPixelFormatRGBA16Uint: case MTLPixelFormatRGBA16Sint: case MTLPixelFormatRGBA16Float:
        case MTLPixelFormatRG32Uint: case MTLPixelFormatRG32Sint: case MTLPixelFormatRG32Float: return 8;
        case MTLPixelFormatRGBA32Uint: case MTLPixelFormatRGBA32Sint: case MTLPixelFormatRGBA32Float: return 16;
        default: return 4;
    }
}

static void opt_private_get_bytes(id<MTLTexture> tex, void *dst, NSUInteger bpr, NSUInteger bpi, MTLRegion reg, NSUInteger lvl, NSUInteger slice) {
    atomic_fetch_add(&private_rt_fallbacks, 1);
    if (!opt_blit_q) opt_blit_q = [opt_dev newCommandQueue];
    NSUInteger bpp = opt_bpp(tex.pixelFormat);
    NSUInteger row = MAX(bpr, (reg.size.width * bpp + 255) & ~255ul);
    NSUInteger img = MAX(bpi, row * reg.size.height);
    NSUInteger tot = img * MAX(1ul, reg.size.depth);
    id<MTLBuffer> buf = [opt_dev newBufferWithLength:tot options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cb = [opt_blit_q commandBuffer];
    id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
    [bl copyFromTexture:tex sourceSlice:slice sourceLevel:lvl sourceOrigin:reg.origin sourceSize:reg.size
               toBuffer:buf destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:img];
    [bl endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    for (NSUInteger z = 0; z < MAX(1ul, reg.size.depth); z++) {
        for (NSUInteger y = 0; y < reg.size.height; y++) {
            memcpy((char *)dst + z * bpi + y * bpr, (const char *)buf.contents + z * img + y * row, MIN(bpr, reg.size.width * bpp));
        }
    }
    [buf release];
}

static void opt_private_replace_region(id<MTLTexture> tex, MTLRegion reg, NSUInteger lvl, NSUInteger slice, const void *src, NSUInteger bpr, NSUInteger bpi) {
    atomic_fetch_add(&private_rt_fallbacks, 1);
    if (!opt_blit_q) opt_blit_q = [opt_dev newCommandQueue];
    NSUInteger bpp = opt_bpp(tex.pixelFormat);
    NSUInteger row = MAX(bpr, (reg.size.width * bpp + 255) & ~255ul);
    NSUInteger img = MAX(bpi, row * reg.size.height);
    NSUInteger tot = img * MAX(1ul, reg.size.depth);
    id<MTLBuffer> buf = [opt_dev newBufferWithLength:tot options:MTLResourceStorageModeShared];
    for (NSUInteger z = 0; z < MAX(1ul, reg.size.depth); z++) {
        for (NSUInteger y = 0; y < reg.size.height; y++) {
            memcpy((char *)buf.contents + z * img + y * row, (const char *)src + z * bpi + y * bpr, MIN(bpr, reg.size.width * bpp));
        }
    }
    id<MTLCommandBuffer> cb = [opt_blit_q commandBuffer];
    id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
    [bl copyFromBuffer:buf sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:img sourceSize:reg.size
             toTexture:tex destinationSlice:slice destinationLevel:lvl destinationOrigin:reg.origin];
    [bl endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    [buf release];
}

static void opt_hook_private_texture_class(Class c) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OPT_HOOK(c, getBytes:bytesPerRow:bytesPerImage:fromRegion:mipmapLevel:slice:, void,
                 (id, SEL, void *, NSUInteger, NSUInteger, MTLRegion, NSUInteger, NSUInteger),
                 ^(id t, void *dst, NSUInteger bpr, NSUInteger bpi, MTLRegion reg, NSUInteger lvl, NSUInteger slice) {
                     if (objc_getAssociatedObject(t, &kOptPromotedPrivate)) { opt_private_get_bytes(t, dst, bpr, bpi, reg, lvl, slice); return; }
                     old(t, _s, dst, bpr, bpi, reg, lvl, slice);
                 });
        OPT_HOOK(c, getBytes:bytesPerRow:fromRegion:mipmapLevel:, void,
                 (id, SEL, void *, NSUInteger, MTLRegion, NSUInteger),
                 ^(id t, void *dst, NSUInteger bpr, MTLRegion reg, NSUInteger lvl) {
                     if (objc_getAssociatedObject(t, &kOptPromotedPrivate)) { opt_private_get_bytes(t, dst, bpr, bpr * reg.size.height, reg, lvl, 0); return; }
                     old(t, _s, dst, bpr, reg, lvl);
                 });
        OPT_HOOK(c, replaceRegion:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:, void,
                 (id, SEL, MTLRegion, NSUInteger, NSUInteger, const void *, NSUInteger, NSUInteger),
                 ^(id t, MTLRegion reg, NSUInteger lvl, NSUInteger slice, const void *src, NSUInteger bpr, NSUInteger bpi) {
                     if (objc_getAssociatedObject(t, &kOptPromotedPrivate)) { opt_private_replace_region(t, reg, lvl, slice, src, bpr, bpi); return; }
                     old(t, _s, reg, lvl, slice, src, bpr, bpi);
                 });
        OPT_HOOK(c, replaceRegion:mipmapLevel:withBytes:bytesPerRow:, void,
                 (id, SEL, MTLRegion, NSUInteger, const void *, NSUInteger),
                 ^(id t, MTLRegion reg, NSUInteger lvl, const void *src, NSUInteger bpr) {
                     if (objc_getAssociatedObject(t, &kOptPromotedPrivate)) { opt_private_replace_region(t, reg, lvl, 0, src, bpr, bpr * reg.size.height); return; }
                     old(t, _s, reg, lvl, src, bpr);
                 });
    });
}

static void opt_hook_library_class(Class c) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OPT_HOOK(c, newFunctionWithName:, id, (id, SEL, id), ^id(id x, id name) {
            id f = old(x, _s, name);
            if (f) {
                id ds = objc_getAssociatedObject(x, &kOptDepthSafe);
                if (ds) objc_setAssociatedObject(f, &kOptDepthSafe, ds, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return f;
        });
        OPT_HOOK(c, newFunctionWithName:constantValues:error:, id, (id, SEL, id, id, NSError **), ^id(id x, id name, id vals, NSError **err) {
            id f = old(x, _s, name, vals, err);
            if (f) {
                id ds = objc_getAssociatedObject(x, &kOptDepthSafe);
                if (ds) objc_setAssociatedObject(f, &kOptDepthSafe, ds, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return f;
        });
    });
}

static BOOL opt_is_depth_only_desc(MTLRenderPipelineDescriptor *d) {
    if (!d.fragmentFunction) return NO;
    if (!d.depthAttachmentPixelFormat && !d.stencilAttachmentPixelFormat) return NO;
    for (int i = 0; i < 8; i++) if (d.colorAttachments[i].pixelFormat) return NO;
    return YES;
}

static BOOL opt_can_drop_fragment(MTLRenderPipelineDescriptor *d) {
    return opt_is_depth_only_desc(d) && objc_getAssociatedObject(d.fragmentFunction, &kOptDepthSafe) != nil;
}

static void opt_hook_encoder_class(Class c) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OPT_HOOK(c, setRenderPipelineState:, void, (id, SEL, id), ^(id e, id ps) {
            OptShadowState *z = objc_getAssociatedObject(e, &kOptShadowEnc);
            if (z) {
                z->req = ps;
                if (opt_zfar_mask && ((opt_zfar_mask >> (z->cas & 7)) & 1)) {
                    id alt = objc_getAssociatedObject(ps, &kOptZFarPSO);
                    if (alt) { ps = alt; atomic_fetch_add_explicit(&zfar_swaps, 1, memory_order_relaxed); }
                }
            }
            old(e, _s, ps);
        });
        OPT_HOOK(c, setViewport:, void, (id, SEL, MTLViewport), ^(id e, MTLViewport v) {
            old(e, _s, v);
            OptShadowState *z = objc_getAssociatedObject(e, &kOptShadowEnc);
            if (!z) return;
            if (!z->nvp || v.originX != z->lx || v.originY != z->ly) {
                z->cas = z->nvp++; z->lx = v.originX; z->ly = v.originY;
                if (z->req) [e setRenderPipelineState:z->req];
            }
        });
        OPT_HOOK(c, setDepthStoreAction:, void, (id, SEL, MTLStoreAction), ^(id e, MTLStoreAction a) {
            if (objc_getAssociatedObject(e, &kOptMemlessEnc)) a = MTLStoreActionDontCare;
            old(e, _s, a);
        });
        OPT_HOOK(c, setStencilStoreAction:, void, (id, SEL, MTLStoreAction), ^(id e, MTLStoreAction a) {
            if (objc_getAssociatedObject(e, &kOptMemlessEnc)) a = MTLStoreActionDontCare;
            old(e, _s, a);
        });
    });
}

static void opt_install_cb_hooks(id<MTLCommandBuffer> sample) {
    BOOL want_zfar = !getenv("MAC_NOZFAR");
    BOOL want_memless = !getenv("MAC_NOMEMORYLESS");
    const char *zm = getenv("MAC_ZFAR_MASK");
    if (zm) opt_zfar_mask = atoi(zm);
    if (!want_zfar) opt_zfar_mask = 0;
    if (!want_zfar && !want_memless) return;

    Class c = object_getClass(sample);
    OPT_HOOK(c, renderCommandEncoderWithDescriptor:, id, (id, SEL, MTLRenderPassDescriptor *),
             ^id(id cb, MTLRenderPassDescriptor *d) {
                 BOOL is_shadow = NO, is_memless = NO;
                 id<MTLTexture> c0 = d.colorAttachments[0].texture;
                 id<MTLTexture> dt = d.depthAttachment.texture;
                 if (want_zfar && opt_zfar_mask && !c0 && dt && dt.width == dt.height && dt.width >= 512) {
                     is_shadow = YES;
                 } else if (want_memless && c0 && dt && c0.pixelFormat == MTLPixelFormatRGBA32Float &&
                            c0.width == 2048 && c0.height == 2048 && dt.width == 2048 && dt.height == 2048 &&
                            dt.pixelFormat == MTLPixelFormatDepth32Float_Stencil8 &&
                            d.depthAttachment.loadAction == MTLLoadActionClear &&
                            (d.depthAttachment.storeAction == MTLStoreActionDontCare || d.depthAttachment.storeAction == MTLStoreActionUnknown)) {
                     if (!opt_memless_d32s8) {
                         MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8 width:2048 height:2048 mipmapped:NO];
                         td.usage = MTLTextureUsageRenderTarget;
                         td.storageMode = MTLStorageModeMemoryless;
                         opt_memless_d32s8 = [opt_dev newTextureWithDescriptor:td];
                     }
                     if (opt_memless_d32s8) {
                         d.depthAttachment.texture = opt_memless_d32s8;
                         d.depthAttachment.storeAction = MTLStoreActionDontCare;
                         if (d.stencilAttachment.texture == dt) {
                             d.stencilAttachment.texture = opt_memless_d32s8;
                             d.stencilAttachment.storeAction = MTLStoreActionDontCare;
                         }
                         is_memless = YES;
                         atomic_fetch_add_explicit(&memless_swaps, 1, memory_order_relaxed);
                     }
                 }
                 id e = old(cb, _s, d);
                 if (e && (is_shadow || is_memless)) {
                     opt_hook_encoder_class(object_getClass(e));
                     if (is_shadow) objc_setAssociatedObject(e, &kOptShadowEnc, [[OptShadowState new] autorelease], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                     if (is_memless) objc_setAssociatedObject(e, &kOptMemlessEnc, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                 }
                 return e;
             });
}

static void metalopt_install(id<MTLDevice> dev, id<MTLCommandBuffer> sample) {
    opt_dev = [dev retain];
    Class dc = object_getClass(dev);
    BOOL want_private = !getenv("MAC_NOPRIVATERT");
    BOOL want_zfar = !getenv("MAC_NOZFAR");

    if (want_private) {
        OPT_HOOK(dc, newTextureWithDescriptor:, id, (id, SEL, MTLTextureDescriptor *),
                 ^id(id d, MTLTextureDescriptor *desc) {
                     BOOL promote = desc &&
                         (desc.usage & MTLTextureUsageRenderTarget) &&
                         desc.storageMode == MTLStorageModeShared &&
                         (desc.textureType == MTLTextureType2D || desc.textureType == MTLTextureType2DArray || desc.textureType == MTLTextureTypeCube);
                     if (promote) {
                         MTLTextureDescriptor *c = [desc copy];
                         c.storageMode = MTLStorageModePrivate;
                         id tex = old(d, _s, c);
                         [c release];
                         if (tex) {
                             opt_hook_private_texture_class(object_getClass(tex));
                             objc_setAssociatedObject(tex, &kOptPromotedPrivate, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                             atomic_fetch_add_explicit(&private_rts, 1, memory_order_relaxed);
                             return tex;
                         }
                     }
                     return old(d, _s, desc);
                 });
    }

    OPT_HOOK(dc, newLibraryWithSource:options:error:, id, (id, SEL, NSString *, id, NSError **),
             ^id(id d, NSString *src, id o, NSError **err) {
                 id lib = old(d, _s, src, o, err);
                 if (lib && src && opaque_shadow(src)) {
                     opt_hook_library_class(object_getClass(lib));
                     objc_setAssociatedObject(lib, &kOptDepthSafe, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                 }
                 return lib;
             });

    OPT_HOOK(dc, newRenderPipelineStateWithDescriptor:error:, id, (id, SEL, MTLRenderPipelineDescriptor *, NSError **),
             ^id(id d, MTLRenderPipelineDescriptor *desc, NSError **err) {
                 if (desc && opt_can_drop_fragment(desc)) {
                     MTLRenderPipelineDescriptor *c = [desc copy];
                     c.fragmentFunction = nil;
                     c.binaryArchives = nil;
                     id pso = old(d, _s, c, NULL);
                     [c release];
                     if (pso) { depth_nil_psos++; return pso; }
                 }
                 id pso = old(d, _s, desc, err);
                 if (want_zfar && pso && desc && opt_is_depth_only_desc(desc)) {
                     // Alpha-tested shadow PSO (e.g. Leaves/Foliage): build/cache companion depth-only PSO off the render thread.
                     MTLRenderPipelineDescriptor *c = [desc copy];
                     c.fragmentFunction = nil;
                     c.binaryArchives = nil;
                     NSString *zk = [NSString stringWithFormat:@"%p:%lu:%lu:%lu:%lu:%lu:%lu",
                                     (void *)c.vertexFunction,
                                     (unsigned long)c.depthAttachmentPixelFormat,
                                     (unsigned long)c.stencilAttachmentPixelFormat,
                                     (unsigned long)c.rasterSampleCount,
                                     (unsigned long)c.inputPrimitiveTopology,
                                     (unsigned long)c.maxVertexCallStackDepth,
                                     (unsigned long)c.vertexDescriptor.hash];
                     static dispatch_once_t zfar_once;
                     dispatch_once(&zfar_once, ^{
                         opt_zfar_cache = [NSMutableDictionary new];
                         opt_zfar_q = dispatch_queue_create("metalopt.zfar", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
                     });
                     os_unfair_lock_lock(&opt_zfar_lock);
                     id cached = [[opt_zfar_cache objectForKey:zk] retain];
                     os_unfair_lock_unlock(&opt_zfar_lock);
                     if (cached) {
                         objc_setAssociatedObject(pso, &kOptZFarPSO, cached, OBJC_ASSOCIATION_RETAIN);
                         [cached release];
                         [c release];
                         atomic_fetch_add_explicit(&zfar_hits, 1, memory_order_relaxed);
                     } else {
                         [pso retain];
                         [d retain];
                         [zk retain];
                         dispatch_async(opt_zfar_q, ^{ @autoreleasepool {
                             os_unfair_lock_lock(&opt_zfar_lock);
                             id alt = [[opt_zfar_cache objectForKey:zk] retain];
                             os_unfair_lock_unlock(&opt_zfar_lock);
                             if (alt) {
                                 atomic_fetch_add_explicit(&zfar_hits, 1, memory_order_relaxed);
                             } else {
                                 alt = [old(d, _s, c, NULL) retain];
                                 if (alt) {
                                     os_unfair_lock_lock(&opt_zfar_lock);
                                     [opt_zfar_cache setObject:alt forKey:zk];
                                     os_unfair_lock_unlock(&opt_zfar_lock);
                                     atomic_fetch_add_explicit(&zfar_psos, 1, memory_order_relaxed);
                                 }
                             }
                             if (alt) {
                                 objc_setAssociatedObject(pso, &kOptZFarPSO, alt, OBJC_ASSOCIATION_RETAIN);
                                 [alt release];
                             }
                             [zk release];
                             [d release];
                             [pso release];
                             [c release];
                         } });
                     }
                 }
                 return pso;
             });

    OPT_HOOK(dc, newRenderPipelineStateWithDescriptor:options:reflection:error:, id,
             (id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, void *, NSError **),
             ^id(id d, MTLRenderPipelineDescriptor *desc, MTLPipelineOption opts, void *refl, NSError **err) {
                 if (desc && !(opts & MTLPipelineOptionFailOnBinaryArchiveMiss) && opt_can_drop_fragment(desc)) {
                     MTLRenderPipelineDescriptor *c = [desc copy];
                     c.fragmentFunction = nil;
                     c.binaryArchives = nil;
                     id pso = old(d, _s, c, opts, refl, NULL);
                     [c release];
                     if (pso) { depth_nil_psos++; return pso; }
                 }
                 return old(d, _s, desc, opts, refl, err);
             });

    opt_install_cb_hooks(sample);

    if (getenv("MAC_STATS")) {
        dispatch_source_t st = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(st, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), 10 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(st, ^{
            fprintf(stderr, "macplayer: stats metalopt private_rts=%d (fallbacks=%d) depth_only=%d zfar_psos=%d (hits=%d swaps=%d) memless=%d\n",
                    atomic_load(&private_rts), atomic_load(&private_rt_fallbacks),
                    atomic_load(&depth_nil_psos), atomic_load(&zfar_psos), atomic_load(&zfar_hits), atomic_load(&zfar_swaps),
                    atomic_load(&memless_swaps));
        });
        dispatch_resume(st);
    }

    box_on_exit(^{
        fprintf(stderr, "macplayer: metalopt private_rts=%d (cpu_fallbacks=%d), depth_only=%d, zfar_psos=%d (hits=%d, swaps=%d, mask=%#x), memless_swaps=%d\n",
                atomic_load(&private_rts), atomic_load(&private_rt_fallbacks),
                atomic_load(&depth_nil_psos), atomic_load(&zfar_psos), atomic_load(&zfar_hits), atomic_load(&zfar_swaps), opt_zfar_mask,
                atomic_load(&memless_swaps));
    });
}
#undef OPT_HOOK
