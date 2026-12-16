// The game as a program: fixed time step, inputs at exact frames, internal state per frame, as fast as the machine goes.
//   SIM=<script> DRIVE_OUT=<folder>   (native/air.sh <label> SIM=<name>)      result: state.tsv, one line per frame
// Script: the first lines declare what is read every frame, then actions by frame, counted from the moment scene 3 is ready:
//   watch <Class.field>            any field of the first live object of that class (float, int, bool, vectors)
//   draw <0|1>                     draw every frame (0: only the simulation)
//   step <seconds>                 simulated time per frame (1/60)        fast <0|1>   run without waiting for a display
//   <frame> down|up <keycode> | <frame> look <x> <y> | <frame> press|release <button> | <frame> shot <name> | <frame> quit
#define install install_ask
#define tick tick_ask
#include "ask.m"
#undef tick
#undef install
#define install install_drive
#define call call_drive
#include "drive.m"
#undef install
#undef call
extern P ask_call(P,P,P *);
typedef struct {int frame; char op[16]; double a,b; char name[64];} Act; static Act acts[4096]; static int nacts,cur;
typedef struct {char cls[96],field[96]; P obj; int off,tag; char type[64];} Watch; static Watch w[64]; static int nw;
static int skip_draw=1; static double step=1/60.; static int fast=1,base=-1,frame_no; static FILE *state; static double t0;
static void *native(const char *icall){ P (*r)(const char *)=sym("resolve_icall"); P s=r?r(icall):0; return s?*(P *)s:0; }   // the bridge's slot starts with the engine's function
static P any_class(const char *name){ size_t n; P *a=C(P *,"domain_get_assemblies")(C(P,"domain_get")(),&n); const char *sp[]={"QuadrillionCarrots","TryMyGames.GameSettings","UnityEngine","","ECM2","QuadrillionCarrots.Rendering","QuadrillionCarrots.UI"};
    for(int k=0;k<7;k++){ P x=klass(sp[k],name); if(x) return x; } return 0; }
static void resolve(Watch *x){ P k=any_class(x->cls); if(!k){fprintf(stderr,"sim: no class %s\n",x->cls); x->off=-1; return;}
    P f=C(P,"class_get_field_from_name")(k,x->field); if(!f){fprintf(stderr,"sim: no field %s.%s\n",x->cls,x->field); x->off=-1; return;}
    x->off=C(int,"field_get_offset")(f); P t=C(P,"field_get_type")(f); x->tag=C(int,"type_get_type")(t); snprintf(x->type,64,"%s",C(char *,"type_get_name")(t));
    P ns=0; x->obj=find(C(const char *,"class_get_namespace")(k),x->cls); if(!x->obj) fprintf(stderr,"sim: no live %s\n",x->cls); }
static void read_one(Watch *x){ if(!x->obj||x->off<0){fprintf(state,"\t-");return;} char *v=(char *)x->obj+x->off;
    if(strstr(x->type,"Vector2")) fprintf(state,"\t%g,%g",((float *)v)[0],((float *)v)[1]); else if(strstr(x->type,"Vector3")) fprintf(state,"\t%g,%g,%g",((float *)v)[0],((float *)v)[1],((float *)v)[2]);
    else if(x->tag==12) fprintf(state,"\t%g",*(float *)v); else if(x->tag==13) fprintf(state,"\t%g",*(double *)v); else if(x->tag==2) fprintf(state,"\t%d",*v); else if(x->tag==8||x->tag==0x11) fprintf(state,"\t%d",*(int *)v); else fprintf(state,"\t%p",*(P *)v); }
