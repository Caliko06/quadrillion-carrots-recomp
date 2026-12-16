// A hand moving a mouse: hand <pid> <events> <countsX> <countsY> <hz> [f]. Each event carries the raw counts, and an accelerated delta
// f (3) times larger, as macOS sends them. A game that turns by anything but the counts gives itself away.
// clang -O2 -fobjc-arc -w native/tools/hand.m -framework ApplicationServices -o build/macplayer/hand
#import <ApplicationServices/ApplicationServices.h>
#include <time.h>
int main(int c,char **v){ if(c<6) return 2; int pid=atoi(v[1]),n=atoi(v[2]),x=atoi(v[3]),y=atoi(v[4]); int f=c>6?atoi(v[6]):3; uint64_t gap=1e9/atof(v[5]);
    CGRect b=CGDisplayBounds(CGMainDisplayID()); CGPoint p=CGPointMake(CGRectGetMidX(b),CGRectGetMidY(b)); CGEventSourceRef s=CGEventSourceCreate(kCGEventSourceStatePrivate);
    uint64_t t=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for(int i=0;i<n;i++){ CGEventRef e=CGEventCreateMouseEvent(s,kCGEventMouseMoved,p,0);
        CGEventSetIntegerValueField(e,kCGMouseEventDeltaX,f*x); CGEventSetIntegerValueField(e,kCGMouseEventDeltaY,f*y);
        CGEventSetDoubleValueField(e,kCGEventUnacceleratedPointerMovementX,x); CGEventSetDoubleValueField(e,kCGEventUnacceleratedPointerMovementY,y);
        CGEventPostToPid(pid,e); CFRelease(e); t+=gap; int64_t w=t-clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if(w>0) usleep(w/1000); }
    usleep(50000); return 0; }
