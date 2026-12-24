// Shaders ready before the first launch.
//   Contents/Resources/Shaders/libraries.bin   compiled MTLLibrary records by 128-bit SHA-256 of (options + source)
//   Contents/Resources/Shaders/pipelines.bin   bundle MTLBinaryArchive
//   ~/Library/Application Support/QuadrillionCarrots-Mac/Shaders/buckets/bXXXX.bin
//       Transactional bucketed MTLBinaryArchives (~24 PSOs per file -> ~15 files instead of 390!).
//       Load time drops from ~685 ms (390 files) to ~25-35 ms (~15 files) and per-PSO archive scan drops 25x.
//       Each bucket is validated with serializeToURL: before atomic rename; if Apple's gpuarchiver refuses a
//       poison pipeline inside a batch ("expecting 'fragment' stage"), the committer isolates and drops ONLY the
//       refused pipeline(s) so valid pipelines are never lost and archives are never poisoned.
//       On first launch after upgrading from legacy learnt/*.bin, legacy files serve zero-hitch read-only lookups
//       while used PSOs silently compact into buckets/.
#import <Metal/Metal.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/message.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define SHADER_BUCKET_SIZE 24

typedef struct { uint64_t a, b; } ShaderKey;
typedef struct { ShaderKey key; uint64_t size; } ShaderRecord;

static struct {
    const uint8_t *map; size_t size; uint32_t *slot; unsigned mask; unsigned nrecs;
    const uint8_t *umap; size_t usize; uint32_t *uslot; unsigned umask; unsigned unrecs;
    id<MTLDevice> dev;
    id<MTLBinaryArchive> archive, fresh;
    NSURL *archive_url;
    NSString *buckets_dir;
    NSArray *archives, *legacy_archives;
    NSMutableArray *pending;
    int record, libs, learn, learnt_n, learn_refused, migrating, bucket_idx;
    int fd;
    BOOL dirty;
    NSUInteger last_pending_n;
    int idle_ticks;
    NSMutableSet *added, *queued_pipes;
    dispatch_queue_t queue;
    _Atomic int hits, misses, pipe_hits, pipe_misses, pipe_bypass, compute_hits, compute_misses;
    double load_ms;
    int archive_count;
} shaders;

static void shaders_slow(const char *what, double t0, const char *how) {
    double ms = (CACurrentMediaTime() - t0) * 1e3;
    if (ms > 20) fprintf(stderr, "macplayer: %s took %.0f ms at %.2f (%s)\n", what, ms, t0, how);
}

static void shaders_index_buf(const uint8_t *map, size_t size, uint32_t **out_slot, unsigned *out_mask, unsigned *out_n) {
    unsigned n = 0;
    for (size_t o = 0; o + sizeof(ShaderRecord) <= size; ) {
        const ShaderRecord *r = (const void *)(map + o);
        size_t next = o + sizeof *r + ((r->size + 15) & ~15ull);
        if (next > size) break;
        n++;
        o = next;
    }
    unsigned mask = 63;
    while (mask < n * 2) mask = mask * 2 + 1;
    uint32_t *slot = calloc(mask + 1, 4);
    for (size_t o = 0; o + sizeof(ShaderRecord) <= size; ) {
        const ShaderRecord *r = (const void *)(map + o);
        size_t next = o + sizeof *r + ((r->size + 15) & ~15ull);
        if (next > size) break;
        unsigned i = (unsigned)(r->key.a & mask);
        while (slot[i]) i = (i + 1) & mask;
        slot[i] = (uint32_t)(o / 8 + 1);
        o = next;
    }
    *out_slot = slot; *out_mask = mask; *out_n = n;
}

static const ShaderRecord *shaders_find_buf(const uint8_t *map, const uint32_t *slot, unsigned mask, ShaderKey k) {
    if (!slot || !map) return NULL;
    for (unsigned i = (unsigned)(k.a & mask); slot[i]; i = (i + 1) & mask) {
        const ShaderRecord *r = (const void *)(map + (slot[i] - 1) * 8ull);
        if (r->key.a == k.a && r->key.b == k.b) return r;
    }
    return NULL;
}

static const ShaderRecord *shaders_find(ShaderKey k) {
    const ShaderRecord *r = shaders_find_buf(shaders.map, shaders.slot, shaders.mask, k);
    return r ? r : shaders_find_buf(shaders.umap, shaders.uslot, shaders.umask, k);
}

