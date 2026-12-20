#import <Cocoa/Cocoa.h>

@interface BMMainWindowController : NSWindowController <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate>

- (void)openAddFolderPanel;
- (void)focusSearchField;
- (void)importDroppedPaths:(NSArray<NSString *> *)paths;

@end
