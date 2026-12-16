// mtlharness <extract dir>: rebuild every Metal program extracted from converted Shader assets the way the
// official player does, and check its bindings against the serialized parameters.
//   payload header as CreateMetalShaderShaderLab 0xc31434 reads it (magic 0xf00dcafe, name and source offsets,
//   flags at +0x24); library from source with fastMathEnabled = !(flags & 0x80) and preserveInvariance
//   (CreateMTLLibraryFromSource 0xc2ff54/0xc2ff60); function constant 1 = output remap (identity 0x76543210);
//   vertex attributes matched to channels by index (CreateRenderPipeline 0xc33120).
// Then every active argument of the pipeline reflection must be a slot the parameters declare.
// clang -fobjc-arc -framework Metal -framework Foundation native/shaders/mtlharness.m -o build/macshaders/mtlharness
#import <Metal/Metal.h>
#import <Foundation/Foundation.h>

static id<MTLDevice> dev;
static NSMutableDictionary *libs;   // payload id -> library or error string

static NSString *payloadSource(NSData *d, uint32_t *flags, NSString **name) {
    const uint8_t *p = d.bytes; uint32_t magic, noff, ver, soff;
    if (d.length < 48) return nil;
    memcpy(&magic, p, 4); memcpy(&noff, p + 4, 4); memcpy(&ver, p + 8, 4); memcpy(&soff, p + 12, 4); memcpy(flags, p + 0x24, 4);
    if (magic != 0xf00dcafe || ver != 7 || noff >= soff || soff >= d.length) return nil;
    *name = [NSString stringWithUTF8String:(const char *)p + noff];
    size_t n = d.length - soff; while (n && p[soff + n - 1] == 0) n--;
    return [[NSString alloc] initWithBytes:p + soff length:n encoding:NSUTF8StringEncoding];
}

static id library(NSString *dir, NSString *pid, uint32_t *flags, NSString **fname) {
    NSData *d = [NSData dataWithContentsOfFile:[NSString stringWithFormat:@"%@/payload/%@", dir, pid]];
    NSString *src = payloadSource(d, flags, fname);
    if (!src) return @"bad payload header";
    id have = libs[pid]; if (have) return have;
    if (*flags & 0x100) return @"binary payload not handled";
    MTLCompileOptions *o = [MTLCompileOptions new];
    o.mathMode = (*flags & 0x80) ? MTLMathModeSafe : MTLMathModeFast;   // setFastMathEnabled: in the player o.preserveInvariance = YES;
    NSError *e = nil; id<MTLLibrary> l = [dev newLibraryWithSource:src options:o error:&e];
    id r = l ? (id)l : (id)[NSString stringWithFormat:@"compile: %@", [e.localizedDescription substringToIndex:MIN(400u, e.localizedDescription.length)]];
    libs[pid] = r; return r;
}

static id<MTLFunction> function(id<MTLLibrary> l, NSString *name, NSString **why) {
    MTLFunctionConstantValues *cv = [MTLFunctionConstantValues new];
    uint32_t remap = 0x76543210; [cv setConstantValue:&remap type:MTLDataTypeUInt atIndex:1];
    NSError *e = nil; id<MTLFunction> f = [l newFunctionWithName:name constantValues:cv error:&e];
    if (!f) *why = [NSString stringWithFormat:@"function: %@", e.localizedDescription];
    return f;
}

