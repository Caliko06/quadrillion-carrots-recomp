// The Mac side of lib_burst_generated.bundle (native/burst/burstlib.py): the image the lifted code reads, the entry
// points the player calls, and the engine functions the library resolves by name, called with their own signatures.
#include "lift_rt.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
typedef struct{u32 rva;void(*fn)(C*);}Fun; extern const Fun burst_fns[]; extern const unsigned burst_nfns;
typedef struct{const char*name;const char*args;char ret;}Ext; extern const Ext burst_ext[]; extern const unsigned burst_next;
extern const u32 burst_init_rva,burst_img_size; extern const u8 burst_image[];
u64 g_img;
static void *(*resolver)(const char *);
#define RESOLVER 0x7e5700000000ull          // what the library is given as its resolver: a call to it comes back to lift_icall
static int trace;
static void load(void){
    void *p=mmap(0,(burst_img_size+0x3fff)&~0x3fffull,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0);
    if(p==MAP_FAILED){ fprintf(stderr,"burst: no memory for the image\n"); abort(); }
    memcpy(p,burst_image,burst_img_size); g_img=(u64)p; trace=getenv("BURST_TRACE")!=0;
}
static pthread_once_t once=PTHREAD_ONCE_INIT;
static __thread u32 last_rva; static __thread void (*last_fn)(C*);
static inline void (*fn_at(u32 rva))(C*){
    if(__builtin_expect(last_fn && last_rva==rva, 1)) return last_fn;
    unsigned lo=0,hi=burst_nfns;
    while(lo<hi){ unsigned m=(lo+hi)/2; if(burst_fns[m].rva<rva) lo=m+1; else hi=m; }
    void (*f)(C*) = (lo<burst_nfns && burst_fns[lo].rva==rva) ? burst_fns[lo].fn : 0;
    if(f){ last_rva=rva; last_fn=f; }
    return f;
}
void lift_trap(C *c,u32 a){ fprintf(stderr,"burst: stopped at %#x (rsp %llx)\n",a,c->r[4]); abort(); }
// engine functions by address, from the resolver; written while initializing, read afterwards
typedef struct{u64 fn; const Ext *e; const char *name;} Known;
static Known known[1024];
static void note(u64 fn,const char *name){
    if(!fn) return;
    const Ext *e=0; for(unsigned i=0;i<burst_next;i++) if(!strcmp(burst_ext[i].name,name)){ e=&burst_ext[i]; break; }
    unsigned h=(unsigned)(fn>>2)*2654435761u>>22;
    while(known[h].fn && known[h].fn!=fn) h=(h+1)&1023;
    known[h]=(Known){fn,e,strdup(name)};
}
static const Known *known_at(u64 fn){
    unsigned h=(unsigned)(fn>>2)*2654435761u>>22;
    for(;;){ if(known[h].fn==fn) return &known[h]; if(!known[h].fn) return 0; h=(h+1)&1023; }
}
typedef u64 (*NI)(u64,u64,u64,u64,u64,u64,u64,u64,double,double,double,double,double,double,double,double);
typedef double (*ND)(u64,u64,u64,u64,u64,u64,u64,u64,double,double,double,double,double,double,double,double);
static void native(C *c,const Known *k){
    static const int reg[4]={1,2,8,9};
    const char *a=k->e?k->e->args:"iiiiiiii"; char ret=k->e?k->e->ret:'i';
    if(*a=='!'){ fprintf(stderr,"burst: %s is not carried (its signature)\n",k->name); abort(); }
    u64 I[8]={0}; union{u64 u; double d;} D[8]={{0}}; int ni=0,nd=0;
    for(int i=0;a[i];i++){
        u64 raw=i<4?c->r[reg[i]]:M64(c->r[4]+0x28+8*(i-4)); V x; if(i<4) x=c->x[i]; else x.q[0]=raw;
        switch(a[i]){
        case 'f': D[nd++].u=x.i[0]; break;
        case 'd': D[nd++].u=x.q[0]; break;
        case 'b': I[ni++]=raw&0xff; break;   // Windows code leaves garbage above a byte; AAPCS64 code reads it extended
        case 'h': I[ni++]=raw&0xffff; break;
        default: I[ni++]=raw;
        }
    }
    if(trace) fprintf(stderr,"burst> %s %llx %llx %llx\n",k->name,I[0],I[1],I[2]);
    if(ret=='f'||ret=='d'){
        union{double d; u64 u;} r={((ND)k->fn)(I[0],I[1],I[2],I[3],I[4],I[5],I[6],I[7],D[0].d,D[1].d,D[2].d,D[3].d,D[4].d,D[5].d,D[6].d,D[7].d)};
        memset(&c->x[0],0,16); if(ret=='f') c->x[0].i[0]=(u32)r.u; else c->x[0].q[0]=r.u;
    } else c->r[0]=((NI)k->fn)(I[0],I[1],I[2],I[3],I[4],I[5],I[6],I[7],D[0].d,D[1].d,D[2].d,D[3].d,D[4].d,D[5].d,D[6].d,D[7].d);
}
void lift_icall(C *c,u64 t){
    if(t-g_img<burst_img_size){
        void (*f)(C*)=fn_at((u32)(t-g_img));
        if(!f){ fprintf(stderr,"burst: no lifted code at rva %#llx\n",t-g_img); abort(); }
        f(c); return;
    }
    if(t==RESOLVER){
        const char *name=(const char *)c->r[1]; u64 p=(u64)resolver(name); note(p,name);
        if(trace||!p) fprintf(stderr,"burst: %s -> %#llx\n",name,p);
        c->r[0]=p; c->r[4]+=8; return;
    }
    const Known *k=known_at(t);
    if(!k){ fprintf(stderr,"burst: call to unknown %#llx\n",t); abort(); }
    native(c,k); c->r[4]+=8;   // the callee's ret
}
// a call from the player (a job's Execute, the initializer): Windows registers and stack on a stack of this thread's own
static __thread u8 *stack; static __thread C *active;
u64 burst_enter(u32 rva,u64 a0,u64 a1,u64 a2,u64 a3,u64 a4,u64 a5,u64 a6,u64 a7){
    pthread_once(&once,load);
    void (*f)(C*)=fn_at(rva); if(!f){ fprintf(stderr,"burst: no entry at %#x\n",rva); abort(); }
    u64 sp;
    if(active) sp=active->r[4]-0x400;   // called back from an engine function this thread is running for the library
    else { if(!stack){ stack=mmap(0,16<<20,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0); if(stack==MAP_FAILED) abort(); } sp=(u64)stack+(16<<20); }
    sp=(sp&~15ull)-0x80+8;   // at entry rsp is 8 past 16, [rsp] the return address, [rsp+0x28...] the fifth argument on
    C c;
    c.r[0]=0; c.r[1]=a0; c.r[2]=a1; c.r[8]=a2; c.r[9]=a3; c.r[4]=sp;
    c.r[3]=c.r[5]=c.r[6]=c.r[7]=c.r[10]=c.r[11]=c.r[12]=c.r[13]=c.r[14]=c.r[15]=0;
    M64(sp)=0; M64(sp+0x28)=a4; M64(sp+0x30)=a5; M64(sp+0x38)=a6; M64(sp+0x40)=a7;
    C *up=active; active=&c; f(&c); active=up;
    return c.r[0];
}
static u64 no_pointer(u64 index){ return 0; }   // managed direct calls keep their IL2CPP code (see README)
__attribute__((visibility("default"))) void burst_initialize(void *res) __asm__("_burst.initialize");
void burst_initialize(void *res){
    resolver=res;
    pthread_once(&once,load);
    burst_enter(burst_init_rva,RESOLVER,0,0,0,0,0,0,0);
    unsigned n=0; for(unsigned i=0;i<1024;i++) n+=known[i].fn!=0;
    const char *name="Unity.Burst.LowLevel.BurstCompilerService::GetAsyncCompiledAsyncDelegateMethod";
    void (*add)(const char *,void *)=dlsym(RTLD_DEFAULT,"il2cpp_add_internal_call");
    void *(*find)(const char *)=dlsym(RTLD_DEFAULT,"il2cpp_resolve_icall");
    void *was=find?find(name):0;
    if(add && !getenv("BURST_DIRECT")) add(name,(void *)no_pointer);
    fprintf(stderr,"burst: initialized at %#llx, %u engine functions; direct calls %s (was %p)\n",g_img,n,getenv("BURST_DIRECT")?"native":"managed",was);
}
