// /Applications/Quadrillion Carrots.app: a shortcut that opens the installed game and exits. Nothing else starts: the game
// uses its local Steam backend, so the old shortcut's `open -g /Applications/Steam.app` and its wait only cost memory, GPU
// and start time. The shortcut is not labeled a game, so gamepolicyd follows the game itself into Game Mode.
//   clang -O2 native/macplayer/shortcut.c -o "/Applications/Quadrillion Carrots.app/Contents/MacOS/QuadrillionCarrotsLauncher"
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
int main(void){
    const char *home=getenv("HOME"); char *app;
    if(!home || asprintf(&app,"%s/Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app",home)<0) return 1;
    char *args[]={"/usr/bin/open",app,NULL};
    execv(args[0],args); perror(args[0]); return 1;
}
