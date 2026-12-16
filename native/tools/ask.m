// Asks the running game, through its own IL2CPP: the camera angles and look settings four times a second (ASK=<file>), and once
// in the farm every value of SystemInfo, Application, QualitySettings, Time, Screen and the Input System settings.
// clang -O2 -dynamiclib -fno-objc-arc -w native/tools/ask.m -framework AppKit -o build/macplayer/ask.dylib   then MAC_INSERT=...
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#import <QuartzCore/QuartzCore.h>
typedef void *P; static void *lib; static FILE *out;
#define F(ret,name,...) static ret name(__VA_ARGS__)
static P sym(const char *n){char b[99];snprintf(b,99,"il2cpp_%s",n);P r=dlsym(lib,b);if(!r)fprintf(stderr,"ask: no %s\n",b);return r;}
#define C(ret,n) ((ret(*)())sym(n))
static P klass(const char *ns,const char *name){ size_t n; P *a=C(P *,"domain_get_assemblies")(C(P,"domain_get")(),&n);
    for(size_t i=0;i<n;i++){P k=C(P,"class_from_name")(C(P,"assembly_get_image")(a[i]),ns,name); if(k) return k;} return 0;}
static P call(P m,P self,P *args){P ex=0; P r=C(P,"runtime_invoke")(m,self,args,&ex); return ex?0:r;}
static void value(P t,P box){
    char *n=C(char *,"type_get_name")(t); int tag=C(int,"type_get_type")(t); if(!box){fprintf(out,"null");return;}
    if(tag==14){int l=C(int,"string_length")(box); unichar *s=C(unichar *,"string_chars")(box); fprintf(out,"\"%s\"",[NSString stringWithCharacters:s length:l].UTF8String);return;}
    char *v=(tag==18||tag==28||tag==29)?0:C(P,"object_unbox")(box);
    if(!v) fprintf(out,"<%s>",n); else if(tag==2) fprintf(out,"%s",*v?"true":"false"); else if(tag==12) fprintf(out,"%g",*(float *)v); else if(tag==13) fprintf(out,"%g",*(double *)v); else fprintf(out,"%d",*(int *)v);
}
static void getters(const char *ns,const char *name,P self){ P k=klass(ns,name),it=0,m; if(!k) return; 
    while((m=C(P,"class_get_methods")(k,&it))){ const char *n=C(const char *,"method_get_name")(m); unsigned fl,at=C(unsigned,"method_get_flags")(m,&fl);
        if(strncmp(n,"get_",4)||C(int,"method_get_param_count")(m)||!(at&16)==!self) continue;
        fprintf(out,"%s.%s = ",name,n+4); value(C(P,"method_get_return_type")(m),call(m,self,0)); fputc('\n',out);} }
static P find(const char *ns,const char *name){ P k=klass(ns,name); if(!k) return 0; P ty=C(P,"type_get_object")(C(P,"class_get_type")(k));
    P o=klass("UnityEngine","Object"),m=0,it=0,x; while((x=C(P,"class_get_methods")(o,&it))){const char *n=C(const char *,"method_get_name")(x);
        if(!strcmp(n,"FindObjectOfType")||!strcmp(n,"FindAnyObjectByType")||!strcmp(n,"FindFirstObjectByType")) if(C(int,"method_get_param_count")(x)==1 && !C(bool,"method_is_generic")(x)) m=x;}
    if(!m){it=0; while((x=C(P,"class_get_methods")(o,&it))){const char *n=C(const char *,"method_get_name")(x); if(!strcmp(n,"FindObjectsByType")||!strcmp(n,"FindObjectsOfType")) fprintf(stderr,"ask: has %s/%d\n",n,C(int,"method_get_param_count")(x));} return 0;}
    return call(m,0,(P[]){ty}); }
// every particle system: name, duration and emission per metre, two of the values that came back as noise
static void particles(void){ P k=klass("UnityEngine","ParticleSystem"),o=klass("UnityEngine","Object"); P ty=C(P,"type_get_object")(C(P,"class_get_type")(k));
    P all=call(C(P,"class_get_method_from_name")(o,"FindObjectsOfTypeAll",1),0,(P[]){ty}); if(!all) return; unsigned n=C(unsigned,"array_length")(all); P *v=(P *)((char *)all+32);
    P gm=C(P,"class_get_method_from_name")(k,"get_main",0),ge=C(P,"class_get_method_from_name")(k,"get_emission",0),gn=C(P,"class_get_method_from_name")(o,"get_name",0);
    fprintf(out,"particle systems %u\n",n); for(unsigned i=0;i<n;i++){ P m=call(gm,v[i],0),e=call(ge,v[i],0),nm=call(gn,v[i],0); if(!m||!e) continue;
        P d=call(C(P,"class_get_method_from_name")(C(P,"object_get_class")(m),"get_duration",0),C(P,"object_unbox")(m),0),r=call(C(P,"class_get_method_from_name")(C(P,"object_get_class")(e),"get_rateOverDistanceMultiplier",0),C(P,"object_unbox")(e),0);
        fprintf(out,"particles\t%s\tduration %g\tper metre %g\n",[NSString stringWithCharacters:C(unichar *,"string_chars")(nm) length:C(int,"string_length")(nm)].UTF8String,d?*(float *)C(P,"object_unbox")(d):-1,r?*(float *)C(P,"object_unbox")(r):-1); } }
static P player; static int asked,ticks;
static void tick(void){
    static int said; if(!lib){ lib=dlopen("@executable_path/../Frameworks/GameAssembly.dylib",RTLD_NOLOAD|RTLD_NOW); if(!lib) for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW); if(!lib) return; }
    if(!player){ if(ticks++%8 || ticks<100) return; player=find("QuadrillionCarrots","PlayerCharacter"); if(!player) return; fprintf(out,"player %p\n",player); }
    char *p=player; float *f=(float *)(p+0x22c);
    fprintf(out,"look\t%.3f\tyaw\t%.4f\tpitch\t%.4f\tscale\t%g %g\tsensitivity\t%g\tsmoothing\t%d %g\n",CACurrentMediaTime(),*(float *)(p+0x280),*(float *)(p+0x284),f[0],f[1],f[2],p[0x238],*(float *)(p+0x23c));
    if(!asked++){ particles(); for(const char **n=(const char *[]){"SystemInfo","Application","QualitySettings","Time","Screen","Physics","AudioSettings",0};*n;n++) getters("UnityEngine",*n,0);
        P is=klass("UnityEngine.InputSystem","InputSystem"); P g=C(P,"class_get_method_from_name")(is,"get_settings",0); if(g) getters("UnityEngine.InputSystem","InputSettings",call(g,0,0)); }
    fflush(out);
}
__attribute__((constructor)) static void install(void){ const char *p=getenv("ASK"); if(!p) return; out=fopen(p,"w");
    [NSTimer scheduledTimerWithTimeInterval:.25 repeats:YES block:^(NSTimer *t){ @try{tick();}@catch(id e){} }]; }
