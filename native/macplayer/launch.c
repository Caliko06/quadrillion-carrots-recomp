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
static char *join(const char *a,const char *b){char *r;asprintf(&r,"%s%s",a,b);return r;}
int main(int argc,char **argv){
    char raw[PATH_MAX],self[PATH_MAX]; uint32_t n=sizeof raw;
    if(_NSGetExecutablePath(raw,&n) || !realpath(raw,self)) return 1;
    for(int i=0;i<2;i++) *strrchr(self,'/')=0;           // <root>/<Name>.app/Contents
    char *contents=strdup(self);
    for(int i=0;i<2;i++) *strrchr(self,'/')=0;           // <root>
    char *home=join(self,"/home");
    const char *log=getenv("MAC_LOG"); if(!log) log=join(self,"/Player.log");
    setenv("DAISY_STEAMCLIENT",join(getenv("HOME"),"/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib"),0);
    if(!getenv("CFFIXED_USER_HOME")){setenv("CFFIXED_USER_HOME",home,1);setenv("HOME",home,1);}
    setenv("W64_ROOT",join(self,"/data"),0);
    setenv("W64_NOALERT","1",0); setenv("W64_EAGER","1",0);
    setenv("SteamAppId","5152560",0); setenv("SteamGameId","5152560",0);
    setenv("CARROTS_STEAM_READONLY","1",0);              // no achievements or stats are sent to the account
    // Present from CAMetalDisplayLink: 77 -> 59 ms from input to screen, no held frames (native/tools/glass.swift)
    setenv("UNITY_USE_METAL_DISPLAY_LINK","1",0);
    char *insert=join(contents,"/Frameworks/Startup.dylib");
    const char *more=getenv("MAC_INSERT");               // extra tools, e.g. armhost/perf/passprof.m
    if(more) insert=join(join(insert,":"),more);
    setenv("DYLD_INSERT_LIBRARIES",insert,1);
    char *player=join(contents,"/MacOS/UnityPlayer");
    // The display's real pixels: text and icons are drawn one to one. The 3D scene is scaled on its own (picture.py).
    CGDisplayModeRef mode=CGDisplayCopyDisplayMode(CGMainDisplayID()); char width[16],height[16];
    snprintf(width,sizeof width,"%zu",mode?CGDisplayModeGetPixelWidth(mode):1920);
    snprintf(height,sizeof height,"%zu",mode?CGDisplayModeGetPixelHeight(mode):1080);
    char *fixed[]={player,"-logFile",(char *)log,"-force-metal","-disable-crash-handler",
        "-screen-fullscreen","1","-screen-width",width,"-screen-height",height};
    int k=sizeof fixed/sizeof *fixed;
    char **args=calloc(k+argc+1,sizeof *args);
    memcpy(args,fixed,sizeof fixed);
    if(argc>1){ k=5; for(int i=1;i<argc;i++) args[k++]=argv[i]; args[k]=0; }   // own arguments replace the screen ones
    execv(player,args);
    perror(player); return 1;
}
