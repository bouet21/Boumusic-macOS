#import <Cocoa/Cocoa.h>
#import "BMAppDelegate.h"

int main(int argc, const char * argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        BMAppDelegate *delegate = [[BMAppDelegate alloc] init];
        [app setDelegate:delegate];
        [app run];
    }
    return 0;
}
