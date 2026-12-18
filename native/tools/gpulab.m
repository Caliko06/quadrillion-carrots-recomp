// A GPU laboratory inside the running game: the same frozen frame, drawn over and over, with one thing changed every other frame.
// Commands come from drive.m (script lines, or `live <file>`: lines appended to a file while the game runs):
//   freeze <0|1>            Time.timeScale through the game's own IL2CPP
//   passes <n>              n sampled frames: every pass with its vertex and fragment time, draws and pipelines
//   ablate <pass> <n>       what each pipeline of a pass costs: n sampled frames without its draws against n with them, interleaved
//   alt <folder> <n>        <folder>/<hash>.metal replaces the shader source <hash> every other sampled frame; prints both times
//   grab <pipeline> <name>   everything the fragment shader of a full screen pipeline (#n in `list`) reads, to DRIVE_OUT/<name>/ (native/tools/passbench.m replays it)
//                           an empty file called `nofragment` in the folder drops the fragment shader of depth passes that do not need one
//   use <a|b>               stay on one side (for pictures); `use -` goes back to alternating
// Results go to DRIVE_OUT/lab.txt, sources to DRIVE_OUT/msl/<hash>.metal. Pass times are stage boundary timestamps (medians, ms).
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdatomic.h>
static NSString *dir; static FILE *out; static id<MTLCounterSet> tsset; static id<MTLDevice> gpu;
static char kState,kConst,kHash,kPass,kBuf; static NSMapTable *psos; static NSMutableDictionary *opts;   // pso -> info
static _Atomic int frame,every=3,want; static _Atomic char side='a',forced; static void *_Atomic skip;
static NSMutableArray *samples; static void *_Atomic grab; static NSString *grabdir; static NSMutableDictionary *state; static _Atomic int grabbed;
@interface Info:NSObject{@public MTLRenderPipelineDescriptor *d; NSString *vs,*fs,*label; id alt,z; int n;} @end @implementation Info @end
// a depth only pass (shadow map): which cascade the draws go to, counted by distinct viewports; zfar swaps in the pipeline without fragment function there
@interface ZS:NSObject{@public int cas,nvp; double lx,ly; id req;} @end @implementation ZS @end
static char kZ; static _Atomic int zmask,vplog; static _Atomic long zdraws[8],blits,blitbytes,blitsp,rtpriv;
@interface Pass:NSObject{@public NSString *desc; double v,f,s,e; int idx; long draws,inst; NSMutableArray *ps; void *cur; } @end
@implementation Pass -(void)dealloc{[desc release];[ps release];[super dealloc];} @end
@interface Buf:NSObject{@public id<MTLCounterSampleBuffer> sb; int n,frame; char side; NSMutableArray *passes;} @end
@implementation Buf -(void)dealloc{[sb release];[passes release];[super dealloc];} @end
#define HOOK(c,sel_,type,args,...) { static type (*old)args; SEL s=@selector(sel_); Method m=class_getInstanceMethod(c,s); if(m){ old=(void *)method_getImplementation(m); class_replaceMethod(c,s,imp_implementationWithBlock((__VA_ARGS__)),method_getTypeEncoding(m)); } else fprintf(stderr,"gpulab: no %s\n",sel_getName(s)); }
static NSString *hash(NSString *s){ @autoreleasepool{ unsigned char d[32]; NSData *u=[s dataUsingEncoding:NSUTF8StringEncoding]; CC_SHA256(u.bytes,(CC_LONG)u.length,d); return [[NSString alloc] initWithFormat:@"%02x%02x%02x%02x%02x%02x%02x%02x",d[0],d[1],d[2],d[3],d[4],d[5],d[6],d[7]]; } }
static NSString *of(id f){ return objc_getAssociatedObject(f,&kHash)?:@"-"; }
static void finish(Buf *b){
    NSData *data=[b->sb resolveCounterRange:NSMakeRange(0,b->n*4)]; const MTLCounterResultTimestamp *t=data.bytes; if(!t) return;
    for(Pass *p in b->passes){ uint64_t x[4]; for(int k=0;k<4;k++){x[k]=t[p->idx*4+k].timestamp; if(x[k]==MTLCounterErrorValue) x[k]=0;}
        p->v=x[0]&&x[1]>x[0]?(x[1]-x[0])/1e6:0; p->f=x[2]&&x[3]>x[2]?(x[3]-x[2])/1e6:0; }
    @synchronized(samples){ [samples addObject:b]; }
}
static Buf *buf_for(id<MTLCommandBuffer> cb){
    Buf *b=objc_getAssociatedObject(cb,&kBuf); if(b) return b->n<64?b:nil;
    if(want<=0||frame%every) return nil;
    MTLCounterSampleBufferDescriptor *d=[[MTLCounterSampleBufferDescriptor new] autorelease]; d.counterSet=tsset; d.storageMode=MTLStorageModeShared; d.sampleCount=256; NSError *e=nil;
    id sb=[gpu newCounterSampleBufferWithDescriptor:d error:&e]; if(!sb){fprintf(stderr,"gpulab: %s\n",e.localizedDescription.UTF8String);return nil;}
    b=[[Buf new] autorelease]; b->sb=sb; b->frame=frame; b->side=side; b->passes=[NSMutableArray new]; objc_setAssociatedObject(cb,&kBuf,b,OBJC_ASSOCIATION_RETAIN);
    [cb addCompletedHandler:^(id<MTLCommandBuffer> c){finish(b);}]; return b;
}
static void attachment(NSMutableString *s,const char *n,MTLRenderPassAttachmentDescriptor *a){ id<MTLTexture> t=a.texture; if(!t) return; static const char *L[]={"dc","load","clear"},*S[]={"dc","store","resolve","store+resolve","?","?"};
    [s appendFormat:@"%s:%lux%lu/f%lu/l%lu.%lu/u%lx/sm%lu%s %s-%s; ",n,t.width,t.height,(unsigned long)t.pixelFormat,a.level,a.slice,(unsigned long)t.usage,(unsigned long)t.storageMode,t.sampleCount>1?"/msaa":"",L[a.loadAction],S[a.storeAction]]; }
