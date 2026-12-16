// Plays a script inside the game with no screen: for the Air's background session (native/air.sh), where windows never reach a display.
// The layer hands out textures of its own instead of drawables, the app believes it is in front, and input comes from the script.
// DRIVE=<script file> DRIVE_OUT=<folder>. One action per line; the clock of a block starts when its scene is loaded:
//   scene <n>                wait until build scene n is loaded (the player's log says "loaded=")
//   wait <s> | key <code> <hold s> | down <code> | up <code> | button <0|1> <hold s> | look <counts x> <counts y> <seconds>
//   shot <name> | film <name> <frames> <every n frames> | cursor <x 0..1> <y 0..1> | click <x> <y> | say <text> | quit
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>
static NSString *outdir; static _Atomic int presented; static dispatch_queue_t disk;
static NSString *film; static int film_left,film_every,film_n; static NSString *shot;
@interface DriveDrawable:NSObject <CAMetalDrawable> @property(retain) id<MTLTexture> texture; @property(assign) CAMetalLayer *layer; @property CFTimeInterval presentedTime; @property NSUInteger drawableID; @end
@implementation DriveDrawable
-(void)present{presented++;} -(void)presentAtTime:(CFTimeInterval)t{presented++;} -(void)presentAfterMinimumDuration:(CFTimeInterval)t{presented++;}
-(void)addPresentedHandler:(MTLDrawablePresentedHandler)h{self.presentedTime=CACurrentMediaTime(); h(self);}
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
static id next(CAMetalLayer *l,SEL s){
    static id<MTLTexture> pool[3]; static unsigned n; CGSize z=l.drawableSize; unsigned k=n%3;
    if(!pool[k]||pool[k].width!=(NSUInteger)z.width||pool[k].height!=(NSUInteger)z.height||pool[k].pixelFormat!=l.pixelFormat){
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:l.pixelFormat width:z.width height:z.height mipmapped:NO];
        d.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead; d.storageMode=MTLStorageModePrivate; [pool[k] release]; pool[k]=[l.device newTextureWithDescriptor:d];
        if(!k) fprintf(stderr,"drive: draws %gx%g format %lu\n",z.width,z.height,(unsigned long)l.pixelFormat); }
    static double last; double t=CACurrentMediaTime(),w=last+1/60.-t; if(w>0&&w<.02) usleep(w*1e6); last=CACurrentMediaTime();   // a 60 Hz display
    DriveDrawable *r=[[DriveDrawable new] autorelease]; r.texture=pool[k]; r.layer=l; r.drawableID=++n; return r;
}
static void shown(id<MTLCommandBuffer> b,DriveDrawable *d){
    if(shot){save(b,d.texture,shot,1); [shot release]; shot=nil;}
    if(film_left>0 && presented%film_every==0){ save(b,d.texture,[NSString stringWithFormat:@"%@-%03d.jpg",film,film_n++],.8); film_left--; }
    presented++;
}
static void hook_present(void){ static dispatch_once_t o; dispatch_once(&o,^{ id b=[[MTLCreateSystemDefaultDevice() newCommandQueue] commandBuffer]; Class c=object_getClass(b);
    for(NSString *n in @[@"presentDrawable:",@"presentDrawable:atTime:",@"presentDrawable:afterMinimumDuration:"]){ SEL s=NSSelectorFromString(n); Method m=class_getInstanceMethod(c,s); IMP old=method_getImplementation(m);
        class_replaceMethod(c,s,imp_implementationWithBlock(^(id x,id d,double t){ if([d isKindOfClass:DriveDrawable.class]) shown(x,d); else ((void(*)(id,SEL,id,double))old)(x,s,d,t); }),method_getTypeEncoding(m)); } }); }
