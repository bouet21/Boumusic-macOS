#import "BMAppDelegate.h"
#import "BMAudioEngine.h"
#import "BMLibraryManager.h"
#import "BMDiscordRPC.h"

@implementation BMAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    @try {
        // NSApplication.setAppearance: solo existe desde macOS 10.14 (Mojave).
        // En macOS 10.13 (High Sierra) el aspecto oscuro se aplica a nivel de NSWindow.
        if (@available(macOS 10.14, *)) {
            if ([NSApp respondsToSelector:@selector(setAppearance:)]) {
                NSAppearance *dark = [NSAppearance appearanceNamed:@"NSAppearanceNameDarkAqua"];
                if (dark) {
                    [NSApp setAppearance:dark];
                }
            }
        }

        [self buildMainMenu];

        self.mainWindowController = [[BMMainWindowController alloc] init];
        [self.mainWindowController showWindow:self];
        [self.mainWindowController.window makeKeyAndOrderFront:self];
        [NSApp activateIgnoringOtherApps:YES];

        // Background library scan on startup
        [[BMLibraryManager sharedManager] rescanAllFoldersWithCompletion:nil];
    } @catch (NSException *ex) {
        fprintf(stderr, "[Boumusic] Excepcion al iniciar: %s - %s\n", ex.name.UTF8String, ex.reason.UTF8String);
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Error al iniciar Boumusic";
        alert.informativeText = [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason];
        [alert runModal];
    }
}

- (void)buildMainMenu {
    NSMenu *mainMenu = [[NSMenu alloc] init];

    // App Menu
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"Boumusic"];
    [appMenu addItemWithTitle:@"Acerca de Boumusic" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Ocultar Boumusic" action:@selector(hide:) keyEquivalent:@"h"];
    [appMenu addItemWithTitle:@"Salir de Boumusic" action:@selector(terminate:) keyEquivalent:@"q"];
    [appItem setSubmenu:appMenu];

    // File Menu
    NSMenuItem *fileItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:fileItem];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"Archivo"];
    NSMenuItem *openFolder = [[NSMenuItem alloc] initWithTitle:@"Añadir carpeta de música..." action:@selector(menuOpenFolder:) keyEquivalent:@"o"];
    openFolder.target = self;
    [fileMenu addItem:openFolder];
    NSMenuItem *rescan = [[NSMenuItem alloc] initWithTitle:@"Reescanear biblioteca" action:@selector(menuRescan:) keyEquivalent:@"r"];
    rescan.target = self;
    [fileMenu addItem:rescan];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *find = [[NSMenuItem alloc] initWithTitle:@"Buscar canciones" action:@selector(menuFind:) keyEquivalent:@"f"];
    find.target = self;
    [fileMenu addItem:find];
    [fileItem setSubmenu:fileMenu];

    // Edit Menu (enables Cmd+C / Cmd+V / Cmd+A in all text fields!)
    NSMenuItem *editItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:editItem];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edición"];
    [editMenu addItemWithTitle:@"Deshacer" action:@selector(undo:) keyEquivalent:@"z"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cortar" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copiar" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Pegar" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Seleccionar todo" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editItem setSubmenu:editMenu];

    // Playback Menu
    NSMenuItem *playItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:playItem];
    NSMenu *playMenu = [[NSMenu alloc] initWithTitle:@"Reproducción"];
    NSMenuItem *toggle = [[NSMenuItem alloc] initWithTitle:@"Reproducir / Pausar" action:@selector(menuPlayPause:) keyEquivalent:@" "];
    toggle.keyEquivalentModifierMask = 0;
    toggle.target = self;
    [playMenu addItem:toggle];

    unichar rightArrow = NSRightArrowFunctionKey;
    NSMenuItem *next = [[NSMenuItem alloc] initWithTitle:@"Siguiente canción" action:@selector(menuNext:) keyEquivalent:[NSString stringWithCharacters:&rightArrow length:1]];
    next.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    next.target = self;
    [playMenu addItem:next];

    unichar leftArrow = NSLeftArrowFunctionKey;
    NSMenuItem *prev = [[NSMenuItem alloc] initWithTitle:@"Canción anterior" action:@selector(menuPrev:) keyEquivalent:[NSString stringWithCharacters:&leftArrow length:1]];
    prev.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    prev.target = self;
    [playMenu addItem:prev];
    [playItem setSubmenu:playMenu];

    // Window Menu
    NSMenuItem *winItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:winItem];
    NSMenu *winMenu = [[NSMenu alloc] initWithTitle:@"Ventana"];
    [winMenu addItemWithTitle:@"Minimizar" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"Cerrar ventana" action:@selector(performClose:) keyEquivalent:@"w"];
    [winItem setSubmenu:winMenu];

    [NSApp setMainMenu:mainMenu];
    [NSApp setWindowsMenu:winMenu];
}

- (void)menuOpenFolder:(id)sender { (void)sender; [self.mainWindowController openAddFolderPanel]; }
- (void)menuRescan:(id)sender { (void)sender; [[BMLibraryManager sharedManager] rescanAllFoldersWithCompletion:nil]; }
- (void)menuFind:(id)sender { (void)sender; [self.mainWindowController focusSearchField]; }
- (void)menuPlayPause:(id)sender { (void)sender; [[BMAudioEngine sharedEngine] togglePlayPause]; }
- (void)menuNext:(id)sender { (void)sender; [[BMAudioEngine sharedEngine] nextTrack]; }
- (void)menuPrev:(id)sender { (void)sender; [[BMAudioEngine sharedEngine] previousTrack]; }

- (void)application:(NSApplication *)sender openFiles:(NSArray<NSString *> *)filenames {
    (void)sender;
    [self.mainWindowController importDroppedPaths:filenames];
    [NSApp replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    if (!flag) {
        [self.mainWindowController showWindow:self];
    }
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [[BMDiscordRPC sharedRPC] clearPresence];
    [[BMDiscordRPC sharedRPC] disconnect];
    [[BMLibraryManager sharedManager] saveState];
}

@end
