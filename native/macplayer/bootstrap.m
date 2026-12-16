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

// The player reads -[NSEvent deltaX/Y], which carries macOS pointer acceleration. The Windows game gets raw mouse
// counts, so the same hand movement must always turn the camera by the same angle.
static CGFloat (*delta_x)(NSEvent *,SEL),(*delta_y)(NSEvent *,SEL);
static CGFloat raw(NSEvent *e,CGFloat accelerated,CGEventField field){
    switch(e.type){
        case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged:
        case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged: break;
        default: return accelerated;
    }
    CGEventRef c=e.CGEvent;
    if(!c) return accelerated;
    double x=CGEventGetDoubleValueField(c,kCGEventUnacceleratedPointerMovementX);
    double y=CGEventGetDoubleValueField(c,kCGEventUnacceleratedPointerMovementY);
    if(x==0 && y==0) return accelerated;   // synthetic events do not fill the raw fields
    return field==kCGEventUnacceleratedPointerMovementX?x:y;
}
static CGFloat raw_x(NSEvent *e,SEL s){return raw(e,delta_x(e,s),kCGEventUnacceleratedPointerMovementX);}
static CGFloat raw_y(NSEvent *e,SEL s){return raw(e,delta_y(e,s),kCGEventUnacceleratedPointerMovementY);}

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
        if(!getenv("MAC_ACCEL")){
            delta_x=(void *)method_setImplementation(class_getInstanceMethod(NSEvent.class,@selector(deltaX)),(IMP)raw_x);
            delta_y=(void *)method_setImplementation(class_getInstanceMethod(NSEvent.class,@selector(deltaY)),(IMP)raw_y);
        }
        if(getenv("MAC_PSO")) log_pipelines();
        [app run];
    }
    return 0;
}
__attribute__((used,section("__DATA,__interpose")))
static const struct {void *replacement,*original;} startup={launch,NSApplicationMain};
