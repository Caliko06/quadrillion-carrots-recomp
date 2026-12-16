// Redundant-rendering elimination on Metal (100% pixel-identical, no frame skips):
//   1. Depth-only pipelines with side-effect-free fragment shaders (no color attachments, no discard_fragment,
//      no depth/sample_mask output, no buffer/texture writes): drop fragmentFunction to nil so Apple Silicon
//      rasterizes at pure depth-only rate without stage-in interpolation or dummy fragment dispatch.
//   2. LutBuilderHdr (1024x32 RGBA16Float color-grading LUT): skip redundant per-frame rebuild when the target
//      texture, PSO, viewport/scissor, bound textures t0..t7, and the exact cb0 slots read by the vertex and
//      fragment shaders (cb0[4], cb0[387], cb0[393..408]) are bit-for-bit identical to the previous build and
//      neither target nor inputs were written since. LoadAction is promoted to Load so the cached LUT stays intact.
// Disable with MAC_NOMETALOPT=1.
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <string.h>
#include <stdatomic.h>

static char kOptDepthSafe, kOptLutFrag, kOptLutPso;

static struct {
    os_unfair_lock lock;
    id active_enc;
    id target_tex;
    id cur_pso;
    id cur_vbuf0, cur_fbuf0;
    NSUInteger cur_voff0, cur_foff0;
    BOOL has_vbytes0, has_fbytes0;
    uint32_t cur_vsnap[18 * 4], cur_fsnap[18 * 4];
    id cur_tex[8];
    MTLViewport cur_vp; BOOL has_vp;
    MTLScissorRect cur_sc; BOOL has_sc;
    // Last rendered LutBuilderHdr snapshot
    BOOL valid;
    id tex;
    id pso;
    id tex_in[8];
    MTLViewport vp; BOOL snap_vp;
    MTLScissorRect sc; BOOL snap_sc;
    NSUInteger prim, vstart, vcount, icount;
    uint32_t cb_snap[18 * 4];   // cb0[4], cb0[387], cb0[393..408]
    _Atomic int depth_nil_psos, lut_hits, lut_misses;
} metalopt = { .lock = OS_UNFAIR_LOCK_INIT };

static BOOL opt_extract_lut_cb(const uint8_t *base, NSUInteger avail, uint32_t out[18 * 4]) {
    if (!base || avail < 409 * 16) return NO;
    memcpy(out, base + 4 * 16, 16);
    memcpy(out + 4, base + 387 * 16, 16);
    memcpy(out + 8, base + 393 * 16, 16 * 16);
    return YES;
}

static BOOL opt_read_lut_cb(id buf, NSUInteger off, BOOL has_inline, const uint32_t inline_snap[18 * 4], uint32_t out[18 * 4]) {
    if (has_inline) {
        memcpy(out, inline_snap, sizeof(uint32_t) * 18 * 4);
        return YES;
    }
    if (!buf) return NO;
    id<MTLBuffer> b = buf;
    if (b.storageMode == MTLStorageModePrivate) return NO;
    void *p = b.contents;
    if (!p || off >= b.length) return NO;
    return opt_extract_lut_cb((const uint8_t *)p + off, b.length - off, out);
}

static void opt_invalidate_tex_locked(id t) {
    if (!metalopt.valid || !t) return;
    if (t == metalopt.tex) { metalopt.valid = NO; return; }
    for (int i = 0; i < 8; i++) if (t == metalopt.tex_in[i]) { metalopt.valid = NO; return; }
}

static BOOL opt_is_lut_candidate(MTLRenderPassDescriptor *d) {
    id<MTLTexture> c0 = d.colorAttachments[0].texture;
    if (!c0 || c0.width != 1024 || c0.height != 32 || c0.pixelFormat != MTLPixelFormatRGBA16Float) return NO;
    if (d.depthAttachment.texture || d.stencilAttachment.texture) return NO;
    for (int i = 1; i < 8; i++) if (d.colorAttachments[i].texture) return NO;
    return YES;
}