// what is bound, followed only while a grab is armed
static void put(id e,NSString *k,id v){ if(!grab||!v) return; @synchronized(state){ id ek=[NSValue valueWithPointer:e]; NSMutableDictionary *d=state[ek]; if(!d) d=state[ek]=[NSMutableDictionary dictionary]; d[k]=v; } }
static void save_bindings(id e){ NSDictionary *d; @synchronized(state){ d=[[state[[NSValue valueWithPointer:e]] copy] autorelease]; } grab=NULL; NSFileManager *m=NSFileManager.defaultManager; [m createDirectoryAtPath:grabdir withIntermediateDirectories:YES attributes:nil error:nil]; NSMutableString *t=[NSMutableString string]; NSMutableArray *tex=[NSMutableArray array];
    for(NSString *k in d){ id v=d[k]; NSString *f=[grabdir stringByAppendingPathComponent:k];
        if([k hasPrefix:@"b"]){ if([v isKindOfClass:NSData.class]){ [v writeToFile:f atomically:NO]; [t appendFormat:@"%@ bytes %lu\n",k,[v length]]; } else { id<MTLBuffer> b=v[0]; NSUInteger o=[v[1] unsignedIntegerValue]; if(b.storageMode==MTLStorageModePrivate){[t appendFormat:@"%@ private\n",k];continue;} NSUInteger n=MIN(b.length-o,65536); [[NSData dataWithBytes:(char *)b.contents+o length:n] writeToFile:f atomically:NO]; [t appendFormat:@"%@ buffer %lu of %lu\n",k,n,b.length]; } }
        else if([k hasPrefix:@"t"]) [tex addObject:@[k,v]]; }
    static id<MTLCommandQueue> q; if(!q) q=[gpu newCommandQueue]; NSString *g=[grabdir retain]; [t retain]; [tex retain];
    dispatch_after(dispatch_time(0,0),dispatch_get_global_queue(0,0),^{ for(NSArray *p in tex){ id<MTLTexture> x=p[1]; NSUInteger pf=x.pixelFormat,bpp=pf==MTLPixelFormatRGBA16Float?8:pf==MTLPixelFormatRGBA32Float?16:pf==MTLPixelFormatR8Unorm||pf==MTLPixelFormatA8Unorm?1:pf==MTLPixelFormatR16Float||pf==MTLPixelFormatRG8Unorm?2:4; if(pf==MTLPixelFormatRG32Float) bpp=8;
            BOOL flat=x.textureType==MTLTextureType2D&&pf<130; [t appendFormat:@"%@ texture format %lu %lux%lu bytes %lu%s\n",p[0],pf,x.width,x.height,bpp,flat?"":" not saved"]; if(!flat) continue; NSUInteger row=(x.width*bpp+255)&~255ul; id<MTLBuffer> b=[gpu newBufferWithLength:row*x.height options:MTLResourceStorageModeShared]; id<MTLCommandBuffer> c=[q commandBuffer]; id<MTLBlitCommandEncoder> w=[c blitCommandEncoder];
            [w copyFromTexture:x sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(x.width,x.height,1) toBuffer:b destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row*x.height]; [w endEncoding]; [c commit]; [c waitUntilCompleted]; FILE *o=fopen([g stringByAppendingPathComponent:p[0]].UTF8String,"w"); for(NSUInteger y=0;y<x.height;y++) fwrite((char *)b.contents+y*row,bpp,x.width,o); fclose(o); [b release]; }
        [t writeToFile:[g stringByAppendingPathComponent:@"bindings.txt"] atomically:NO encoding:NSUTF8StringEncoding error:nil]; grabbed=1; }); }
