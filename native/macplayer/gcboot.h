// The game's collector (Boehm, inside GameAssembly) stays off until the menu scene is loaded.
// In build 27552034 an incremental collection while the engine starts freed live objects: every System.Type made at start
// ended up at one address ("class named 'System.Reflection.RuntimeFieldInfo' is not derived from ...") or the player
// crashed (Air, 2026-12-21: 7 of 7 starts). Hidden by GC_DISABLE_INCREMENTAL=1, or by a first stack walk that takes
// 300 ms (vquery.h made it short). Why is not known. With this file, 318 forced incremental cycles in the loaded farm had no
// fault (Air); repeat it with native/tools/scripts/update.txt.
// GC_DONT_GC is the collector's own switch: it starts its "do not collect" count at 1, il2cpp_gc_enable takes it to 0.
// MAC_GCBOOT=0 leaves the collector on from the start.
#include <dlfcn.h>
#include <mach-o/dyld.h>
#define GCBOOT_SCENES " Menu World "   /* scenes 2 (menu) and 3 (farm) */
static void *gcboot_lib; static double gcboot_t0;
static bool gcboot_menu(void){   // a loaded scene of GCBOOT_SCENES; a new game file may drop unused functions, so only ones this one keeps
    typedef void *P; static P count,at,is_loaded,name; P ex=0;
    static P (*invoke)(P,P,P *,P *); static P (*unbox)(P);
    if(!name){
        P (*domain)(void)=dlsym(gcboot_lib,"il2cpp_domain_get"); P *(*all)(P,size_t *)=dlsym(gcboot_lib,"il2cpp_domain_get_assemblies"); P (*image)(P)=dlsym(gcboot_lib,"il2cpp_assembly_get_image");
        P (*cls)(P,const char *,const char *)=dlsym(gcboot_lib,"il2cpp_class_from_name"); P (*method)(P,const char *,int)=dlsym(gcboot_lib,"il2cpp_class_get_method_from_name");
        invoke=dlsym(gcboot_lib,"il2cpp_runtime_invoke"); unbox=dlsym(gcboot_lib,"il2cpp_object_unbox");
        size_t n=0; P *a=all(domain(),&n),m=0,s=0;
        for(size_t i=0;i<n&&!(m&&s);i++){ P im=image(a[i]); if(!m) m=cls(im,"UnityEngine.SceneManagement","SceneManager"); if(!s) s=cls(im,"UnityEngine.SceneManagement","Scene"); }
        if(!m||!s) return false; count=method(m,"get_sceneCount",0); at=method(m,"GetSceneAt",1); is_loaded=method(s,"get_isLoaded",0); name=method(s,"get_name",0);
        if(!count||!at||!is_loaded||!name){ name=0; return false; } }
    P c=invoke(count,0,0,&ex); if(!c||ex) return false; int n=*(int *)unbox(c);
    for(int i=0;i<n;i++){ P r=invoke(at,0,(P[]){&i},&ex); if(!r||ex) return false; P l=invoke(is_loaded,unbox(r),0,&ex); if(!l||ex||!*(bool *)unbox(l)) continue;
        P t=invoke(name,unbox(r),0,&ex); if(!t||ex) continue; int len=*(int *)((char *)t+16); const uint16_t *u=(const uint16_t *)((char *)t+20); char b[64]={0}; for(int k=0;k<len&&k<63;k++) b[k]=(char)u[k];
        static char seen[256]; if(!strstr(seen,b)&&strlen(seen)+strlen(b)<250){ strcat(strcat(seen,b)," "); fprintf(stderr,"macplayer: scene %s\n",b); }
        if(*b&&strstr(GCBOOT_SCENES,b)) return true; }
    return false;
}
static void gcboot_poll(void){
    double t=CACurrentMediaTime()-gcboot_t0; bool menu=gcboot_menu();
    if(!menu&&t<60){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{gcboot_poll();}); return; }
    ((void (*)(void))dlsym(gcboot_lib,"il2cpp_gc_enable"))();
    fprintf(stderr,"macplayer: collector on at %.1f s (%s), still disabled=%d\n",t,menu?"menu loaded":"no menu after 60 s",((bool (*)(void))dlsym(gcboot_lib,"il2cpp_gc_is_disabled"))());
}
static void gcboot_image(const struct mach_header *h,intptr_t slide){
    Dl_info d; if(gcboot_lib||!dladdr(h,&d)||!d.dli_fname||!strstr(d.dli_fname,"/GameAssembly.dylib")) return;
    char *path=strdup(d.dli_fname); gcboot_t0=CACurrentMediaTime();   // il2cpp_init runs on the main thread right after this load, before the main queue gets a turn
    dispatch_async(dispatch_get_main_queue(),^{ gcboot_lib=dlopen(path,RTLD_NOLOAD|RTLD_NOW); if(gcboot_lib) gcboot_poll(); });
}
__attribute__((constructor)) static void gcboot_install(void){
    const char *e=getenv("MAC_GCBOOT"); if((e&&*e=='0')||getenv("GC_DONT_GC")) return;
    setenv("GC_DONT_GC","1",1); _dyld_register_func_for_add_image(gcboot_image);
}