static ShaderKey shader_key(NSString *src, MTLCompileOptions *o) {
    unsigned char d[32]; CC_SHA256_CTX c; CC_SHA256_Init(&c);
    uint64_t opt[3] = { o ? (uint64_t)o.languageVersion : 0, o ? (uint64_t)o.fastMathEnabled : 1, o ? (uint64_t)o.preserveInvariance : 0 };
    CC_SHA256_Update(&c, opt, sizeof opt);
    @autoreleasepool {
        const char *s = src.UTF8String;
        if (s) CC_SHA256_Update(&c, s, (CC_LONG)strlen(s));
    }
    CC_SHA256_Final(d, &c);
    ShaderKey k; memcpy(&k, d, sizeof k); return k;
}

static void shaders_save_library(ShaderKey k, id lib) { @autoreleasepool {
    if (shaders.fd < 0) return;
    NSString *p = [NSTemporaryDirectory() stringByAppendingFormat:@"/shader-%016llx%016llx.metallib", k.a, k.b];
    NSError *e = nil;
    if (!((BOOL(*)(id, SEL, id, NSError **))objc_msgSend)(lib, sel_registerName("serializeToURL:error:"), [NSURL fileURLWithPath:p], &e)) {
        NSLog(@"shaders: %@", e); return;
    }
    NSData *d = [NSData dataWithContentsOfFile:p];
    unlink(p.fileSystemRepresentation);
    if (d.length < 4 || memcmp(d.bytes, "MTLB", 4)) return;
    NSData *kd = [NSData dataWithBytes:&k length:sizeof k];
    dispatch_async(shaders.queue, ^{ @autoreleasepool {
        if ([shaders.added containsObject:kd]) return;
        [shaders.added addObject:kd];
        ShaderRecord r = { k, d.length };
        size_t pad = (d.length + 15) & ~15ull;
        char *b = calloc(1, sizeof r + pad);
        memcpy(b, &r, sizeof r);
        memcpy(b + sizeof r, d.bytes, d.length);
        (void)write(shaders.fd, b, sizeof r + pad);
        free(b);
    } });
}}

static BOOL pipe_is_archivable_render(MTLRenderPipelineDescriptor *x) {
    if (!x || !x.fragmentFunction || !x.rasterizationEnabled) return NO;
    for (int i = 0; i < 8; i++) if (x.colorAttachments[i].pixelFormat != MTLPixelFormatInvalid) return YES;
    return NO;
}

static NSString *pipe_dedup_key(MTLRenderPipelineDescriptor *r) {
    uint64_t h = (uintptr_t)r.vertexFunction ^ ((uintptr_t)r.fragmentFunction * 1315423911ull);
    h ^= (uint64_t)r.depthAttachmentPixelFormat * 2654435761ull;
    h ^= (uint64_t)r.stencilAttachmentPixelFormat * 40503ull;
    h ^= (uint64_t)r.rasterSampleCount << 40;
    for (int i = 0; i < 8; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *ca = r.colorAttachments[i];
        if (ca.pixelFormat) h ^= ((uint64_t)ca.pixelFormat << (i * 5)) ^ ((uint64_t)ca.blendingEnabled << (i + 50));
    }
    return [NSString stringWithFormat:@"R%016llx", (unsigned long long)h];
}

static NSString *compute_dedup_key(MTLComputePipelineDescriptor *c) {
    uint64_t h = (uintptr_t)c.computeFunction;
    h ^= (uint64_t)c.threadGroupSizeIsMultipleOfThreadExecutionWidth << 48;
    h ^= (uint64_t)c.maxTotalThreadsPerThreadgroup << 32;
    return [NSString stringWithFormat:@"C%016llx", (unsigned long long)h];
}

