/* DXMT v0.81 resolves `macdrv_functions` with dlsym(RTLD_DEFAULT). Stock Wine 11.10
 * winemac.so does not export it, but has WineContentView -newMetalViewWithDevice:.
 * Inserted with DYLD_INSERT_LIBRARIES, this provides the table on top of the ObjC classes. */
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <AudioToolbox/AudioToolbox.h>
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
__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *mine, *theirs; }
interpose[] = { { (const void *)muted_start, (const void *)AudioOutputUnitStart },
                { (const void *)muted_set, (const void *)AudioUnitSetParameter } };