static inline BOOL draw(id e,NSUInteger inst){ if(zmask&&want>0){ ZS *z=objc_getAssociatedObject(e,&kZ); if(z) zdraws[z->cas&7]++; } if(grab){ id c=objc_getAssociatedObject(e,&kState); if([c pointerValue]==grab) save_bindings(e); } Pass *p=objc_getAssociatedObject(e,&kPass); if(!p) return YES; p->draws++; p->inst+=inst; return !(skip&&side=='b'&&p->cur==skip); }
static void hook_encoder(Class c){
    #define KEY(k,i) [NSString stringWithFormat:@k "%lu",(unsigned long)(i)]
    HOOK(c,setFragmentTexture:atIndex:,void,(id,SEL,id,NSUInteger),^(id e,id t,NSUInteger i){ if(grab&&t) put(e,KEY("t",i),t); old(e,s,t,i); })
    HOOK(c,setFragmentTextures:withRange:,void,(id,SEL,id const *,NSRange),^(id e,id const *t,NSRange r){ if(grab) for(NSUInteger i=0;i<r.length;i++) if(t[i]) put(e,KEY("t",r.location+i),t[i]); old(e,s,t,r); })
    HOOK(c,setFragmentBuffer:offset:atIndex:,void,(id,SEL,id,NSUInteger,NSUInteger),^(id e,id b,NSUInteger o,NSUInteger i){ if(grab&&b) put(e,KEY("b",i),@[b,@(o)]); old(e,s,b,o,i); })
    HOOK(c,setFragmentBuffers:offsets:withRange:,void,(id,SEL,id const *,NSUInteger const *,NSRange),^(id e,id const *b,NSUInteger const *o,NSRange r){ if(grab) for(NSUInteger i=0;i<r.length;i++) if(b[i]) put(e,KEY("b",r.location+i),@[b[i],@(o[i])]); old(e,s,b,o,r); })
    HOOK(c,setFragmentBufferOffset:atIndex:,void,(id,SEL,NSUInteger,NSUInteger),^(id e,NSUInteger o,NSUInteger i){ if(grab){ id v; @synchronized(state){ v=state[[NSValue valueWithPointer:e]][KEY("b",i)]; } if([v isKindOfClass:NSArray.class]) put(e,KEY("b",i),@[v[0],@(o)]); } old(e,s,o,i); })
    HOOK(c,setFragmentBytes:length:atIndex:,void,(id,SEL,const void *,NSUInteger,NSUInteger),^(id e,const void *b,NSUInteger n,NSUInteger i){ if(grab) put(e,KEY("b",i),[NSData dataWithBytes:b length:n]); old(e,s,b,n,i); })
    HOOK(c,setRenderPipelineState:,void,(id,SEL,id),^(id e,id ps){ if(grab) objc_setAssociatedObject(e,&kState,[NSValue valueWithPointer:ps],OBJC_ASSOCIATION_RETAIN); Pass *p=objc_getAssociatedObject(e,&kPass); if(p){ p->cur=ps; NSValue *v=[NSValue valueWithPointer:ps]; if(![p->ps containsObject:v]) [p->ps addObject:v]; }
        if(side=='b'&&!skip){ Info *i; @synchronized(psos){ i=[psos objectForKey:ps]; } if(i&&i->alt) ps=i->alt; }
        ZS *z=objc_getAssociatedObject(e,&kZ); if(z){ z->req=ps; if(zmask&&side=='b'&&(zmask>>z->cas&1)){ Info *i; @synchronized(psos){ i=[psos objectForKey:ps]; } if(i&&i->z) ps=i->z; } } old(e,s,ps); })
    HOOK(c,setViewport:,void,(id,SEL,MTLViewport),^(id e,MTLViewport v){ old(e,s,v); ZS *z=objc_getAssociatedObject(e,&kZ); if(!z) return;
        if(!z->nvp||v.originX!=z->lx||v.originY!=z->ly){ z->cas=z->nvp++; z->lx=v.originX; z->ly=v.originY; if(vplog<12){ vplog++; fprintf(out,"shadow viewport %d: %g %g %gx%g\n",z->cas,v.originX,v.originY,v.width,v.height); fflush(out); } if(z->req) [e setRenderPipelineState:z->req]; } })
    HOOK(c,setDepthStoreAction:,void,(id,SEL,MTLStoreAction),^(id e,MTLStoreAction a){ Pass *p=objc_getAssociatedObject(e,&kPass); if(p&&[p->desc isKindOfClass:NSMutableString.class]) [(NSMutableString *)p->desc appendFormat:@"[d-store %lu]",(unsigned long)a]; old(e,s,a); })
    HOOK(c,setStencilStoreAction:,void,(id,SEL,MTLStoreAction),^(id e,MTLStoreAction a){ Pass *p=objc_getAssociatedObject(e,&kPass); if(p&&[p->desc isKindOfClass:NSMutableString.class]) [(NSMutableString *)p->desc appendFormat:@"[s-store %lu]",(unsigned long)a]; old(e,s,a); })
    HOOK(c,setColorStoreAction:atIndex:,void,(id,SEL,MTLStoreAction,NSUInteger),^(id e,MTLStoreAction a,NSUInteger i){ Pass *p=objc_getAssociatedObject(e,&kPass); if(p&&[p->desc isKindOfClass:NSMutableString.class]) [(NSMutableString *)p->desc appendFormat:@"[c%lu-store %lu]",(unsigned long)i,(unsigned long)a]; old(e,s,a,i); })
    HOOK(c,drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:,void,(id,SEL,NSUInteger,NSUInteger,NSUInteger,NSUInteger,NSUInteger),^(id e,NSUInteger t,NSUInteger a,NSUInteger n,NSUInteger i,NSUInteger b){ if(draw(e,i)) old(e,s,t,a,n,i,b); })
    HOOK(c,drawPrimitives:vertexStart:vertexCount:,void,(id,SEL,NSUInteger,NSUInteger,NSUInteger),^(id e,NSUInteger t,NSUInteger a,NSUInteger n){ if(draw(e,1)) old(e,s,t,a,n); })
    HOOK(c,drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:,void,(id,SEL,NSUInteger,NSUInteger,NSUInteger,id,NSUInteger,NSUInteger,NSInteger,NSUInteger),^(id e,NSUInteger t,NSUInteger n,NSUInteger it,id ib,NSUInteger o,NSUInteger i,NSInteger bv,NSUInteger bi){ if(draw(e,i)) old(e,s,t,n,it,ib,o,i,bv,bi); })
    HOOK(c,drawPrimitives:vertexStart:vertexCount:instanceCount:,void,(id,SEL,NSUInteger,NSUInteger,NSUInteger,NSUInteger),^(id e,NSUInteger t,NSUInteger a,NSUInteger n,NSUInteger i){ if(draw(e,i)) old(e,s,t,a,n,i); })
    HOOK(c,drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:,void,(id,SEL,NSUInteger,NSUInteger,NSUInteger,id,NSUInteger),^(id e,NSUInteger t,NSUInteger n,NSUInteger it,id ib,NSUInteger o){ if(draw(e,1)) old(e,s,t,n,it,ib,o); })
    HOOK(c,drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:,void,(id,SEL,NSUInteger,NSUInteger,NSUInteger,id,NSUInteger,NSUInteger),^(id e,NSUInteger t,NSUInteger n,NSUInteger it,id ib,NSUInteger o,NSUInteger i){ if(draw(e,i)) old(e,s,t,n,it,ib,o,i); })
    HOOK(c,drawPrimitives:indirectBuffer:indirectBufferOffset:,void,(id,SEL,NSUInteger,id,NSUInteger),^(id e,NSUInteger t,id b,NSUInteger o){ if(draw(e,0)) old(e,s,t,b,o); })
    HOOK(c,drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:indirectBufferOffset:,void,(id,SEL,NSUInteger,NSUInteger,id,NSUInteger,id,NSUInteger),^(id e,NSUInteger t,NSUInteger it,id ib,NSUInteger io,id b,NSUInteger o){ if(draw(e,0)) old(e,s,t,it,ib,io,b,o); })
}
static void hook_buffer(Class c){
    HOOK(c,renderCommandEncoderWithDescriptor:,id,(id,SEL,id),^id(id cb,MTLRenderPassDescriptor *d){ Buf *b=buf_for(cb); Pass *p=nil;
        if(b||skip){ p=[[Pass new] autorelease]; p->ps=[NSMutableArray new]; if(b){ p->idx=b->n++; [b->passes addObject:p]; MTLRenderPassSampleBufferAttachmentDescriptor *a=d.sampleBufferAttachments[0]; a.sampleBuffer=b->sb;
            a.startOfVertexSampleIndex=p->idx*4; a.endOfVertexSampleIndex=p->idx*4+1; a.startOfFragmentSampleIndex=p->idx*4+2; a.endOfFragmentSampleIndex=p->idx*4+3;
            NSMutableString *x=[NSMutableString new]; for(int i=0;i<8;i++){char n[4]; snprintf(n,4,"c%d",i); attachment(x,n,d.colorAttachments[i]);} attachment(x,"d",d.depthAttachment); attachment(x,"s",d.stencilAttachment); p->desc=x; } }
        id e=old(cb,s,d); if(b) d.sampleBufferAttachments[0].sampleBuffer=nil;
        id<MTLTexture> dt=d.depthAttachment.texture; if(dt&&!d.colorAttachments[0].texture&&dt.width==dt.height&&dt.width>=1024) objc_setAssociatedObject(e,&kZ,[[ZS new] autorelease],OBJC_ASSOCIATION_RETAIN); static dispatch_once_t o; dispatch_once(&o,^{hook_encoder(object_getClass(e));}); if(p) objc_setAssociatedObject(e,&kPass,p,OBJC_ASSOCIATION_RETAIN); return e; })
    HOOK(c,computeCommandEncoderWithDispatchType:,id,(id,SEL,MTLDispatchType),^id(id<MTLCommandBuffer> cb,MTLDispatchType t){ Buf *b=buf_for(cb); if(!b) return old(cb,s,t); Pass *p=[[Pass new] autorelease]; p->idx=b->n++; p->desc=@"compute"; p->ps=[NSMutableArray new]; [b->passes addObject:p];
        MTLComputePassDescriptor *d=[MTLComputePassDescriptor computePassDescriptor]; d.dispatchType=t; d.sampleBufferAttachments[0].sampleBuffer=b->sb; d.sampleBufferAttachments[0].startOfEncoderSampleIndex=p->idx*4+2; d.sampleBufferAttachments[0].endOfEncoderSampleIndex=p->idx*4+3; return [cb computeCommandEncoderWithDescriptor:d]; })
    HOOK(c,blitCommandEncoder,id,(id,SEL),^id(id cb){ id e=old(cb,s); static dispatch_once_t o; dispatch_once(&o,^{ Class k=object_getClass(e);
        HOOK(k,copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:,void,(id,SEL,id,NSUInteger,id,NSUInteger,NSUInteger),^(id x,id<MTLBuffer> a,NSUInteger ao,id<MTLBuffer> b,NSUInteger bo,NSUInteger n){ if(want>0){ blits++; blitbytes+=n; if(a.storageMode==MTLStorageModeShared&&b.storageMode==MTLStorageModePrivate) blitsp+=n; } old(x,s,a,ao,b,bo,n); }) }); return e; })
    HOOK(c,presentDrawable:,void,(id,SEL,id),^(id cb,id d){ old(cb,s,d); int f=++frame; if(want>0&&f%every==0) want--; char z=forced; side=z?z:(f/every)%2?'b':'a'; })
}
static void hook_device(Class c){
    HOOK(c,newLibraryWithSource:options:error:,id,(id,SEL,NSString *,id,NSError **),^id(id d,NSString *src,MTLCompileOptions *o,NSError **e){ id l=old(d,s,src,o,e); if(!l) return l; NSString *h=hash(src); objc_setAssociatedObject(l,&kHash,h,OBJC_ASSOCIATION_RETAIN);
        @synchronized(opts){ if(!opts[h]){ opts[h]=o?[[o copy] autorelease]:(id)NSNull.null; [src writeToFile:[NSString stringWithFormat:@"%@/msl/%@.metal",dir,h] atomically:NO encoding:NSUTF8StringEncoding error:nil]; } } return l; })
    HOOK(c,newRenderPipelineStateWithDescriptor:error:,id,(id,SEL,id,NSError **),^id(id d,MTLRenderPipelineDescriptor *x,NSError **e){ id p=old(d,s,x,e); if(!p) return p; Info *i=[[Info new] autorelease]; i->d=[x copy]; i->vs=[of(x.vertexFunction) retain]; i->fs=[of(x.fragmentFunction) retain]; i->label=[[NSString stringWithFormat:@"%@",x.label?:@""] retain];
        @synchronized(psos){ i->n=(int)psos.count; [psos setObject:i forKey:p]; } return p; })
    if(getenv("GPULAB_PRIVATE")) HOOK(c,newTextureWithDescriptor:,id,(id,SEL,MTLTextureDescriptor *),^id(id d,MTLTextureDescriptor *x){ if((x.usage&MTLTextureUsageRenderTarget)&&x.storageMode==MTLStorageModeShared){ x=[[x copy] autorelease]; x.storageMode=MTLStorageModePrivate; rtpriv++; } return old(d,s,x); })
    id l=[gpu newLibraryWithSource:@"kernel void k(){}" options:nil error:nil];
    HOOK(object_getClass(l),newFunctionWithName:,id,(id,SEL,id),^id(id x,id n){ id f=old(x,s,n); id h=objc_getAssociatedObject(x,&kHash); if(f&&h) objc_setAssociatedObject(f,&kHash,h,OBJC_ASSOCIATION_RETAIN); return f; })
    HOOK(object_getClass(l),newFunctionWithName:constantValues:error:,id,(id,SEL,id,id,NSError **),^id(id x,id n,id v,NSError **e){ id f=old(x,s,n,v,e); id h=objc_getAssociatedObject(x,&kHash); if(f&&h){ objc_setAssociatedObject(f,&kHash,h,OBJC_ASSOCIATION_RETAIN); objc_setAssociatedObject(f,&kConst,[[v copy] autorelease],OBJC_ASSOCIATION_RETAIN); } return f; })
}
static double median(NSMutableArray *a){ if(!a.count) return 0; [a sortUsingSelector:@selector(compare:)]; return [a[a.count/2] doubleValue]; }
static void collect(int n){ @synchronized(samples){[samples removeAllObjects];} want=n; while(want>0) usleep(20000); usleep(150000); }
// pass k of a frame = k-th pass over all its sampled command buffers
static NSMutableDictionary *table(void){ NSMutableDictionary *t=[NSMutableDictionary dictionary]; @synchronized(samples){ NSMutableDictionary *frames=[NSMutableDictionary dictionary]; for(Buf *b in samples){ id k=@(b->frame); if(!frames[k]) frames[k]=[NSMutableArray array]; [frames[k] addObject:b]; }
    for(id k in frames){ int n=0; double total=0; char sd='a'; for(Buf *b in frames[k]) { sd=b->side; for(Pass *p in b->passes){ NSString *key=[NSString stringWithFormat:@"%03d",n++]; NSMutableDictionary *r=t[key]; if(!r){ r=t[key]=[NSMutableDictionary dictionary]; r[@"p"]=p; for(NSString *q in @[@"av",@"af",@"bv",@"bf"]) r[q]=[NSMutableArray array]; }
        if(((Pass *)r[@"p"])->draws<p->draws&&sd=='a') r[@"p"]=p; [r[[NSString stringWithFormat:@"%cv",sd]] addObject:@(p->v)]; [r[[NSString stringWithFormat:@"%cf",sd]] addObject:@(p->f)]; total+=p->f+p->v; } }
        NSMutableDictionary *r=t[@"sum"]; if(!r){ r=t[@"sum"]=[NSMutableDictionary dictionary]; for(NSString *q in @[@"av",@"af",@"bv",@"bf"]) r[q]=[NSMutableArray array]; } [r[[NSString stringWithFormat:@"%cf",sd]] addObject:@(total)]; } } return t; }
