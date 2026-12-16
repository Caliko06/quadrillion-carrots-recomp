// Only the three audited shadow shaders from this game write constant zero
// without discard, depth, coverage or storage effects. A different source,
// including a shader update, keeps its original fragment function.
// Hash the same UTF-8 bytes (including embedded NUL) as tools/gpulab.m.
#import <CommonCrypto/CommonDigest.h>
static char kOptDepthSafe;
static _Atomic int depth_nil_psos;
static BOOL opaque_shadow(NSString *src) {
    NSData *bytes = [src dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    static const unsigned char known[][16] = {
        {0x70, 0xe7, 0xd1, 0x9f, 0xb3, 0xae, 0x3c, 0x5d, 0xbb, 0x95, 0x81, 0x1e, 0xdd, 0xaf, 0x6a, 0x70},
        {0x97, 0xd1, 0x63, 0x75, 0xca, 0xe8, 0xda, 0x9a, 0x7c, 0x9b, 0x82, 0xa3, 0xbe, 0xc6, 0x0e, 0x8c},
        {0xae, 0xdb, 0x28, 0xad, 0xae, 0x1a, 0x8d, 0xc4, 0xa6, 0xf9, 0x10, 0x08, 0x43, 0x24, 0x29, 0x14},
    };
    for (unsigned i=0; i<sizeof known/sizeof *known; ++i)
        if (!memcmp(digest,known[i],16)) return YES;
    return NO;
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

static BOOL opt_can_drop_fragment(MTLRenderPipelineDescriptor *d) {
    if (!d.fragmentFunction) return NO;
    if (!objc_getAssociatedObject(d.fragmentFunction, &kOptDepthSafe)) return NO;
    if (!d.depthAttachmentPixelFormat && !d.stencilAttachmentPixelFormat) return NO;
    for (int i = 0; i < 8; i++) if (d.colorAttachments[i].pixelFormat) return NO;
    return YES;
}

static void metalopt_install(id<MTLDevice> dev) {
    Class dc = object_getClass(dev);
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
                 id pso = nil;
                 if (desc && opt_can_drop_fragment(desc)) {
                     MTLRenderPipelineDescriptor *c = [desc copy];
                     c.fragmentFunction = nil;
                     c.binaryArchives = nil;
                     pso = old(d, _s, c, NULL);
                     [c release];
                     if (pso) { depth_nil_psos++; return pso; }
                 }
                 pso = old(d, _s, desc, err);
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
                     if (pso) { depth_nil_psos++; return pso; }
                 }
                 pso = old(d, _s, desc, opts, refl, err);
                 return pso;
             });

    atexit_b(^{ fprintf(stderr,"macplayer: depth-only pipelines %d\n", depth_nil_psos); });
}
#undef OPT_HOOK