static BOOL yes(id x,SEL s){return YES;} static NSWindow *win(void){ for(NSWindow *w in NSApp.windows) if([NSStringFromClass(w.class) containsString:@"Player"]||w.contentView.frame.size.width>600) return w; return nil; }
static id keywin(id a,SEL s){return win();}
static void post(NSEvent *e){ [NSApp sendEvent:e]; }
static void key(int code,BOOL down){ CGEventRef c=CGEventCreateKeyboardEvent(NULL,code,down); NSEvent *q=[NSEvent eventWithCGEvent:c]; CFRelease(c);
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
static void main_do(void (^b)(void)){ dispatch_sync(dispatch_get_main_queue(),b); }
static void play(NSArray *lines){
    for(NSString *line in lines){ @autoreleasepool{ NSArray *a=[[line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length>0"]];
        if(!a.count||[line hasPrefix:@"#"]) continue; NSString *c=a[0]; double av[4]={0},*v=av; for(int i=1;i<MIN(5,(int)a.count);i++) v[i-1]=[a[i] doubleValue];
        fprintf(stderr,"drive: %.2f frame %d %s\n",CACurrentMediaTime(),presented,line.UTF8String);
        if([c isEqual:@"scene"]) while(!loaded(v[0])) usleep(200000);
        else if([c isEqual:@"wait"]) usleep(v[0]*1e6);
        else if([c isEqual:@"key"]){ main_do(^{key(v[0],YES);}); usleep(v[1]*1e6); main_do(^{key(v[0],NO);}); }
        else if([c isEqual:@"down"]||[c isEqual:@"up"]) main_do(^{key(v[0],[c isEqual:@"down"]);});
        else if([c isEqual:@"cursor"]) main_do(^{at=CGPointMake(v[0],v[1]); mouse(kCGEventMouseMoved,1,0,0);});
        else if([c isEqual:@"button"]||[c isEqual:@"click"]){ BOOL k=[c isEqual:@"click"]; int r=k?0:v[0]; if(k){main_do(^{at=CGPointMake(v[0],v[1]); mouse(kCGEventMouseMoved,1,0,0);}); usleep(150000);}
            main_do(^{mouse(r?kCGEventRightMouseDown:kCGEventLeftMouseDown,0,0,r);}); usleep(k?100000:v[1]*1e6); main_do(^{mouse(r?kCGEventRightMouseUp:kCGEventLeftMouseUp,0,0,r);}); }
        else if([c isEqual:@"look"]){ int n=MAX(1,v[2]*120); double x=0,y=0; for(int i=1;i<=n;i++){ double nx=round(v[0]*i/n),ny=round(v[1]*i/n),dx=nx-x,dy=ny-y; x=nx;y=ny; main_do(^{mouse(kCGEventMouseMoved,dx,dy,0);}); usleep(1e6/120); } }
        else if([c isEqual:@"shot"]) main_do(^{shot=[[a[1] stringByAppendingString:@".png"] retain];});
        else if([c isEqual:@"film"]) main_do(^{film=[a[1] retain]; film_every=MAX(1,v[2]); film_n=0; film_left=v[1];});
        else if([c isEqual:@"quit"]){ dispatch_sync(disk,^{}); sleep(1); main_do(^{[NSApp terminate:nil];}); }
    } }
}
__attribute__((constructor)) static void install(void){ const char *p=getenv("DRIVE"); if(!p) return;
    outdir=[@(getenv("DRIVE_OUT")?:".") retain]; disk=dispatch_queue_create("drive",0);
    NSArray *lines=[[[NSString stringWithContentsOfFile:@(p) encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"] retain];
    class_replaceMethod(CAMetalLayer.class,@selector(nextDrawable),(IMP)next,"@@:");
    class_replaceMethod(NSApplication.class,@selector(isActive),(IMP)yes,"c@:"); class_replaceMethod(NSApplication.class,@selector(keyWindow),(IMP)keywin,"@@:");
    class_replaceMethod(NSWindow.class,@selector(isKeyWindow),(IMP)yes,"c@:"); class_replaceMethod(NSWindow.class,@selector(isMainWindow),(IMP)yes,"c@:");
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n){
        hook_present();
        dispatch_after(dispatch_time(0,2e9),dispatch_get_main_queue(),^{ [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidBecomeActiveNotification object:NSApp]; NSWindow *w=win(); if(w) [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:w]; });
        dispatch_async(dispatch_get_global_queue(0,0),^{play(lines);}); }];
}