static void names(Pass *p){ for(NSValue *v in p->ps){ Info *i; @synchronized(psos){ i=[psos objectForKey:(id)v.pointerValue]; } if(i) fprintf(out,"        #%d %s vs %s fs %s blend %d%s\n",i->n,i->label.UTF8String,i->vs.UTF8String,i->fs.UTF8String,i->d.colorAttachments[0].blendingEnabled,i->alt?" ALT":""); } }
static void passes(int n,BOOL two,BOOL list){ for(int k=0;k<8;k++) zdraws[k]=0; blits=blitbytes=blitsp=0; int f0=frame; collect(n); int nf=MAX(1,frame-f0);
    fprintf(out,"per frame: blits %.1f, %.1f KB (shared->private %.1f KB); render targets made private %ld; shadow draws by cascade %ld %ld %ld %ld (sampled frames)\n",(double)blits/nf,blitbytes/1024./nf,blitsp/1024./nf,(long)rtpriv,(long)zdraws[0],(long)zdraws[1],(long)zdraws[2],(long)zdraws[3]); NSMutableDictionary *t=table(); for(NSString *k in [t.allKeys sortedArrayUsingSelector:@selector(compare:)]){ NSMutableDictionary *r=t[k]; Pass *p=r[@"p"]; double av=median(r[@"av"]),af=median(r[@"af"]),bv=median(r[@"bv"]),bf=median(r[@"bf"]);
        if(p&&MAX(av+af,bv+bf)<.05&&!list) continue; fprintf(out,"%s  vert %6.2f frag %6.2f",k.UTF8String,av,af); if(two) fprintf(out,"  | b vert %6.2f frag %6.2f",bv,bf); fprintf(out,"  draws %ld inst %ld  %s\n",p?p->draws:0,p?p->inst:0,p?p->desc.UTF8String:""); if(p&&list) names(p); } fflush(out); }
