// Shaders ready before the first launch. The game's Metal shaders are source text: macOS compiles each one the first
// time it is needed (37 s of loading on an empty system cache, plus hitches in play) and forgets them when it clears its cache.
// Two files next to the player carry the results instead (Contents/Resources/Shaders):
//   libraries.bin       records {sha256[16], u64 length, data padded to 16}: compiled libraries by hash of their source
//   pipelines.bin       MTLBinaryArchive: GPU code of every known pipeline (macOS ignores it after a GPU compiler
//                       update and compiles as before)
// Every session appends the libraries it had to compile to libraries.bin (portable, append-only): a new shader stalls once,
// then never again. MAC_SHADERS_FROZEN=1 stops that. MAC_SHADERS_RECORD=1 also records pipelines.bin (GPU-specific).
// Pipelines the bundle's archive misses on this Mac (another GPU, or a macOS whose GPU compiler no longer takes it) are learnt
// the same way, into ~/Library/Application Support/QuadrillionCarrots-Mac/Shaders/pipelines.bin: each compiles once, on the
// first session, then comes from the archive. The file is written beside and renamed, so the copy in use stays mapped intact.
#import <Metal/Metal.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/message.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
typedef struct {uint64_t a,b;} ShaderKey;
typedef struct {ShaderKey key; uint64_t size;} ShaderRecord;
static struct {
    const uint8_t *map; size_t size; uint32_t *slot; unsigned mask;   // open addressing: record offset / 8 + 1 (a 24-byte header keeps records 8-aligned, not 16)
    id<MTLBinaryArchive> archive,fresh; NSURL *archive_url; NSArray *archives; int record,libs; int fd; BOOL dirty; NSMutableSet *added; dispatch_queue_t queue;
    _Atomic int hits,misses,pipe_hits,pipe_misses;
} shaders;