static BOOL opt_check_lut_draw(id e, NSUInteger prim, NSUInteger vstart, NSUInteger vcount, NSUInteger icount) {
    if (__builtin_expect(e != metalopt.active_enc, 1)) return YES;
    os_unfair_lock_lock(&metalopt.lock);
    if (e != metalopt.active_enc) { os_unfair_lock_unlock(&metalopt.lock); return YES; }
    id pso = metalopt.cur_pso;
    if (!pso || !objc_getAssociatedObject(pso, &kOptLutPso)) {
        opt_invalidate_tex_locked(metalopt.target_tex);
        os_unfair_lock_unlock(&metalopt.lock);
        return YES;
    }
    uint32_t snap[18 * 4];
    BOOL ok = opt_read_lut_cb(metalopt.cur_fbuf0, metalopt.cur_foff0, metalopt.has_fbytes0, metalopt.cur_fsnap, snap);
    if (ok && (metalopt.cur_vbuf0 || metalopt.has_vbytes0)) {
        uint32_t vsnap[18 * 4];
        if (!opt_read_lut_cb(metalopt.cur_vbuf0, metalopt.cur_voff0, metalopt.has_vbytes0, metalopt.cur_vsnap, vsnap) ||
            memcmp(vsnap + 4, snap + 4, 16) != 0) ok = NO;
    }
    if (!ok) {
        metalopt.valid = NO;
        os_unfair_lock_unlock(&metalopt.lock);
        return YES;
    }
    BOOL same = metalopt.valid &&
                metalopt.tex == metalopt.target_tex &&
                metalopt.pso == pso &&
                metalopt.prim == prim && metalopt.vstart == vstart &&
                metalopt.vcount == vcount && metalopt.icount == icount &&
                metalopt.snap_vp == metalopt.has_vp &&
                (!metalopt.has_vp || memcmp(&metalopt.vp, &metalopt.cur_vp, sizeof(MTLViewport)) == 0) &&
                metalopt.snap_sc == metalopt.has_sc &&
                (!metalopt.has_sc || memcmp(&metalopt.sc, &metalopt.cur_sc, sizeof(MTLScissorRect)) == 0) &&
                memcmp(metalopt.cb_snap, snap, sizeof(snap)) == 0;
    if (same) {
        for (int i = 0; i < 8; i++) if (metalopt.tex_in[i] != metalopt.cur_tex[i]) { same = NO; break; }
    }
    if (same) {
        metalopt.lut_hits++;
        os_unfair_lock_unlock(&metalopt.lock);
        return NO;   // skip redundant draw; loadAction=Load keeps cached LUT intact
    }
    metalopt.lut_misses++;
    metalopt.valid = YES;
    metalopt.tex = metalopt.target_tex;
    metalopt.pso = pso;
    for (int i = 0; i < 8; i++) metalopt.tex_in[i] = metalopt.cur_tex[i];
    metalopt.vp = metalopt.cur_vp; metalopt.snap_vp = metalopt.has_vp;
    metalopt.sc = metalopt.cur_sc; metalopt.snap_sc = metalopt.has_sc;
    metalopt.prim = prim; metalopt.vstart = vstart; metalopt.vcount = vcount; metalopt.icount = icount;
    memcpy(metalopt.cb_snap, snap, sizeof(snap));
    os_unfair_lock_unlock(&metalopt.lock);
    return YES;
}

#define OPT_HOOK(cls, sel_, ret, args, ...) do { \
    SEL _s = @selector(sel_); Method _m = class_getInstanceMethod((cls), _s); \
    if (_m) { static ret (*old)args; old = (void *)method_getImplementation(_m); \
        class_replaceMethod((cls), _s, imp_implementationWithBlock((__VA_ARGS__)), method_getTypeEncoding(_m)); } \
} while (0)

