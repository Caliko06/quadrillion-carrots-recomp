#include <dlfcn.h>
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
// The session recorder (blackbox.h, in the other library): what the engine is asked to do, one line per frame and call.
static void (*record)(const char *,float);
static void garbage(const char *name){ if(!record) return; char s[48]; const char *n=strrchr(name,'.'); snprintf(s,sizeof s,"!false %s",n?n+1:name); record(s,0); }
static void start(void) {
    if(!getenv("W64_ROOT") || !getenv("CARROTS_STEAM_READONLY")) _exit(98);
    trace = getenv("MAC_TRACE") != NULL;
    if(getenv("MAC_BOX")) record=dlsym(RTLD_DEFAULT,"box_engine");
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
typedef struct {const char *name; Thunk call; int narrow;} Entry;
#if __has_include("signatures.inc")
#include "signatures.inc"
#else
static const Entry signatures[]={{NULL,NULL,0}};
#endif
typedef struct {U fn; const char *name; Thunk call; signed char note; unsigned char bytes;} Callback;   // note: argument to record, -1 none; bytes: which arguments are bools or bytes
static Callback slots[16384];
static unsigned used;
static U callback(U fn,const char *name){
    if(!fn) return 0;
    unsigned k=__atomic_fetch_add(&used,1,__ATOMIC_RELAXED);
    if(k>=16384) abort();
    slots[k]=(Callback){fn,strdup(name)}; slots[k].note=-1;
    static const struct {const char *name; int arg;} noted[]={{"GameObject::SetActive_Injected",1},{"Time::set_timeScale",8},{"Cursor::set_lockState",0},
        {"AudioSource::Play_Injected",7},{"AudioSource::PlayHelper_Injected",7},{"AudioSource::PlayOneShotHelper_Injected",7},{"Animator::SetTriggerID_Injected",1},
        {"Animator::SetTriggerString_Injected",7},{"Animator::Play_Injected",1},{"Animator::CrossFadeInFixedTime_Injected",1},{"ParticleSystem::Play_Injected",7},
        {"ParticleSystem::Emit_Internal_Injected",1},{"SceneManagerAPIInternal::LoadSceneAsyncNameIndexInternal_Injected",1},{"Application::Quit",7}};
    for(unsigned i=0;i<sizeof noted/sizeof *noted;i++){ size_t a=strlen(name),b=strlen(noted[i].name); if(a>b && name[a-b-1]=='.' && !strcmp(name+a-b,noted[i].name)) slots[k].note=noted[i].arg; }
    for(const Entry *e=signatures;e->name;e++){
        if(!strcmp(name,e->name)){const char *mode=getenv("MAC_NARROW"); if(!e->narrow || (mode && !strcmp(mode,"typed"))) slots[k].call=e->call; else if(!mode || strcmp(mode,"0")) slots[k].bytes=e->narrow>>1; break;}
    }
    return (U)&slots[k];
}
// for callbacks handed over again and again (Resources.UnloadUnusedAssets passes two each time): one slot per function
static U callback_once(U fn,const char *name){
    for(unsigned k=used;k--;) if(slots[k].fn==fn && !slots[k].call) return (U)&slots[k];
    return callback(fn,name);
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
    if(cb->note>=0 && record){ const char *n=strrchr(cb->name,'.'); int a=cb->note;   // 7: no value, 8: the first float
        record(n+1,a==8?fp(c,0).f:a==7?0:!strcmp(n+1,"GameObject::SetActive_Injected")?(uint8_t)a64_slot(c,1):(float)(int32_t)a64_slot(c,a)); }
    if(cb->call){cb->call(c,cb->fn);return;}
    U a[8]; for(int i=0;i<8;i++) a[i]=a64_slot(c,i);
    // Windows code leaves garbage above a bool or a byte; ARM64 code expects it extended, and took such a `false` for `true`.
    for(int i=0,m=cb->bytes;m;i++,m>>=1) if(m&1){ if(!(a[i]&0xff) && (uint32_t)a[i]) garbage(cb->name); a[i]&=0xff; }
    c->r[0]=((Native)cb->fn)(a[0],a[1],a[2],a[3],a[4],a[5],a[6],a[7]);
    if(cb->fn==frame_count) sample_frames(c->r[0]);
}
static int windows_player(void){return 2;}   // RuntimePlatform.WindowsPlayer
// the game looks for the saved pipelines of its own platform, and only the Mac ones are usable here
static int (*collection_platform)(U); static int windows_collection(U x){int p=collection_platform(x); return p==1?2:p;}
static U invoke(const char *name,U rva,U *args){
    static pthread_once_t once=PTHREAD_ONCE_INIT;
    pthread_once(&once,start);
    if(trace) fprintf(stderr,"> %s %llx %llx\n",name,args[0],args[1]);
    if(!strcmp(name,"add_internal_call")){
        if(trace) fprintf(stderr,"+ %s\n",(char *)args[0]);
        watch((char *)args[0],args[1]);
        // The game is the Windows build and branches on this: on any other system it opens the pause menu when it loses the
        // focus, reports another device type and picks other button prompts. What depends on the GPU asks for Metal instead.
        // Only with MAC_WINPLATFORM=1: not proven in a running game yet.
        if(!strcmp((char *)args[0],"UnityEngine.Application::get_platform") && getenv("MAC_WINPLATFORM")) args[1]=(U)windows_player;
        if(!strcmp((char *)args[0],"UnityEngine.Rendering.GraphicsStateCollection::get_runtimePlatform_Injected") && getenv("MAC_WINPLATFORM")){
            collection_platform=(void *)args[1]; args[1]=(U)windows_collection;
        }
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
    // Every other function pointer the player passes in. Without this the lifted code jumps to native code and the
    // process ends ("w64: no code at ..."), e.g. the first time the game unloads unused assets.
    static const struct {const char *name; int at[2];} pointers[]={
        {"unity_liveness_allocate_struct",{2,4}},{"class_for_each",{0,-1}},{"debug_foreach_method",{0,-1}},
        {"gc_foreach_heap",{0,-1}},{"gchandle_foreach_get_target",{0,-1}},{"current_thread_walk_frame_stack",{0,-1}},
        {"thread_walk_frame_stack",{1,-1}}};
    for(unsigned i=0;i<sizeof pointers/sizeof *pointers;i++) if(!strcmp(name,pointers[i].name))
        for(int k=0;k<2;k++) if(pointers[i].at[k]>=0) args[pointers[i].at[k]]=callback_once(args[pointers[i].at[k]],name);
    if(entering && !strcmp(name,"raise_exception")) raise_managed(args[0],m5_mod.base+rva);
    U r=a64_call64(m5_mod.base+rva,8,args);
    if(trace) fprintf(stderr,"= %s %llx\n",name,r);
    return r;
}
#define API(name,rva,boolean) U name(U a,U b,U c,U d,U e,U f,U g,U h){U result=invoke(&(#name)[7],rva,(U[]){a,b,c,d,e,f,g,h}); return boolean ? result&1 : result;}
#include "api.inc"
