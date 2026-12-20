#import <Cocoa/Cocoa.h>

@interface BMVisualizerView : NSView
@property (nonatomic, assign) BOOL active;
- (void)updateBands:(NSArray<NSNumber *> *)bands;
@end