static void opt_hook_library_class(Class c) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OPT_HOOK(c, newFunctionWithName:, id, (id, SEL, id), ^id(id x, id name) {
            id f = old(x, _s, name);
            if (f) {
                id ds = objc_getAssociatedObject(x, &kOptDepthSafe);
                if (ds) objc_setAssociatedObject(f, &kOptDepthSafe, ds, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                id lf = objc_getAssociatedObject(x, &kOptLutFrag);
                if (lf) objc_setAssociatedObject(f, &kOptLutFrag, lf, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return f;
        });
        OPT_HOOK(c, newFunctionWithName:constantValues:error:, id, (id, SEL, id, id, NSError **), ^id(id x, id name, id vals, NSError **err) {
            id f = old(x, _s, name, vals, err);
            if (f) {
                id ds = objc_getAssociatedObject(x, &kOptDepthSafe);
                if (ds) objc_setAssociatedObject(f, &kOptDepthSafe, ds, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                id lf = objc_getAssociatedObject(x, &kOptLutFrag);
                if (lf) objc_setAssociatedObject(f, &kOptLutFrag, lf, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return f;
        });
    });
}

static void opt_hook_render_encoder(Class c) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OPT_HOOK(c, setRenderPipelineState:, void, (id, SEL, id), ^(id e, id p) {
            if (__builtin_expect(e == metalopt.active_enc, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) metalopt.cur_pso = p;
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, p);
        });
        OPT_HOOK(c, setVertexBuffer:offset:atIndex:, void, (id, SEL, id, NSUInteger, NSUInteger), ^(id e, id b, NSUInteger o, NSUInteger i) {
            if (__builtin_expect(e == metalopt.active_enc && i == 0, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_vbuf0 = b; metalopt.cur_voff0 = o; metalopt.has_vbytes0 = NO; }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, b, o, i);
        });
        OPT_HOOK(c, setVertexBuffers:offsets:withRange:, void, (id, SEL, const id *, const NSUInteger *, NSRange), ^(id e, const id *b, const NSUInteger *o, NSRange r) {
            if (__builtin_expect(e == metalopt.active_enc && r.location == 0 && r.length > 0, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_vbuf0 = b[0]; metalopt.cur_voff0 = o[0]; metalopt.has_vbytes0 = NO; }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, b, o, r);
        });
        OPT_HOOK(c, setVertexBufferOffset:atIndex:, void, (id, SEL, NSUInteger, NSUInteger), ^(id e, NSUInteger o, NSUInteger i) {
            if (__builtin_expect(e == metalopt.active_enc && i == 0, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_voff0 = o; metalopt.has_vbytes0 = NO; }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, o, i);
        });
        OPT_HOOK(c, setVertexBytes:length:atIndex:, void, (id, SEL, const void *, NSUInteger, NSUInteger), ^(id e, const void *p, NSUInteger n, NSUInteger i) {
            if (__builtin_expect(e == metalopt.active_enc && i == 0, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_vbuf0 = nil; metalopt.has_vbytes0 = opt_extract_lut_cb((const uint8_t *)p, n, metalopt.cur_vsnap); }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, p, n, i);
        });
        OPT_HOOK(c, setFragmentBuffer:offset:atIndex:, void, (id, SEL, id, NSUInteger, NSUInteger), ^(id e, id b, NSUInteger o, NSUInteger i) {
            if (__builtin_expect(e == metalopt.active_enc && i == 0, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_fbuf0 = b; metalopt.cur_foff0 = o; metalopt.has_fbytes0 = NO; }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, b, o, i);
        });
        OPT_HOOK(c, setFragmentBuffers:offsets:withRange:, void, (id, SEL, const id *, const NSUInteger *, NSRange), ^(id e, const id *b, const NSUInteger *o, NSRange r) {
            if (__builtin_expect(e == metalopt.active_enc && r.location == 0 && r.length > 0, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_fbuf0 = b[0]; metalopt.cur_foff0 = o[0]; metalopt.has_fbytes0 = NO; }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, b, o, r);
        });
        OPT_HOOK(c, setFragmentBufferOffset:atIndex:, void, (id, SEL, NSUInteger, NSUInteger), ^(id e, NSUInteger o, NSUInteger i) {
            if (__builtin_expect(e == metalopt.active_enc && i == 0, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_foff0 = o; metalopt.has_fbytes0 = NO; }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, o, i);
        });
        OPT_HOOK(c, setFragmentBytes:length:atIndex:, void, (id, SEL, const void *, NSUInteger, NSUInteger), ^(id e, const void *p, NSUInteger n, NSUInteger i) {
            if (__builtin_expect(e == metalopt.active_enc && i == 0, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_fbuf0 = nil; metalopt.has_fbytes0 = opt_extract_lut_cb((const uint8_t *)p, n, metalopt.cur_fsnap); }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, p, n, i);
        });
        OPT_HOOK(c, setFragmentTexture:atIndex:, void, (id, SEL, id, NSUInteger), ^(id e, id t, NSUInteger i) {
            if (__builtin_expect(e == metalopt.active_enc && i < 8, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) metalopt.cur_tex[i] = t;
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, t, i);
        });
        OPT_HOOK(c, setFragmentTextures:withRange:, void, (id, SEL, const id *, NSRange), ^(id e, const id *t, NSRange r) {
            if (__builtin_expect(e == metalopt.active_enc && r.location < 8, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) {
                    for (NSUInteger k = 0; k < r.length && r.location + k < 8; k++) metalopt.cur_tex[r.location + k] = t[k];
                }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, t, r);
        });
        OPT_HOOK(c, setViewport:, void, (id, SEL, MTLViewport), ^(id e, MTLViewport vp) {
            if (__builtin_expect(e == metalopt.active_enc, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_vp = vp; metalopt.has_vp = YES; }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, vp);
        });
        OPT_HOOK(c, setScissorRect:, void, (id, SEL, MTLScissorRect), ^(id e, MTLScissorRect sc) {
            if (__builtin_expect(e == metalopt.active_enc, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) { metalopt.cur_sc = sc; metalopt.has_sc = YES; }
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s, sc);
        });
        OPT_HOOK(c, drawPrimitives:vertexStart:vertexCount:, void, (id, SEL, NSUInteger, NSUInteger, NSUInteger),
                 ^(id e, NSUInteger pt, NSUInteger vs, NSUInteger vc) {
                     if (opt_check_lut_draw(e, pt, vs, vc, 1)) old(e, _s, pt, vs, vc);
                 });
        OPT_HOOK(c, drawPrimitives:vertexStart:vertexCount:instanceCount:, void, (id, SEL, NSUInteger, NSUInteger, NSUInteger, NSUInteger),
                 ^(id e, NSUInteger pt, NSUInteger vs, NSUInteger vc, NSUInteger ic) {
                     if (opt_check_lut_draw(e, pt, vs, vc, ic)) old(e, _s, pt, vs, vc, ic);
                 });
        OPT_HOOK(c, drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:, void,
                 (id, SEL, NSUInteger, NSUInteger, NSUInteger, NSUInteger, NSUInteger),
                 ^(id e, NSUInteger pt, NSUInteger vs, NSUInteger vc, NSUInteger ic, NSUInteger bi) {
                     if (bi != 0 || opt_check_lut_draw(e, pt, vs, vc, ic)) old(e, _s, pt, vs, vc, ic, bi);
                 });
        OPT_HOOK(c, endEncoding, void, (id, SEL), ^(id e) {
            if (__builtin_expect(e == metalopt.active_enc, 0)) {
                os_unfair_lock_lock(&metalopt.lock);
                if (e == metalopt.active_enc) metalopt.active_enc = nil;
                os_unfair_lock_unlock(&metalopt.lock);
            }
            old(e, _s);
        });
    });
}

