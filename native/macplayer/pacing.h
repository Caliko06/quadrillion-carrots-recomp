// Latency. The display link asks for each frame two refreshes ahead of the glass. After any frame that misses its
// refresh the queue stays one frame fuller for good: every later frame waits a whole refresh (16.7 ms) ready but not shown,
// until something else breaks the rhythm (measured: 55% of play ran that way). When frames keep arriving
// late although the GPU finished them in time, one is not presented: the next takes its place on the glass, nothing is
// held, and the delay is gone.
#import <QuartzCore/QuartzCore.h>
// blackbox.h is included first by bootstrap.m
#define PACE_N 16
typedef struct {void *drawable; double start,target; int n;} PaceFrame;
static struct {
    PaceFrame ring[PACE_N]; os_unfair_lock lock; double period;
    int late,wait,backoff,dropped; double margin,spare;   // spare: smallest (target - GPU end) of the last frames
    int n,last_drop; double ends[PACE_N];
} pace={.lock=OS_UNFAIR_LOCK_INIT,.backoff=8,.margin=.005};
static int pace_off;
static void pace_begin(id<CAMetalDrawable> d,double start,double target,double period){
    os_unfair_lock_lock(&pace.lock);
    pace.n++; pace.period=period;
    pace.ring[pace.n%PACE_N]=(PaceFrame){d,start,target,pace.n};
    os_unfair_lock_unlock(&pace.lock);
}
static void pace_present(id<MTLCommandBuffer> b,id<CAMetalDrawable> d,void (^show)(void)){
    PaceFrame f={0}; BOOL drop=NO;
    os_unfair_lock_lock(&pace.lock);
    for(int i=0;i<PACE_N;i++) if(pace.ring[i].drawable==d && pace.ring[i].n>f.n) f=pace.ring[i];
    if(f.n){
        if(pace.wait>0) pace.wait--;
        // three late arrivals in a row, each with its picture done in time: the queue is stuck, not the GPU
        if(!pace_off && pace.late>=3 && !pace.wait && pace.period>0){
            drop=YES; pace.dropped++; pace.late=0;
            pace.backoff=f.n-pace.last_drop<120?MIN(pace.backoff*2,240):8;   // it did not last: try less often
            pace.last_drop=f.n; pace.wait=pace.backoff;
        }
    }
    os_unfair_lock_unlock(&pace.lock);
    if(drop){
        box_skipped(f.n);
        // Keep the drawable leased until the GPU finishes rendering into d.texture;
        // otherwise CAMetalLayer can recycle its IOSurface before b completes.
        id<CAMetalDrawable> held=[d retain];
        [b addCompletedHandler:^(id<MTLCommandBuffer> c){ (void)c; [held release]; }];
        return;
    }
    if(f.n){
        box_look(b,d,f.n);
        [b addCompletedHandler:^(id<MTLCommandBuffer> c){ os_unfair_lock_lock(&pace.lock); box_gpu(f.n,c.GPUStartTime,c.GPUEndTime); pace.ends[f.n%PACE_N]=c.GPUEndTime; os_unfair_lock_unlock(&pace.lock); }];
        [d addPresentedHandler:^(id<MTLDrawable> x){
            double t=x.presentedTime; if(t<=0) return; box_shown(f.n,t);
            os_unfair_lock_lock(&pace.lock);
            BOOL ready=pace.ends[f.n%PACE_N]>0 && pace.ends[f.n%PACE_N]<f.target-pace.margin;
            if(t-f.target>pace.period*.5 && ready) pace.late++; else pace.late=0;
            os_unfair_lock_unlock(&pace.lock);
        }];
    }
    show();
}
// Under glass (glass.h) the queue described above no longer exists: a frame dropped here is a finished picture never shown,
// the previous one stays a refresh longer (871 times in a 38-minute session on the M4). Then this only measures.
static void pacing_install(id<MTLCommandBuffer> sample,BOOL glass_on){
    pace_off=glass_on||getenv("MAC_NOPACE")!=NULL;
    Class v=NSClassFromString(@"PlayerWindowView"); SEL n=@selector(metalDisplayLink:needsUpdate:); Method m=class_getInstanceMethod(v,n);
    if(!m) return;
    static IMP update,present; update=method_getImplementation(m);
    class_replaceMethod(v,n,imp_implementationWithBlock(^(id self,CAMetalDisplayLink *l,CAMetalDisplayLinkUpdate *u){
        input_before_frame();
        double now=CACurrentMediaTime();
        pace_begin(u.drawable,now,u.targetPresentationTimestamp,u.targetPresentationTimestamp-u.targetTimestamp);
        int k=pace.n; box_begin(k,now,u.targetPresentationTimestamp,u.targetPresentationTimestamp-u.targetTimestamp);
        ((void(*)(id,SEL,id,id))update)(self,n,l,u);
        box_end(k);
    }),method_getTypeEncoding(m));
    Class c=object_getClass(sample); SEL p=@selector(presentDrawable:); Method pm=class_getInstanceMethod(c,p); present=method_getImplementation(pm);
    class_replaceMethod(c,p,imp_implementationWithBlock(^(id b,id d){ pace_present(b,d,^{((void(*)(id,SEL,id))present)(b,p,d);}); }),method_getTypeEncoding(pm));
    box_on_exit(^{fprintf(stderr,"macplayer: frames %d, skipped to empty the queue %d\n",pace.n,pace.dropped);});
}
