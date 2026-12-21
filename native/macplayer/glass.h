// Presentation. Draws into 4 own private textures on CADisplayLink ticks, then copies to the layer's real
// CAMetalDrawable once the GPU finishes.
// Uses a 1-triangle fullscreen render pass by default so CAMetalLayer keeps framebufferOnly = YES (preserving
// Apple Silicon lossless framebuffer compression & direct display scanout). MAC_GLASS_BLIT=1 restores the blit path.
// MAC_NOGLASS=1 restores the player's own display link.
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#define GLASS_N 4
static struct {
    CAMetalLayer *layer; id link; CADisplayLink *clock; BOOL paused;
    id<MTLCommandQueue> queue; dispatch_queue_t out;
    id<MTLTexture> tex[GLASS_N]; _Atomic int busy[GLASS_N];
    _Atomic int starved, missing, frames; BOOL link_hooked, use_blit;
    _Atomic int inflight, held; int cap;
    id<MTLRenderPipelineState> copy_pso; MTLPixelFormat copy_fmt;
} glass;

@interface GlassDrawable:NSObject <CAMetalDrawable>
@property(retain) id<MTLTexture> texture; @property(assign) CAMetalLayer *layer; @property(nonatomic) CFTimeInterval presentedTime; @property(nonatomic) NSUInteger drawableID;
@property int slot; @property BOOL sent, counted; @property double target; @property(retain) NSMutableArray *handlers;
@end
@implementation GlassDrawable
-(void)present{} -(void)presentAtTime:(CFTimeInterval)t{} -(void)presentAfterMinimumDuration:(CFTimeInterval)t{}
-(void)addPresentedHandler:(MTLDrawablePresentedHandler)h{ @synchronized(self){ if(!self.handlers) self.handlers=[NSMutableArray array]; [self.handlers addObject:[[h copy] autorelease]]; } }
-(void)dealloc{ if(!self.sent){ glass.busy[self.slot]=0; if(self.counted) glass.inflight--; } self.texture=nil; self.handlers=nil; [super dealloc]; }
@end
@interface GlassUpdate:NSObject @property(retain) id drawable; @property CFTimeInterval targetTimestamp, targetPresentationTimestamp; @end
@implementation GlassUpdate -(void)dealloc{ self.drawable=nil; [super dealloc]; } @end

static id<MTLRenderPipelineState> glass_copy_pso(id<MTLDevice> dev, MTLPixelFormat fmt) {
    if (glass.copy_pso && glass.copy_fmt == fmt) return glass.copy_pso;
    static NSString *src =
        @"#include <metal_stdlib>\nusing namespace metal;\n"
         "struct V { float4 p [[position]]; float2 uv; };\n"
         "vertex V gv(uint id [[vertex_id]]) { float2 u = float2((id << 1) & 2, id & 2); return { float4(u * float2(2,-2) + float2(-1,1), 0, 1), u }; }\n"
         "fragment float4 gf(V v [[stage_in]], texture2d<float> t [[texture(0)]]) {\n"
         "  constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);\n"
         "  return t.sample(s, v.uv);\n"
         "}\n";
    NSError *e = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&e];
    if (!lib) return nil;
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor new] autorelease];
    d.vertexFunction = [[lib newFunctionWithName:@"gv"] autorelease];
    d.fragmentFunction = [[lib newFunctionWithName:@"gf"] autorelease];
    d.colorAttachments[0].pixelFormat = fmt;
    id<MTLRenderPipelineState> pso = [dev newRenderPipelineStateWithDescriptor:d error:&e];
    [lib release];
    if (pso) { [glass.copy_pso release]; glass.copy_pso = pso; glass.copy_fmt = fmt; }
    return pso;
}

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
    if(glass.use_blit && l.framebufferOnly) l.framebufferOnly=NO;
    GlassDrawable *r=[[GlassDrawable new] autorelease]; r.texture=t; r.layer=l; r.slot=k; r.drawableID=++n; return r;
}

