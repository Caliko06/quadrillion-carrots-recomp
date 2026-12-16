// Read the player's live scene list on the main thread. Indices refer to
// BuildSettings.scenes, emitted by metal.py. Exclude partially loaded scenes.
#include <sys/resource.h>
#include <time.h>
static int (*count_scenes)(void);
static void (*scene_at)(int, void *);
static int (*scene_index)(void *);
static bool (*scene_loaded)(void *);
static U frame_count;
static void watch(const char *name,U address){
    #define BIND(var,method) if(!strcmp(name,"UnityEngine." method)) var=(__typeof__(var))address
    BIND(count_scenes,"SceneManagement.SceneManager::get_sceneCount");
    BIND(scene_at,"SceneManagement.SceneManager::GetSceneAt_Injected");
    BIND(scene_index,"SceneManagement.Scene::GetBuildIndexInternal_Injected");
    BIND(scene_loaded,"SceneManagement.Scene::GetIsLoadedInternal_Injected");
    BIND(frame_count,"Time::get_frameCount");
    #undef BIND
}
static void sample_frames(unsigned frame){
    static unsigned last;
    static U then,cpu;
    if(!pthread_main_np() || last==frame) return;
    U now=clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if(now-then<1000000000) return;
    struct rusage r;
    getrusage(RUSAGE_SELF,&r);
    U t=(r.ru_utime.tv_sec+r.ru_stime.tv_sec)*1000000ull+r.ru_utime.tv_usec+r.ru_stime.tv_usec;
    if(then){
        fprintf(stderr,"macplayer: frame=%u engine_fps=%.1f cpu=%.1f%% loaded=",
            frame,(frame-last)*1e9/(now-then),(t-cpu)*1e5/(now-then));
        if(count_scenes && scene_at && scene_index && scene_loaded){
            int n=count_scenes();
            for(int i=0;i<n;i++){
                U scene[4]={0};
                scene_at(i,scene);
                if(scene_loaded(scene)) fprintf(stderr," %d",scene_index(scene));
            }
        }
        fputc('\n',stderr);
    }
    last=frame; then=now; cpu=t;
}
