// Plays a script inside the game with no screen: for the Air's background session (native/air.sh), where windows never reach a display.
// The layer hands out textures of its own instead of drawables, the app believes it is in front, and input comes from the script.
// CAMetalDisplayLink is replaced by a 60 Hz glass that behaves like the real one: an update per refresh with a drawable to be shown two
// refreshes later, three drawables, a picture stays on the glass until the next one, a late picture waits for the next refresh.
// DRIVE_OUT/frames.tsv: one line per frame shown (seconds): update, main thread done, GPU start, GPU end, asked for, shown.
// DRIVE=<script file> DRIVE_OUT=<folder>. One action per line; the clock of a block starts when its scene is loaded:
//   scene <n>                wait until build scene n is loaded (the player's log says "loaded=")
//   continue                 call the menu's own Continue (MenuScreen::dgp in build 27552034) and wait for the farm; keys depend on a focus this session may not have
//   wait <s> | key <code> <hold s> | down <code> | up <code> | button <0|1> <hold s> | look <counts x> <counts y> <seconds>
//   shot <name> | film <name> <frames> <every n frames> | cursor <x 0..1> <y 0..1> | click <x> <y> | say <text> | gc | quit
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
static NSString *outdir; static _Atomic int presented; static dispatch_queue_t disk;
static NSString *film; static int film_left,film_every,film_n; static NSString *shot;
#define HZ 60.
enum {MAXSLOTS=8}; static int SLOTS=3;   // DRIVE_SLOTS=<n>: drawables in the off-screen pool (CAMetalLayer gives 3)
static struct {id<MTLTexture> t; _Atomic int busy;} pool[MAXSLOTS];
static double epoch,last_shown=-1; static int held=-1; static os_unfair_lock glass_lock=OS_UNFAIR_LOCK_INIT; static FILE *timeline; static _Atomic int starved;
static double refresh(double t){ return epoch+ceil((t-epoch)*HZ-1e-3)/HZ; }   // first refresh at or after t
@interface DriveDrawable:NSObject <CAMetalDrawable> @property(retain) id<MTLTexture> texture; @property(assign) CAMetalLayer *layer; @property(nonatomic) CFTimeInterval presentedTime; @property(nonatomic) NSUInteger drawableID;
@property int slot; @property BOOL asked; @property double update,done,target; @property(retain) NSMutableArray *handlers; @end
@implementation DriveDrawable
-(void)present{ self.asked=YES; presented++; [self shown:CACurrentMediaTime() from:0]; } -(void)presentAtTime:(CFTimeInterval)t{[self present];} -(void)presentAfterMinimumDuration:(CFTimeInterval)t{[self present];}
-(void)addPresentedHandler:(MTLDrawablePresentedHandler)h{ @synchronized(self){ if(!self.handlers) self.handlers=[NSMutableArray array]; [self.handlers addObject:[[h copy] autorelease]]; } }
-(void)shown:(double)gpu_end from:(double)gpu_start{   // the GPU is done: when does it reach the glass, and which texture does that free
    os_unfair_lock_lock(&glass_lock);
    double t=refresh(MAX(gpu_end,self.target)); if(t<last_shown+.5/HZ) t=last_shown+1/HZ; last_shown=t; int old=held; held=self.slot;
    if(timeline) fprintf(timeline,"%.5f\t%.5f\t%.5f\t%.5f\t%.5f\t%.5f\n",self.update,self.done,gpu_start,gpu_end,self.target,t);
    os_unfair_lock_unlock(&glass_lock);
    double wait=MAX(0,t-CACurrentMediaTime()); self.presentedTime=t; [self retain];
    dispatch_after(dispatch_time(0,wait*1e9),dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE,0),^{ if(old>=0) pool[old].busy=0; for(MTLDrawablePresentedHandler h in self.handlers) h(self); [self release]; });
}
-(void)dealloc{ if(!self.asked) pool[self.slot].busy=0; self.texture=nil; self.handlers=nil; [super dealloc]; }
@end
static void save(id<MTLCommandBuffer> b,id<MTLTexture> t,NSString *name,float quality){
    NSUInteger w=t.width,h=t.height,row=w*4; id<MTLBuffer> m=[t.device newBufferWithLength:row*h options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> e=[b blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(w,h,1) toBuffer:m destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row*h]; [e endEncoding];
    BOOL bgra=t.pixelFormat==MTLPixelFormatBGRA8Unorm||t.pixelFormat==MTLPixelFormatBGRA8Unorm_sRGB; NSUInteger pf=t.pixelFormat;
    NSString *path=[[outdir stringByAppendingPathComponent:name] retain];
    [b addCompletedHandler:^(id<MTLCommandBuffer> c){ dispatch_async(disk,^{ @autoreleasepool{
        BOOL ten=pf==MTLPixelFormatBGR10A2Unorm||pf==MTLPixelFormatRGB10A2Unorm;
        if(ten){uint32_t *p=m.contents; BOOL rgb=pf==MTLPixelFormatRGB10A2Unorm; for(size_t i=0;i<w*h;i++){uint32_t v=p[i],a=v>>2&255,g=v>>12&255,z=v>>22&255; p[i]=rgb?z|g<<8|a<<16:a|g<<8|z<<16;}}
        CGColorSpaceRef s=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef x=CGBitmapContextCreate(m.contents,w,h,8,row,s,(bgra||ten?kCGBitmapByteOrder32Little|kCGImageAlphaNoneSkipFirst:kCGBitmapByteOrder32Big|kCGImageAlphaNoneSkipLast)); CGImageRef i=CGBitmapContextCreateImage(x);
        CGImageDestinationRef d=CGImageDestinationCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path],[path hasSuffix:@"png"]?CFSTR("public.png"):CFSTR("public.jpeg"),1,0);
        CGImageDestinationAddImage(d,i,(CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality:@(quality)}); CGImageDestinationFinalize(d);
        CFRelease(d);CGImageRelease(i);CGContextRelease(x);CGColorSpaceRelease(s);[m release];[path release]; } }); }];
}
static DriveDrawable *take(CAMetalLayer *l){
    static unsigned n; CGSize z=l.drawableSize; int k=-1; for(int i=0;i<SLOTS;i++){int no=0; if(atomic_compare_exchange_strong(&pool[i].busy,&no,1)){k=i;break;}} if(k<0) return nil;
    id<MTLTexture> t=pool[k].t;
    if(!t||t.width!=(NSUInteger)z.width||t.height!=(NSUInteger)z.height||t.pixelFormat!=l.pixelFormat){
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:l.pixelFormat width:z.width height:z.height mipmapped:NO];
        d.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead; d.storageMode=MTLStorageModePrivate; [t release]; pool[k].t=t=[l.device newTextureWithDescriptor:d];
        fprintf(stderr,"drive: draws %gx%g format %lu\n",z.width,z.height,(unsigned long)l.pixelFormat); }
    DriveDrawable *r=[[DriveDrawable new] autorelease]; r.texture=t; r.layer=l; r.slot=k; r.drawableID=++n; r.update=CACurrentMediaTime(); r.target=r.update; return r;
}
static id next(CAMetalLayer *l,SEL s){ id r; for(int i=0;!(r=take(l))&&i<1000;i++) usleep(1000); return r; }
static void small(id<MTLCommandBuffer> b,id<MTLTexture> t,NSString *name){   // films: 960 wide, so that recording does not change what is measured
    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:960 height:960*t.height/t.width mipmapped:NO]; d.usage=MTLTextureUsageShaderWrite|MTLTextureUsageShaderRead; d.storageMode=MTLStorageModePrivate;
    static MPSImageBilinearScale *m; if(!m) m=[[MPSImageBilinearScale alloc] initWithDevice:t.device]; id<MTLTexture> o=[t.device newTextureWithDescriptor:d];
    [m encodeToCommandBuffer:b sourceTexture:t destinationTexture:o]; save(b,o,name,.8); [o release];
}
static void shown(id<MTLCommandBuffer> b,DriveDrawable *d){
    if(shot){save(b,d.texture,shot,1); [shot release]; shot=nil;}
    if(film_left>0 && presented%film_every==0){ small(b,d.texture,[NSString stringWithFormat:@"%@-%03d.jpg",film,film_n++]); film_left--; }
    presented++; d.asked=YES; d.done=CACurrentMediaTime();
    [b addCompletedHandler:^(id<MTLCommandBuffer> c){ [d shown:c.GPUEndTime from:c.GPUStartTime]; }];
}
// The player's display link
@interface DriveUpdate:NSObject @property(retain) id drawable; @property CFTimeInterval targetTimestamp,targetPresentationTimestamp; @end
@implementation DriveUpdate -(void)dealloc{self.drawable=nil;[super dealloc];} @end
static struct {CAMetalLayer *layer; id me; CFRunLoopTimerRef timer; BOOL paused;} lnk;
static void tick(CFRunLoopTimerRef t,void *x){ @autoreleasepool{
    if(lnk.paused||!lnk.me) return; DriveDrawable *d=take(lnk.layer); if(!d){starved++; return;}
    double now=CACurrentMediaTime(),v=epoch+floor((now-epoch)*HZ)/HZ; DriveUpdate *u=[[DriveUpdate new] autorelease]; u.drawable=d; u.targetTimestamp=v+1/HZ; u.targetPresentationTimestamp=d.target=v+2/HZ;
    [[(CAMetalDisplayLink *)lnk.me delegate] metalDisplayLink:lnk.me needsUpdate:(id)u];
} }
static void hook_link(void){ Class c=CAMetalDisplayLink.class; SEL s=@selector(initWithMetalLayer:); static IMP init; init=method_getImplementation(class_getInstanceMethod(c,s));
    class_replaceMethod(c,s,imp_implementationWithBlock(^id(id x,CAMetalLayer *l){ lnk.layer=[l retain]; return lnk.me=((id(*)(id,SEL,id))init)(x,s,l); }),"@@:@");
    class_replaceMethod(c,@selector(addToRunLoop:forMode:),imp_implementationWithBlock(^(id x,NSRunLoop *r,NSString *m){
        if(!lnk.timer) lnk.timer=CFRunLoopTimerCreate(NULL,CFAbsoluteTimeGetCurrent()+(refresh(CACurrentMediaTime())-CACurrentMediaTime()),1/HZ,0,0,tick,NULL); CFRunLoopAddTimer(r.getCFRunLoop,lnk.timer,(CFStringRef)m); fprintf(stderr,"drive: display link at 60 Hz\n"); }),"v@:@@");
    class_replaceMethod(c,@selector(setPaused:),imp_implementationWithBlock(^(id x,BOOL p){lnk.paused=p;}),"v@:c");
    class_replaceMethod(c,@selector(isPaused),imp_implementationWithBlock(^BOOL(id x){return lnk.paused;}),"c@:");
    class_replaceMethod(c,@selector(invalidate),imp_implementationWithBlock(^(id x){ if(lnk.me==x) lnk.me=nil; if(lnk.timer){CFRunLoopTimerInvalidate(lnk.timer);CFRelease(lnk.timer);lnk.timer=NULL;} }),"v@:"); }
