// Presentation. CAMetalLayer lends at most three drawables. The display link takes one each time it asks for a frame,
// two refreshes before the glass, and the drawable comes back only after the next frame reaches the glass: a frame holds it
// for three refreshes, so three drawables leave no slack. Main (~9 ms) and GPU (~13 ms) both fit in a refresh, yet any
// jitter makes the link skip a refresh for want of a drawable (measured on the Air, moving: 40 fps with 3 drawables,
// 59 fps with 4, same GPU work).
// Here the player draws into textures of its own, asked for at every refresh by a CADisplayLink, and the layer's
// drawable is taken only once the GPU has finished the picture, for one copy (~0.2 ms) and the present at the time the
// player was given. The real drawable is held from GPU end to the next frame on glass, not from the start of the frame.
// MAC_NOGLASS=1 restores the player's own display link.
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#define GLASS_N 4
static struct {
    CAMetalLayer *layer; id link; CADisplayLink *clock; BOOL paused;
    id<MTLCommandQueue> queue; dispatch_queue_t out;
    id<MTLTexture> tex[GLASS_N]; _Atomic int busy[GLASS_N];
    _Atomic int starved,missing,frames; BOOL link_hooked;
    _Atomic int inflight,held; int cap;   // frames given to the player and not yet finished by the GPU; ticks let pass at the cap
} glass;
@interface GlassDrawable:NSObject <CAMetalDrawable>
@property(retain) id<MTLTexture> texture; @property(assign) CAMetalLayer *layer; @property(nonatomic) CFTimeInterval presentedTime; @property(nonatomic) NSUInteger drawableID;
@property int slot; @property BOOL sent,counted; @property double target; @property(retain) NSMutableArray *handlers;
@end
@implementation GlassDrawable
-(void)present{} -(void)presentAtTime:(CFTimeInterval)t{} -(void)presentAfterMinimumDuration:(CFTimeInterval)t{}
-(void)addPresentedHandler:(MTLDrawablePresentedHandler)h{ @synchronized(self){ if(!self.handlers) self.handlers=[NSMutableArray array]; [self.handlers addObject:[[h copy] autorelease]]; } }
-(void)dealloc{ if(!self.sent){ glass.busy[self.slot]=0; if(self.counted) glass.inflight--; } self.texture=nil; self.handlers=nil; [super dealloc]; }
@end
@interface GlassUpdate:NSObject @property(retain) id drawable; @property CFTimeInterval targetTimestamp,targetPresentationTimestamp; @end
@implementation GlassUpdate -(void)dealloc{ self.drawable=nil; [super dealloc]; } @end
static GlassDrawable *glass_take(CAMetalLayer *l){
    static unsigned n; int k=-1;
    for(int i=0;i<GLASS_N;i++){ int no=0; if(atomic_compare_exchange_strong(&glass.busy[i],&no,1)){ k=i; break; } }
    if(k<0) return nil;
    CGSize z=l.drawableSize; id<MTLTexture> t=glass.tex[k];
    if(!t||t.width!=(NSUInteger)z.width||t.height!=(NSUInteger)z.height||t.pixelFormat!=l.pixelFormat){
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:l.pixelFormat width:MAX(1,z.width) height:MAX(1,z.height) mipmapped:NO];
        d.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead; d.storageMode=MTLStorageModePrivate;
        [t release]; glass.tex[k]=t=[l.device newTextureWithDescriptor:d];
    }
    if(l.framebufferOnly) l.framebufferOnly=NO;   // the layer's texture is the destination of a copy
    GlassDrawable *r=[[GlassDrawable new] autorelease]; r.texture=t; r.layer=l; r.slot=k; r.drawableID=++n; return r;
}
// The player's picture is finished: take the layer's drawable, copy, present at the time the player was given.
static void glass_send(id<MTLCommandBuffer> b,GlassDrawable *d){
    d.sent=YES; [d retain];
    [b addCompletedHandler:^(id<MTLCommandBuffer> c){ if(d.counted) glass.inflight--; dispatch_async(glass.out,^{ @autoreleasepool{
        int s=d.slot; id<CAMetalDrawable> r=c.status==MTLCommandBufferStatusCompleted?[d.layer nextDrawable]:nil;
        id<MTLTexture> a=d.texture,z=r.texture;
        if(!r||a.pixelFormat!=z.pixelFormat){ glass.missing++; glass.busy[s]=0; [d release]; return; }
        id<MTLCommandBuffer> x=[glass.queue commandBuffer]; id<MTLBlitCommandEncoder> e=[x blitCommandEncoder];
        [e copyFromTexture:a sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(MIN(a.width,z.width),MIN(a.height,z.height),1)
                 toTexture:z destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
        [e endEncoding];
        [x addCompletedHandler:^(id<MTLCommandBuffer> y){ (void)y; glass.busy[s]=0; }];
        NSArray *hs; @synchronized(d){ hs=[d.handlers copy]; }
        [r addPresentedHandler:^(id<MTLDrawable> p){ d.presentedTime=p.presentedTime; for(MTLDrawablePresentedHandler h in hs) h(d); [hs release]; [d release]; }];
        [x presentDrawable:r atTime:d.target]; [x commit]; glass.frames++;
    } }); }];
}
static void glass_tick(double now,double next){ @autoreleasepool{   // a refresh: now is its time, next the following one
    if(glass.paused||!glass.link) return;
    // MAC_GLASS_CAP=n (lab, off by default): no new frame while n are unfinished. Measured on the Air: GPU-bound
    // (2880x1620, 45 fps) latency p90 69.5 -> 47.4 ms for about 1 fps; near 60 it turns a frame's passing delay into a
    // missed refresh (2240x1260: 59.4 -> 55.4 fps), and engaged only below ~53 fps it fed on itself (1080p: 55.5 -> 40 fps).
    if(glass.cap && glass.inflight>=glass.cap){ glass.held++; return; }
    GlassDrawable *d=glass_take(glass.layer); if(!d){ glass.starved++; return; }
    d.counted=YES; glass.inflight++;
    double period=next-now; if(period<=0||period>.1) period=1/60.;
    GlassUpdate *u=[[GlassUpdate new] autorelease]; u.drawable=d; u.targetTimestamp=next; u.targetPresentationTimestamp=d.target=next+period;
    CAMetalDisplayLink *l=glass.link; [l.delegate metalDisplayLink:l needsUpdate:(id)u];
} }
@interface GlassClock:NSObject @end
@implementation GlassClock -(void)tick:(CADisplayLink *)c{ glass_tick(c.timestamp,c.targetTimestamp); } @end
static double glass_epoch;
static void glass_timer(CFRunLoopTimerRef t,void *x){ double v=glass_epoch+floor((CACurrentMediaTime()-glass_epoch)*60)/60; glass_tick(v,v+1/60.); }
static void glass_install(id<MTLCommandBuffer> sample){
    static BOOL lab; lab=NSClassFromString(@"DriveDrawable")!=nil && !getenv("DRIVE_REAL");   // drive.m: the lab's layer (DRIVE_REAL: the real one, as shipped)
    if(getenv("MAC_NOGLASS")||(lab&&!getenv("DRIVE_NOLINK"))) return;   // drive.m's own link stays in charge
    glass.queue=[sample.device newCommandQueue]; glass.link_hooked=YES;
    { const char *k=getenv("MAC_GLASS_CAP"); glass.cap=k?atoi(k):0; }
    glass.out=dispatch_queue_create("glass",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));
    Class c=CAMetalDisplayLink.class; SEL s=@selector(initWithMetalLayer:); static IMP init; init=method_getImplementation(class_getInstanceMethod(c,s));
    class_replaceMethod(c,s,imp_implementationWithBlock(^id(id x,CAMetalLayer *l){ glass.layer=[l retain];   // the link gets a layer of its own: a layer tied to a link throws on -nextDrawable
        return glass.link=((id(*)(id,SEL,id))init)(x,s,[CAMetalLayer layer]); }),"@@:@");
    class_replaceMethod(c,@selector(addToRunLoop:forMode:),imp_implementationWithBlock(^(id x,NSRunLoop *r,NSString *m){
        if(glass.clock) return;
        if(lab){   // the lab's Air session has no display that refreshes: a 60 Hz timer, as drive.m's own link
            glass_epoch=CACurrentMediaTime(); CFRunLoopTimerRef t=CFRunLoopTimerCreate(NULL,CFAbsoluteTimeGetCurrent()+1/60.,1/60.,0,0,glass_timer,NULL);
            CFRunLoopAddTimer(r.getCFRunLoop,t,(CFStringRef)m); glass.clock=(id)@"timer"; [glass.clock retain];
        } else {
            id v=[(CAMetalDisplayLink *)x delegate]; static GlassClock *k; k=[GlassClock new];   // the screen's link: ticks with no window in front too (tested)
            NSScreen *z=[v respondsToSelector:@selector(window)]?[[v window] screen]:nil;
            glass.clock=[(z?:NSScreen.mainScreen) displayLinkWithTarget:k selector:@selector(tick:)];
            glass.clock.preferredFrameRateRange=((CAMetalDisplayLink *)x).preferredFrameRateRange;   // what the player asked of its own link
            [glass.clock retain]; [glass.clock addToRunLoop:r forMode:m];
        }
        fprintf(stderr,"macplayer: frames drawn into %d textures of their own, the layer's drawable taken at the end\n",GLASS_N);
    }),"v@:@@");
    SEL q=@selector(setPreferredFrameRateRange:); Method qm=class_getInstanceMethod(c,q); static IMP range; range=method_getImplementation(qm);
    class_replaceMethod(c,q,imp_implementationWithBlock(^(id x,CAFrameRateRange f){ ((void(*)(id,SEL,CAFrameRateRange))range)(x,q,f);
        if([glass.clock isKindOfClass:CADisplayLink.class]) glass.clock.preferredFrameRateRange=f; }),method_getTypeEncoding(qm));
    class_replaceMethod(c,@selector(setPaused:),imp_implementationWithBlock(^(id x,BOOL p){ glass.paused=p; }),"v@:c");
    class_replaceMethod(c,@selector(isPaused),imp_implementationWithBlock(^BOOL(id x){ return glass.paused; }),"c@:");
    class_replaceMethod(c,@selector(invalidate),imp_implementationWithBlock(^(id x){ if(glass.link==x) glass.link=nil; if([glass.clock respondsToSelector:@selector(invalidate)]) [glass.clock invalidate]; [glass.clock release]; glass.clock=nil; }),"v@:");
    Class b=object_getClass(sample); SEL p=@selector(presentDrawable:); Method m=class_getInstanceMethod(b,p); static IMP present; present=method_getImplementation(m);
    class_replaceMethod(b,p,imp_implementationWithBlock(^(id x,id d){ if([d isKindOfClass:GlassDrawable.class]) glass_send(x,d); else ((void(*)(id,SEL,id))present)(x,p,d); }),method_getTypeEncoding(m));
    atexit_b(^{ fprintf(stderr,"macplayer: glass frames %d, refreshes without a free texture %d, frames without a drawable %d, refreshes let pass at %d in flight %d\n",glass.frames,glass.starved,glass.missing,glass.cap,glass.held); });
}
