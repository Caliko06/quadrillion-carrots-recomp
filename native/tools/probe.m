// Frame timeline and memory probe, loaded with MAC_INSERT. PROBE=<file> tab separated lines:
//   C frame cb_s target_s present_s update_ms   display link callback (CACurrentMediaTime base), UpdatePlayer duration
//   G cb commit_s sched_s gstart_s gend_s       command buffer that presents, or any with PROBE_ALL=1
//   P drawable presented_s commit_s             drawable on screen
//   T/B/H                                       texture, buffer (>=1 MB), heap creation: bytes and shape
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <sys/stat.h>
#include <unistd.h>
#include <libgen.h>
static FILE *out; static _Atomic int frame;
// Experiments, started by creating a file next to PROBE:
//   diff.go    every pipeline in use is switched off on alternate frames (32 frames each): its real GPU cost
//   sweep.go   the frame starts N ms after the display link callback (events keep being read): N=0,2,4..12, 240 frames each
static char dir[1024],kHash; static void *list[512]; static int nlist,idx=-1; static _Atomic(void *) skip; static int sweep=-1,sweep0;
static BOOL go(const char *n){char p[1100];snprintf(p,sizeof p,"%s/%s",dir,n);return !unlink(p);}
static void seen(void *p){for(int i=0;i<nlist;i++)if(list[i]==p)return;if(nlist<512)list[nlist++]=p;}
static __thread void *cur;
static IMP swap(Class c,SEL s,id block){
    Method m=class_getInstanceMethod(c,s); if(!m){fprintf(out,"! no %s\n",sel_getName(s));return NULL;}
    IMP o=method_getImplementation(m); class_replaceMethod(c,s,imp_implementationWithBlock(block),method_getTypeEncoding(m)); return o;
}
static void hook_enc(Class c);
static void hook_cb(Class c){
    static IMP cm,pr;
    SEL s=@selector(commit);
    cm=swap(c,s,^(id<MTLCommandBuffer> b){
        double t=CACurrentMediaTime(); int f=frame; void *k=skip,*at=idx>=0&&idx/32<nlist?list[idx/32]:NULL;
        [b addCompletedHandler:^(id<MTLCommandBuffer> d){fprintf(out,"G\t%d\t%.6f\t%.6f\t%.6f\t%.6f\t%.6f\n",f,t,d.kernelStartTime,d.GPUStartTime,d.GPUEndTime,CACurrentMediaTime());
            if(at) fprintf(out,"X\t%p\t%d\t%.4f\n",at,k!=NULL,(d.GPUEndTime-d.GPUStartTime)*1e3);}];
        ((void(*)(id,SEL))cm)(b,s);
        if(idx<0 && go("diff.go")) idx=0;
        if(idx>=0){ idx++; if(idx/32>=nlist){idx=-1;skip=NULL;fprintf(out,"X\tdone\n");} else skip=idx&1?list[idx/32]:NULL; }
    });
    static IMP rc; SEL rs=@selector(renderCommandEncoderWithDescriptor:);
    if(getenv("PROBE_SRC")) rc=swap(c,rs,^id(id b,id d){id e=((id(*)(id,SEL,id))rc)(b,rs,d);static dispatch_once_t once;dispatch_once(&once,^{hook_enc(object_getClass(e));});cur=NULL;return e;});
    SEL p=@selector(presentDrawable:);
    pr=swap(c,p,^(id b,id<CAMetalDrawable> d){
        double t=CACurrentMediaTime(); int f=frame; static id last;
        if(d!=last){ last=d; [d addPresentedHandler:^(id<MTLDrawable> x){fprintf(out,"P\t%d\t%.6f\t%.6f\n",f,x.presentedTime,t);}]; }
        ((void(*)(id,SEL,id))pr)(b,p,d);
    });
}
static void hook_enc(Class c){
    static IMP sp,d1,d2,d3,d4,d5,d6,d7,d8; SEL s=@selector(setRenderPipelineState:);
    sp=swap(c,s,^(id e,id p){cur=p; if(idx<0)seen(p); ((void(*)(id,SEL,id))sp)(e,s,p);});
    #define D(v,sel_,types,args,call) {SEL q=@selector(sel_); v=swap(c,q,^types{ if(skip && skip==cur) return; ((void(*)call)v) args; });}
    typedef NSUInteger N;
    {SEL q=@selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:);
     d1=swap(c,q,^(id e,N a,N b,N t,id i,N o){if(skip&&skip==cur)return;((void(*)(id,SEL,N,N,N,id,N))d1)(e,q,a,b,t,i,o);});}
    {SEL q=@selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:);
     d2=swap(c,q,^(id e,N a,N b,N t,id i,N o,N n){if(skip&&skip==cur)return;((void(*)(id,SEL,N,N,N,id,N,N))d2)(e,q,a,b,t,i,o,n);});}
    {SEL q=@selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:);
     d3=swap(c,q,^(id e,N a,N b,N t,id i,N o,N n,long bv,N bi){if(skip&&skip==cur)return;((void(*)(id,SEL,N,N,N,id,N,N,long,N))d3)(e,q,a,b,t,i,o,n,bv,bi);});}
    {SEL q=@selector(drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:indirectBufferOffset:);
     d4=swap(c,q,^(id e,N a,N t,id i,N o,id b,N x){if(skip&&skip==cur)return;((void(*)(id,SEL,N,N,id,N,id,N))d4)(e,q,a,t,i,o,b,x);});}
    {SEL q=@selector(drawPrimitives:vertexStart:vertexCount:);
     d5=swap(c,q,^(id e,N a,N b,N n){if(skip&&skip==cur)return;((void(*)(id,SEL,N,N,N))d5)(e,q,a,b,n);});}
    {SEL q=@selector(drawPrimitives:vertexStart:vertexCount:instanceCount:);
     d6=swap(c,q,^(id e,N a,N b,N n,N i){if(skip&&skip==cur)return;((void(*)(id,SEL,N,N,N,N))d6)(e,q,a,b,n,i);});}
    {SEL q=@selector(drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:);
     d7=swap(c,q,^(id e,N a,N b,N n,N i,N z){if(skip&&skip==cur)return;((void(*)(id,SEL,N,N,N,N,N))d7)(e,q,a,b,n,i,z);});}
    {SEL q=@selector(drawPrimitives:indirectBuffer:indirectBufferOffset:);
     d8=swap(c,q,^(id e,N a,id b,N o){if(skip&&skip==cur)return;((void(*)(id,SEL,N,id,N))d8)(e,q,a,b,o);});}
}
// after the app's own hooks: which source every pipeline comes from (files in shaders-seen/)
static void hook_sources(id<MTLDevice> dev){
    Class c=object_getClass(dev); static IMP ls,rp,f1,f2; char p[1100]; snprintf(p,sizeof p,"%s/shaders-seen",dir); mkdir(p,0755);
    SEL s=@selector(newLibraryWithSource:options:error:);
    ls=swap(c,s,^id(id d,NSString *src,MTLCompileOptions *o,NSError **e){
        double t=CACurrentMediaTime(); id l=((id(*)(id,SEL,id,id,NSError **))ls)(d,s,src,o,e); if(!l) return l; t=(CACurrentMediaTime()-t)*1e3;
        uint64_t h=0xcbf29ce484222325; for(const char *x=src.UTF8String;*x;x++) h=(h^(unsigned char)*x)*0x100000001b3;
        NSString *n=[NSString stringWithFormat:@"%016llx",h]; objc_setAssociatedObject(l,&kHash,n,OBJC_ASSOCIATION_RETAIN);
        NSString *f=[NSString stringWithFormat:@"%s/shaders-seen/%@.metal",dir,n]; if(access(f.UTF8String,0)) [src writeToFile:f atomically:NO encoding:4 error:nil];
        fprintf(out,"LIB\t%s\t%lu\t%.2f\n",n.UTF8String,src.length,t);
        static dispatch_once_t once; dispatch_once(&once,^{ Class k=object_getClass(l);
            SEL a=@selector(newFunctionWithName:),b=@selector(newFunctionWithName:constantValues:error:);
            f1=swap(k,a,^id(id L,id N){id r=((id(*)(id,SEL,id))f1)(L,a,N);if(r)objc_setAssociatedObject(r,&kHash,objc_getAssociatedObject(L,&kHash),OBJC_ASSOCIATION_RETAIN);return r;});
            f2=swap(k,b,^id(id L,id N,id C,NSError **E){id r=((id(*)(id,SEL,id,id,NSError **))f2)(L,b,N,C,E);if(r)objc_setAssociatedObject(r,&kHash,objc_getAssociatedObject(L,&kHash),OBJC_ASSOCIATION_RETAIN);return r;});
        });
        return l;});
    SEL r=@selector(newRenderPipelineStateWithDescriptor:error:);
    rp=swap(c,r,^id(id d,MTLRenderPipelineDescriptor *x,NSError **e){ double t=CACurrentMediaTime();
        id ps=((id(*)(id,SEL,id,NSError **))rp)(d,r,x,e);
        fprintf(out,"S\t%p\t%.2f\t%.4f\t%s\t%s\t%s\tc%lu,%lu d%lu x%lu\n",ps,(CACurrentMediaTime()-t)*1e3,t,x.label.UTF8String?:"-",[objc_getAssociatedObject(x.vertexFunction,&kHash) UTF8String]?:"-",
            [objc_getAssociatedObject(x.fragmentFunction,&kHash) UTF8String]?:"-",(unsigned long)x.colorAttachments[0].pixelFormat,(unsigned long)x.colorAttachments[1].pixelFormat,(unsigned long)x.depthAttachmentPixelFormat,x.rasterSampleCount);
        return ps;});
}
static void tex(id<MTLTexture> t,const char *k,double ms){
    if(!t || t.allocatedSize<1<<20) return;
    fprintf(out,"T\t%s\t%p\t%lu\t%lux%lux%lu a%lu m%lu f%lu x%lu u%lx st%lu comp%lu ty%lu\t%.1f ms\n",k,t,(unsigned long)t.allocatedSize,t.width,t.height,t.depth,
        t.arrayLength,t.mipmapLevelCount,(unsigned long)t.pixelFormat,t.sampleCount,(unsigned long)t.usage,(unsigned long)t.storageMode,(unsigned long)t.compressionType,(unsigned long)t.textureType,ms);
}
static void install_device(id<MTLDevice> dev){
    Class c=object_getClass(dev);
    static IMP t1,b1,b2,b3,h1,q1;
    SEL s1=@selector(newTextureWithDescriptor:);
    t1=swap(c,s1,^id(id d,id x){double a=CACurrentMediaTime();id r=((id(*)(id,SEL,id))t1)(d,s1,x);tex(r,"tex",(CACurrentMediaTime()-a)*1e3);return r;});
    SEL s2=@selector(newBufferWithLength:options:);
    b1=swap(c,s2,^id(id d,NSUInteger n,NSUInteger o){id r=((id(*)(id,SEL,NSUInteger,NSUInteger))b1)(d,s2,n,o);if(n>=1<<20)fprintf(out,"B\t%p\t%lu\to%lx\n",r,n,o);return r;});
    SEL s3=@selector(newBufferWithBytesNoCopy:length:options:deallocator:);
    b2=swap(c,s3,^id(id d,void *p,NSUInteger n,NSUInteger o,id k){id r=((id(*)(id,SEL,void*,NSUInteger,NSUInteger,id))b2)(d,s3,p,n,o,k);if(n>=1<<20)fprintf(out,"B\t%p\t%lu\tnocopy\n",r,n);return r;});
    SEL s4=@selector(newHeapWithDescriptor:);
    h1=swap(c,s4,^id(id d,MTLHeapDescriptor *x){id r=((id(*)(id,SEL,id))h1)(d,s4,x);fprintf(out,"H\t%p\t%lu\n",r,x.size);return r;});
}
static int vmon;
__attribute__((constructor)) static void install(void){
    vmon=getenv("PROBE_VM")!=NULL;
    const char *p=getenv("PROBE"); if(!p) return;
    char tmp[1024]; strlcpy(tmp,p,sizeof tmp); strlcpy(dir,dirname(tmp),sizeof dir); out=fopen(p,"w"); setvbuf(out,NULL,_IOFBF,1<<16);
    id<MTLDevice> dev=MTLCreateSystemDefaultDevice(); install_device(dev);
    static IMP nq; SEL s=@selector(newCommandQueueWithMaxCommandBufferCount:);
    nq=swap(object_getClass(dev),s,^id(id d,NSUInteger n){ id q=((id(*)(id,SEL,NSUInteger))nq)(d,s,n);
        static dispatch_once_t once; dispatch_once(&once,^{hook_cb(object_getClass([q commandBuffer]));}); fprintf(out,"Q\t%lu\n",n); return q;});
    dispatch_async(dispatch_get_main_queue(),^{
        if(getenv("PROBE_SRC")) hook_sources(dev);
        Class v=NSClassFromString(@"PlayerWindowView"); static IMP u; SEL n=@selector(metalDisplayLink:needsUpdate:);
        u=swap(v,n,^(id self,CAMetalDisplayLink *l,CAMetalDisplayLinkUpdate *up){
            double t=CACurrentMediaTime(); int f=++frame;
            if(f==5||f==600) fprintf(out,"L\tlatency=%.2f range=%.0f-%.0f/%.0f drawables=%lu size=%.0fx%.0f fb=%d sync=%d fmt=%lu cs=%s edr=%d opaque=%d coalesce=%d\n",l.preferredFrameLatency,l.preferredFrameRateRange.minimum,l.preferredFrameRateRange.maximum,l.preferredFrameRateRange.preferred,
                up.drawable.layer.maximumDrawableCount,up.drawable.layer.drawableSize.width,up.drawable.layer.drawableSize.height,up.drawable.layer.framebufferOnly,up.drawable.layer.displaySyncEnabled,(unsigned long)up.drawable.layer.pixelFormat,
                [(id)CGColorSpaceCopyName(up.drawable.layer.colorspace) UTF8String]?:"nil",up.drawable.layer.wantsExtendedDynamicRangeContent,up.drawable.layer.opaque,NSEvent.mouseCoalescingEnabled);
            double a=up.targetTimestamp,b=up.targetPresentationTimestamp;
            if(sweep<0 && f%30==0 && go("sweep.go")) {sweep=0;sweep0=f;}
            int dly=0; if(sweep>=0){ dly=(f-sweep0)/240*2; if(dly>12){sweep=-1;dly=0;} }
            if(dly){ double z=t+dly/1e3,r; while((r=z-CACurrentMediaTime())>0){ NSEvent *e=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:r] inMode:NSDefaultRunLoopMode dequeue:YES]; if(e)[NSApp sendEvent:e]; } }
            fprintf(out,"W\t%d\t%d\n",f,sweep<0?-1:dly);
            ((void(*)(id,SEL,id,id))u)(self,n,l,up);
            fprintf(out,"C\t%d\t%.6f\t%.6f\t%.6f\t%.3f\n",f,t,a,b,(CACurrentMediaTime()-t)*1e3);
        });
    });
    atexit_b(^{fflush(out);});
    dispatch_source_t tm=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_global_queue(0,0));
    dispatch_source_set_timer(tm,0,2*NSEC_PER_SEC,0); dispatch_source_set_event_handler(tm,^{fflush(out); void vdump_(void); vdump_();}); dispatch_resume(tm);
}