static void hook_present(void){ id b=[[MTLCreateSystemDefaultDevice() newCommandQueue] commandBuffer]; Class c=object_getClass(b);
    for(NSString *n in @[@"presentDrawable:",@"presentDrawable:atTime:",@"presentDrawable:afterMinimumDuration:"]){ SEL s=NSSelectorFromString(n); Method m=class_getInstanceMethod(c,s); IMP old=method_getImplementation(m);
        class_replaceMethod(c,s,imp_implementationWithBlock(^(id x,id d,double t){ if([d isKindOfClass:DriveDrawable.class]){ if(s==@selector(presentDrawable:atTime:)) ((DriveDrawable *)d).target=t; shown(x,d); } else ((void(*)(id,SEL,id,double))old)(x,s,d,t); }),method_getTypeEncoding(m)); } }
static BOOL yes(id x,SEL s){return YES;} static NSWindow *win(void){ for(NSWindow *w in NSApp.windows) if([NSStringFromClass(w.class) containsString:@"Player"]||w.contentView.frame.size.width>600) return w; return nil; }
static id keywin(id a,SEL s){return win();}
static void post(NSEvent *e){ if(e.type==NSEventTypeKeyDown||e.type==NSEventTypeKeyUp) [NSApp sendEvent:e]; else [NSApp postEvent:e atStart:NO]; }   // keys queued by a program are dropped, the window is not really key
static NSEventModifierFlags held_mods;
static NSEventModifierFlags modifier(int code){ switch(code){ case 56: case 60: return NSEventModifierFlagShift; case 59: case 62: return NSEventModifierFlagControl; case 58: case 61: return NSEventModifierFlagOption; case 55: case 54: return NSEventModifierFlagCommand; } return 0; }
static void key(int code,BOOL down){ NSEventModifierFlags m=modifier(code);
    if(m){ held_mods=down?held_mods|m:held_mods&~m;   // a modifier only ever arrives as flagsChanged
        CGEventRef c=CGEventCreateKeyboardEvent(NULL,code,down); CGEventSetType(c,kCGEventFlagsChanged); CGEventSetFlags(c,(CGEventFlags)held_mods); NSEvent *q=[NSEvent eventWithCGEvent:c]; CFRelease(c);
        [NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint modifierFlags:held_mods timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win().windowNumber context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code]?:q]; return; }
    CGEventRef c=CGEventCreateKeyboardEvent(NULL,code,down); NSEvent *q=[NSEvent eventWithCGEvent:c]; CFRelease(c);
    post([NSEvent keyEventWithType:down?NSEventTypeKeyDown:NSEventTypeKeyUp location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win().windowNumber context:nil characters:q.characters?:@"" charactersIgnoringModifiers:q.charactersIgnoringModifiers?:@"" isARepeat:NO keyCode:code]); }