// Try serializing a list of render/compute descriptors into one bucket archive file. Returns YES iff all packed cleanly.
static BOOL shaders_try_pack(NSArray *descs, NSString *dst_path) {
    if (!descs.count) return YES;
    MTLBinaryArchiveDescriptor *bd = [[MTLBinaryArchiveDescriptor new] autorelease];
    NSError *e = nil;
    id<MTLBinaryArchive> arch = [[shaders.dev newBinaryArchiveWithDescriptor:bd error:&e] autorelease];
    if (!arch) return NO;
    for (id d in descs) {
        if ([d isKindOfClass:MTLRenderPipelineDescriptor.class]) {
            if (![arch addRenderPipelineFunctionsWithDescriptor:d error:&e]) return NO;
        } else if ([d isKindOfClass:MTLComputePipelineDescriptor.class]) {
            if (![arch addComputePipelineFunctionsWithDescriptor:d error:&e]) return NO;
        } else {
            return NO;
        }
    }
    NSString *tmp = [dst_path stringByAppendingString:@".new"];
    if (![arch serializeToURL:[NSURL fileURLWithPath:tmp] error:&e]) {
        unlink(tmp.fileSystemRepresentation);
        return NO;
    }
    rename(tmp.fileSystemRepresentation, dst_path.fileSystemRepresentation);
    return YES;
}

// Recursively bisect a batch on gpuarchiver refusal so every valid PSO is packed and ONLY poison PSOs are dropped.
static void shaders_pack_bisect(NSArray *descs) {
    if (!descs.count) return;
    NSString *dst = [shaders.buckets_dir stringByAppendingFormat:@"/b%04d.bin", shaders.bucket_idx];
    if (shaders_try_pack(descs, dst)) {
        shaders.bucket_idx++;
        shaders.learnt_n += (int)descs.count;
        return;
    }
    if (descs.count == 1) {
        shaders.learn_refused++;
        return;
    }
    NSUInteger mid = descs.count / 2;
    shaders_pack_bisect([descs subarrayWithRange:NSMakeRange(0, mid)]);
    shaders_pack_bisect([descs subarrayWithRange:NSMakeRange(mid, descs.count - mid)]);
}

static void shaders_commit_pending_locked(void) {
    if (shaders.record && shaders.dirty && shaders.fresh) {
        shaders.dirty = NO;
        NSError *e = nil;
        NSURL *tmp = [shaders.archive_url URLByAppendingPathExtension:@"new"];
        if (![shaders.fresh serializeToURL:tmp error:&e]) { unlink(tmp.fileSystemRepresentation); NSLog(@"shaders: archive %@", e); }
        else rename(tmp.fileSystemRepresentation, shaders.archive_url.fileSystemRepresentation);
    }
    if (!shaders.learn || !shaders.pending.count) return;
    NSArray *batch = [NSArray arrayWithArray:shaders.pending];
    [shaders.pending removeAllObjects];
    shaders.last_pending_n = 0;
    shaders.idle_ticks = 0;
    int before = shaders.learnt_n;
    shaders_pack_bisect(batch);
    if (shaders.learnt_n > before) {
        fprintf(stderr, "macplayer: pipelines packed %d into %d bucket%s (refused %d)\n",
                shaders.learnt_n, shaders.bucket_idx, shaders.bucket_idx == 1 ? "" : "s", shaders.learn_refused);
    }
}

static void shaders_learn_enqueue(MTLRenderPipelineDescriptor *desc) {
    dispatch_async(shaders.queue, ^{ @autoreleasepool {
        if (!pipe_is_archivable_render(desc)) { [desc release]; return; }
        NSString *dk = pipe_dedup_key(desc);
        if ([shaders.queued_pipes containsObject:dk]) { [desc release]; return; }
        [shaders.queued_pipes addObject:dk];
        if (shaders.record) {
            NSError *q = nil;
            if ([shaders.fresh addRenderPipelineFunctionsWithDescriptor:desc error:&q]) shaders.dirty = YES;
            else shaders.learn_refused++;
            [desc release];
            return;
        }
        [shaders.pending addObject:desc];
        [desc release];
        if (shaders.pending.count >= SHADER_BUCKET_SIZE) shaders_commit_pending_locked();
    } });
}

static void shaders_learn_compute_enqueue(MTLComputePipelineDescriptor *desc) {
    dispatch_async(shaders.queue, ^{ @autoreleasepool {
        if (!desc || !desc.computeFunction) { [desc release]; return; }
        NSString *dk = compute_dedup_key(desc);
        if ([shaders.queued_pipes containsObject:dk]) { [desc release]; return; }
        [shaders.queued_pipes addObject:dk];
        if (shaders.record) {
            NSError *q = nil;
            if ([shaders.fresh addComputePipelineFunctionsWithDescriptor:desc error:&q]) shaders.dirty = YES;
            else shaders.learn_refused++;
            [desc release];
            return;
        }
        [shaders.pending addObject:desc];
        [desc release];
        if (shaders.pending.count >= SHADER_BUCKET_SIZE) shaders_commit_pending_locked();
    } });
}