static void set_side(char c){ forced=c; if(c) side=c; }
static void ablate(int k,int n){ set_side('a'); collect(4); Pass *p=[table()[[NSString stringWithFormat:@"%03d",k]][@"p"] retain]; if(!p){fprintf(out,"no pass %d\n",k);return;} set_side(0); NSString *key=[NSString stringWithFormat:@"%03d",k];
    fprintf(out,"ablate %d (%s)\n",k,p->desc.UTF8String); for(NSValue *v in p->ps){ skip=v.pointerValue; collect(n); skip=NULL; NSMutableDictionary *r=table()[key],*z=table()[@"sum"]; Info *i; @synchronized(psos){ i=[psos objectForKey:(id)v.pointerValue]; }
        fprintf(out,"  costs vert %6.2f frag %6.2f all %6.2f  #%d %s vs %s fs %s\n",median(r[@"av"])-median(r[@"bv"]),median(r[@"af"])-median(r[@"bf"]),median(z[@"af"])-median(z[@"bf"]),i?i->n:-1,i?i->label.UTF8String:"",i?i->vs.UTF8String:"",i?i->fs.UTF8String:""); fflush(out); } [p release]; }
static id fn(NSString *folder,NSString *h,id<MTLFunction> was){ NSString *p=[NSString stringWithFormat:@"%@/%@.metal",folder,h],*src=[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil]; if(!src) return nil; static NSMutableDictionary *done; if(!done) done=[NSMutableDictionary new]; NSString *key=hash(src); id l=done[key];
    if(!l){ NSError *e=nil; id o=opts[h]; l=[gpu newLibraryWithSource:src options:o==NSNull.null?nil:o error:&e]; if(!l){fprintf(out,"%s: %s\n",p.UTF8String,e.localizedDescription.UTF8String);return nil;} done[key]=l; } id v=objc_getAssociatedObject(was,&kConst); NSError *e=nil; id f=v?[l newFunctionWithName:was.name constantValues:v error:&e]:[l newFunctionWithName:was.name]; if(!f) fprintf(out,"%s: no function %s\n",p.UTF8String,e.localizedDescription.UTF8String); return f; }