// PROBE_VM=1: who holds the memory. Live mappings of 64 KB or more made by the player or the game, summed by call stack
// into vm.txt next to PROBE when mem.go appears (and how much of each stack is resident or compressed).
#include <execinfo.h>
#include <sys/mman.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <os/lock.h>
#include <dlfcn.h>
#define VN (1<<17)
static struct {uint64_t a,n; int st;} vm[VN]; static struct {void *f[14]; int n; uint64_t bytes,res,cnt;} stk[8192]; static int nst; static os_unfair_lock vml=OS_UNFAIR_LOCK_INIT;
static int on(void){ return vmon; } // set by the constructor: the hooks run before libc can read the environment
static void vadd(uint64_t a,uint64_t n){
    if(!on()||n<65536||!a) return; void *f[16]={0}; int k=backtrace(f,16)-2; if(k<1)return; if(k>14)k=14; uint64_t h=0; for(int i=0;i<k;i++) h=h*31+(uint64_t)f[i+2];
    os_unfair_lock_lock(&vml); int s=h%8192,t=0; while(stk[s].n&&memcmp(stk[s].f,f+2,k*8)&&t++<8191) s=(s+1)%8192; if(!stk[s].n){memcpy(stk[s].f,f+2,k*8);stk[s].n=k;}
    unsigned i=(a>>14)*2654435761u%VN; for(int t=0;t<VN&&vm[i].a>1&&vm[i].a!=a;t++) i=(i+1)%VN; vm[i].a=a;vm[i].n=n;vm[i].st=s; os_unfair_lock_unlock(&vml);
}
static void vdel(uint64_t a,uint64_t n){ if(!on()||n<65536) return; os_unfair_lock_lock(&vml); unsigned i=(a>>14)*2654435761u%VN; for(int t=0;t<4096&&vm[i].a;t++){ if(vm[i].a==a){vm[i].a=1;break;} i=(i+1)%VN; } os_unfair_lock_unlock(&vml); }
static void *my_mmap(void *a,size_t n,int p,int f,int d,off_t o){void *r=mmap(a,n,p,f,d,o);if(r!=MAP_FAILED&&(f&MAP_ANON))vadd((uint64_t)r,n);return r;}
static int my_munmap(void *a,size_t n){vdel((uint64_t)a,n);return munmap(a,n);}
static kern_return_t my_va(vm_map_t t,vm_address_t *a,vm_size_t n,int f){kern_return_t r=vm_allocate(t,a,n,f);if(!r)vadd(*a,n);return r;}
static kern_return_t my_mva(vm_map_t t,mach_vm_address_t *a,mach_vm_size_t n,int f){kern_return_t r=mach_vm_allocate(t,a,n,f);if(!r)vadd(*a,n);return r;}
static kern_return_t my_vmap(vm_map_t t,mach_vm_address_t *a,mach_vm_size_t n,mach_vm_offset_t m,int f,mem_entry_name_port_t o,memory_object_offset_t of,boolean_t c,vm_prot_t p,vm_prot_t mp,vm_inherit_t i){kern_return_t r=mach_vm_map(t,a,n,m,f,o,of,c,p,mp,i);if(!r)vadd(*a,n);return r;}
static kern_return_t my_vd(vm_map_t t,vm_address_t a,vm_size_t n){vdel(a,n);return vm_deallocate(t,a,n);}
static kern_return_t my_mvd(vm_map_t t,mach_vm_address_t a,mach_vm_size_t n){vdel(a,n);return mach_vm_deallocate(t,a,n);}
#define IP(a,b) __attribute__((used,section("__DATA,__interpose"))) static const struct{void*r,*o;} ip_##a={a,b};
IP(my_mmap,mmap) IP(my_munmap,munmap) IP(my_va,vm_allocate) IP(my_mva,mach_vm_allocate) IP(my_vmap,mach_vm_map) IP(my_vd,vm_deallocate) IP(my_mvd,mach_vm_deallocate)
static void vdump(void){
    char p[1100]; snprintf(p,sizeof p,"%s/vm.txt",dir); FILE *o=fopen(p,"w");
    for(int i=0;i<8192;i++) stk[i].bytes=stk[i].res=stk[i].cnt=0;
    for(int i=0;i<VN;i++){ if(vm[i].a<2) continue; int s=vm[i].st; stk[s].bytes+=vm[i].n; stk[s].cnt++;
        mach_vm_address_t a=vm[i].a,e=a+vm[i].n; int disp; static mach_vm_size_t cnt; static int pages[1<<14];
        for(;a<e;){ mach_vm_size_t want=MIN((e-a)/16384,1<<14); if(!want)break; cnt=want; if(mach_vm_page_range_query(mach_task_self(),a,want*16384,(mach_vm_address_t)pages,&cnt)||!cnt)break; for(uint64_t k=0;k<cnt;k++) if(pages[k]&(VM_PAGE_QUERY_PAGE_PRESENT|VM_PAGE_QUERY_PAGE_PAGED_OUT)) stk[s].res+=16384; a+=cnt*16384; } }
    for(int i=0;i<8192;i++) if(stk[i].res>1<<20){ fprintf(o,"%.1f\t%.1f\t%llu",stk[i].res/1048576.,stk[i].bytes/1048576.,stk[i].cnt);
        for(int k=0;k<stk[i].n;k++){Dl_info d; if(dladdr(stk[i].f[k],&d)) fprintf(o,"\t%s+%lx",strrchr(d.dli_fname,'/')+1,(long)stk[i].f[k]-(long)d.dli_fbase); else fprintf(o,"\t%p",stk[i].f[k]);} fprintf(o,"\n"); }
    fclose(o);
}
void vdump_(void){ if(go("mem.go")) vdump(); }
