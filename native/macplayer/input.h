// The mouse, as the original gets it. Windows' player reads raw input: one unit per mouse count, nothing scaled, every count
// delivered before the next frame is computed (UnityPlayer.dll InputSetWindow+0x24e, and its message loop drains the queue first).
//
// The Mac player differs in three places, all undone here:
//  1. it reads -[NSEvent deltaX/Y], which carries macOS pointer acceleration;
//  2. it multiplies them by 0.25 before handing them to the same Input System (UpdateMousePosition);
//  3. macOS merges the events that pile up while a frame is computed: the merged one adds up deltaX but keeps the raw counts of
//     a single event (16 events of 1 count arrived as 1).
#import <Cocoa/Cocoa.h>
static struct {CGFloat (*dx)(NSEvent *,SEL),(*dy)(NSEvent *,SEL),(*sy)(NSEvent *,SEL); int off; unsigned events; double x,y;} mouse;
// The engine's own factor: the instruction it returns to is `fmov dN, #factor` when it is about to scale the delta.
static double engine_factor(const void *caller){
    uint32_t i=*(const uint32_t *)caller;
    if((i&0xffe01fe0)!=0x1e601000) return 1;
    unsigned imm=i>>13&255; double v=(16+(imm&15))/16.; int e=(imm>>4&7)^4; v=ldexp(v,e-3);   // VFPExpandImm
    return v>0?v:1;
}
static CGFloat counts(NSEvent *e,CGFloat accelerated,CGEventField field,const void *caller){
    switch(e.type){
        case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged:
        case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged: break;
        default: return accelerated;
    }
    CGEventRef c=e.CGEvent; double v=accelerated;
    if(c){
        double x=CGEventGetDoubleValueField(c,kCGEventUnacceleratedPointerMovementX), y=CGEventGetDoubleValueField(c,kCGEventUnacceleratedPointerMovementY);
        if(x!=0 || y!=0) v=field==kCGEventUnacceleratedPointerMovementX?x:y;   // events made by programs do not fill them
    }
    double f=engine_factor(caller);
    if(f!=1){ if(field==kCGEventUnacceleratedPointerMovementX){mouse.x+=v; mouse.events++;} else mouse.y+=v; }
    return v/f;
}
static CGFloat counts_x(NSEvent *e,SEL s){return counts(e,mouse.dx(e,s),kCGEventUnacceleratedPointerMovementX,__builtin_return_address(0));}
static CGFloat counts_y(NSEvent *e,SEL s){return counts(e,mouse.dy(e,s),kCGEventUnacceleratedPointerMovementY,__builtin_return_address(0));}
// A notched wheel: Windows reports 1 per notch. macOS accelerates it (0.1 for a slow notch, 10 and more for a fast turn).
// The direction is the one chosen in System Settings. Trackpads (precise deltas) are left alone.
static CGFloat notches(NSEvent *e,SEL s){
    CGFloat v=mouse.sy(e,s);
    CGEventRef c=e.type==NSEventTypeScrollWheel && !e.hasPreciseScrollingDeltas?e.CGEvent:NULL;
    double n=c?fabs(CGEventGetDoubleValueField(c,kCGScrollWheelEventRawDeltaAxis1)):0;
    return n>0 && v!=0?copysign(n,v):v;
}
// Checked every frame: the switch only holds once the event loop runs (set at launch, macOS puts it back without a word).
// Do not pull events from here: a nested nextEventMatchingMask inside the display link callback can stop the link for good
// (the game froze at frame 25). Motion that arrives during a frame of more than 16 ms therefore still shows one frame late.
static void input_before_frame(void){ if(!mouse.off && NSEvent.mouseCoalescingEnabled) NSEvent.mouseCoalescingEnabled=NO; }
static void input_install(void){
    mouse.off=getenv("MAC_ACCEL")!=NULL; if(mouse.off) return;
    #define HOOK(var,sel,fn) var=(void *)method_setImplementation(class_getInstanceMethod(NSEvent.class,@selector(sel)),(IMP)fn)
    HOOK(mouse.dx,deltaX,counts_x); HOOK(mouse.dy,deltaY,counts_y); HOOK(mouse.sy,scrollingDeltaY,notches);
    #undef HOOK
    box_on_exit(^{fprintf(stderr,"macplayer: mouse events %u, counts %.0f %.0f\n",mouse.events,mouse.x,mouse.y);});
}