static void alternates(NSString *folder){ int n=0; BOOL nofs=[NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:@"nofragment"]]; NSArray *all; @synchronized(psos){ all=[[psos objectEnumerator] allObjects]; } for(Info *i in all){ i->alt=nil; id f=fn(folder,i->fs,i->d.fragmentFunction),v=fn(folder,i->vs,i->d.vertexFunction);
        BOOL nil_=NO; if(nofs&&i->d.fragmentFunction){ nil_=YES; for(int k=0;k<8;k++) if(i->d.colorAttachments[k].pixelFormat) nil_=NO; NSString *t=nil_?[NSString stringWithContentsOfFile:[NSString stringWithFormat:@"%@/msl/%@.metal",dir,i->fs] encoding:NSUTF8StringEncoding error:nil]:nil; if(!t||[t containsString:@"discard_fragment()"]||[t containsString:@"[[depth("]) nil_=NO; }
        if(!f&&!v&&!nil_) continue; MTLRenderPipelineDescriptor *d=[[i->d copy] autorelease]; d.binaryArchives=nil; if(f) d.fragmentFunction=f; if(nil_) d.fragmentFunction=nil; if(v) d.vertexFunction=v;
        NSError *e=nil; id p=[gpu newRenderPipelineStateWithDescriptor:d options:0 reflection:NULL error:&e]; if(p){i->alt=p;n++;} else fprintf(out,"pipeline: %s\n",e.localizedDescription.UTF8String); } fprintf(out,"%d pipelines replaced from %s\n",n,folder.UTF8String); fflush(out); }