static void before(void){
    if(base<0) return; int f=frame_no-base;
    for(;cur<nacts&&acts[cur].frame<=f;cur++){ Act *a=&acts[cur];
        if(!strcmp(a->op,"down")||!strcmp(a->op,"up")) key(a->a,a->op[0]=='d');
        else if(!strcmp(a->op,"look")) mouse(kCGEventMouseMoved,a->a,a->b,0);
        else if(!strcmp(a->op,"press")) mouse(a->a?kCGEventRightMouseDown:kCGEventLeftMouseDown,0,0,a->a); else if(!strcmp(a->op,"release")) mouse(a->a?kCGEventRightMouseUp:kCGEventLeftMouseUp,0,0,a->a);
        else if(!strcmp(a->op,"shot")) shot=[[NSString stringWithFormat:@"%s.png",a->name] retain];
        else if(!strcmp(a->op,"quit")){ fprintf(stderr,"sim: %d frames in %.2f s\n",f,CACurrentMediaTime()-t0); fclose(state); [NSApp terminate:nil]; } }
}
static void after(void){
    frame_no++;
    if(!lib){ for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW); }
    if(lib && fast && base>=0 && frame_no%30==0){ static void (*rate)(int),(*sync)(int); if(!rate){ rate=native("UnityEngine.Application::set_targetFrameRate"); sync=native("UnityEngine.QualitySettings::set_vSyncCount"); fprintf(stderr,"sim: rate %p sync %p\n",rate,sync);} static int off=-2; static P k; if(off==-2){ k=klass("UnityEngine.Rendering","OnDemandRendering"); off=k?0:-1; }
        if(k){ P f=C(P,"class_get_field_from_name")(k,"m_RenderFrameInterval"); int n=skip_draw?1000000:1; if(f) C(void,"field_static_set_value")(f,&n); else {fprintf(stderr,"sim: no render interval field\n"); k=0;} }
        if(rate) rate(-1); if(sync) sync(0); }
    if(frame_no==60){ [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidBecomeActiveNotification object:NSApp]; [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:win()]; }
    if(base<0){ if(frame_no%10) return;
        if(loaded(3)){ static int since; if(!since) since=frame_no; if(frame_no-since<300) return; base=frame_no; t0=CACurrentMediaTime(); void (*dt)(float)=native("UnityEngine.Time::set_captureDeltaTime"); fprintf(stderr,"sim: farm at frame %d, step %p\n",base,dt); if(dt) dt(step);
            fprintf(state,"frame\tms"); for(int i=0;i<nw;i++){resolve(w+i); fprintf(state,"\t%s.%s",w[i].cls,w[i].field);} fputc('\n',state); }
        return; }
    static double last; double t=CACurrentMediaTime(); fprintf(state,"%d\t%.2f",frame_no-base,last?(t-last)*1e3:0); last=t; for(int i=0;i<nw;i++) read_one(w+i); fputc('\n',state);
}
static IMP update;
static void one(id s,SEL c){ before(); ((void(*)(id,SEL))update)(s,c); after(); }
static void frame(id s,SEL c){ static int busy; if(busy) return; busy=1; one(s,c);
    if(fast && base>=0) for(double t=CACurrentMediaTime();CACurrentMediaTime()-t<.1;) { @autoreleasepool{ for(NSEvent *e;(e=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]);) [NSApp sendEvent:e]; one(s,c); } }
    busy=0; }
__attribute__((constructor)) static void install(void){ const char *p=getenv("SIM"); if(!p) return; FILE *f=fopen(p,"r"); if(!f){fprintf(stderr,"sim: no %s\n",p);return;} char l[256];
    while(fgets(l,256,f)){ Act a={0}; char x[128],y[128]; double d;
        if(sscanf(l,"watch %95[^.].%95s",x,y)==2){strcpy(w[nw].cls,x);strcpy(w[nw++].field,y);} else if(sscanf(l,"step %lf",&d)==1) step=d; else if(sscanf(l,"fast %lf",&d)==1) fast=d; else if(sscanf(l,"draw %lf",&d)==1) skip_draw=!d;
        else if(sscanf(l,"%d %15s",&a.frame,a.op)==2){ if(!strcmp(a.op,"shot")) sscanf(l,"%*d %*s %63s",a.name); else sscanf(l,"%*d %*s %lf %lf",&a.a,&a.b); acts[nacts++]=a; } } fclose(f);
    outdir=[@(getenv("DRIVE_OUT")?:".") retain]; disk=dispatch_queue_create("sim",0); epoch=CACurrentMediaTime(); hook_present(); state=fopen([outdir stringByAppendingString:@"/state.tsv"].UTF8String,"w");
    static id awake; awake=[[NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated|NSActivityLatencyCritical reason:@"test"] retain];
    class_replaceMethod(CAMetalLayer.class,@selector(nextDrawable),(IMP)next,"@@:"); class_replaceMethod(NSApplication.class,@selector(isActive),(IMP)yes,"c@:"); class_replaceMethod(NSApplication.class,@selector(keyWindow),(IMP)keywin,"@@:"); class_replaceMethod(NSWindow.class,@selector(isKeyWindow),(IMP)yes,"c@:"); class_replaceMethod(NSWindow.class,@selector(isMainWindow),(IMP)yes,"c@:");
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n){ dispatch_async(dispatch_get_global_queue(0,0),^{play(@[@"scene 2",@"enter 3"]);});
        unsigned k; Class *all=objc_copyClassList(&k); SEL u=sel_registerName("UpdatePlayer"); for(unsigned i=0;i<k;i++){ unsigned m; Method *ms=class_copyMethodList(all[i],&m); for(unsigned j=0;j<m;j++) if(method_getName(ms[j])==u){ fprintf(stderr,"sim: %s UpdatePlayer\n",class_getName(all[i])); update=method_setImplementation(ms[j],(IMP)frame);} free(ms);} }];
}
