#import "BMVisualizerView.h"
#import "BMAudioEngine.h"

@interface BMVisualizerView () {
    float _levels[BM_SPECTRUM_BANDS];
    float _peaks[BM_SPECTRUM_BANDS];
    NSTimer *_decayTimer;
}
@end

@implementation BMVisualizerView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        memset(_levels, 0, sizeof(_levels));
        memset(_peaks, 0, sizeof(_peaks));
        self.wantsLayer = YES;
        _decayTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 30.0)
                                                       target:self
                                                     selector:@selector(decayTick)
                                                     userInfo:nil
                                                      repeats:YES];
    }
    return self;
}

- (void)dealloc {
    [_decayTimer invalidate];
}

- (void)updateBands:(NSArray<NSNumber *> *)bands {
    for (int i = 0; i < BM_SPECTRUM_BANDS; i++) {
        float val = (i < (int)bands.count) ? [bands[i] floatValue] : 0.0f;
        if (val < 0.0f) val = 0.0f;
        if (val > 1.0f) val = 1.0f;
        _levels[i] = val;
        if (val > _peaks[i]) _peaks[i] = val;
    }
    self.active = YES;
    [self setNeedsDisplay:YES];
}

- (void)decayTick {
    BOOL needsRedraw = NO;
    for (int i = 0; i < BM_SPECTRUM_BANDS; i++) {
        if (!self.active && _levels[i] > 0.001f) {
            _levels[i] *= 0.84f;
            if (_levels[i] < 0.005f) _levels[i] = 0.0f;
            needsRedraw = YES;
        }
        if (_peaks[i] > _levels[i]) {
            _peaks[i] -= 0.025f;
            if (_peaks[i] < _levels[i]) _peaks[i] = _levels[i];
            needsRedraw = YES;
        }
    }
    if (needsRedraw) {
        [self setNeedsDisplay:YES];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];

    NSRect bounds = self.bounds;
    [[NSColor colorWithSRGBRed:0.06 green:0.07 blue:0.11 alpha:1.0] setFill];
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:bounds xRadius:8.0 yRadius:8.0];
    [bg fill];

    CGFloat padX = 8.0;
    CGFloat padY = 6.0;
    CGFloat usableW = bounds.size.width - padX * 2.0;
    CGFloat usableH = bounds.size.height - padY * 2.0;
    if (usableW <= 10 || usableH <= 6) return;

    CGFloat gap = 3.0;
    CGFloat barW = (usableW - gap * (BM_SPECTRUM_BANDS - 1)) / (CGFloat)BM_SPECTRUM_BANDS;
    if (barW < 2.0) barW = 2.0;

    for (int i = 0; i < BM_SPECTRUM_BANDS; i++) {
        CGFloat x = padX + i * (barW + gap);
        CGFloat level = _levels[i];
        CGFloat h = MAX(3.0, level * usableH);
        CGFloat t = (CGFloat)i / (CGFloat)(BM_SPECTRUM_BANDS - 1);

        // Gradient color from Boumusic Cyan (#00F5D4) to Purple (#9D4EDD)
        CGFloat r = 0.00 * (1.0 - t) + 0.62 * t;
        CGFloat g = 0.96 * (1.0 - t) + 0.31 * t;
        CGFloat b = 0.83 * (1.0 - t) + 0.87 * t;
        NSColor *barColor = [NSColor colorWithSRGBRed:r green:g blue:b alpha:0.92];
        [barColor setFill];

        NSRect barRect = NSMakeRect(x, padY, barW, h);
        NSBezierPath *barPath = [NSBezierPath bezierPathWithRoundedRect:barRect xRadius:2.0 yRadius:2.0];
        [barPath fill];

        // Peak hold cap
        CGFloat peakY = padY + MAX(3.0, _peaks[i] * usableH);
        if (_peaks[i] > 0.04f) {
            [[NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.75] setFill];
            NSRect capRect = NSMakeRect(x, MIN(bounds.size.height - padY - 2.0, peakY + 1.0), barW, 2.0);
            NSRectFill(capRect);
        }
    }
}

@end
