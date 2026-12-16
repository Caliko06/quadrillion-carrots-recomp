/* DXMT v0.81 resolves `macdrv_functions` with dlsym(RTLD_DEFAULT). Stock Wine 11.10
 * winemac.so does not export it, but has WineContentView -newMetalViewWithDevice:.
 * Inserted with DYLD_INSERT_LIBRARIES, this provides the table on top of the ObjC classes. */
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <AudioToolbox/AudioToolbox.h>
#import <mach-o/dyld.h>
#import <mach-o/nlist.h>
#import <objc/runtime.h>
struct win_data { void *hwnd, *cocoa_window, *cocoa_view, *client_cocoa_view; };
static void on_main(dispatch_block_t b) {
    if ([NSThread isMainThread]) b(); else dispatch_sync(dispatch_get_main_queue(), b);
}
static NSWindow *find_window(void *hwnd) {
    __block NSWindow *found = nil;
    on_main(^{
        for (NSWindow *w in [NSApp windows]) {
            if (![w respondsToSelector:@selector(hwnd)]) continue;
            void *h = ((void *(*)(id, SEL))[w methodForSelector:@selector(hwnd)])(w, @selector(hwnd));
            fprintf(stderr, "[shim] window %s hwnd=%p want=%p\n", object_getClassName(w), h, hwnd);
            if (h == hwnd) { found = w; break; }
        }
    });
    return found;
}
static struct win_data *get_win_data(void *hwnd) {
    struct win_data *d = calloc(1, sizeof *d);
    d->hwnd = hwnd;
    for (int i = 0; i < 100; i++) {
        NSWindow *w = find_window(hwnd);
        if (w) {
            __block NSView *v = nil;
            on_main(^{ v = [w contentView]; });
            d->cocoa_window = w; d->cocoa_view = v; d->client_cocoa_view = v;
            break;
        }
        usleep(50000);
    }
    fprintf(stderr, "[shim] get_win_data %p -> window %p view %p\n", hwnd, d->cocoa_window, d->client_cocoa_view);
    return d;
}
static void release_win_data(struct win_data *d) { free(d); }
static void *cocoa_window(void *hwnd, int req) { return find_window(hwnd); }
static void *create_device(void) { return MTLCreateSystemDefaultDevice(); }
static void release_device(void *d) { [(id)d release]; }
static void *create_view(void *v, void *dev) {
    if (!v) return NULL;
    __block id mv = nil;
    on_main(^{
        SEL s = NSSelectorFromString(@"newMetalViewWithDevice:");
        if ([(id)v respondsToSelector:s])
            mv = ((id (*)(id, SEL, id))[(id)v methodForSelector:s])((id)v, s, (id)dev);
        fprintf(stderr, "[shim] view %s -> metal view %p\n", object_getClassName((id)v), mv);
    });
    return mv;
}
static void *get_layer(void *mv) {
    __block void *l = NULL;
    on_main(^{ l = [(NSView *)mv layer]; });
    return l;
}
static void release_view(void *mv) {
    on_main(^{ [(NSView *)mv removeFromSuperview]; [(id)mv release]; });
}
static void init_displays(int force) {}
__attribute__((visibility("default"))) void *macdrv_functions[] = {
    init_displays, get_win_data, release_win_data, cocoa_window, create_device,
    release_device, create_view, get_layer, release_view, on_main,
};

/* CARROTS_MUTE=1 (dev launcher and tests): the game's whole audio path runs, at volume 0. */
static OSStatus muted_start(AudioUnit u) {
    if (getenv("CARROTS_MUTE")) {
        OSStatus e = AudioUnitSetParameter(u, kHALOutputParam_Volume, kAudioUnitScope_Global, 0, 0, 0);
        fprintf(stderr, "[shim] audio unit %p start, muted=%d\n", u, e == noErr);
        if (e != noErr) return e; /* never play audibly when asked to be silent */
    } else fprintf(stderr, "[shim] audio unit %p start\n", u);
    return AudioOutputUnitStart(u);
}
static OSStatus muted_set(AudioUnit u, AudioUnitParameterID p, AudioUnitScope s, AudioUnitElement el,
                          AudioUnitParameterValue v, UInt32 f) {
    return AudioUnitSetParameter(u, p, s, el, p == kHALOutputParam_Volume && getenv("CARROTS_MUTE") ? 0 : v, f);
}
/* DXMT marks every typeless D3D texture MTLTextureUsagePixelFormatView (only Metal's validation layer needs it
 * for same-size formats). On Apple GPUs that flag turns off lossless compression, and Unity allocates its render
 * targets typeless: on an M4 a 4K full-screen pass costs 0.65 ms with the flag and 0.16 ms without it
 * (armhost/perf/tilebench.m). Views of another format still read back identical (armhost/perf/viewtest.m).
 * Depth and R32F (the depth copy) keep the flag: with every target compressed, SSAO went from 7.4 to 10.5 ms. */