static CGPoint at={.5,.5};
static void mouse(CGEventType t,double dx,double dy,int button){ NSWindow *w=win(); NSRect f=w.frame; CGFloat H=NSScreen.screens.firstObject.frame.size.height; NSRect v=[w convertRectToScreen:w.contentView.frame];
    CGPoint p=CGPointMake(v.origin.x+at.x*v.size.width,H-(v.origin.y+(1-at.y)*v.size.height)); (void)f;
    CGEventRef c=CGEventCreateMouseEvent(NULL,t,p,button); CGEventSetIntegerValueField(c,kCGMouseEventDeltaX,dx); CGEventSetIntegerValueField(c,kCGMouseEventDeltaY,dy);
    CGEventSetDoubleValueField(c,kCGEventUnacceleratedPointerMovementX,dx); CGEventSetDoubleValueField(c,kCGEventUnacceleratedPointerMovementY,dy);
    CGEventSetIntegerValueField(c,(CGEventField)91,w.windowNumber); CGEventSetIntegerValueField(c,(CGEventField)92,w.windowNumber); if(button>=0&&t!=kCGEventMouseMoved) CGEventSetIntegerValueField(c,kCGMouseEventClickState,1);
    post([NSEvent eventWithCGEvent:c]); CFRelease(c); }