static void shaders_install(id<MTLDevice> dev, NSString *dir) {
    double t0 = CACurrentMediaTime();
    shaders.dev = [dev retain];
    shaders.record = getenv("MAC_SHADERS_RECORD") != NULL;
    shaders.libs = shaders.record || !getenv("MAC_SHADERS_FROZEN");
    NSString *sdir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
                      stringByAppendingPathComponent:@"QuadrillionCarrots-Mac/Shaders"];
    if (shaders.libs) [NSFileManager.defaultManager createDirectoryAtPath:sdir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *libs = [dir stringByAppendingPathComponent:@"libraries.bin"];
    NSString *pipes = [dir stringByAppendingPathComponent:@"pipelines.bin"];
    int bfd = open(libs.fileSystemRepresentation, O_RDONLY);
    if (bfd >= 0) {
        struct stat st; fstat(bfd, &st);
        if (st.st_size) {
            shaders.size = st.st_size;
            shaders.map = mmap(NULL, shaders.size, PROT_READ, MAP_PRIVATE, bfd, 0);
            if (shaders.map == MAP_FAILED) { shaders.map = NULL; shaders.size = 0; }
            else shaders_index_buf(shaders.map, shaders.size, &shaders.slot, &shaders.mask, &shaders.nrecs);
        }
        close(bfd);
    }
    // User-learnt shader libraries live in Application Support so app updates never wipe them.
    NSString *ulibs = shaders.record ? libs : [sdir stringByAppendingPathComponent:@"libraries.user.bin"];
    shaders.fd = open(ulibs.fileSystemRepresentation, shaders.libs ? O_RDWR | O_CREAT | O_APPEND : O_RDONLY, 0644);
    if (shaders.fd < 0 && !shaders.map) return;
    if (shaders.fd >= 0 && !shaders.record) {
        struct stat ust; fstat(shaders.fd, &ust);
        if (ust.st_size) {
            shaders.usize = ust.st_size;
            shaders.umap = mmap(NULL, shaders.usize, PROT_READ, MAP_PRIVATE, shaders.fd, 0);
            if (shaders.umap == MAP_FAILED) { shaders.umap = NULL; shaders.usize = 0; }
            else shaders_index_buf(shaders.umap, shaders.usize, &shaders.uslot, &shaders.umask, &shaders.unrecs);
        }
    }
    shaders.archive_url = [[NSURL fileURLWithPath:pipes] retain];
    NSError *e = nil;
    MTLBinaryArchiveDescriptor *a = [[MTLBinaryArchiveDescriptor new] autorelease];
    if (!access(pipes.fileSystemRepresentation, R_OK)) a.url = shaders.archive_url;
    shaders.archive = [dev newBinaryArchiveWithDescriptor:a error:&e];
    if (!shaders.archive) {
        NSLog(@"shaders: bundle archive not usable: %@", e);
        if (shaders.record) { a.url = nil; shaders.archive = [dev newBinaryArchiveWithDescriptor:a error:&e]; }
    }
    NSMutableArray *all = [NSMutableArray array];
    if (shaders.archive) [all addObject:shaders.archive];

    if (!shaders.record && shaders.libs) {
        NSString *sdir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
                          stringByAppendingPathComponent:@"QuadrillionCarrots-Mac/Shaders"];
        NSString *bdir = [sdir stringByAppendingPathComponent:@"buckets"];
        [NSFileManager.defaultManager createDirectoryAtPath:bdir withIntermediateDirectories:YES attributes:nil error:nil];
        shaders.buckets_dir = [bdir retain];
        shaders.learn = 1;
        int max_idx = -1;
        NSArray *files = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:bdir error:nil]
                          sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *f in files) {
            if (![f hasSuffix:@".bin"]) continue;
            MTLBinaryArchiveDescriptor *bd = [[MTLBinaryArchiveDescriptor new] autorelease];
            bd.url = [NSURL fileURLWithPath:[bdir stringByAppendingPathComponent:f]];
            id<MTLBinaryArchive> one = [dev newBinaryArchiveWithDescriptor:bd error:NULL];
            if (one) {
                [all addObject:[one autorelease]];
                int idx = atoi(f.UTF8String + 1);
                if (idx > max_idx) max_idx = idx;
            } else {
                // GPU compiler update or different Apple GPU family (e.g. M4 -> M1): drop incompatible bucket
                unlink(bd.url.fileSystemRepresentation);
            }
        }
        shaders.bucket_idx = max_idx + 1;
        // One-time zero-hitch migration from legacy learnt/*.bin (390 files) -> compact buckets/ (~15 files)
        if (shaders.bucket_idx == 0) {
            NSString *legacy_dir = [sdir stringByAppendingPathComponent:@"learnt"];
            NSMutableArray *leg = [NSMutableArray array];
            for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:legacy_dir error:nil]) {
                if (![f hasSuffix:@".bin"]) continue;
                MTLBinaryArchiveDescriptor *b = [[MTLBinaryArchiveDescriptor new] autorelease];
                b.url = [NSURL fileURLWithPath:[legacy_dir stringByAppendingPathComponent:f]];
                id<MTLBinaryArchive> one = [dev newBinaryArchiveWithDescriptor:b error:NULL];
                if (one) [leg addObject:[one autorelease]];
            }
            if (leg.count) { shaders.legacy_archives = [leg retain]; shaders.migrating = 1; }
        }
    } else if (shaders.record) {
        shaders.fresh = [dev newBinaryArchiveWithDescriptor:a error:&e];
    }

    shaders.archives = all.count ? [all retain] : nil;
    shaders.archive_count = (int)all.count;
    shaders.load_ms = (CACurrentMediaTime() - t0) * 1e3;
    fprintf(stderr, "macplayer: shadercache ready (%d archive%s, %u+%u libs%s, %.1f ms)\n",
            shaders.archive_count, shaders.archive_count == 1 ? "" : "s",
            shaders.nrecs, shaders.unrecs,
            shaders.migrating ? ", migrating legacy learnt/ -> buckets/" : "", shaders.load_ms);

    dispatch_queue_attr_t qa = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
    shaders.queue = dispatch_queue_create("shaders", qa);
    shaders.added = [NSMutableSet new];
    shaders.queued_pipes = [NSMutableSet new];
    shaders.pending = [NSMutableArray new];

    if (shaders.record || shaders.learn) {
        dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(t, ^{ dispatch_async(shaders.queue, ^{ @autoreleasepool {
            if (getenv("MAC_STATS")) {
                fprintf(stderr, "macplayer: stats libs hit=%d miss=%d | render hit=%d miss=%d bypass=%d | compute hit=%d miss=%d | packed=%d buckets=%d refused=%d pending=%lu\n",
                        shaders.hits, shaders.misses, shaders.pipe_hits, shaders.pipe_misses, shaders.pipe_bypass,
                        shaders.compute_hits, shaders.compute_misses, shaders.learnt_n, shaders.bucket_idx, shaders.learn_refused,
                        (unsigned long)shaders.pending.count);
            }
            if (shaders.record && shaders.dirty) { shaders_commit_pending_locked(); return; }
            NSUInteger c = shaders.pending.count;
            if (!c) { shaders.last_pending_n = 0; shaders.idle_ticks = 0; return; }
            if (c >= SHADER_BUCKET_SIZE) { shaders_commit_pending_locked(); return; }
            if (c == shaders.last_pending_n) {
                if (++shaders.idle_ticks >= 2) shaders_commit_pending_locked();
            } else {
                shaders.last_pending_n = c;
                shaders.idle_ticks = 0;
            }
        } }); });
        dispatch_resume(t);
    }

    Class c = object_getClass(dev); static IMP ls, rp, cp;
    SEL s = @selector(newLibraryWithSource:options:error:); Method m = class_getInstanceMethod(c, s); ls = method_getImplementation(m);
    class_replaceMethod(c, s, imp_implementationWithBlock(^id(id d, NSString *src, MTLCompileOptions *o, NSError **err) {
        ShaderKey k = shader_key(src, o); const ShaderRecord *r = shaders_find(k);
        if (r) {
            dispatch_data_t data = dispatch_data_create(r + 1, r->size, dispatch_get_global_queue(0, 0), ^{});
            id lib = [d newLibraryWithData:data error:NULL]; dispatch_release(data);
            if (lib) { shaders.hits++; return lib; }
        }
        shaders.misses++; double t1 = CACurrentMediaTime();
        id lib = ((id(*)(id, SEL, id, id, NSError **))ls)(d, s, src, o, err);
        shaders_slow("shader library", t1, "not in libraries.bin");
        if (lib && shaders.libs && !r) shaders_save_library(k, lib);
        return lib;
    }), method_getTypeEncoding(m));

    SEL p = @selector(newRenderPipelineStateWithDescriptor:error:); Method pm = class_getInstanceMethod(c, p); rp = method_getImplementation(pm);
    class_replaceMethod(c, p, imp_implementationWithBlock(^id(id d, MTLRenderPipelineDescriptor *x, NSError **err) {
        if (!pipe_is_archivable_render(x)) {
            shaders.pipe_bypass++;
            x.binaryArchives = nil;
            return ((id(*)(id, SEL, id, NSError **))rp)(d, p, x, err);
        }
        if (shaders.archives) x.binaryArchives = shaders.archives;
        if (shaders.record || shaders.learn) {
            id ok = [d newRenderPipelineStateWithDescriptor:x options:MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL error:NULL];
            if (ok) { shaders.pipe_hits++; return ok; }
            if (shaders.legacy_archives) {
                x.binaryArchives = shaders.legacy_archives;
                ok = [d newRenderPipelineStateWithDescriptor:x options:MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL error:NULL];
                if (ok) {
                    shaders.pipe_hits++;
                    MTLRenderPipelineDescriptor *y = [x copy]; y.binaryArchives = nil;
                    shaders_learn_enqueue(y);
                    return ok;
                }
            }
            shaders.pipe_misses++;
            MTLRenderPipelineDescriptor *y = [x copy]; y.binaryArchives = nil;
            shaders_learn_enqueue(y);
            x.binaryArchives = nil;
        }
        double t1 = CACurrentMediaTime();
        id r = ((id(*)(id, SEL, id, NSError **))rp)(d, p, x, err);
        shaders_slow("render pipeline", t1, x.label.UTF8String ?: "");
        return r;
    }), method_getTypeEncoding(pm));

    SEL q = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:); Method qm = class_getInstanceMethod(c, q); cp = method_getImplementation(qm);
    class_replaceMethod(c, q, imp_implementationWithBlock(^id(id d, MTLComputePipelineDescriptor *x, NSUInteger o, void *r, NSError **err) {
        if (shaders.archives) x.binaryArchives = shaders.archives;
        if ((shaders.record || shaders.learn) && x && x.computeFunction && !r && !(o & MTLPipelineOptionFailOnBinaryArchiveMiss)) {
            id ok = ((id(*)(id, SEL, id, NSUInteger, void *, NSError **))cp)(d, q, x, o | MTLPipelineOptionFailOnBinaryArchiveMiss, NULL, NULL);
            if (ok) { shaders.compute_hits++; return ok; }
            shaders.compute_misses++;
            MTLComputePipelineDescriptor *y = [x copy]; y.binaryArchives = nil;
            shaders_learn_compute_enqueue(y);
            x.binaryArchives = nil;
        }
        double t1 = CACurrentMediaTime();
        id k = ((id(*)(id, SEL, id, NSUInteger, void *, NSError **))cp)(d, q, x, o, r, err);
        shaders_slow("compute pipeline", t1, x.label.UTF8String ?: "");
        return k;
    }), method_getTypeEncoding(qm));

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        box_on_exit(^{
            if (shaders.queue) dispatch_sync(shaders.queue, ^{ @autoreleasepool { shaders_commit_pending_locked(); } });
            fprintf(stderr, "macplayer: shaders ready %d, compiled %d; pipelines found %d, made %d, bypass %d; compute found %d, made %d; packed %d into %d buckets (refused %d)\n",
                    shaders.hits, shaders.misses, shaders.pipe_hits, shaders.pipe_misses, shaders.pipe_bypass,
                    shaders.compute_hits, shaders.compute_misses,
                    shaders.learnt_n, shaders.bucket_idx, shaders.learn_refused);
        });
    });
}