static void compress_targets(id<MTLDevice> dev) {
    static dispatch_once_t once;
    if (!dev) return;
    dispatch_once(&once, ^{
        static id (*real)(id, SEL, MTLTextureDescriptor *);
        SEL sel = @selector(newTextureWithDescriptor:);
        Class c = object_getClass(dev);
        Method m = class_getInstanceMethod(c, sel);
        real = (void *)method_getImplementation(m);
        class_replaceMethod(c, sel, imp_implementationWithBlock(^id(id d, MTLTextureDescriptor *t) {
            BOOL scattered = t.pixelFormat == MTLPixelFormatR32Uint || t.pixelFormat == MTLPixelFormatR32Float ||
                             t.pixelFormat >= MTLPixelFormatDepth16Unorm;
            if ((t.usage & MTLTextureUsageRenderTarget) && !(t.usage & MTLTextureUsageShaderWrite) && !scattered)
                t.usage &= ~MTLTextureUsagePixelFormatView;
            return real(d, sel, t);
        }), method_getTypeEncoding(m));
    });
}
static NSArray<id<MTLDevice>> *copy_devices(void) {
    NSArray *all = MTLCopyAllDevices();
    compress_targets(all.firstObject);
    return all;
}
static id<MTLDevice> default_device(void) {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    compress_targets(d);
    return d;
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *mine, *theirs; }
interpose[] = { { (const void *)muted_start, (const void *)AudioOutputUnitStart },
                { (const void *)muted_set, (const void *)AudioUnitSetParameter },
                { (const void *)copy_devices, (const void *)MTLCopyAllDevices },
                { (const void *)default_device, (const void *)MTLCreateSystemDefaultDevice } };

/* In Retina mode Wine's -handleMouseMove: multiplies relative motion by 2 (its static retina_on).
 * Windows gives games motion that does not depend on pixel density, so the camera would turn twice
 * as fast. Halve what the driver reads; its own doubling restores 1x. */
static const uint8_t *wine_retina_on(void) {
    static const uint8_t *flag;
    for (uint32_t i = 0; !flag && i < _dyld_image_count(); i++) {
        if (!strstr(_dyld_get_image_name(i), "winemac.so")) continue;
        const struct mach_header_64 *h = (const void *)_dyld_get_image_header(i);
        const struct load_command *c = (const void *)(h + 1);
        const struct symtab_command *st = NULL;
        const struct segment_command_64 *le = NULL;
        for (uint32_t k = 0; k < h->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize)) {
            if (c->cmd == LC_SYMTAB) st = (const void *)c;
            if (c->cmd == LC_SEGMENT_64 && !strcmp(((const struct segment_command_64 *)c)->segname, SEG_LINKEDIT))
                le = (const void *)c;
        }
        if (!st || !le) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const char *base = (const char *)(le->vmaddr + slide - le->fileoff);
        const struct nlist_64 *sym = (const void *)(base + st->symoff);
        for (uint32_t n = 0; n < st->nsyms; n++)
            if ((sym[n].n_type & N_TYPE) == N_SECT && !strcmp(base + st->stroff + sym[n].n_un.n_strx, "_retina_on"))
                flag = (const uint8_t *)(sym[n].n_value + slide);
    }
    return flag;
}
static void unscale_delta(SEL sel) {
    Method m = class_getInstanceMethod([NSEvent class], sel);
    CGFloat (*real)(id, SEL) = (void *)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^CGFloat(NSEvent *e) {
        CGFloat v = real(e, sel);
        NSEventType t = e.type;
        if (t != NSEventTypeMouseMoved && t != NSEventTypeLeftMouseDragged &&
            t != NSEventTypeRightMouseDragged && t != NSEventTypeOtherMouseDragged) return v;
        const uint8_t *retina = wine_retina_on();
        return retina && *retina ? v / 2 : v;
    }));
}
__attribute__((constructor)) static void hook_mouse(void) {
    unscale_delta(@selector(deltaX));
    unscale_delta(@selector(deltaY));
}
