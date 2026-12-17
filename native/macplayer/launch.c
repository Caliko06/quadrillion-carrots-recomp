// The app's main executable: prepares the environment and becomes Unity's player (same process, same bundle).
// Layout: <root>/<Name>.app, <root>/data (Windows root the lifted code sees), <root>/home (save and preferences).
// Anything already set in the environment wins, so the tests run this same program with their own folders.
#include <CoreGraphics/CoreGraphics.h>
#include <mach-o/dyld.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <dirent.h>
#include <time.h>
#include <sys/stat.h>
static char *join(const char *a,const char *b){char *r;asprintf(&r,"%s%s",a,b);return r;}
static int dated(const struct dirent *d){return d->d_name[0]=='2' && strlen(d->d_name)==15;}
int main(int argc,char **argv){
    char raw[PATH_MAX],self[PATH_MAX]; uint32_t n=sizeof raw;
    if(_NSGetExecutablePath(raw,&n) || !realpath(raw,self)) return 1;
    for(int i=0;i<2;i++) *strrchr(self,'/')=0;           // <root>/<Name>.app/Contents
    char *contents=strdup(self);
    for(int i=0;i<2;i++) *strrchr(self,'/')=0;           // <root>
    char *home=join(self,"/home");
    // Every session keeps its own folder, <root>/sessions/<date>: the log and the recorder's file (blackbox.h). The last 12 stay.
    const char *log=getenv("MAC_LOG");
    if(!log){
        char stamp[32],*all=join(self,"/sessions"),*dir; time_t now=time(NULL); strftime(stamp,sizeof stamp,"/%Y%m%d-%H%M%S",localtime(&now));
        mkdir(all,0755); dir=join(all,stamp); mkdir(dir,0755); log=join(dir,"/Player.log"); setenv("MAC_BOX",join(dir,"/box.bin"),0);
        char *link=join(self,"/Player.log"); unlink(link); symlink(log,link);
        struct dirent **list; int n=scandir(all,&list,dated,alphasort);
        for(int i=0;i<n-12;i++){ char *old=join(join(all,"/"),list[i]->d_name); unlink(join(old,"/Player.log")); unlink(join(old,"/box.bin")); rmdir(old); }
    }
    setenv("DAISY_STEAMCLIENT",join(getenv("HOME"),"/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib"),0);
    if(!getenv("CFFIXED_USER_HOME")){setenv("CFFIXED_USER_HOME",home,1);setenv("HOME",home,1);}
    setenv("W64_ROOT",join(self,"/data"),0);
    setenv("W64_NOALERT","1",0); setenv("W64_EAGER","1",0);
    setenv("SteamAppId","5152560",0); setenv("SteamGameId","5152560",0);
    setenv("CARROTS_STEAM_OFFLINE","1",0);              // local Steam backend: no Steam app, account or network
    setenv("CARROTS_STEAM_READONLY","1",0);              // no achievements or stats are sent to the account
    // Present from CAMetalDisplayLink: 77 -> 59 ms from input to screen, no held frames (native/tools/glass.swift)
    setenv("UNITY_USE_METAL_DISPLAY_LINK","1",0);
    char *insert=join(contents,"/Frameworks/Startup.dylib");
    const char *more=getenv("MAC_INSERT");               // extra tools, e.g. armhost/perf/passprof.m
    if(more) insert=join(join(insert,":"),more);
    setenv("DYLD_INSERT_LIBRARIES",insert,1);
    char *player=join(contents,"/MacOS/UnityPlayer");
    // Render at logical display resolution capped at 1080p for locked 60 fps with original 100% URP scale (no 4K/FSR tradeoff).
    CGDisplayModeRef mode=CGDisplayCopyDisplayMode(CGMainDisplayID()); char width[16],height[16];
    size_t w=mode?CGDisplayModeGetWidth(mode):1920, h=mode?CGDisplayModeGetHeight(mode):1080;
    if(mode) CGDisplayModeRelease(mode);
    if(w>1920){ h=(h*1920)/w; w=1920; }
    snprintf(width,sizeof width,"%zu",w);
    snprintf(height,sizeof height,"%zu",h);
    char *fixed[]={player,"-logFile",(char *)log,"-force-metal","-disable-crash-handler",
        "-screen-fullscreen","1","-screen-width",width,"-screen-height",height};
    int k=sizeof fixed/sizeof *fixed;
    char **args=calloc(k+argc+1,sizeof *args);
    memcpy(args,fixed,sizeof fixed);
    if(argc>1){ k=5; for(int i=1;i<argc;i++) args[k++]=argv[i]; args[k]=0; }   // own arguments replace the screen ones
    execv(player,args);
    perror(player); return 1;
}