static BOOL loaded(int n){ static char b[1<<20]; const char *p=getenv("MAC_LOG"); FILE *f=fopen(p,"r"); if(!f) return NO; fseek(f,0,SEEK_END); long z=ftell(f); fseek(f,z>4000?z-4000:0,SEEK_SET); size_t r=fread(b,1,sizeof b-1,f); b[r]=0; fclose(f);
    char *q=NULL,*x=b; while((x=strstr(x,"loaded="))) q=x++; if(!q) return NO; char *e=strchr(q,'\n'); if(!e) return NO; *e=0; char w[9]; snprintf(w,9," %d",n); x=strstr(q,w); return x && !(x[strlen(w)]>='0'&&x[strlen(w)]<='9'); }
static void game_call(const char *ns,const char *cls,const char *method){   // on the first object of that class, through the game's IL2CPP
    typedef void *P; void *lib=NULL; for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW); if(!lib) return;
    #define I(n) ((P(*)())dlsym(lib,"il2cpp_" n))
    size_t n; P *a=I("domain_get_assemblies")(I("domain_get")(),&n),k=0,o=0; for(size_t i=0;i<n;i++){ P im=I("assembly_get_image")(a[i]); if(!k) k=I("class_from_name")(im,ns,cls); if(!o) o=I("class_from_name")(im,"UnityEngine","Object"); }
    if(!k||!o) return; P ex=0,ty=I("type_get_object")(I("class_get_type")(k)),all=I("runtime_invoke")(I("class_get_method_from_name")(o,"FindObjectsOfTypeAll",1),0,(P[]){ty},&ex);
    if(!all||ex||!((unsigned(*)(P))dlsym(lib,"il2cpp_array_length"))(all)){ fprintf(stderr,"drive: no %s yet\n",cls); return; }
    P m=I("class_get_method_from_name")(k,method,0); if(!m){ fprintf(stderr,"drive: no %s::%s, its name changes with each build (native/tools/methods.py)\n",cls,method); return; }
    I("runtime_invoke")(m,((P *)all)[4],0,&ex); fprintf(stderr,"drive: %s::%s%s\n",cls,method,ex?" threw":""); }