static void opt_hook_blit_encoder(Class c) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OPT_HOOK(c, copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:,
                 void, (id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin),
                 ^(id e, id src, NSUInteger ss, NSUInteger sl, MTLOrigin so, MTLSize sz, id dst, NSUInteger ds, NSUInteger dl, MTLOrigin do_) {
                     if (metalopt.valid) { os_unfair_lock_lock(&metalopt.lock); opt_invalidate_tex_locked(dst); os_unfair_lock_unlock(&metalopt.lock); }
                     old(e, _s, src, ss, sl, so, sz, dst, ds, dl, do_);
                 });
        OPT_HOOK(c, copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:,
                 void, (id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin),
                 ^(id e, id src, NSUInteger so, NSUInteger bpr, NSUInteger bpi, MTLSize sz, id dst, NSUInteger ds, NSUInteger dl, MTLOrigin do_) {
                     if (metalopt.valid) { os_unfair_lock_lock(&metalopt.lock); opt_invalidate_tex_locked(dst); os_unfair_lock_unlock(&metalopt.lock); }
                     old(e, _s, src, so, bpr, bpi, sz, dst, ds, dl, do_);
                 });
    });
}

static BOOL opt_can_drop_fragment(MTLRenderPipelineDescriptor *d) {
    if (!d.fragmentFunction) return NO;
    if (!objc_getAssociatedObject(d.fragmentFunction, &kOptDepthSafe)) return NO;
    if (!d.depthAttachmentPixelFormat && !d.stencilAttachmentPixelFormat) return NO;
    for (int i = 0; i < 8; i++) if (d.colorAttachments[i].pixelFormat) return NO;
    return YES;
}

