#import <AppKit/AppKit.h>
#include <math.h>

// Use the same monotonic clock as hs.timer.absoluteTime(), so launching the
// panel doesn't add to the hold duration or leave it behind Mission Control.
static double uptime(void) {
    return NSProcessInfo.processInfo.systemUptime;
}

@interface CountdownView : NSView
@property double duration;
@property double deadline;
@end

@implementation CountdownView
- (void)drawRect:(NSRect)dirtyRect {
    double remaining = fmax(0, self.deadline - uptime());
    double fraction = fmax(0, 1 - remaining / self.duration);
    NSPoint center = NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds));
    CGFloat base = fmin(NSWidth(self.bounds), NSHeight(self.bounds));
    CGFloat unit = base > 0 ? base / 80.0 : 1.0;
    CGFloat radius = fmax(1.0, center.x - 6 * unit);
    NSColor *ink = NSColor.labelColor;
    NSBezierPath *ring = [NSBezierPath bezierPath];
    ring.lineWidth = fmax(1.0, 2.5 * unit);
    ring.lineCapStyle = NSLineCapStyleRound;
    [ring appendBezierPathWithArcWithCenter:center radius:radius startAngle:90 endAngle:-270 clockwise:YES];
    [[ink colorWithAlphaComponent:0.14] setStroke];
    [ring stroke];
    [ring removeAllPoints];
    [ring appendBezierPathWithArcWithCenter:center radius:radius startAngle:90 endAngle:90-360*fraction clockwise:YES];
    [ink setStroke];
    [ring stroke];

    NSString *text = [NSString stringWithFormat:@"%.1f", ceil(remaining * 10) / 10];
    CGFloat fontSize = fmax(7.0, (text.length > 3 ? 19 : 24) * unit);
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:fontSize weight:NSFontWeightMedium];
    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:ink};
    NSSize size = [text sizeWithAttributes:attrs];
    [text drawAtPoint:NSMakePoint(center.x - size.width/2, center.y - size.height/2) withAttributes:attrs];
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 3) return 2;
        double duration = argc > 1 ? atof(argv[1]) : 2;
        double deadline = argc > 2 ? atof(argv[2]) : uptime() + duration;
        if (!isfinite(duration) || duration <= 0 || !isfinite(deadline) || deadline > uptime()+duration+0.1) return 2;
        if (deadline <= uptime()) return 0;

        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        NSScreen *display = NSScreen.mainScreen;
        if (!display) display = NSScreen.screens.firstObject;
        if (!display) return 0;
        NSRect screen = display.visibleFrame;
        CGFloat side = 80;
        CGFloat fit = fmin(NSWidth(screen), NSHeight(screen)) - 16;
        if (fit < side) side = fmax(24, fit);
        side = round(side);
        NSRect frame = NSMakeRect(round(NSMidX(screen)-side/2), round(NSMidY(screen)-side/2), side, side);
        NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO];
        panel.opaque = NO;
        panel.backgroundColor = NSColor.clearColor;
        panel.ignoresMouseEvents = YES;
        panel.hidesOnDeactivate = NO;
        panel.level = NSFloatingWindowLevel;
        panel.collectionBehavior = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle
            | NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
        panel.animationBehavior = NSWindowAnimationBehaviorNone;

        NSRect bounds = NSMakeRect(0, 0, side, side);
        CountdownView *face = [[CountdownView alloc] initWithFrame:bounds];
        face.duration = duration;
        face.deadline = deadline;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
        if (@available(macOS 26.0, *)) {
            NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:bounds];
            glass.cornerRadius = side / 2;
            glass.style = NSGlassEffectViewStyleRegular;
            glass.contentView = face;
            panel.contentView = glass;
        } else
#endif
        {
            NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:bounds];
            blur.material = NSVisualEffectMaterialHUDWindow;
            blur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
            blur.state = NSVisualEffectStateActive;
            blur.maskImage = [NSImage imageWithSize:bounds.size flipped:NO drawingHandler:^BOOL(NSRect rect) {
                [[NSBezierPath bezierPathWithOvalInRect:rect] fill];
                return YES;
            }];
            [blur addSubview:face];
            panel.contentView = blur;
        }

        if (deadline <= uptime()) return 0;
        [panel orderFrontRegardless];
        [NSTimer scheduledTimerWithTimeInterval:1.0/60 repeats:YES block:^(NSTimer *timer) {
            face.needsDisplay = YES;
            if (uptime() < deadline) return;
            [timer invalidate];
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
                context.duration = 0.13;
                panel.animator.alphaValue = 0;
            } completionHandler:^{ [NSApp terminate:nil]; }];
        }];
        [NSApp run];
    }
    return 0;
}