static void glass_send(id<MTLCommandBuffer> b,GlassDrawable *d){
    d.sent=YES; [d retain];
    [b addCompletedHandler:^(id<MTLCommandBuffer> c){ if(d.counted) glass.inflight--; dispatch_async(glass.out,^{ @autoreleasepool{
        int s=d.slot; id<CAMetalDrawable> r=c.status==MTLCommandBufferStatusCompleted?[d.layer nextDrawable]:nil;
        id<MTLTexture> a=d.texture,z=r.texture;
        if(!r||a.pixelFormat!=z.pixelFormat){ glass.missing++; glass.busy[s]=0; [d release]; return; }
        id<MTLCommandBuffer> x=[glass.queue commandBuffer];
        id<MTLRenderPipelineState> pso = glass.use_blit ? nil : glass_copy_pso(z.device, z.pixelFormat);
        if (pso) {
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = z;
            rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc = [x renderCommandEncoderWithDescriptor:rp];
            [enc setRenderPipelineState:pso];
            [enc setFragmentTexture:a atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [enc endEncoding];
        } else {
            if (d.layer.framebufferOnly) d.layer.framebufferOnly = NO;
            id<MTLBlitCommandEncoder> e=[x blitCommandEncoder];
            [e copyFromTexture:a sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(MIN(a.width,z.width),MIN(a.height,z.height),1)
                     toTexture:z destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
            [e endEncoding];
        }
        [x addCompletedHandler:^(id<MTLCommandBuffer> y){ (void)y; glass.busy[s]=0; }];
        NSArray *hs; @synchronized(d){ hs=[d.handlers copy]; }
        [r addPresentedHandler:^(id<MTLDrawable> p){ d.presentedTime=p.presentedTime; for(MTLDrawablePresentedHandler h in hs) h(d); [hs release]; [d release]; }];
        [x presentDrawable:r atTime:d.target]; [x commit]; glass.frames++;
    } }); }];
}

static void glass_tick(double now,double next){ @autoreleasepool{
    if(glass.paused||!glass.link) return;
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
    static BOOL lab; lab=NSClassFromString(@"DriveDrawable")!=nil && !getenv("DRIVE_REAL");
    if(getenv("MAC_NOGLASS")||(lab&&!getenv("DRIVE_NOLINK"))) return;
    glass.queue=[sample.device newCommandQueue]; glass.link_hooked=YES;
    glass.use_blit = getenv("MAC_GLASS_BLIT") != NULL;
    { const char *k=getenv("MAC_GLASS_CAP"); glass.cap=k?atoi(k):0; }
    glass.out=dispatch_queue_create("glass",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));
    Class c=CAMetalDisplayLink.class; SEL s=@selector(initWithMetalLayer:); static IMP init; init=method_getImplementation(class_getInstanceMethod(c,s));
    class_replaceMethod(c,s,imp_implementationWithBlock(^id(id x,CAMetalLayer *l){ glass.layer=[l retain];
        return glass.link=((id(*)(id,SEL,id))init)(x,s,[CAMetalLayer layer]); }),"@@:@");
    class_replaceMethod(c,@selector(addToRunLoop:forMode:),imp_implementationWithBlock(^(id x,NSRunLoop *r,NSString *m){
        if(glass.clock) return;
        if(lab){
            glass_epoch=CACurrentMediaTime(); CFRunLoopTimerRef t=CFRunLoopTimerCreate(NULL,CFAbsoluteTimeGetCurrent()+1/60.,1/60.,0,0,glass_timer,NULL);
            CFRunLoopAddTimer(r.getCFRunLoop,t,(CFStringRef)m); glass.clock=(id)@"timer"; [glass.clock retain];
        } else {
            id v=[(CAMetalDisplayLink *)x delegate]; static GlassClock *k; k=[GlassClock new];
            NSScreen *z=[v respondsToSelector:@selector(window)]?[[v window] screen]:nil;
            glass.clock=[(z?:NSScreen.mainScreen) displayLinkWithTarget:k selector:@selector(tick:)];
            glass.clock.preferredFrameRateRange=((CAMetalDisplayLink *)x).preferredFrameRateRange;
            [glass.clock retain]; [glass.clock addToRunLoop:r forMode:m];
        }
        fprintf(stderr,"macplayer: frames drawn into %d textures of their own (%s, framebufferOnly=%d)\n",
                GLASS_N, glass.use_blit ? "blit" : "render-pass", !glass.use_blit);
    }),"v@:@@");
    SEL q=@selector(setPreferredFrameRateRange:); Method qm=class_getInstanceMethod(c,q); static IMP range; range=method_getImplementation(qm);
    class_replaceMethod(c,q,imp_implementationWithBlock(^(id x,CAFrameRateRange f){ ((void(*)(id,SEL,CAFrameRateRange))range)(x,q,f);
        if([glass.clock isKindOfClass:CADisplayLink.class]) glass.clock.preferredFrameRateRange=f; }),method_getTypeEncoding(qm));
    class_replaceMethod(c,@selector(setPaused:),imp_implementationWithBlock(^(id x,BOOL p){ glass.paused=p; }),"v@:c");
    class_replaceMethod(c,@selector(isPaused),imp_implementationWithBlock(^BOOL(id x){ return glass.paused; }),"c@:");
    class_replaceMethod(c,@selector(invalidate),imp_implementationWithBlock(^(id x){ if(glass.link==x) glass.link=nil; if([glass.clock respondsToSelector:@selector(invalidate)]) [glass.clock invalidate]; [glass.clock release]; glass.clock=nil; }),"v@:");
    Class b=object_getClass(sample); SEL p=@selector(presentDrawable:); Method m=class_getInstanceMethod(b,p); static IMP present; present=method_getImplementation(m);
    class_replaceMethod(b,p,imp_implementationWithBlock(^(id x,id d){ if([d isKindOfClass:GlassDrawable.class]) glass_send(x,d); else ((void(*)(id,SEL,id))present)(x,p,d); }),method_getTypeEncoding(m));
    box_on_exit(^{ fprintf(stderr,"macplayer: glass frames %d, refreshes without a free texture %d, frames without a drawable %d, refreshes let pass at %d in flight %d\n",glass.frames,glass.starved,glass.missing,glass.cap,glass.held); });
}
