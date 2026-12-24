// The owner's play session as an instrument: frames, inputs, what the engine did in answer, state changes, stalls and picture anomalies.
// Everything goes to one memory-mapped file, so it is already on disk (in the system's cache) when the process dies: a crash, a kill or
// a freeze loses nothing. No text, no locks and no allocation while playing. Read it with native/macplayer/session.py.
// MAC_BOX=<file> (launch.c: <root>/sessions/<date>/box.bin). Without it nothing is recorded.
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <stdatomic.h>
enum {BOX_FRAMES=1<<18,BOX_EVENTS=1<<16};
typedef struct {double start,target,shown; float main_ms,gpu_ms,gpu_end; uint32_t n,flags; int16_t dx,dy; float main_cpu; uint32_t pad[3];} BoxFrame;   // 64 bytes; gpu_end: ms after start; flags 1: not presented; main_cpu: ms the main thread ran (main_ms less its waits)
typedef struct {double t; uint32_t n; uint16_t kind,count; union {char text[48]; uint64_t at[6]; float f[12]; int32_t i[12];};} BoxEvent;   // 64 bytes
typedef struct {char magic[8]; uint32_t version,pid; double wall,uptime,period; _Atomic uint32_t frames,events; uint32_t clean,pad; double beat; uint64_t unity,game;} BoxHeader;
enum {BOX_KEY=1,BOX_BUTTON,BOX_WHEEL,BOX_FOCUS,BOX_ENGINE,BOX_STALL,BOX_STACK,BOX_FLICKER,BOX_SAVE,BOX_MEMORY,BOX_TEXT,BOX_GPU,BOX_CB};
static struct {BoxHeader *h; BoxFrame *f; BoxEvent *e; _Atomic double begun; _Atomic uint32_t now; _Atomic int busy,focus; double mx,my; thread_t main;} box;
_Static_assert(sizeof(BoxFrame)==64 && sizeof(BoxEvent)==64,"session.py reads this");
// Exit callbacks that still run when Unity quits via _exit() (bypassing atexit_b).
static void (^box_exit_fns[12])(void);
static _Atomic int box_exit_n, box_exited;
static void box_on_exit(void (^b)(void)){
    if(!b) return;
    int i=atomic_fetch_add(&box_exit_n,1);
    if(i<12) box_exit_fns[i]=[b copy];
}
static void box_run_exits(void){
    if(atomic_exchange(&box_exited,1)) return;
    int n=atomic_load(&box_exit_n); if(n>12) n=12;
    for(int i=0;i<n;i++) if(box_exit_fns[i]) box_exit_fns[i]();
    fflush(stderr); fflush(stdout);
}
static BoxEvent *box_event(int kind){
    if(!box.h) return NULL;
    BoxEvent *e=&box.e[atomic_fetch_add(&box.h->events,1)%BOX_EVENTS]; memset(e,0,sizeof *e);
    e->t=CACurrentMediaTime(); e->n=box.now; e->kind=kind; return e;
}
// Called by the game's side (bridge.c) for the engine calls that a working interaction ends in: name, and the argument that says what.
__attribute__((visibility("default"))) void box_engine(const char *name,float value){
    static __thread BoxEvent *last; if(!box.h) return;
    if(last && last->kind==BOX_ENGINE && last->n==box.now && !strncmp(last->text,name,43) && last->f[11]==value){ last->count++; return; }   // one line per frame and call
    BoxEvent *e=box_event(BOX_ENGINE); strlcpy(e->text,name,44); e->f[11]=value; e->count=1; last=e;
}
static BoxFrame *box_frame(int n){ return box.h?&box.f[n%BOX_FRAMES]:NULL; }
static uint64_t box_cpu_ns(void){ return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); }
static uint64_t box_cpu0;
static void box_begin(int n,double start,double target,double period){
    BoxFrame *f=box_frame(n); if(!f) return; memset(f,0,sizeof *f); box_cpu0=box_cpu_ns();
    f->n=n; f->start=start; f->target=target; f->dx=box.mx; f->dy=box.my; box.mx=box.my=0;
    box.h->period=period; box.h->beat=start; box.h->frames=n; box.now=n; box.begun=start; box.busy=1;
    static double second; static struct timespec saved; static NSString *world;
    if(start-second>1){ second=start; struct stat s;
        if(!world) world=[[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/OWN IT SOLUTIONS/Quadrillion Carrots/Game/World.bin"] retain];
        if(!stat(world.fileSystemRepresentation,&s) && (s.st_mtimespec.tv_sec!=saved.tv_sec||s.st_mtimespec.tv_nsec!=saved.tv_nsec)){
            if(saved.tv_sec){ BoxEvent *e=box_event(BOX_SAVE); e->i[0]=(int)s.st_size; } saved=s.st_mtimespec; }
        if(n%600<60){ task_vm_info_data_t v; mach_msg_type_number_t c=TASK_VM_INFO_COUNT; if(!task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&v,&c)){ BoxEvent *e=box_event(BOX_MEMORY); e->f[0]=v.phys_footprint/1e6; } } }
}
static void box_end(int n){ BoxFrame *f=box_frame(n); if(f){ f->main_ms=(CACurrentMediaTime()-f->start)*1e3; f->main_cpu=(box_cpu_ns()-box_cpu0)/1e6; } box.busy=0; }
static void box_gpu(int n,double a,double b){ BoxFrame *f=box_frame(n); if(f&&f->n==(uint32_t)n){ f->gpu_ms=(b-a)*1e3; f->gpu_end=(b-f->start)*1e3; } }
static void box_shown(int n,double t){ BoxFrame *f=box_frame(n); if(f&&f->n==(uint32_t)n) f->shown=t; }
static void box_skipped(int n){ BoxFrame *f=box_frame(n); if(f) f->flags|=1; }
// A frame that takes more than 30 ms on the main thread: where is it? One stack every 8 ms while it lasts, read from outside the thread.
// How busy the GPU really is, once a second, as the driver counts it (the whole GPU: other apps and the compositor too).
// A command buffer's GPUStart..GPUEnd is no measure of work: it spans waits and overlaps the next frame's buffers.
#include <IOKit/IOKitLib.h>
#include <libproc.h>
// The whole chip's energy by domain, as macOS's Energy Model counts it (IOReport, no privileges): f[7..9] GPU, CPU, DRAM watts.
typedef struct IOReportSubscriptionRef *IOReportSubscriptionRef;
extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef,CFStringRef,uint64_t,uint64_t,uint64_t);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *,CFMutableDictionaryRef,CFMutableDictionaryRef *,uint64_t,CFTypeRef);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef,CFMutableDictionaryRef,CFTypeRef);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef,CFDictionaryRef,CFTypeRef);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef,int32_t);
static void box_soc_power(float *w,double dt){
    static IOReportSubscriptionRef s; static CFMutableDictionaryRef sub; static CFDictionaryRef last;
    if(!s){ CFDictionaryRef ch=IOReportCopyChannelsInGroup(CFSTR("Energy Model"),NULL,0,0,0); if(!ch) return;
        CFMutableDictionaryRef m=CFDictionaryCreateMutableCopy(NULL,0,ch); CFRelease(ch); s=IOReportCreateSubscription(NULL,m,&sub,0,NULL); if(!s) return; }
    CFDictionaryRef now=IOReportCreateSamples(s,sub,NULL); if(!now) return;
    if(last && dt>0){ CFDictionaryRef d=IOReportCreateSamplesDelta(last,now,NULL); CFArrayRef a=d?CFDictionaryGetValue(d,CFSTR("IOReportChannels")):NULL;
        for(CFIndex i=0;a&&i<CFArrayGetCount(a);i++){ CFDictionaryRef e=CFArrayGetValueAtIndex(a,i); CFStringRef n=IOReportChannelGetChannelName(e); if(!n) continue;
            double v=(double)IOReportSimpleGetIntegerValue(e,0);
            if(CFEqual(n,CFSTR("GPU Energy"))) w[0]=v/1e9/dt; else if(CFEqual(n,CFSTR("CPU Energy"))) w[1]=v/1e3/dt; else if(CFEqual(n,CFSTR("DRAM"))) w[2]=v/1e3/dt; }
        if(d) CFRelease(d); }
    if(last) CFRelease(last); last=now;
}
static void box_gpu_load(void){
    static io_service_t g; if(!g) g=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOAccelerator")); if(!g) return;
    CFDictionaryRef d=IORegistryEntryCreateCFProperty(g,CFSTR("PerformanceStatistics"),kCFAllocatorDefault,0); if(!d) return;
    BoxEvent *e=box_event(BOX_GPU); const CFStringRef k[3]={CFSTR("Device Utilization %"),CFSTR("Renderer Utilization %"),CFSTR("Tiler Utilization %")};
    for(int i=0;i<3;i++){ CFNumberRef v=CFDictionaryGetValue(d,k[i]); int x=-1; if(v) CFNumberGetValue(v,kCFNumberIntType,&x); e->f[i]=x; }
    CFRelease(d);
    // What the game itself costs, as the kernel bills it: CPU energy (all cores, and P cores), the task's energy
    // including its GPU work, and the GPU time it was given. f[3..6]: watts, watts, watts, GPU ms per second.
    static double t0; static uint64_t c0,p0,e0,g0; double t=CACurrentMediaTime();
    struct rusage_info_v6 r; task_power_info_v2_data_t w; mach_msg_type_number_t n=TASK_POWER_INFO_V2_COUNT;
    if(proc_pid_rusage(getpid(),RUSAGE_INFO_V6,(rusage_info_t *)&r)||task_info(mach_task_self(),TASK_POWER_INFO_V2,(task_info_t)&w,&n)) return;
    uint64_t c=r.ri_energy_nj,p=r.ri_penergy_nj,en=w.task_energy,gu=w.gpu_energy.task_gpu_utilisation;
    if(t0>0 && t>t0){ double s=t-t0; e->f[3]=(c-c0)/1e9/s; e->f[4]=(p-p0)/1e9/s; e->f[5]=(en-e0)/1e9/s; e->f[6]=(gu-g0)/1e6/s; box_soc_power(e->f+7,s); } else box_soc_power(e->f+7,0);
    t0=t; c0=c; p0=p; e0=en; g0=gu;
}
static void *box_watch(void *x){
    pthread_setname_np("session recorder"); uint32_t told=0; mach_port_t me=mach_task_self(); double load=0;
    for(;;){ usleep(4000); double now=CACurrentMediaTime(); if(now-load>=1){ load=now; box_gpu_load(); } if(!box.busy) continue; double late=CACurrentMediaTime()-box.begun; uint32_t n=box.now; if(late<.03) continue;
        if(told!=n){ told=n; BoxEvent *e=box_event(BOX_STALL); e->f[0]=late*1e3; }
        arm_thread_state64_t s; mach_msg_type_number_t c=ARM_THREAD_STATE64_COUNT; uint64_t at[6]={0};
        if(thread_suspend(box.main)) continue;
        if(!thread_get_state(box.main,ARM_THREAD_STATE64,(thread_state_t)&s,&c)){
            at[0]=arm_thread_state64_get_pc(s); at[1]=arm_thread_state64_get_lr(s); uint64_t fp=arm_thread_state64_get_fp(s);
            for(int k=2;k<6;k++){ uint64_t pair[2]; vm_size_t got; if(!fp||fp&7||vm_read_overwrite(me,fp,16,(vm_address_t)pair,&got)) break; at[k]=pair[1]&0x7fffffffffff; fp=pair[0]; } }
        thread_resume(box.main);
        BoxEvent *e=box_event(BOX_STACK); memcpy(e->at,at,sizeof at); usleep(late>1?100000:4000); }
    return x;
}
// Flicker: four frames in a row each second, 64x36 points. A spot that goes A B A B is flicker; motion never comes back like that.
enum {BOX_W=64,BOX_H=36};
static void box_look(id<MTLCommandBuffer> b,id<CAMetalDrawable> d,int n){
    static int on=-1; if(on<0) on=getenv("MAC_FLICKER")!=NULL; if(!on) return;
    static id<MTLComputePipelineState> p; static id<MTLBuffer> r[4]; static int off,group; int k=n%60; if(!box.h||off||k>3) return;
    id<MTLTexture> t=d.texture; if(!(t.usage&MTLTextureUsageShaderRead)){ if(d.layer.framebufferOnly) d.layer.framebufferOnly=NO; return; }
    if(!p){ NSError *e=nil; id<MTLLibrary> l=[t.device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; kernel void look(texture2d<float> t [[texture(0)]],device float *o [[buffer(0)]],uint2 i [[thread_position_in_grid]]){"
            "uint2 z=uint2(t.get_width(),t.get_height()),c=z/uint2(64,36); float s=0; for(uint y=0;y<8;y++) for(uint x=0;x<8;x++) s+=dot(t.read(i*c+uint2(x,y)*c/8).rgb,float3(.3,.6,.1)); o[i.y*64+i.x]=s/64; }" options:nil error:&e];
        if(l) p=[t.device newComputePipelineStateWithFunction:[[l newFunctionWithName:@"look"] autorelease] error:&e]; [l release]; if(!p){ off=1; return; }
        for(int i=0;i<4;i++) r[i]=[t.device newBufferWithLength:BOX_W*BOX_H*4 options:MTLResourceStorageModeShared]; }
    if(k==0) group=n; if(n-group!=k) return;
    id<MTLComputeCommandEncoder> c=[b computeCommandEncoder]; [c setComputePipelineState:p]; [c setTexture:t atIndex:0]; [c setBuffer:r[k] offset:0 atIndex:0];
    [c dispatchThreads:MTLSizeMake(BOX_W,BOX_H,1) threadsPerThreadgroup:MTLSizeMake(8,4,1)]; [c endEncoding];
    if(k==3) [b addCompletedHandler:^(id<MTLCommandBuffer> z){ float *f[4]; for(int i=0;i<4;i++) f[i]=r[i].contents; int hits=0,worst=0; float most=0;
        for(int i=0;i<BOX_W*BOX_H;i++){ float a=f[0][i]-f[1][i],b2=f[2][i]-f[1][i],c2=f[2][i]-f[3][i],same=MAX(fabsf(f[0][i]-f[2][i]),fabsf(f[1][i]-f[3][i])),m=MIN(fabsf(a),MIN(fabsf(b2),fabsf(c2)));
            if(a*b2>0 && a*c2>0 && m>.02 && same<m*.5){ hits++; if(m>most){most=m;worst=i;} } }
        if(hits){ BoxEvent *e=box_event(BOX_FLICKER); e->n=n; e->count=hits; e->f[0]=most; e->f[1]=(worst%BOX_W+.5)/BOX_W; e->f[2]=(worst/BOX_W+.5)/BOX_H; } }];
}
static void box_input(NSEvent *v){
    BoxEvent *e;
    switch(v.type){
        case NSEventTypeKeyDown: if(v.isARepeat) return; case NSEventTypeKeyUp: e=box_event(BOX_KEY); e->i[0]=v.keyCode; e->i[1]=v.type==NSEventTypeKeyDown; break;
        case NSEventTypeFlagsChanged: e=box_event(BOX_KEY); e->i[0]=v.keyCode; e->i[1]=(v.modifierFlags&NSEventModifierFlagDeviceIndependentFlagsMask)!=0; break;
        case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown:
        case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseUp:{ NSView *w=v.window.contentView; NSPoint p=v.locationInWindow;
            e=box_event(BOX_BUTTON); e->i[0]=(int)v.buttonNumber; e->i[1]=v.type==NSEventTypeLeftMouseDown||v.type==NSEventTypeRightMouseDown||v.type==NSEventTypeOtherMouseDown;
            if(w){e->f[2]=p.x/w.frame.size.width; e->f[3]=1-p.y/w.frame.size.height;} break; }
        case NSEventTypeScrollWheel: if(v.scrollingDeltaY==0) return; e=box_event(BOX_WHEEL); e->f[0]=v.scrollingDeltaY; break;
        case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged: box.mx+=v.deltaX; box.my+=v.deltaY; break;
        default: break;
    }
}
static void box_install(void){
    const char *p=getenv("MAC_BOX"); if(!p) return;
    size_t size=16384+(size_t)BOX_FRAMES*64+(size_t)BOX_EVENTS*64; int fd=open(p,O_RDWR|O_CREAT|O_TRUNC,0644); if(fd<0||ftruncate(fd,size)) return;
    char *m=mmap(NULL,size,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0); close(fd); if(m==MAP_FAILED) return;
    BoxHeader *h=(void *)m; memcpy(h->magic,"CARROTS",8); h->version=1; h->pid=getpid(); h->wall=NSDate.date.timeIntervalSince1970; h->uptime=CACurrentMediaTime();
    for(uint32_t i=0;i<_dyld_image_count();i++){ const char *n=_dyld_get_image_name(i);
        if(strstr(n,"/UnityPlayer.dylib")) h->unity=(uint64_t)_dyld_get_image_header(i);
        else if(strstr(n,"/GameAssembly.dylib")) h->game=(uint64_t)_dyld_get_image_header(i); }
    box.f=(void *)(m+16384); box.e=(void *)(m+16384+(size_t)BOX_FRAMES*64); box.main=mach_thread_self(); box.h=h;
    static void (*send)(id,SEL,id); Method q=class_getInstanceMethod(NSApp.class,@selector(sendEvent:)); send=(void *)method_getImplementation(q);
    class_replaceMethod(NSApp.class,@selector(sendEvent:),imp_implementationWithBlock(^(id a,NSEvent *v){ box_input(v); send(a,@selector(sendEvent:),v); }),method_getTypeEncoding(q));
    for(int on=0;on<2;on++) [NSNotificationCenter.defaultCenter addObserverForName:on?NSApplicationDidBecomeActiveNotification:NSApplicationDidResignActiveNotification object:nil queue:nil usingBlock:^(NSNotification *z){ BoxEvent *e=box_event(BOX_FOCUS); e->i[0]=on; }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *z){ box.h->clean=1; box_run_exits(); }];
    atexit_b(^{ box.h->clean=1; box_run_exits(); });
    pthread_t t; pthread_create(&t,NULL,box_watch,NULL);
}
// Unity's quit ends in exit() (and sometimes _exit()), past atexit in some paths: run exit hooks while Metal and queues are still alive.
static void box_exit(int c){ if(box.h) box.h->clean=1; box_run_exits(); _exit(c); }
static void box_libc_exit(int c){ if(box.h) box.h->clean=1; box_run_exits(); exit(c); }
__attribute__((used,section("__DATA,__interpose"))) static const struct {void *replacement,*original;} box_exit_interpose={box_exit,_exit};
__attribute__((used,section("__DATA,__interpose"))) static const struct {void *replacement,*original;} box_libc_exit_interpose={box_libc_exit,exit};
// MAC_CBTRACE=1 (lab): every command buffer's commit, GPU start and GPU end. Where no buffer is on the GPU, the GPU is idle;
// a buffer committed after that idle began means the CPU was late, one committed before means it waited on something else.
static void box_cbtrace(id<MTLCommandBuffer> sample){
    if(!getenv("MAC_CBTRACE")) return;
    Class c=object_getClass(sample); SEL s=@selector(commit); Method m=class_getInstanceMethod(c,s); static IMP commit; commit=method_getImplementation(m);
    class_replaceMethod(c,s,imp_implementationWithBlock(^(id<MTLCommandBuffer> b){
        double t=CACurrentMediaTime(); uint32_t n=box.now; NSUInteger q=(NSUInteger)b.commandQueue;
        [b addCompletedHandler:^(id<MTLCommandBuffer> z){ BoxEvent *e=box_event(BOX_CB); e->n=n; double *d=(double *)e->f; d[0]=t; d[1]=z.GPUStartTime; d[2]=z.GPUEndTime; d[3]=(double)(q&0xffffff); }];
        ((void(*)(id,SEL))commit)(b,s); }),method_getTypeEncoding(m));
}
