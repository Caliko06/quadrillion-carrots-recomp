// Loaded into the official player before it starts (DYLD_INSERT_LIBRARIES, see launch.c).
#import <AppKit/AppKit.h>
#include <AudioUnit/AudioUnit.h>
#include <objc/runtime.h>
#include <stdio.h>
#include <pthread.h>
#include <time.h>

// W64_MUTE=1 (tests): the game mixes and plays as usual, every buffer is measured and then zeroed before the device.
static OSStatus hush(void *ctx,AudioUnitRenderActionFlags *flags,const AudioTimeStamp *t,UInt32 bus,UInt32 n,AudioBufferList *b){
    static float peak; static unsigned frames,secs;
    if(!(*flags&kAudioUnitRenderAction_PostRender) || !b) return noErr;
    for(UInt32 i=0;i<b->mNumberBuffers;i++){
        float *s=b->mBuffers[i].mData;
        if(!s) continue;
        for(UInt32 k=0;k<b->mBuffers[i].mDataByteSize/4;k++) if(fabsf(s[k])>peak) peak=fabsf(s[k]);
        memset(s,0,b->mBuffers[i].mDataByteSize);
    }
    if((frames+=n)>=48000*5){ fprintf(stderr,"macplayer: sound t=%us peak=%.3f (muted)\n",secs+=5,peak); peak=0; frames=0; }
    return noErr;
}
static OSStatus start_audio(AudioUnit unit){
    if(getenv("W64_MUTE")){
        OSStatus e=AudioUnitAddRenderNotify(unit,hush,NULL);
        fprintf(stderr,"macplayer: audio output muted (%d)\n",(int)e);
        if(e) return noErr;   // cannot guarantee silence: do not start it
    }
    return AudioOutputUnitStart(unit);
}
__attribute__((used,section("__DATA,__interpose")))
static const struct {void *replacement,*original;} sound={start_audio,AudioOutputUnitStart};

// MAC_PSO=1: log every Metal library and pipeline the player makes, and how long the render thread waited for it.
#import <Metal/Metal.h>
static double ms(uint64_t since){return (clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-since)/1e6;}
static void made(const char *what,NSString *name,uint64_t since){
    fprintf(stderr,"macplayer: made %s %.1f ms main=%d t=%.3f %s\n",what,ms(since),pthread_main_np(),since/1e9,name.UTF8String?:"");
}
static void log_pipelines(void){
    Class c=object_getClass(MTLCreateSystemDefaultDevice());
    #define WRAP(sel_,type,args,call,what,name) { SEL s=@selector(sel_); Method m=class_getInstanceMethod(c,s); \
        type (*old)args=(void *)method_getImplementation(m); \
        class_replaceMethod(c,s,imp_implementationWithBlock(call),method_getTypeEncoding(m)); }
    WRAP(newLibraryWithSource:options:error:,id,(id,SEL,id,id,NSError **),
        ^id(id d,NSString *src,id o,NSError **e){uint64_t t=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);id r=old(d,s,src,o,e);made("library",nil,t);return r;},,)
    WRAP(newRenderPipelineStateWithDescriptor:error:,id,(id,SEL,id,NSError **),
        ^id(id d,MTLRenderPipelineDescriptor *p,NSError **e){uint64_t t=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);id r=old(d,s,p,e);made("pipeline",p.label,t);return r;},,)
}

#include <os/lock.h>
#include <dlfcn.h>
#include "blackbox.h"
#include "burstsym.h"
#include "shadercache.h"
#include "metalopt.h"
#include "input.h"
#include "pacing.h"
#include "glass.h"
#include "vquery.h"
#include "gcboot.h"

// Optional 8 GB Mac RAM saver (only when MAC_LOWMEM=1, set by launch.c on <=8 GB Macs):
// lowers texture mipmap limit by 1 (saves ~1.5-2 GB IOAccelerator VRAM) and enables texture streaming.
static void apply_lowmem_tier(void) {
    if (!getenv("MAC_LOWMEM")) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        void *lib = NULL;
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *n = _dyld_get_image_name(i);
            if (n && strstr(n, "GameAssembly.dylib")) { lib = dlopen(n, RTLD_NOLOAD | RTLD_NOW); break; }
        }
        if (!lib) return;
        typedef void *P;
        P (*dom_get)(void) = dlsym(lib, "il2cpp_domain_get");
        P *(*dom_as)(P, size_t *) = dlsym(lib, "il2cpp_domain_get_assemblies");
        P (*as_img)(P) = dlsym(lib, "il2cpp_assembly_get_image");
        P (*cls_name)(P, const char *, const char *) = dlsym(lib, "il2cpp_class_from_name");
        P (*meth_name)(P, const char *, int) = dlsym(lib, "il2cpp_class_get_method_from_name");
        P (*inv)(P, P, P *, P *) = dlsym(lib, "il2cpp_runtime_invoke");
        if (!dom_get || !dom_as || !as_img || !cls_name || !meth_name || !inv) return;
        P dom = dom_get(); size_t na = 0;
        P *as = dom_as(dom, &na), qs = 0;
        for (size_t i = 0; i < na && !qs; i++) qs = cls_name(as_img(as[i]), "UnityEngine", "QualitySettings");
        if (qs) {
            P m1 = meth_name(qs, "set_globalTextureMipmapLimit", 1);
            int lim = 1; P ex = 0;
            if (m1) inv(m1, 0, (P[]){&lim}, &ex);
            P m2 = meth_name(qs, "set_streamingMipmapsActive", 1);
            uint8_t on = 1; ex = 0;
            if (m2) inv(m2, 0, (P[]){&on}, &ex);
            fprintf(stderr, "macplayer: low-memory tier applied (globalTextureMipmapLimit=1, streamingMipmapsActive=1)\n");
        }
    });
}

// The player variation has no MainMenu.nib. Bind Unity's own application and delegate, and give it a minimal menu
// (without one, Cmd-Q does nothing).
static int launch(int argc,const char **argv){
    @autoreleasepool {
        NSApplication *app=[NSClassFromString(@"PlayerApplication") sharedApplication];
        static id delegate;
        delegate=[NSClassFromString(@"PlayerAppDelegate") new];
        if(!app || !delegate) abort();
        app.delegate=delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSMenu *bar=[NSMenu new],*menu=[NSMenu new];
        [menu addItemWithTitle:@"Ocultar" action:@selector(hide:) keyEquivalent:@"h"];
        [menu addItemWithTitle:@"Salir" action:@selector(terminate:) keyEquivalent:@"q"];
        NSMenuItem *item=[NSMenuItem new];
        item.submenu=menu;
        [bar addItem:item];
        app.mainMenu=bar;
        box_install();
        burstsym_install();
        input_install();
        id<MTLDevice> gpu=MTLCreateSystemDefaultDevice();
        if(!getenv("MAC_NOSHADERCACHE")) shaders_install(gpu,[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Shaders"]);
        id<MTLCommandBuffer> sample=[[gpu newCommandQueue] commandBuffer];
        if(!getenv("MAC_NOMETALOPT")) metalopt_install(gpu,sample);
        box_cbtrace(sample);
        glass_install(sample);   // before pacing: pacing wraps its present
        pacing_install(sample,glass.link_hooked);
        if(getenv("MAC_PSO")) log_pipelines();
        apply_lowmem_tier();
        [app run];
    }
    return 0;
}
__attribute__((used,section("__DATA,__interpose")))
static const struct {void *replacement,*original;} startup={launch,NSApplicationMain};