static void opt_tag_pso(id pso, MTLRenderPipelineDescriptor *d) {
    if (!pso) return;
    if ((d.fragmentFunction && objc_getAssociatedObject(d.fragmentFunction, &kOptLutFrag)) ||
        (d.label && [d.label containsString:@"LutBuilderHdr"])) {
        objc_setAssociatedObject(pso, &kOptLutPso, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void metalopt_install(id<MTLDevice> dev, id<MTLCommandBuffer> sample) {
    Class dc = object_getClass(dev);
    OPT_HOOK(dc, newLibraryWithSource:options:error:, id, (id, SEL, NSString *, id, NSError **),
             ^id(id d, NSString *src, id o, NSError **err) {
                 id lib = old(d, _s, src, o, err);
                 if (lib && src) {
                     opt_hook_library_class(object_getClass(lib));
                     NSRange frag = [src rangeOfString:@"fragment "];
                     if (frag.location != NSNotFound) {
                         NSString *body = [src substringFromIndex:frag.location];
                         if (![body containsString:@"discard_fragment"] &&
                             ![body containsString:@"[[depth("] &&
                             ![body containsString:@"[[sample_mask"] &&
                             ![body containsString:@"atomic"] &&
                             ![body containsString:@".write("] &&
                             ![body containsString:@"device "]) {
                             objc_setAssociatedObject(lib, &kOptDepthSafe, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                         }
                         if ([body containsString:@"cb0[408]"] && [body containsString:@"texture2d<float> t7"]) {
                             objc_setAssociatedObject(lib, &kOptLutFrag, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                         }
                     }
                 }
                 return lib;
             });

    OPT_HOOK(dc, newRenderPipelineStateWithDescriptor:error:, id, (id, SEL, MTLRenderPipelineDescriptor *, NSError **),
             ^id(id d, MTLRenderPipelineDescriptor *desc, NSError **err) {
                 id pso = nil;
                 if (desc && opt_can_drop_fragment(desc)) {
                     MTLRenderPipelineDescriptor *c = [desc copy];
                     c.fragmentFunction = nil;
                     c.binaryArchives = nil;
                     pso = old(d, _s, c, NULL);
                     [c release];
                     if (pso) { metalopt.depth_nil_psos++; return pso; }
                 }
                 pso = old(d, _s, desc, err);
                 if (desc) opt_tag_pso(pso, desc);
                 return pso;
             });

    OPT_HOOK(dc, newRenderPipelineStateWithDescriptor:options:reflection:error:, id,
             (id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, void *, NSError **),
             ^id(id d, MTLRenderPipelineDescriptor *desc, MTLPipelineOption opts, void *refl, NSError **err) {
                 id pso = nil;
                 if (desc && !(opts & MTLPipelineOptionFailOnBinaryArchiveMiss) && opt_can_drop_fragment(desc)) {
                     MTLRenderPipelineDescriptor *c = [desc copy];
                     c.fragmentFunction = nil;
                     c.binaryArchives = nil;
                     pso = old(d, _s, c, opts, refl, NULL);
                     [c release];
                     if (pso) { metalopt.depth_nil_psos++; return pso; }
                 }
                 pso = old(d, _s, desc, opts, refl, err);
                 if (desc) opt_tag_pso(pso, desc);
                 return pso;
             });

    OPT_HOOK(dc, newTextureWithDescriptor:, id, (id, SEL, MTLTextureDescriptor *),
             ^id(id d, MTLTextureDescriptor *td) {
                 id t = old(d, _s, td);
                 if (t && metalopt.valid) {
                     os_unfair_lock_lock(&metalopt.lock);
                     opt_invalidate_tex_locked(t);
                     os_unfair_lock_unlock(&metalopt.lock);
                 }
                 return t;
             });

    Class cc = object_getClass(sample);
    OPT_HOOK(cc, renderCommandEncoderWithDescriptor:, id, (id, SEL, MTLRenderPassDescriptor *),
             ^id(id cb, MTLRenderPassDescriptor *d) {
                 BOOL cand = d && opt_is_lut_candidate(d);
                 MTLLoadAction orig_load = MTLLoadActionDontCare;
                 BOOL promoted = NO;
                 os_unfair_lock_lock(&metalopt.lock);
                 if (cand) {
                     id c0 = d.colorAttachments[0].texture;
                     if (metalopt.valid && metalopt.tex == c0 && d.colorAttachments[0].loadAction == MTLLoadActionDontCare) {
                         orig_load = d.colorAttachments[0].loadAction;
                         d.colorAttachments[0].loadAction = MTLLoadActionLoad;
                         promoted = YES;
                     }
                 } else if (d && metalopt.valid) {
                     for (int i = 0; i < 8; i++) opt_invalidate_tex_locked(d.colorAttachments[i].texture);
                     opt_invalidate_tex_locked(d.depthAttachment.texture);
                     opt_invalidate_tex_locked(d.stencilAttachment.texture);
                 }
                 os_unfair_lock_unlock(&metalopt.lock);

                 id e = old(cb, _s, d);
                 if (promoted) d.colorAttachments[0].loadAction = orig_load;
                 if (e) {
                     opt_hook_render_encoder(object_getClass(e));
                     if (cand) {
                         os_unfair_lock_lock(&metalopt.lock);
                         metalopt.active_enc = e;
                         metalopt.target_tex = d.colorAttachments[0].texture;
                         metalopt.cur_pso = nil;
                         metalopt.cur_vbuf0 = metalopt.cur_fbuf0 = nil;
                         metalopt.cur_voff0 = metalopt.cur_foff0 = 0;
                         metalopt.has_vbytes0 = metalopt.has_fbytes0 = NO;
                         memset(metalopt.cur_tex, 0, sizeof(metalopt.cur_tex));
                         metalopt.has_vp = metalopt.has_sc = NO;
                         os_unfair_lock_unlock(&metalopt.lock);
                     }
                 }
                 return e;
             });

    OPT_HOOK(cc, blitCommandEncoder, id, (id, SEL), ^id(id cb) {
        id e = old(cb, _s);
        if (e) opt_hook_blit_encoder(object_getClass(e));
        return e;
    });
    OPT_HOOK(cc, blitCommandEncoderWithDescriptor:, id, (id, SEL, id), ^id(id cb, id d) {
        id e = old(cb, _s, d);
        if (e) opt_hook_blit_encoder(object_getClass(e));
        return e;
    });

    atexit_b(^{
        fprintf(stderr, "macplayer: metalopt depth_nil_psos=%d lut_hits=%d lut_misses=%d\n",
                metalopt.depth_nil_psos, metalopt.lut_hits, metalopt.lut_misses);
    });
}
#undef OPT_HOOK