static void timescale(float x){ void *lib=NULL; for(uint32_t i=0;i<_dyld_image_count();i++) if(strstr(_dyld_get_image_name(i),"GameAssembly.dylib")) lib=dlopen(_dyld_get_image_name(i),RTLD_NOLOAD|RTLD_NOW); if(!lib) return; typedef void *P;
    #define I(n) ((P(*)())dlsym(lib,"il2cpp_" n))
    size_t n; P *a=I("domain_get_assemblies")(I("domain_get")(),&n),k=0; for(size_t i=0;i<n&&!k;i++) k=I("class_from_name")(I("assembly_get_image")(a[i]),"UnityEngine","Time"); P m=I("class_get_method_from_name")(k,"set_timeScale",1),ex=0; I("runtime_invoke")(m,0,(P[]){&x},&ex); fprintf(out,"time scale %g%s\n",x,ex?" failed":""); fflush(out); }
// every pipeline of a frame left out in turn, with a picture of each (drive_shot from drive.m): which draw makes what is on screen
static void sweep(const char *tag,int blended){ set_side('a'); collect(2); NSMutableDictionary *t=table(); NSMutableArray *all=[NSMutableArray array],*where=[NSMutableArray array];
    for(NSString *k in [t.allKeys sortedArrayUsingSelector:@selector(compare:)]){ Pass *p=t[k][@"p"]; if(!p) continue; for(NSValue *v in p->ps) if(![all containsObject:v]){ [all addObject:v]; [where addObject:k]; } }
    void (*shoot)(const char *)=dlsym(RTLD_DEFAULT,"drive_shot"); if(!shoot){ fprintf(out,"sweep: no drive_shot\n"); return; }
    set_side('b'); skip=NULL; usleep(300000); char n[300]; snprintf(n,sizeof n,"%s-all",tag); shoot(n);
    for(NSUInteger j=0;j<all.count;j++){ NSValue *v=all[j]; Info *i; @synchronized(psos){ i=[psos objectForKey:(id)v.pointerValue]; } if(!i) continue;
        BOOL b=i->d.colorAttachments[0].blendingEnabled; if(blended&&!b) continue;
        skip=v.pointerValue; usleep(300000); snprintf(n,sizeof n,"%s-%d",tag,i->n); shoot(n); skip=NULL;
        fprintf(out,"sweep %s pass %s #%d %s vs %s fs %s blend %d\n",n,[where[j] UTF8String],i->n,i->label.UTF8String,i->vs.UTF8String,i->fs.UTF8String,b); fflush(out); }
    skip=NULL; set_side(0); }
