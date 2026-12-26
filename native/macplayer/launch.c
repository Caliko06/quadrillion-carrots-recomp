// The app's main executable: prepares the environment and becomes Unity's player (same process, same bundle).
// Two layouts work with the same binary:
//   standalone (the downloadable app): the lifted game files travel inside the bundle in Contents/Resources/Game
//     (GameAssembly.dll, baselib.dll, Quadrillion_Carrots_Data -> ../Data); saves, logs, sessions and learnt
//     shaders live in ~/Library/Application Support/QuadrillionCarrots-Mac so the app can sit anywhere, even
//     read-only (App Translocation) and a download needs nothing beside the .app.
//   legacy (<root>/<Name>.app with a complete <root>/data and no bundled game): only old dev builds.
// Anything already set in the environment wins, so the tests run this same program with their own folders.
#include <CoreGraphics/CoreGraphics.h>
#include <mach-o/dyld.h>
#include <limits.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <dirent.h>
#include <time.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <sys/sysctl.h>
static char *join(const char *a,const char *b){char *r;asprintf(&r,"%s%s",a,b);return r;}
static void mkdir_p(const char *path){
    char *p=strdup(path); if(!p) return;
    for(char *s=p+1;*s;s++) if(*s=='/'){ *s=0; mkdir(p,0755); *s='/'; }
    mkdir(p,0755); free(p);
}
static int dated(const struct dirent *d){size_t n=strlen(d->d_name); return d->d_name[0]=='2' && n>=15 && d->d_name[8]=='-' && (n==15 || d->d_name[15]=='-');}
static int has_game(const char *dir){
    if(!dir || !*dir) return 0;
    const char *need[]={"/GameAssembly.dll","/baselib.dll","/Quadrillion_Carrots_Data/il2cpp_data/Metadata/global-metadata.dat"};
    for(size_t i=0;i<sizeof need/sizeof *need;i++){ char *p=join(dir,need[i]); int ok=access(p,F_OK)==0; free(p); if(!ok) return 0; }
    return 1;
}
// The log never makes the game wait for the disk. Unity, the lifted runtime and the bridge write stdout/stderr
// unbuffered, one write() per line, from the main thread too; with the disk full and swapping those writes stalled
// for tens of ms (25% of the main thread's stall samples in session 20261217-190858 were in write() from vfprintf).
// Now fd 1 and 2 are a pipe, and a child process holds what arrives in memory and writes it to the file.
static struct { pthread_mutex_t m; pthread_cond_t c; char *b; size_t n,cap; int eof; } q={PTHREAD_MUTEX_INITIALIZER,PTHREAD_COND_INITIALIZER};
static int qfd;
static void *drain(void *x){
    for(;;){ pthread_mutex_lock(&q.m); while(!q.n && !q.eof) pthread_cond_wait(&q.c,&q.m);
        if(!q.n){ pthread_mutex_unlock(&q.m); return x; }
        char *b=q.b; size_t n=q.n; q.b=NULL; q.n=q.cap=0; pthread_mutex_unlock(&q.m);
        for(size_t o=0;o<n;){ ssize_t w=write(qfd,b+o,n-o); if(w<=0) break; o+=(size_t)w; } free(b); }
}
static int log_pump(const char *path){
    int p[2]; if(pipe(p)) return 0;
    int fd=open(path,O_WRONLY|O_CREAT|O_TRUNC|O_APPEND,0644); if(fd<0){ close(p[0]); close(p[1]); return 0; }
    pid_t c=fork(); if(c<0){ close(fd); close(p[0]); close(p[1]); return 0; }
    if(c==0){                                             // the pump: reads as fast as the game writes, the disk waits here
        close(p[1]); signal(SIGINT,SIG_IGN); signal(SIGTERM,SIG_IGN); qfd=fd; pthread_t t; pthread_create(&t,NULL,drain,NULL);
        char b[65536]; ssize_t r; while((r=read(p[0],b,sizeof b))>0){ pthread_mutex_lock(&q.m);
            if(q.n+(size_t)r>q.cap){ q.cap=(q.n+(size_t)r)*2; q.b=realloc(q.b,q.cap); } memcpy(q.b+q.n,b,(size_t)r); q.n+=(size_t)r;
            pthread_cond_signal(&q.c); pthread_mutex_unlock(&q.m); }
        pthread_mutex_lock(&q.m); q.eof=1; pthread_cond_signal(&q.c); pthread_mutex_unlock(&q.m); pthread_join(t,NULL); _exit(0); }
    close(fd); close(p[0]); dup2(p[1],1); dup2(p[1],2); if(p[1]>2) close(p[1]); return 1;
}
int main(int argc,char **argv){
    char raw[PATH_MAX],self[PATH_MAX]; uint32_t n=sizeof raw;
    if(_NSGetExecutablePath(raw,&n) || !realpath(raw,self)) return 1;
    for(int i=0;i<2;i++) *strrchr(self,'/')=0;           // <root>/<Name>.app/Contents
    char *contents=strdup(self);
    for(int i=0;i<2;i++) *strrchr(self,'/')=0;           // <root>
    // Standalone: game data travels inside the bundle and always wins, so a stray sibling data/ folder
    // cannot hijack it. Legacy (old dev builds without bundled data): complete <root>/data next to the .app.
    char *bundled=join(contents,"/Resources/Game");
    char *legacy_data=join(self,"/data");
    int legacy=!has_game(bundled) && has_game(legacy_data);
    char *base;
    if(legacy) base=strdup(self);
    else {
        const char *realhome=NULL; struct passwd *pw=getpwuid(getuid());
        if(pw && pw->pw_dir && *pw->pw_dir) realhome=pw->pw_dir;
        if(!realhome) realhome=getenv("HOME");
        const char *over=getenv("MAC_USER_ROOT");          // tests / portable installs; Finder launches ignore it
        if(over && *over) base=strdup(over);
        else if(realhome) base=join(realhome,"/Library/Application Support/QuadrillionCarrots-Mac");
        else return 1;
    }
    char *home=join(base,"/home");
    mkdir_p(join(home,"/Library/Logs"));
    // Every session keeps its own folder, <base>/sessions/<date>-<pid>: the log, and the recorder's file only when
    // MAC_RECORD=1 (blackbox.h). The last 12 stay.
    const char *log=getenv("MAC_LOG");
    if(!log){
        char stamp[32],full[64],*all=join(base,"/sessions"),*dir; time_t now=time(NULL);
        strftime(stamp,sizeof stamp,"/%Y%m%d-%H%M%S",localtime(&now));
        snprintf(full,sizeof full,"%s-%d",stamp,(int)getpid());
        mkdir_p(all); dir=join(all,full); mkdir_p(dir); log=join(dir,"/Player.log");
        if(getenv("MAC_RECORD")) setenv("MAC_BOX",join(dir,"/box.bin"),0);
        char *link=join(base,"/Player.log"); unlink(link); symlink(log,link);
        struct dirent **list; int n=scandir(all,&list,dated,alphasort);
        for(int i=0;i<n-12;i++){ char *old=join(join(all,"/"),list[i]->d_name); unlink(join(old,"/Player.log")); unlink(join(old,"/box.bin")); rmdir(old); }
    }
    setenv("MAC_LOG",log,0);   // injected lab tools (drive.m) read the log path from here; Finder launches do not set it
    if(!getenv("CFFIXED_USER_HOME")){setenv("CFFIXED_USER_HOME",home,1);setenv("HOME",home,1);}
    else if(!getenv("HOME")) setenv("HOME",home,1);
    if(!getenv("W64_ROOT")){
        char *wroot=legacy?legacy_data:bundled;
        if(!has_game(wroot)){ fprintf(stderr,"Carrots: game data not found in %s\n",wroot); return 1; }
        setenv("W64_ROOT",wroot,1);
    }
    setenv("W64_NOALERT","1",0); setenv("W64_EAGER","1",0);
    // The lifted runtime answers the game's Steam API calls in-process (w64/steam64.m): no Steam client,
    // account, license or network is used or required.
    // Present from CAMetalDisplayLink: 77 -> 59 ms from input to screen, no held frames (native/tools/glass.swift)
    setenv("UNITY_USE_METAL_DISPLAY_LINK","1",0);
    char *insert=join(contents,"/Frameworks/Startup.dylib");
    const char *more=getenv("MAC_INSERT");               // extra tools, e.g. armhost/perf/passprof.m
    if(more) insert=join(join(insert,":"),more);
    setenv("DYLD_INSERT_LIBRARIES",insert,1);
    char *player=join(contents,"/MacOS/UnityPlayer");
    // Render at logical display resolution capped by Apple Silicon tier so M4 runs crisp 1080p while base M1/8GB stays 60 fps.
    char brand[128] = ""; size_t bsz = sizeof brand;
    sysctlbyname("machdep.cpu.brand_string", brand, &bsz, NULL, 0);
    uint64_t memsize = 0; size_t msz = sizeof memsize;
    sysctlbyname("hw.memsize", &memsize, &msz, NULL, 0);
    const char *tier = getenv("MAC_TIER");
    size_t cap_w = 1920;
    int low_mem = (memsize > 0 && memsize <= (9ull << 30));
    if (tier) {
        if (!strcmp(tier, "m1")) { cap_w = 1280; low_mem = 1; }
        else if (!strcmp(tier, "m2")) { cap_w = 1600; }
    } else if (strstr(brand, "Apple M1") && !strstr(brand, "Pro") && !strstr(brand, "Max") && !strstr(brand, "Ultra")) {
        cap_w = 1280;
    } else if (strstr(brand, "Apple M2") && !strstr(brand, "Pro") && !strstr(brand, "Max") && !strstr(brand, "Ultra")) {
        cap_w = 1600;
    }
    if (low_mem) { setenv("MAC_LOWMEM", "1", 0); if (cap_w > 1280) cap_w = 1280; }
    CGDisplayModeRef mode=CGDisplayCopyDisplayMode(CGMainDisplayID()); char width[16],height[16];
    size_t w=mode?CGDisplayModeGetWidth(mode):cap_w, h=mode?CGDisplayModeGetHeight(mode):(cap_w*9/16);
    if(mode) CGDisplayModeRelease(mode);
    if(w>cap_w){ h=(h*cap_w)/w; w=cap_w; }
    snprintf(width,sizeof width,"%zu",w);
    snprintf(height,sizeof height,"%zu",h);
    char *fixed[]={player,"-logFile",log_pump(log)?"-":(char *)log,"-force-metal","-disable-crash-handler",
        "-screen-fullscreen","1","-screen-width",width,"-screen-height",height};
    int k=sizeof fixed/sizeof *fixed;
    char **args=calloc(k+argc+1,sizeof *args);
    memcpy(args,fixed,sizeof fixed);
    if(argc>1){ k=5; for(int i=1;i<argc;i++) args[k++]=argv[i]; args[k]=0; }   // own arguments replace the screen ones
    execv(player,args);
    perror(player); return 1;
}
