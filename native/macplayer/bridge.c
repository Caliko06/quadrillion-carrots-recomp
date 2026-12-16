#include "w64/w64.h"
#include <stdio.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
typedef uint64_t U;
extern const w64_mod m1_mod,m4_mod,m5_mod,m6_mod;
extern void w64_prepare(const w64_mod *, int, char **);
int w64_offline;
static int trace;
static void start(void) {
    if(!getenv("W64_ROOT") || !getenv("CARROTS_STEAM_READONLY")) _exit(98);
    trace = getenv("MAC_TRACE") != NULL;
    static char *args[2];
    w64_init();
    w64_prepare(&m6_mod,1,args);
    if(w64_load(&m1_mod)||w64_load(&m4_mod)||w64_load(&m5_mod)) _exit(97);
}
#include <stdbool.h>
#include "scenes.h"
typedef union {U u; double d; float f;} Bits;
static Bits fp(cpu_t *c,int i){
    return (Bits){.u=i<4?c->x[i].q[0]:a64_slot(c,i)};
}
typedef void (*Thunk)(cpu_t *,U);
typedef struct {const char *name; Thunk call;} Entry;
#if __has_include("signatures.inc")
#include "signatures.inc"
#else
static const Entry signatures[]={{NULL,NULL}};
#endif
typedef struct {U fn; const char *name; Thunk call;} Callback;
static Callback slots[16384];
static unsigned used;
static U callback(U fn,const char *name){
    if(!fn) return 0;
    unsigned k=__atomic_fetch_add(&used,1,__ATOMIC_RELAXED);
    if(k>=16384) abort();
    slots[k]=(Callback){fn,strdup(name)};
    for(const Entry *e=signatures;e->name;e++){
        if(!strcmp(name,e->name)){slots[k].call=e->call;break;}
    }
    return (U)&slots[k];
}
typedef U (*Native)(U,U,U,U,U,U,U,U);
extern U guarded_call(void *,void *,U *);
extern void raise_managed(U,U) __attribute__((noreturn));
static __thread int entering;
int bridge_call(cpu_t *c,U pc){
    if(pc-(U)slots>=sizeof slots) return 0;
    U ex;
    entering++;
    U target=guarded_call(c,(void *)pc,&ex);
    entering--;
    if(!target) return 1;
    fprintf(stderr,"macplayer: rethrow from %s\n",((Callback *)pc)->name);
    c->r[1]=ex;
    c->eip=target;
    return 2;
}
void call_native(void *cpu,void *slot){
    cpu_t *c=cpu;
    Callback *cb=slot;
    if(trace) fprintf(stderr,"< %s %llx %llx\n",cb->name,a64_slot(c,0),a64_slot(c,1));
    if(cb->call){cb->call(c,cb->fn);return;}
    c->r[0]=((Native)cb->fn)(a64_slot(c,0),a64_slot(c,1),a64_slot(c,2),a64_slot(c,3),
                             a64_slot(c,4),a64_slot(c,5),a64_slot(c,6),a64_slot(c,7));
    if(cb->fn==frame_count) sample_frames(c->r[0]);
}
static U invoke(const char *name,U rva,U *args){
    static pthread_once_t once=PTHREAD_ONCE_INIT;
    pthread_once(&once,start);
    if(trace) fprintf(stderr,"> %s %llx %llx\n",name,args[0],args[1]);
    if(!strcmp(name,"add_internal_call")){
        if(trace) fprintf(stderr,"+ %s\n",(char *)args[0]);
        watch((char *)args[0],args[1]);
        args[1]=callback(args[1],(char *)args[0]);
    } else if(!strcmp(name,"set_data_dir")){
        fprintf(stderr,"data dir %s\n",(char *)args[0]);
        args[0]=(U)"C:\\daisy\\Quadrillion_Carrots_Data\\il2cpp_data";
    } else if(!strcmp(name,"set_find_plugin_callback")){
        // Windows plugins are resolved by DAISY.
        return 0;
    } else if(!strcmp(name,"register_log_callback") || !strcmp(name,"override_stack_backtrace")){
        args[0]=callback(args[0],name);
    } else if(!strcmp(name,"set_memory_callbacks")){
        static U mem[7];
        for(int i=0;i<7;i++) mem[i]=callback(((U *)args[0])[i],name);
        args[0]=(U)mem;
    }
    if(entering && !strcmp(name,"raise_exception")) raise_managed(args[0],m5_mod.base+rva);
    U r=a64_call64(m5_mod.base+rva,8,args);
    if(trace) fprintf(stderr,"= %s %llx\n",name,r);
    return r;
}
#define API(name,rva,boolean) U name(U a,U b,U c,U d,U e,U f,U g,U h){U result=invoke(&(#name)[7],rva,(U[]){a,b,c,d,e,f,g,h}); return boolean ? result&1 : result;}
#include "api.inc"
