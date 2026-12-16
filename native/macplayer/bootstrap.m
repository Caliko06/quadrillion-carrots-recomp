#include <AudioUnit/AudioUnit.h>
#include <stdio.h>
static OSStatus silent(AudioUnit unit){
    fprintf(stderr,"macplayer: audio output suppressed\n");
    return noErr;
}
__attribute__((used,section("__DATA,__interpose")))
static const struct {void *replacement,*original;} mute={silent,AudioOutputUnitStart};
#import <AppKit/AppKit.h>
// The variation has no MainMenu.nib. Bind Unity's own application and delegate.
static int launch(int argc,const char **argv){
    @autoreleasepool {
        NSApplication *app=[NSClassFromString(@"PlayerApplication") sharedApplication];
        static id delegate;
        delegate=[NSClassFromString(@"PlayerAppDelegate") new];
        if(!app || !delegate) abort();
        app.delegate=delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app run];
    }
    return 0;
}
__attribute__((used,section("__DATA,__interpose")))
static const struct {void *replacement,*original;} startup={launch,NSApplicationMain};