// Any shader or pipeline that takes more than 20 ms to make is logged: a hitch in play that the caches did not cover.
static void shaders_slow(const char *what,double t0,const char *how){ double ms=(CACurrentMediaTime()-t0)*1e3; if(ms>20) fprintf(stderr,"macplayer: %s took %.0f ms at %.2f (%s)\n",what,ms,t0,how); }
static void shaders_index(void){
    unsigned n=0; for(size_t o=0;o+sizeof(ShaderRecord)<=shaders.size;){const ShaderRecord *r=(void *)(shaders.map+o); n++; o+=sizeof *r+(r->size+15&~15ull);}
    shaders.mask=63; while(shaders.mask<n*2) shaders.mask=shaders.mask*2+1;
    shaders.slot=calloc(shaders.mask+1,4);
    for(size_t o=0;o+sizeof(ShaderRecord)<=shaders.size;){
        const ShaderRecord *r=(void *)(shaders.map+o); size_t next=o+sizeof *r+(r->size+15&~15ull);
        if(next>shaders.size) break;   // cut short while recording
        unsigned i=r->key.a&shaders.mask; while(shaders.slot[i]) i=(i+1)&shaders.mask;
        shaders.slot[i]=o/8+1; o=next;
    }
}
static const ShaderRecord *shaders_find(ShaderKey k){
    if(!shaders.slot) return NULL;
    for(unsigned i=k.a&shaders.mask;shaders.slot[i];i=(i+1)&shaders.mask){
        const ShaderRecord *r=(void *)(shaders.map+(shaders.slot[i]-1)*8ull);
        if(r->key.a==k.a && r->key.b==k.b) return r;
    }
    return NULL;
}
static ShaderKey shader_key(NSString *src,MTLCompileOptions *o){
    unsigned char d[32]; CC_SHA256_CTX c; CC_SHA256_Init(&c);
    uint64_t opt[3]={o?(uint64_t)o.languageVersion:0,o?o.fastMathEnabled:1,o?o.preserveInvariance:0};
    CC_SHA256_Update(&c,opt,sizeof opt);
    @autoreleasepool{const char *s=src.UTF8String; CC_SHA256_Update(&c,s,(CC_LONG)strlen(s));}   // called on threads without a pool
    CC_SHA256_Final(d,&c);
    ShaderKey k; memcpy(&k,d,sizeof k); return k;
}
static void shaders_save_library(ShaderKey k,id lib){ @autoreleasepool{
    NSString *p=[NSTemporaryDirectory() stringByAppendingFormat:@"/shader-%016llx%016llx.metallib",k.a,k.b]; NSError *e=nil;
    // private but stable since macOS 11; used only while recording
    if(!((BOOL(*)(id,SEL,id,NSError **))objc_msgSend)(lib,sel_registerName("serializeToURL:error:"),[NSURL fileURLWithPath:p],&e)){NSLog(@"shaders: %@",e);return;}
    NSData *d=[NSData dataWithContentsOfFile:p]; unlink(p.fileSystemRepresentation);
    if(d.length<4 || memcmp(d.bytes,"MTLB",4)) return;
    dispatch_async(shaders.queue,^{
        NSNumber *n=@(k.a); if([shaders.added containsObject:n]) return; [shaders.added addObject:n];
        ShaderRecord r={k,d.length}; size_t pad=d.length+15&~15ull; char *b=calloc(1,sizeof r+pad);
        memcpy(b,&r,sizeof r); memcpy(b+sizeof r,d.bytes,d.length); write(shaders.fd,b,sizeof r+pad); free(b);
    });
}}
static void shaders_save_pipelines(void){
    dispatch_async(shaders.queue,^{
        if(!shaders.dirty) return; shaders.dirty=NO; NSError *e=nil;
        NSURL *tmp=[shaders.archive_url URLByAppendingPathExtension:@"new"];
        if(![shaders.fresh serializeToURL:tmp error:&e]) NSLog(@"shaders: archive %@",e);
        else rename(tmp.fileSystemRepresentation,shaders.archive_url.fileSystemRepresentation);
    });
}
static void shaders_install(id<MTLDevice> dev,NSString *dir){
    shaders.record=getenv("MAC_SHADERS_RECORD")!=NULL; shaders.libs=shaders.record||!getenv("MAC_SHADERS_FROZEN");
    if(shaders.libs) [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *libs=[dir stringByAppendingPathComponent:@"libraries.bin"],*pipes=[dir stringByAppendingPathComponent:@"pipelines.bin"];
    shaders.fd=open(libs.fileSystemRepresentation,shaders.libs?O_RDWR|O_CREAT|O_APPEND:O_RDONLY,0644);
    if(shaders.fd<0) return;
    struct stat st; fstat(shaders.fd,&st);
    if(st.st_size){ shaders.size=st.st_size; shaders.map=mmap(NULL,shaders.size,PROT_READ,MAP_PRIVATE,shaders.fd,0); if(shaders.map==MAP_FAILED){shaders.map=NULL;return;} shaders_index(); }
    shaders.archive_url=[[NSURL fileURLWithPath:pipes] retain]; NSError *e=nil;
    MTLBinaryArchiveDescriptor *a=[MTLBinaryArchiveDescriptor new];
    if(!access(pipes.fileSystemRepresentation,R_OK)) a.url=shaders.archive_url;
    shaders.archive=[dev newBinaryArchiveWithDescriptor:a error:&e];
    if(!shaders.archive){ NSLog(@"shaders: archive not usable: %@",e); if(shaders.record){a.url=nil;shaders.archive=[dev newBinaryArchiveWithDescriptor:a error:&e];} }
    NSMutableArray *all=[NSMutableArray array]; if(shaders.archive) [all addObject:shaders.archive];
    if(!shaders.record && shaders.libs){   // learn: the bundle's archive stays as shipped, what it misses goes to the user's
        NSString *u=[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,NSUserDomainMask,YES).firstObject stringByAppendingPathComponent:@"QuadrillionCarrots-Mac/Shaders"];
        [NSFileManager.defaultManager createDirectoryAtPath:u withIntermediateDirectories:YES attributes:nil error:nil];
        [shaders.archive_url release]; shaders.archive_url=[[NSURL fileURLWithPath:[u stringByAppendingPathComponent:@"pipelines.bin"]] retain];
        a.url=access(shaders.archive_url.fileSystemRepresentation,R_OK)?nil:shaders.archive_url;
        id<MTLBinaryArchive> mine=[dev newBinaryArchiveWithDescriptor:a error:&e];
        if(!mine){ NSLog(@"shaders: learnt archive not usable, starting again: %@",e); a.url=nil; mine=[dev newBinaryArchiveWithDescriptor:a error:&e]; }
        if(mine) [all addObject:mine];
        shaders.record=mine!=nil;   // from here on, record into the user's archive
    }
    shaders.archives=all.count?[all retain]:nil;
    shaders.queue=dispatch_queue_create("shaders",DISPATCH_QUEUE_SERIAL); shaders.added=[NSMutableSet new];
    if(shaders.record){
        shaders.fresh=[dev newBinaryArchiveWithDescriptor:a error:&e];   // lookups use one copy, additions another
        dispatch_source_t t=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_global_queue(0,0));
        dispatch_source_set_timer(t,0,8*NSEC_PER_SEC,0); dispatch_source_set_event_handler(t,^{shaders_save_pipelines();}); dispatch_resume(t);
    }
    Class c=object_getClass(dev); static IMP ls,rp,cp;
    SEL s=@selector(newLibraryWithSource:options:error:); Method m=class_getInstanceMethod(c,s); ls=method_getImplementation(m);
    class_replaceMethod(c,s,imp_implementationWithBlock(^id(id d,NSString *src,MTLCompileOptions *o,NSError **err){
        ShaderKey k=shader_key(src,o); const ShaderRecord *r=shaders_find(k);
        if(r){
            dispatch_data_t data=dispatch_data_create(r+1,r->size,dispatch_get_global_queue(0,0),^{});   // the mapping lives as long as the process
            id lib=[d newLibraryWithData:data error:NULL]; dispatch_release(data);
            if(lib){ shaders.hits++; return lib; }
        }
        shaders.misses++; double t0=CACurrentMediaTime();
        id lib=((id(*)(id,SEL,id,id,NSError **))ls)(d,s,src,o,err); shaders_slow("shader library",t0,"not in libraries.bin");
        if(lib && shaders.libs && !r) shaders_save_library(k,lib);
        return lib;
    }),method_getTypeEncoding(m));
    // With the archive attached a known pipeline takes 0.3 ms instead of 10 to 80 even when macOS has never seen it.
    SEL p=@selector(newRenderPipelineStateWithDescriptor:error:); Method pm=class_getInstanceMethod(c,p); rp=method_getImplementation(pm);
    class_replaceMethod(c,p,imp_implementationWithBlock(^id(id d,MTLRenderPipelineDescriptor *x,NSError **err){
        if(shaders.archives){ x.binaryArchives=shaders.archives; }
        if(shaders.record){ id ok=[d newRenderPipelineStateWithDescriptor:x options:MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL error:NULL];
            if(ok){shaders.pipe_hits++;return ok;}
            shaders.pipe_misses++; MTLRenderPipelineDescriptor *y=[x copy]; y.binaryArchives=nil;
            dispatch_async(shaders.queue,^{ NSError *q=nil; if([shaders.fresh addRenderPipelineFunctionsWithDescriptor:y error:&q]) shaders.dirty=YES; else NSLog(@"shaders: %@",q); [y release]; });
        }
        double t0=CACurrentMediaTime(); id r=((id(*)(id,SEL,id,NSError **))rp)(d,p,x,err); shaders_slow("render pipeline",t0,x.label.UTF8String?:"");
        return r;
    }),method_getTypeEncoding(pm));
    SEL q=@selector(newComputePipelineStateWithDescriptor:options:reflection:error:); Method qm=class_getInstanceMethod(c,q); cp=method_getImplementation(qm);
    class_replaceMethod(c,q,imp_implementationWithBlock(^id(id d,MTLComputePipelineDescriptor *x,NSUInteger o,void *r,NSError **err){
        if(shaders.archives) x.binaryArchives=shaders.archives;
        if(shaders.record && !(o&MTLPipelineOptionFailOnBinaryArchiveMiss)){
            id ok=((id(*)(id,SEL,id,NSUInteger,void *,NSError **))cp)(d,q,x,o|MTLPipelineOptionFailOnBinaryArchiveMiss,r,NULL); if(ok){shaders.pipe_hits++;return ok;}
            shaders.pipe_misses++; MTLComputePipelineDescriptor *y=[x copy]; y.binaryArchives=nil;
            dispatch_async(shaders.queue,^{ NSError *z=nil; if([shaders.fresh addComputePipelineFunctionsWithDescriptor:y error:&z]) shaders.dirty=YES; else NSLog(@"shaders: %@",z); [y release]; }); }
        double t0=CACurrentMediaTime(); id k=((id(*)(id,SEL,id,NSUInteger,void *,NSError **))cp)(d,q,x,o,r,err); shaders_slow("compute pipeline",t0,x.label.UTF8String?:"");
        return k;
    }),method_getTypeEncoding(qm));
    static dispatch_once_t once; dispatch_once(&once,^{ atexit_b(^{ fprintf(stderr,"macplayer: shaders ready %d, compiled %d; pipelines found %d, made %d\n",shaders.hits,shaders.misses,shaders.pipe_hits,shaders.pipe_misses); }); });
}