static void static_call(const char *ns,const char *cls,const char *getter,const char *method){   // for objects that are not UnityEngine.Object: reached through a static getter
    typedef void *P; void *lib=NULL; for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW); if(!lib) return;
    size_t n; P *a=I("domain_get_assemblies")(I("domain_get")(),&n),k=0; for(size_t i=0;i<n&&!k;i++) k=I("class_from_name")(I("assembly_get_image")(a[i]),ns,cls);
    P g=k?I("class_get_method_from_name")(k,getter,0):0,ex=0,o=g?I("runtime_invoke")(g,0,0,&ex):0; if(!o||ex){ fprintf(stderr,"drive: no %s.%s yet\n",cls,getter); return; }
    P m=0; for(P c=I("object_get_class")(o);c&&!m;c=I("class_get_parent")(c)) m=I("class_get_method_from_name")(c,method,0); if(!m){ fprintf(stderr,"drive: no %s\n",method); return; }
    double t=CACurrentMediaTime(); I("runtime_invoke")(m,o,0,&ex); fprintf(stderr,"drive: %s.%s()->%s %.1f ms%s\n",cls,getter,method,(CACurrentMediaTime()-t)*1e3,ex?" threw":""); }
static void main_do(void (^b)(void)){ dispatch_sync(dispatch_get_main_queue(),b); }
void drive_shot(const char *name){ NSString *n=[[@(name) stringByAppendingString:@".png"] retain]; main_do(^{shot=n;}); for(int i=0;shot&&i<300;i++) usleep(10000); dispatch_sync(disk,^{}); }   // for gpulab: waits until it is on disk
static void play(NSArray *lines){
    for(NSString *line in lines){ @autoreleasepool{ NSArray *a=[[line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length>0"]];
        if(!a.count||[line hasPrefix:@"#"]) continue; NSString *c=a[0]; double av[4]={0},*v=av; for(int i=1;i<MIN(5,(int)a.count);i++) v[i-1]=[a[i] doubleValue];
        fprintf(stderr,"drive: %.2f frame %d %s\n",CACurrentMediaTime(),presented,line.UTF8String);
        if([c isEqual:@"scene"]) while(!loaded(v[0])) usleep(200000);
        else if([c isEqual:@"continue"]){ int k=0; while(!loaded(3)&&k++<60){ if(k%10==1) main_do(^{ game_call("QuadrillionCarrots.UI","MenuScreen","dgp"); }); usleep(500000); } if(!loaded(3)){ fprintf(stderr,"drive: the farm did not load\n"); main_do(^{[NSApp terminate:nil];}); return; } }
        else if([c isEqual:@"wait"]) usleep(v[0]*1e6);
        else if([c isEqual:@"call"]&&a.count>3) main_do(^{ game_call([a[1] UTF8String],[a[2] UTF8String],[a[3] UTF8String]); });   // call <namespace> <class> <method>: on its first object
        else if([c isEqual:@"callon"]&&a.count>4) main_do(^{ static_call([a[1] UTF8String],[a[2] UTF8String],[a[3] UTF8String],[a[4] UTF8String]); });   // callon <namespace> <class> <static getter> <method>: QuadrillionCarrots Game get_World btg = autosave
        else if([c isEqual:@"calli"]&&a.count>4){ void *lib=NULL; for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW);   // calli <namespace> <class> <static method> <int>...: what it returns for each
            if(lib) main_do(^{ typedef void *P;
                #define J(n) ((P(*)())dlsym(lib,"il2cpp_" n))
                size_t n; P *as=J("domain_get_assemblies")(J("domain_get")(),&n),k=0; for(size_t i=0;i<n&&!k;i++) k=J("class_from_name")(J("assembly_get_image")(as[i]),[a[1] UTF8String],[a[2] UTF8String]);
                P m=k?J("class_get_method_from_name")(k,[a[3] UTF8String],1):0; if(!m){ fprintf(stderr,"drive: calli: no %s.%s::%s\n",[a[1] UTF8String],[a[2] UTF8String],[a[3] UTF8String]); return; }
                for(NSUInteger j=4;j<a.count;j++){ int x=[a[j] intValue]; P ex=0; P r=J("runtime_invoke")(m,0,(P[]){&x},&ex); fprintf(stderr,"drive: calli %s(%d) = %d%s\n",[a[3] UTF8String],x,r&&!ex?*(int *)J("object_unbox")(r):-999999,ex?" threw":""); }
                #undef J
            }); }
        else if([c isEqual:@"rpint"]&&a.count>2){ void *lib=NULL; for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW);   // rpint <method> <int>: on the active render pipeline asset
            if(lib) main_do(^{ typedef void *P;
                #define J(n) ((P(*)())dlsym(lib,"il2cpp_" n))
                size_t n; P *as=J("domain_get_assemblies")(J("domain_get")(),&n),k=0; for(size_t i=0;i<n&&!k;i++) k=J("class_from_name")(J("assembly_get_image")(as[i]),"UnityEngine.Rendering","GraphicsSettings");
                P ex=0,rp=k?J("runtime_invoke")(J("class_get_method_from_name")(k,"get_currentRenderPipeline",0),0,0,&ex):0; if(!rp){ fprintf(stderr,"drive: rpint: no pipeline asset\n"); return; }
                P m=0; for(P c=J("object_get_class")(rp);c&&!m;c=J("class_get_parent")(c)) m=J("class_get_method_from_name")(c,[a[1] UTF8String],1);
                int x=[a[2] intValue]; if(m) J("runtime_invoke")(m,rp,(P[]){&x},&ex); fprintf(stderr,"drive: rpint %s(%d)%s\n",[a[1] UTF8String],x,!m?" not found":ex?" threw":"");
                #undef J
            }); }
        else if([c isEqual:@"rpfloat"]&&a.count>2){ void *lib=NULL; for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW);   // rpfloat <method> <float>: on the active render pipeline asset
            if(lib) main_do(^{ typedef void *P;
                #define J(n) ((P(*)())dlsym(lib,"il2cpp_" n))
                size_t n; P *as=J("domain_get_assemblies")(J("domain_get")(),&n),k=0; for(size_t i=0;i<n&&!k;i++) k=J("class_from_name")(J("assembly_get_image")(as[i]),"UnityEngine.Rendering","GraphicsSettings");
                P ex=0,rp=k?J("runtime_invoke")(J("class_get_method_from_name")(k,"get_currentRenderPipeline",0),0,0,&ex):0; if(!rp){ fprintf(stderr,"drive: rpfloat: no pipeline asset\n"); return; }
                P m=0; for(P c=J("object_get_class")(rp);c&&!m;c=J("class_get_parent")(c)) m=J("class_get_method_from_name")(c,[a[1] UTF8String],1);
                float x=[a[2] floatValue]; if(m) J("runtime_invoke")(m,rp,(P[]){&x},&ex); fprintf(stderr,"drive: rpfloat %s(%g)%s\n",[a[1] UTF8String],x,!m?" not found":ex?" threw":"");
                #undef J
            }); }
        else if([c isEqual:@"gc"]){ void *lib=NULL; for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW);   // a full collection of the game's heap, timed
            void (*collect)(int)=lib?dlsym(lib,"il2cpp_gc_collect"):NULL; int64_t (*used)(void)=lib?dlsym(lib,"il2cpp_gc_get_used_size"):NULL;
            if(collect) main_do(^{ double t=CACurrentMediaTime(); collect(0); fprintf(stderr,"drive: gc %.1f ms, heap in use %.0f MB\n",(CACurrentMediaTime()-t)*1e3,used?used()/1e6:-1.); }); }
        else if([c isEqual:@"gcstress"]){ void *lib=NULL; for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW);   // gcstress <seconds>: one incremental collection after another, a slice every 4 ms
            void (*start)(void)=lib?dlsym(lib,"il2cpp_gc_start_incremental_collection"):NULL; int (*little)(void)=lib?dlsym(lib,"il2cpp_gc_collect_a_little"):NULL; bool (*off)(void)=lib?dlsym(lib,"il2cpp_gc_is_disabled"):NULL;
            if(!start||!little||!off){ fprintf(stderr,"drive: gcstress: no collector\n"); continue; }
            __block int slices=0,cycles=0,going=0; double end=CACurrentMediaTime()+v[0]; while(CACurrentMediaTime()<end){ main_do(^{ if(!going){ start(); going=1; } slices++; if(!little()){ cycles++; going=0; } }); usleep(4000); }
            fprintf(stderr,"drive: gcstress %d slices, %d cycles, collector disabled=%d\n",slices,cycles,off()); }
        else if([c isEqual:@"key"]){ main_do(^{key(v[0],YES);}); usleep(v[1]*1e6); main_do(^{key(v[0],NO);}); }
        else if([c isEqual:@"down"]||[c isEqual:@"up"]) main_do(^{key(v[0],[c isEqual:@"down"]);});
        else if([c isEqual:@"cursor"]) main_do(^{at=CGPointMake(v[0],v[1]); mouse(kCGEventMouseMoved,1,0,0);});
        else if([c isEqual:@"button"]||[c isEqual:@"click"]){ BOOL k=[c isEqual:@"click"]; int r=k?0:v[0]; if(k){main_do(^{at=CGPointMake(v[0],v[1]); mouse(kCGEventMouseMoved,1,0,0);}); usleep(150000);}
            main_do(^{mouse(r?kCGEventRightMouseDown:kCGEventLeftMouseDown,0,0,r);}); usleep(k?100000:v[1]*1e6); main_do(^{mouse(r?kCGEventRightMouseUp:kCGEventLeftMouseUp,0,0,r);}); }
        else if([c isEqual:@"look"]){ int n=MAX(1,v[2]*120); double x=0,y=0; for(int i=1;i<=n;i++){ double nx=round(v[0]*i/n),ny=round(v[1]*i/n),dx=nx-x,dy=ny-y; x=nx;y=ny; main_do(^{mouse(kCGEventMouseMoved,dx,dy,0);}); usleep(1e6/120); } }
        else if([c isEqual:@"shot"]) main_do(^{shot=[[a[1] stringByAppendingString:@".png"] retain];});
        else if([c isEqual:@"film"]) main_do(^{film=[a[1] retain]; film_every=MAX(1,v[2]); film_n=0; film_left=v[1];});
        else if([c isEqual:@"live"]){ NSUInteger at=0; NSString *f=[outdir stringByAppendingPathComponent:a[1]]; for(;;){ usleep(50000); NSString *t=[NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil]; NSRange r=[t rangeOfString:@"\n" options:0 range:NSMakeRange(MIN(at,t.length),t.length-MIN(at,t.length))]; if(!t||r.location==NSNotFound) continue; NSString *l=[t substringWithRange:NSMakeRange(at,r.location-at)]; at=r.location+1; if([l isEqual:@"end"]) break; play(@[l]); } }
        else if([c isEqual:@"quit"]){ dispatch_sync(disk,^{}); sleep(1); fprintf(stderr,"drive: refreshes without a free drawable %d\n",starved); if(timeline) fflush(timeline); main_do(^{[NSApp terminate:nil];}); }
        else { BOOL (*lab)(const char *)=dlsym(RTLD_DEFAULT,"lab_command"); if(!lab||!lab(line.UTF8String)) fprintf(stderr,"drive: ? %s\n",line.UTF8String); }
    } }
}
__attribute__((constructor)) static void install(void){ const char *p=getenv("DRIVE"); if(!p) return;
    outdir=[@(getenv("DRIVE_OUT")?:".") retain]; if(getenv("DRIVE_SLOTS")) SLOTS=MAX(1,MIN(MAXSLOTS,atoi(getenv("DRIVE_SLOTS")))); epoch=CACurrentMediaTime(); static id awake; awake=[[NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated|NSActivityLatencyCritical reason:@"test"] retain]; timeline=fopen([outdir stringByAppendingPathComponent:@"frames.tsv"].UTF8String,"w"); if(!getenv("DRIVE_REAL")){ hook_present(); if(!getenv("DRIVE_NOLINK")) hook_link(); }   /* DRIVE_NOLINK=1: the player's link is left to Startup (glass.h), which then asks this layer for drawables */   /* DRIVE_REAL=1: the real display link and glass (shot and frames.tsv are off; box.bin records the frames) */ disk=dispatch_queue_create("drive",0);
    NSArray *lines=[[[NSString stringWithContentsOfFile:@(p) encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"] retain];
    if(!getenv("DRIVE_REAL")) class_replaceMethod(CAMetalLayer.class,@selector(nextDrawable),(IMP)next,"@@:");
    class_replaceMethod(NSApplication.class,@selector(isActive),(IMP)yes,"c@:"); class_replaceMethod(NSApplication.class,@selector(keyWindow),(IMP)keywin,"@@:");
    class_replaceMethod(NSWindow.class,@selector(isKeyWindow),(IMP)yes,"c@:"); class_replaceMethod(NSWindow.class,@selector(isMainWindow),(IMP)yes,"c@:");
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n){
        dispatch_after(dispatch_time(0,2e9),dispatch_get_main_queue(),^{ [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidBecomeActiveNotification object:NSApp]; NSWindow *w=win(); if(w) [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:w]; });
        dispatch_async(dispatch_get_global_queue(0,0),^{play(lines);}); }];
}