static NSString *check(NSArray<id<MTLBinding>> *bindings, NSDictionary *ex, const char *stage) {
    NSSet *bufs = [NSSet setWithArray:ex[@"buffers"]], *samps = [NSSet setWithArray:[ex[@"samplers"] arrayByAddingObjectsFromArray:ex[@"inline"]]];
    NSDictionary *tex = ex[@"textures"];
    for (id<MTLBinding> b in bindings) {
        if (!b.used || [b.name hasPrefix:@"vertexBuffer."]) continue;   // the harness's own vertex stream
        NSNumber *i = @(b.index);
        switch (b.type) {
        case MTLBindingTypeBuffer: if (![bufs containsObject:i]) return [NSString stringWithFormat:@"%s buffer %@ (%@) not declared", stage, i, b.name]; break;
        case MTLBindingTypeTexture: if (!tex[i.stringValue]) return [NSString stringWithFormat:@"%s texture %@ (%@) not declared", stage, i, b.name]; break;
        case MTLBindingTypeSampler: if (![samps containsObject:i]) return [NSString stringWithFormat:@"%s sampler %@ (%@) not declared", stage, i, b.name]; break;
        default: break;
        }
    }
    return nil;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: mtlharness <extract dir> [limit]\n"); return 2; }
        NSString *dir = @(argv[1]); dev = MTLCreateSystemDefaultDevice(); libs = [NSMutableDictionary new];
        NSDictionary *m = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[dir stringByAppendingString:@"/manifest.json"]] options:0 error:nil];
        NSArray *items = m[@"items"]; long limit = argc > 2 ? atol(argv[2]) : (long)items.count;
        NSMutableDictionary *count = [NSMutableDictionary new], *why = [NSMutableDictionary new];
        NSMutableArray *rows = [NSMutableArray new];
        void (^bump)(NSString *) = ^(NSString *k) { count[k] = @([count[k] intValue] + 1); };
        for (long n = 0; n < MIN(limit, (long)items.count); n++) @autoreleasepool {
            NSDictionary *it = items[n];
            if (it[@"compute"]) {
                NSDictionary *c = it[@"compute"]; NSString *fail = nil;
                NSData *d = [NSData dataWithContentsOfFile:[NSString stringWithFormat:@"%@/payload/%@", dir, c[@"payload"]]];
                const uint8_t *p = d.bytes; uint32_t magic, ver, soff; uint16_t tg[4];
                memcpy(&magic, p, 4); memcpy(&ver, p + 4, 4); memcpy(&soff, p + 8, 4); memcpy(tg, p + 12, 8);
                if (magic != 0xdeadcafe || ver != 2) fail = @"bad compute header";
                else if (tg[0] != [c[@"threads"][0] intValue] || tg[1] != [c[@"threads"][1] intValue] || tg[2] != [c[@"threads"][2] intValue]) fail = @"thread group size";
                id<MTLComputePipelineState> cp = nil;
                if (!fail) {
                    size_t len = d.length - soff; while (len && p[soff + len - 1] == 0) len--;
                    NSString *src = [[NSString alloc] initWithBytes:p + soff length:len encoding:NSUTF8StringEncoding];
                    MTLCompileOptions *o = [MTLCompileOptions new]; o.mathMode = (tg[3] & 4) ? MTLMathModeSafe : MTLMathModeFast; o.preserveInvariance = YES;
                    NSError *e = nil; id<MTLLibrary> l = [dev newLibraryWithSource:src options:o error:&e];
                    if (!l) fail = [NSString stringWithFormat:@"compile: %@", [e.localizedDescription substringToIndex:MIN(300u, e.localizedDescription.length)]];
                    else {
                        id<MTLFunction> f = [l newFunctionWithName:@"computeMain"];
                        MTLComputePipelineDescriptor *cd = [MTLComputePipelineDescriptor new]; cd.computeFunction = f;
                        MTLAutoreleasedComputePipelineReflection r = nil;
                        cp = f ? [dev newComputePipelineStateWithDescriptor:cd options:MTLPipelineOptionBindingInfo reflection:&r error:&e] : nil;
                        if (!cp) fail = f ? [NSString stringWithFormat:@"pipeline: %@", e.localizedDescription] : @"no computeMain";
                        else if (cp.maxTotalThreadsPerThreadgroup < (NSUInteger)tg[0] * tg[1] * tg[2]) fail = @"thread group too large";
                        else fail = check(r.bindings, c[@"expect"], "cs");
                    }
                }
                NSString *k = fail ? @"compute FAIL" : @"compute ok"; bump(k);
                if (fail) { why[fail] = @([why[fail] intValue] + 1); [rows addObject:[NSString stringWithFormat:@"%@\t%@", it[@"shader"], fail]]; }
                continue;
            }
            NSDictionary *vs = it[@"vs"], *fs = it[@"fs"] == [NSNull null] ? nil : it[@"fs"];
            BOOL used = [it[@"used"] boolValue]; NSString *kind = fs ? @"pair" : @"vertex";
            NSString *fail = nil; uint32_t vflags = 0, fflags = 0; NSString *vname, *fname;
            id vl = library(dir, vs[@"payload"], &vflags, &vname), fl = fs ? library(dir, fs[@"payload"], &fflags, &fname) : nil;
            if ([vl isKindOfClass:NSString.class]) fail = [@"vs " stringByAppendingString:vl];
            else if ([fl isKindOfClass:NSString.class]) fail = [@"fs " stringByAppendingString:fl];
            id<MTLFunction> vf = nil, ff = nil;
            if (!fail) vf = function(vl, vname, &fail);
            if (!fail && fs) ff = function(fl, fname, &fail);
            if (!fail) {
                MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
                d.vertexFunction = vf; d.fragmentFunction = ff;
                if (!fs) { static id<MTLFunction> nop; if (!nop) nop = [[dev newLibraryWithSource:@"fragment void nop() {}" options:nil error:nil] newFunctionWithName:@"nop"]; d.fragmentFunction = nop; }
                MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
                NSMutableSet *chan = [NSMutableSet new];
                for (NSArray *c in vs[@"channels"]) [chan addObject:@([c[1] intValue] - 13)];
                for (MTLVertexAttribute *a in vf.vertexAttributes) {
                    if (!a.active) continue;
                    if (![chan containsObject:@(a.attributeIndex)]) { fail = [NSString stringWithFormat:@"attribute %lu has no channel", a.attributeIndex]; break; }
                    BOOL isint = a.attributeType == MTLDataTypeUInt4 || a.attributeType == MTLDataTypeInt4;
                    vd.attributes[a.attributeIndex].format = a.attributeType == MTLDataTypeInt4 ? MTLVertexFormatInt4 : isint ? MTLVertexFormatUInt4 : MTLVertexFormatFloat4;
                    vd.attributes[a.attributeIndex].bufferIndex = 30; vd.attributes[a.attributeIndex].offset = 16 * a.attributeIndex;
                }
                vd.layouts[30].stride = 16 * 32; d.vertexDescriptor = vd;
                if (fs) {
                    NSString *src = [[NSString alloc] initWithData:[NSData dataWithContentsOfFile:[NSString stringWithFormat:@"%@/payload/%@", dir, fs[@"payload"]]] encoding:NSISOLatin1StringEncoding];
                    for (int c = 0; c < 8; c++) {
                        NSRange r = [src rangeOfString:[NSString stringWithFormat:@"c%d [[color(rp_output_remap_%d)]]", c, c]];
                        if (r.location == NSNotFound) continue;
                        NSString *ty = [src substringWithRange:NSMakeRange(r.location - 7, 7)];
                        d.colorAttachments[c].pixelFormat = [ty containsString:@"uint4"] ? MTLPixelFormatRGBA32Uint : [ty containsString:@"int4"] ? MTLPixelFormatRGBA32Sint : MTLPixelFormatRGBA16Float;
                    }
                    if ([src containsString:@"[[depth("]) d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
                }
                MTLAutoreleasedRenderPipelineReflection refl = nil; NSError *e = nil;
                if (!fail) {
                    id<MTLRenderPipelineState> ps = [dev newRenderPipelineStateWithDescriptor:d options:MTLPipelineOptionBindingInfo reflection:&refl error:&e];
                    if (!ps) fail = [NSString stringWithFormat:@"pipeline: %@", e.localizedDescription];
                    else fail = check(refl.vertexBindings, vs[@"expect"], "vs") ?: (fs ? check(refl.fragmentBindings, fs[@"expect"], "fs") : nil);
                }
            }
            NSString *k = [NSString stringWithFormat:@"%@ %@%@", kind, fail ? @"FAIL" : @"ok", used ? @" (used)" : @""];
            bump(k);
            if (fail) { NSString *w = [fail substringToIndex:MIN(140u, fail.length)]; why[w] = @([why[w] intValue] + 1);
                [rows addObject:[NSString stringWithFormat:@"%@\t%@\t%@\t%@", it[@"shader"], it[@"passno"], vs[@"payload"], fail]]; }
        }
        printf("%s\n", [[count description] UTF8String]);
        NSArray *top = [why keysSortedByValueUsingComparator:^(id a, id b) { return [b compare:a]; }];
        for (NSUInteger i = 0; i < MIN(15u, top.count); i++) printf("%6d  %s\n", [why[top[i]] intValue], [top[i] UTF8String]);
        [[rows componentsJoinedByString:@"\n"] writeToFile:[dir stringByAppendingString:@"/failures.tsv"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [[NSJSONSerialization dataWithJSONObject:count options:0 error:nil] writeToFile:[dir stringByAppendingString:@"/harness.json"] atomically:YES];
    }
    return 0;
}
