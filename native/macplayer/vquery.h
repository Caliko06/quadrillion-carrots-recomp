// VirtualQuery, as the lifted game reaches it (the w64 shim in GameAssembly.dylib, natives.c), counted per caller.
// When GameAssembly is mapped, before its runtime sorts the a64thk table, that import's thunk is pointed here.
// The shim answered a free range 64 KB at a time; Windows answers all of it, up to the next allocation: fixed after
// the shim answers. MAC_VQTRACE=1: every 10 s, the number of calls, their time and the guest callers that make most.
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdatomic.h>
#include "../../build/macplayer/guest.h"
typedef struct { void *fn; void (*thunk)(void *); const char *name; } vq_thunk_t;
static void (*vq_original)(void *);
static _Atomic uint64_t vq_calls,vq_free,vq_ns; static int vq_trace;
static struct { _Atomic uint64_t at,n; } vq_from[4096];
static void vq_thunk(void *cpu){
    uint64_t *r=cpu;   // cpu_t starts with the 16 guest registers: rcx r[1], rdx r[2], r8 r[8], rsp r[4], result in rax r[0]
    uint64_t t0=vq_trace?clock_gettime_nsec_np(CLOCK_UPTIME_RAW):0, ad=r[1]&~0xfffull,*i=(uint64_t *)r[2];
    uint64_t from=*(uint64_t *)r[4];   // the guest return address
    vq_original(cpu);
    // GC_get_stack_min (the IL2CPP collector, win32_threads.c; its returns come from native/tools/guestaddr.py:
    // GC_STACK_MIN_1 and _2) walks down with `bottom = BaseAddress; VirtualQuery(bottom - 1)` while the memory is read-write.
    // The shim gives BaseAddress = the page asked about, so the walk went one 4 KB page per Mach call through the
    // stack and all the read-write memory under it: 995 594 of 995 715 calls on the Air. Windows ends that walk at
    // the stack's guard page. Here it gets the start of the mapping (the shim's AllocationBase): the same bottom,
    // one call per mapping. Only this caller: others read RegionSize from the page they asked about.
    if((from==GC_STACK_MIN_2||from==GC_STACK_MIN_1)&&r[0]==48&&((uint32_t *)i)[8]==0x1000&&((uint32_t *)i)[10]==0x20000&&i[1]&&i[1]<=ad){ i[3]+=ad-i[1]; i[0]=i[1]; }
    if(r[0]==48&&((uint32_t *)i)[8]==0x10000&&i[3]==0x10000){   // MEM_FREE: how far the free range really goes
        mach_vm_address_t q=ad; mach_vm_size_t sz=0; vm_region_basic_info_data_64_t b; mach_msg_type_number_t c=VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
        kern_return_t k=mach_vm_region(mach_task_self(),&q,&sz,VM_REGION_BASIC_INFO_64,(vm_region_info_t)&b,&c,&o);
        uint64_t end=k?0x7fffffff0000ull:q; if(end>ad+0x10000) i[3]=end-ad;
        if(vq_trace) atomic_fetch_add_explicit(&vq_free,1,memory_order_relaxed);
    }
    if(!vq_trace) return;
    atomic_fetch_add_explicit(&vq_calls,1,memory_order_relaxed);
    unsigned h=(unsigned)((from*0x9E3779B97F4A7C15ull)>>52);
    for(int k=0;k<4096;k++,h=(h+1)&4095){ uint64_t z=0; if(vq_from[h].at==from||atomic_compare_exchange_strong(&vq_from[h].at,&z,from)||vq_from[h].at==from){ atomic_fetch_add_explicit(&vq_from[h].n,1,memory_order_relaxed); break; } }
    atomic_fetch_add_explicit(&vq_ns,clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-t0,memory_order_relaxed);
}
static void vq_image(const struct mach_header *h,intptr_t slide){
    Dl_info d; if(!dladdr(h,&d)||!d.dli_fname||!strstr(d.dli_fname,"/GameAssembly.dylib")) return;
    if(box.h) box.h->game=(uint64_t)h;
    unsigned long n=0; vq_thunk_t *t=(vq_thunk_t *)getsectiondata((const struct mach_header_64 *)h,"__DATA","a64thk",&n);
    for(unsigned long k=0;t&&k<n/sizeof *t;k++) if(t[k].name&&!strcmp(t[k].name,"w_KERNEL32_VirtualQuery")){ vq_original=t[k].thunk; t[k].thunk=vq_thunk; return; }
    fprintf(stderr,"macplayer: VirtualQuery entry not found, left as it was\n");
}
__attribute__((constructor)) static void vquery_install(void){
    if(getenv("MAC_VQ64K")) return;
    _dyld_register_func_for_add_image(vq_image);
    if(!(vq_trace=getenv("MAC_VQTRACE")!=NULL)) return;
    dispatch_source_t t=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_global_queue(QOS_CLASS_UTILITY,0)); static uint64_t told;
    dispatch_source_set_timer(t,dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC),10*NSEC_PER_SEC,NSEC_PER_SEC);
    dispatch_source_set_event_handler(t,^{ uint64_t n=vq_calls; if(n==told) return; told=n;
        uint64_t top[6][2]={{0}}; for(int k=0;k<4096;k++){ uint64_t c=vq_from[k].n,a=vq_from[k].at; for(int j=0;j<6;j++) if(c>top[j][1]){ memmove(top[j+1],top[j],sizeof top[0]*(5-j)); top[j][0]=a; top[j][1]=c; break; } }
        fprintf(stderr,"macplayer: VirtualQuery calls=%llu free=%llu ms=%.1f from",n,(unsigned long long)vq_free,vq_ns/1e6);
        for(int j=0;j<6&&top[j][1];j++) fprintf(stderr," %llx:%llu",top[j][0],top[j][1]); fprintf(stderr,"\n"); });
    dispatch_resume(t);
}
