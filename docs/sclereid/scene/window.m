// Reuse the offscreen benchmark verbatim, replacing only its measurement loop.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import "scene.h"
@interface SceneView : NSView
@property CGImageRef frameImage;
@end
@implementation SceneView
- (BOOL)isOpaque {return YES;}
- (void)drawRect:(NSRect)rect {
    if (_frameImage) CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, NSRectToCGRect(self.bounds), _frameImage);
}
@end
static void pump(void){
    NSEvent *e; while ((e=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantPast inMode:NSDefaultRunLoopMode dequeue:YES])) [NSApp sendEvent:e];
    [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
}
static void visible(int w, unsigned char *pixels, void (^render)(int)) {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSWindow *win=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,w,w) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed=NO; win.hasShadow=NO; win.level=NSFloatingWindowLevel;
    SceneView *v=[[SceneView alloc] initWithFrame:NSMakeRect(0,0,w,w)]; v.wantsLayer=YES; win.contentView=v;
    [win center]; [NSApp activateIgnoringOtherApps:YES]; [win orderFrontRegardless]; pump();
    CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    unsigned char *cap=calloc(w*w,4); CGContextRef ctx=CGBitmapContextCreate(cap,w,w,8,w*4,cs,kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big); assert(ctx);
    printf("window=%ld width=%d scale=%.1f screenCapturePreflight=%d\n",(long)win.windowNumber,w,win.backingScaleFactor,CGPreflightScreenCaptureAccess());
    double start=0, submitted=0; int attempts=0;
    for(int seq=1;seq<=158;seq++) @autoreleasepool {
        if(seq>=9 && (seq-9)%30==0){start=clockms();submitted=0;attempts=0;}
        double t=clockms(); render(1); if(seq==1) check(pixels,w);
        // Eight black/white cells in the otherwise clear left margin. Stamp CPU readback, not the view.
        for(int b=0;b<8;b++) for(int y=w/2-16+b*4;y<w/2-12+b*4;y++) for(int x=0;x<8;x++) memset(pixels+4*(y*w+x),(seq>>b&1)*255,3);
        CFDataRef data=CFDataCreate(NULL,pixels,w*w*4); CGDataProviderRef p=CGDataProviderCreateWithCFData(data);
        CGImageRef im=CGImageCreate(w,w,8,32,w*4,cs,kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big,p,NULL,false,kCGRenderingIntentDefault); assert(im);
        v.frameImage=im; [v setNeedsDisplay:YES]; [v displayIfNeeded]; [CATransaction flush]; submitted+=clockms()-t;
        int observed=-1; do {
            pump(); attempts++;
            CGImageRef shot=CGWindowListCreateImage(CGRectNull,kCGWindowListOptionIncludingWindow,(CGWindowID)win.windowNumber,kCGWindowImageBoundsIgnoreFraming|kCGWindowImageNominalResolution);
            if(shot && CGImageGetWidth(shot)==w && CGImageGetHeight(shot)==w){
                CGContextDrawImage(ctx,CGRectMake(0,0,w,w),shot); observed=0;
                for(int b=0;b<8;b++) observed|=(cap[4*((w/2-14+b*4)*w+4)]>128)<<b;
                if(cap[4*((w/2)*w+w/2)]<60) observed=-1;
            }
            if(shot) CGImageRelease(shot);
            if(clockms()-t>3000 && observed!=seq){fprintf(stderr,"capture failed width=%d seq=%d observed=%d\n",w,seq,observed); [win close]; exit(3);}
        } while(observed!=seq);
        v.frameImage=NULL; CGImageRelease(im); CGDataProviderRelease(p); CFRelease(data);
        if(seq>=38 && (seq-38)%30==0) printf("width=%d seq=%d..%d captures=%d submit_ms/frame=%.4f validated_ms/frame=%.4f\n",w,seq-29,seq,attempts,submitted/30,(clockms()-start)/30);
    }
    CGContextRelease(ctx); CGColorSpaceRelease(cs); free(cap); [win orderOut:nil]; [win close]; pump();
}
// scene.h is intentionally shared with metal.m, which includes it again.
#undef MEASURE
#define MEASURE(frame) visible(w,out.contents,draw)
#include "metal.m"