BOOL lab_command(const char *line){ @autoreleasepool{ char c[32]="",w[512]=""; int n=0; sscanf(line,"%31s",c); if(!out) return NO;
    if(!strcmp(c,"freeze")){ float x=1; sscanf(line,"%*s %f",&x); dispatch_sync(dispatch_get_main_queue(),^{timescale(x?0:1);}); }
    else if(!strcmp(c,"passes")||!strcmp(c,"list")){ n=20; sscanf(line,"%*s %d",&n); set_side('a'); fprintf(out,"== %s\n",line); passes(n,NO,c[0]=='l'); set_side(0); }
    else if(!strcmp(c,"ablate")){ int k=0; n=12; sscanf(line,"%*s %d %d",&k,&n); ablate(k,n); }
    else if(!strcmp(c,"alt")){ n=40; sscanf(line,"%*s %511s %d",w,&n); alternates(@(w)); set_side(0); fprintf(out,"== %s\n",line); passes(n,YES,NO); }
    else if(!strcmp(c,"zfar")){ int m=0; n=24; sscanf(line,"%*s %d %d",&m,&n); int made=0; NSArray *all; @synchronized(psos){ all=[[psos objectEnumerator] allObjects]; }
        for(Info *i in all){ if(i->z||!i->d.fragmentFunction||!i->d.depthAttachmentPixelFormat) continue; BOOL color=NO; for(int k=0;k<8;k++) if(i->d.colorAttachments[k].pixelFormat) color=YES; if(color) continue;
            MTLRenderPipelineDescriptor *d=[[i->d copy] autorelease]; d.binaryArchives=nil; d.fragmentFunction=nil; NSError *e=nil; i->z=[gpu newRenderPipelineStateWithDescriptor:d error:&e]; if(i->z) made++; else fprintf(out,"zfar: %s\n",e.localizedDescription.UTF8String); }
        zmask=m; fprintf(out,"== %s (%d depth only pipelines made)\n",line,made); if(n>0){ set_side(0); passes(n,YES,NO); } }
    else if(!strcmp(c,"grab")){ int k=0; sscanf(line,"%*s %d %511s",&k,w); grabdir=[[dir stringByAppendingPathComponent:@(w)] retain]; void *t=NULL; @synchronized(psos){ for(id p in psos) if(((Info *)[psos objectForKey:p])->n==k) t=p; } grabbed=0; int f=frame; grab=t; while(!grabbed&&frame<f+30) usleep(20000); grab=NULL; @synchronized(state){[state removeAllObjects];} fprintf(out,"grab %d %s\n",k,grabbed?"done":"failed"); }
    else if(!strcmp(c,"sweep")){ int b=0; sscanf(line,"%*s %511s %d",w,&b); sweep(w,b); }
    else if(!strcmp(c,"use")){ sscanf(line,"%*s %511s",w); set_side(w[0]=='-'?0:w[0]); usleep(200000); }
    else return NO; fprintf(out,"-- done %s\n",line); fflush(out); return YES; } }
__attribute__((constructor)) static void install(void){ const char *o=getenv("DRIVE_OUT"); if(!o||!getenv("GPULAB")) return; dir=[@(o) retain]; [NSFileManager.defaultManager createDirectoryAtPath:[dir stringByAppendingString:@"/msl"] withIntermediateDirectories:YES attributes:nil error:nil]; out=fopen([dir stringByAppendingString:@"/lab.txt"].UTF8String,"w");
    samples=[NSMutableArray new]; state=[NSMutableDictionary new]; opts=[NSMutableDictionary new]; psos=[[NSMapTable strongToStrongObjectsMapTable] retain]; set_side('a');
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n){ gpu=MTLCreateSystemDefaultDevice(); for(id<MTLCounterSet> s in gpu.counterSets) if([s.name isEqualToString:MTLCommonCounterSetTimestamp]) tsset=[s retain]; hook_device(object_getClass(gpu)); hook_buffer(object_getClass([[gpu newCommandQueue] commandBuffer])); }]; }
