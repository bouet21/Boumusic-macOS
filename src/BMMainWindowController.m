#import "BMMainWindowController.h"
#import "BMModels.h"
#import "BMAudioEngine.h"
#import "BMLibraryManager.h"
#import "BMDownloader.h"
#import "BMServerClient.h"
#import "BMDiscordRPC.h"
#import "BMVisualizerView.h"

typedef NS_ENUM(NSInteger, BMSection) {
    BMSectionLibrary = 0,
    BMSectionFavorites = 1,
    BMSectionPlaylists = 2,
    BMSectionDownloader = 3,
    BMSectionServers = 4,
    BMSectionEqualizer = 5,
    BMSectionSettings = 6
};

static NSColor *BMColorBg(void)      { return [NSColor colorWithSRGBRed:0.06 green:0.07 blue:0.10 alpha:1.0]; }
static NSColor *BMColorSurface(void) { return [NSColor colorWithSRGBRed:0.09 green:0.10 blue:0.15 alpha:1.0]; }
static NSColor *BMColorCyan(void)    { return [NSColor colorWithSRGBRed:0.00 green:0.96 blue:0.83 alpha:1.0]; }
static NSColor *BMColorPurple(void)  { return [NSColor colorWithSRGBRed:0.62 green:0.31 blue:0.87 alpha:1.0]; }

@interface BMColoredView : NSView
@property (nonatomic, strong) NSColor *bgColor;
@end
@implementation BMColoredView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (self.bgColor) {
        [self.bgColor setFill];
        NSRectFill(dirtyRect);
    }
}
@end

@interface BMMainWindowController () {
    BMSection _currentSection;
    NSArray<NSButton *> *_navButtons;
    NSView *_contentContainer;

    // Section views
    NSView *_libraryView;
    NSView *_playlistsView;
    NSView *_downloaderView;
    NSView *_serversView;
    NSView *_equalizerView;
    NSView *_settingsView;

    // Library controls
    NSTextField *_libraryHeaderLabel;
    NSSearchField *_searchField;
    NSTableView *_songsTable;
    NSArray<BMSong *> *_displayedSongs;

    // Playlists controls
    NSTableView *_playlistsTable;
    NSTableView *_playlistSongsTable;
    BMPlaylist *_selectedPlaylist;
    NSArray<BMSong *> *_selectedPlaylistSongs;

    // Downloader controls
    NSTextField *_downloadInputField;
    NSTableView *_downloadsTable;
    NSArray<BMDownloadItem *> *_displayedDownloads;

    // Servers controls
    NSTableView *_serversListTable;
    NSTableView *_remoteItemsTable;
    NSTextField *_serverStatusLabel;
    NSSearchField *_remoteSearchField;
    BMServerConfig *_selectedServer;
    NSString *_remoteCurrentPath;
    NSArray<BMRemoteItem *> *_displayedRemoteItems;

    // Equalizer controls
    NSButton *_eqToggleCheck;
    NSPopUpButton *_eqPresetPopup;
    NSMutableArray<NSSlider *> *_eqSliders;
    NSMutableArray<NSTextField *> *_eqValueLabels;
    BMVisualizerView *_eqBigVisualizer;

    // Settings / Discord controls
    NSButton *_discordCheck;
    NSTextField *_discordIdField;
    NSTextField *_discordStatusLabel;
    NSTextField *_sleepStatusLabel;
    NSTextField *_foldersSummaryLabel;

    // Player bar controls
    NSImageView *_coverView;
    NSTextField *_nowTitleLabel;
    NSTextField *_nowArtistLabel;
    NSButton *_shuffleBtn;
    NSButton *_playPauseBtn;
    NSButton *_repeatBtn;
    NSSlider *_progressSlider;
    NSTextField *_elapsedLabel;
    NSTextField *_durationLabel;
    NSSlider *_volumeSlider;
    BMVisualizerView *_miniVisualizer;
    BOOL _isSeeking;
}
@end

@implementation BMMainWindowController

- (instancetype)init {
    NSRect frame = NSMakeRect(0, 0, 1120, 720);
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    NSWindow *win = [[NSWindow alloc] initWithContentRect:frame styleMask:style backing:NSBackingStoreBuffered defer:NO];
    win.title = @"Boumusic — macOS Universal";
    win.minSize = NSMakeSize(880, 580);
    win.backgroundColor = BMColorBg();
    if (@available(macOS 10.14, *)) {
        NSAppearance *dark = [NSAppearance appearanceNamed:@"NSAppearanceNameDarkAqua"];
        if (dark) win.appearance = dark;
    } else {
        NSAppearance *vibDark = [NSAppearance appearanceNamed:NSAppearanceNameVibrantDark];
        if (vibDark) win.appearance = vibDark;
    }
    [win center];

    self = [super initWithWindow:win];
    if (self) {
        win.delegate = self;
        _currentSection = BMSectionLibrary;
        _displayedSongs = @[];
        _selectedPlaylistSongs = @[];
        _displayedDownloads = @[];
        _displayedRemoteItems = @[];
        _remoteCurrentPath = @"";
        _eqSliders = [NSMutableArray array];
        _eqValueLabels = [NSMutableArray array];

        [self buildUI];
        [self registerNotifications];
        [self refreshLibraryUI];
        [self refreshPlayerBar];
        [self refreshDiscordUI];

        // Enable drag & drop of folders/audio files
        [win registerForDraggedTypes:@[NSURLPboardType]];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Drag & Drop

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    (void)sender;
    return NSDragOperationCopy;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSPasteboard *pb = [sender draggingPasteboard];
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSURL *u in urls) {
        if (u.path.length > 0) [paths addObject:u.path];
    }
    if (paths.count > 0) {
        [self importDroppedPaths:paths];
        return YES;
    }
    return NO;
}

- (void)importDroppedPaths:(NSArray<NSString *> *)paths {
    NSFileManager *fm = [NSFileManager defaultManager];
    BMSong *firstImported = nil;
    for (NSString *p in paths) {
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:p isDirectory:&isDir]) continue;
        if (isDir) {
            [[BMLibraryManager sharedManager] addFolderAndScan:p completion:nil];
        } else if ([BMLibraryManager isSupportedAudioExtension:p.pathExtension]) {
            BMSong *s = [[BMLibraryManager sharedManager] importSingleAudioFile:p];
            if (!firstImported && s) firstImported = s;
        }
    }
    if (firstImported) {
        [[BMAudioEngine sharedEngine] playSong:firstImported];
    }
}

#pragma mark - Helper UI Builders

- (NSTextField *)makeLabel:(NSString *)text font:(NSFont *)font color:(NSColor *)color frame:(NSRect)frame {
    NSTextField *lbl = [[NSTextField alloc] initWithFrame:frame];
    lbl.stringValue = text ?: @"";
    lbl.font = font;
    lbl.textColor = color;
    lbl.editable = NO;
    lbl.selectable = NO;
    lbl.bordered = NO;
    lbl.drawsBackground = NO;
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
    return lbl;
}

- (NSButton *)makeButton:(NSString *)title frame:(NSRect)frame action:(SEL)action {
    NSButton *b = [[NSButton alloc] initWithFrame:frame];
    b.title = title;
    b.bezelStyle = NSBezelStyleRounded;
    b.target = self;
    b.action = action;
    return b;
}

- (NSImage *)defaultArtworkImage {
    NSSize sz = NSMakeSize(64, 64);
    NSImage *img = [[NSImage alloc] initWithSize:sz];
    [img lockFocus];
    [[NSColor colorWithSRGBRed:0.12 green:0.14 blue:0.22 alpha:1.0] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, 64, 64) xRadius:10 yRadius:10] fill];
    [BMColorCyan() setStroke];
    NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(12, 12, 40, 40)];
    ring.lineWidth = 3.0;
    [ring stroke];
    NSDictionary *attrs = @{NSFontAttributeName: [NSFont boldSystemFontOfSize:22], NSForegroundColorAttributeName: BMColorCyan()};
    [@"♪" drawAtPoint:NSMakePoint(24, 18) withAttributes:attrs];
    [img unlockFocus];
    return img;
}

#pragma mark - Build Root Layout

- (void)buildUI {
    NSView *root = self.window.contentView;
    root.wantsLayer = YES;
    CGFloat W = root.bounds.size.width;
    CGFloat H = root.bounds.size.height;
    CGFloat sidebarW = 210.0;
    CGFloat playerH = 96.0;

    // 1. Left Sidebar
    BMColoredView *sidebar = [[BMColoredView alloc] initWithFrame:NSMakeRect(0, playerH, sidebarW, H - playerH)];
    sidebar.bgColor = BMColorSurface();
    sidebar.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;
    [root addSubview:sidebar];

    NSTextField *brand = [self makeLabel:@"♪ Boumusic" font:[NSFont boldSystemFontOfSize:22] color:BMColorCyan() frame:NSMakeRect(18, sidebar.bounds.size.height - 46, 174, 28)];
    brand.autoresizingMask = NSViewMinYMargin;
    [sidebar addSubview:brand];

    NSTextField *sub = [self makeLabel:@"macOS 10.13 → 27 Universal" font:[NSFont systemFontOfSize:10.5] color:[NSColor lightGrayColor] frame:NSMakeRect(18, sidebar.bounds.size.height - 64, 180, 16)];
    sub.autoresizingMask = NSViewMinYMargin;
    [sidebar addSubview:sub];

    NSArray<NSString *> *titles = @[
        @"🎵  Biblioteca",
        @"★   Favoritos",
        @"📑  Playlists",
        @"⬇   Descargador",
        @"🌐  Servidores",
        @"🎚  Ecualizador",
        @"⚙   Ajustes / Discord"
    ];
    NSMutableArray<NSButton *> *btns = [NSMutableArray array];
    CGFloat btnY = sidebar.bounds.size.height - 112;
    for (NSInteger i = 0; i < (NSInteger)titles.count; i++) {
        NSButton *b = [[NSButton alloc] initWithFrame:NSMakeRect(12, btnY - i * 40, sidebarW - 24, 34)];
        b.title = titles[i];
        b.alignment = NSTextAlignmentLeft;
        b.bezelStyle = NSBezelStyleRounded;
        b.tag = i;
        b.target = self;
        b.action = @selector(onSelectNavButton:);
        b.autoresizingMask = NSViewMinYMargin;
        [sidebar addSubview:b];
        [btns addObject:b];
    }
    _navButtons = btns;

    // 2. Main Content Container
    _contentContainer = [[BMColoredView alloc] initWithFrame:NSMakeRect(sidebarW, playerH, W - sidebarW, H - playerH)];
    ((BMColoredView *)_contentContainer).bgColor = BMColorBg();
    _contentContainer.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [root addSubview:_contentContainer];

    // 3. Bottom Player Bar
    [self buildPlayerBarInRoot:root width:W height:playerH];

    // 4. Build all section views
    [self buildLibrarySection];
    [self buildPlaylistsSection];
    [self buildDownloaderSection];
    [self buildServersSection];
    [self buildEqualizerSection];
    [self buildSettingsSection];

    [self switchToSection:BMSectionLibrary];
}

- (void)buildPlayerBarInRoot:(NSView *)root width:(CGFloat)W height:(CGFloat)playerH {
    BMColoredView *bar = [[BMColoredView alloc] initWithFrame:NSMakeRect(0, 0, W, playerH)];
    bar.bgColor = [NSColor colorWithSRGBRed:0.08 green:0.09 blue:0.13 alpha:1.0];
    bar.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    [root addSubview:bar];

    // Top separator line
    BMColoredView *sep = [[BMColoredView alloc] initWithFrame:NSMakeRect(0, playerH - 1, W, 1)];
    sep.bgColor = [NSColor colorWithSRGBRed:0.0 green:0.96 blue:0.83 alpha:0.25];
    sep.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [bar addSubview:sep];

    // Artwork
    _coverView = [[NSImageView alloc] initWithFrame:NSMakeRect(16, 16, 64, 64)];
    _coverView.imageScaling = NSImageScaleProportionallyUpOrDown;
    _coverView.image = [self defaultArtworkImage];
    _coverView.wantsLayer = YES;
    _coverView.layer.cornerRadius = 8.0;
    _coverView.layer.masksToBounds = YES;
    [bar addSubview:_coverView];

    _nowTitleLabel = [self makeLabel:@"Sin reproducción" font:[NSFont boldSystemFontOfSize:13.5] color:[NSColor whiteColor] frame:NSMakeRect(92, 52, 230, 20)];
    [bar addSubview:_nowTitleLabel];

    _nowArtistLabel = [self makeLabel:@"Añade una carpeta o descarga música" font:[NSFont systemFontOfSize:11.5] color:[NSColor lightGrayColor] frame:NSMakeRect(92, 30, 230, 18)];
    [bar addSubview:_nowArtistLabel];

    // Center transport & progress container
    CGFloat centerW = 430.0;
    CGFloat centerX = (W - centerW) * 0.5;
    NSView *centerBox = [[NSView alloc] initWithFrame:NSMakeRect(centerX, 6, centerW, 84)];
    centerBox.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin;
    [bar addSubview:centerBox];

    _shuffleBtn = [self makeButton:@"🔀" frame:NSMakeRect(75, 46, 44, 30) action:@selector(onToggleShuffle:)];
    NSButton *prevBtn = [self makeButton:@"⏮" frame:NSMakeRect(125, 46, 44, 30) action:@selector(onPrev:)];
    _playPauseBtn = [self makeButton:@"▶" frame:NSMakeRect(175, 44, 72, 34) action:@selector(onPlayPause:)];
    NSButton *nextBtn = [self makeButton:@"⏭" frame:NSMakeRect(253, 46, 44, 30) action:@selector(onNext:)];
    _repeatBtn = [self makeButton:@"🔁" frame:NSMakeRect(303, 46, 44, 30) action:@selector(onToggleRepeat:)];

    [centerBox addSubview:_shuffleBtn];
    [centerBox addSubview:prevBtn];
    [centerBox addSubview:_playPauseBtn];
    [centerBox addSubview:nextBtn];
    [centerBox addSubview:_repeatBtn];

    _elapsedLabel = [self makeLabel:@"0:00" font:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular] color:[NSColor lightGrayColor] frame:NSMakeRect(0, 14, 44, 16)];
    _elapsedLabel.alignment = NSTextAlignmentRight;
    [centerBox addSubview:_elapsedLabel];

    _progressSlider = [[NSSlider alloc] initWithFrame:NSMakeRect(50, 12, 330, 20)];
    _progressSlider.minValue = 0.0;
    _progressSlider.maxValue = 1.0;
    _progressSlider.doubleValue = 0.0;
    _progressSlider.target = self;
    _progressSlider.action = @selector(onSeekSlider:);
    [centerBox addSubview:_progressSlider];

    _durationLabel = [self makeLabel:@"0:00" font:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular] color:[NSColor lightGrayColor] frame:NSMakeRect(386, 14, 44, 16)];
    [centerBox addSubview:_durationLabel];

    // Right: Mini Visualizer + Volume
    NSView *rightBox = [[NSView alloc] initWithFrame:NSMakeRect(W - 295, 8, 280, 80)];
    rightBox.autoresizingMask = NSViewMinXMargin;
    [bar addSubview:rightBox];

    _miniVisualizer = [[BMVisualizerView alloc] initWithFrame:NSMakeRect(0, 34, 276, 42)];
    [rightBox addSubview:_miniVisualizer];

    NSTextField *volIcon = [self makeLabel:@"🔊" font:[NSFont systemFontOfSize:13] color:[NSColor whiteColor] frame:NSMakeRect(40, 7, 24, 18)];
    [rightBox addSubview:volIcon];

    _volumeSlider = [[NSSlider alloc] initWithFrame:NSMakeRect(66, 6, 196, 20)];
    _volumeSlider.minValue = 0.0;
    _volumeSlider.maxValue = 1.0;
    _volumeSlider.floatValue = [BMAudioEngine sharedEngine].volume;
    _volumeSlider.target = self;
    _volumeSlider.action = @selector(onVolumeSlider:);
    [rightBox addSubview:_volumeSlider];
}

#pragma mark - Section 1 & 2: Library / Favorites

- (void)buildLibrarySection {
    NSRect b = _contentContainer.bounds;
    _libraryView = [[NSView alloc] initWithFrame:b];
    _libraryView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _libraryHeaderLabel = [self makeLabel:@"Biblioteca" font:[NSFont boldSystemFontOfSize:22] color:[NSColor whiteColor] frame:NSMakeRect(20, b.size.height - 46, 360, 28)];
    _libraryHeaderLabel.autoresizingMask = NSViewMinYMargin;
    [_libraryView addSubview:_libraryHeaderLabel];

    _searchField = [[NSSearchField alloc] initWithFrame:NSMakeRect(20, b.size.height - 84, 320, 26)];
    _searchField.placeholderString = @"Buscar título, artista o álbum...";
    _searchField.delegate = self;
    _searchField.autoresizingMask = NSViewMinYMargin;
    [_libraryView addSubview:_searchField];

    NSButton *addFolderBtn = [self makeButton:@"+ Carpeta" frame:NSMakeRect(352, b.size.height - 86, 100, 30) action:@selector(onAddFolderClicked:)];
    addFolderBtn.autoresizingMask = NSViewMinYMargin;
    [_libraryView addSubview:addFolderBtn];

    NSButton *rescanBtn = [self makeButton:@"Reescanear" frame:NSMakeRect(458, b.size.height - 86, 100, 30) action:@selector(onRescanClicked:)];
    rescanBtn.autoresizingMask = NSViewMinYMargin;
    [_libraryView addSubview:rescanBtn];

    NSButton *shuffleAllBtn = [self makeButton:@"🔀 Aleatorio" frame:NSMakeRect(564, b.size.height - 86, 110, 30) action:@selector(onShuffleLibrary:)];
    shuffleAllBtn.autoresizingMask = NSViewMinYMargin;
    [_libraryView addSubview:shuffleAllBtn];

    NSButton *actionsBtn = [self makeButton:@"⋯ Opciones" frame:NSMakeRect(680, b.size.height - 86, 108, 30) action:@selector(onShowSelectedSongMenu:)];
    actionsBtn.autoresizingMask = NSViewMinYMargin;
    [_libraryView addSubview:actionsBtn];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 16, b.size.width - 40, b.size.height - 112)];
    scroll.hasVerticalScroller = YES;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scroll.borderType = NSBezelBorder;

    _songsTable = [[NSTableView alloc] initWithFrame:scroll.bounds];
    _songsTable.dataSource = self;
    _songsTable.delegate = self;
    _songsTable.rowHeight = 28.0;
    _songsTable.usesAlternatingRowBackgroundColors = YES;
    _songsTable.doubleAction = @selector(onSongDoubleClicked:);
    _songsTable.target = self;

    NSTableColumn *colFav = [[NSTableColumn alloc] initWithIdentifier:@"fav"];
    colFav.title = @"★";
    colFav.width = 28;
    [_songsTable addTableColumn:colFav];

    NSTableColumn *colTitle = [[NSTableColumn alloc] initWithIdentifier:@"title"];
    colTitle.title = @"Título";
    colTitle.width = 290;
    [_songsTable addTableColumn:colTitle];

    NSTableColumn *colArtist = [[NSTableColumn alloc] initWithIdentifier:@"artist"];
    colArtist.title = @"Artista";
    colArtist.width = 200;
    [_songsTable addTableColumn:colArtist];

    NSTableColumn *colAlbum = [[NSTableColumn alloc] initWithIdentifier:@"album"];
    colAlbum.title = @"Álbum";
    colAlbum.width = 180;
    [_songsTable addTableColumn:colAlbum];

    NSTableColumn *colDur = [[NSTableColumn alloc] initWithIdentifier:@"duration"];
    colDur.title = @"Duración";
    colDur.width = 72;
    [_songsTable addTableColumn:colDur];

    // Right-click menu with Delete Song!
    NSMenu *ctxMenu = [[NSMenu alloc] initWithTitle:@"Canción"];
    [ctxMenu addItemWithTitle:@"▶ Reproducir" action:@selector(ctxPlaySong:) keyEquivalent:@""];
    [ctxMenu addItemWithTitle:@"⏭ Reproducir siguiente" action:@selector(ctxPlayNext:) keyEquivalent:@""];
    [ctxMenu addItemWithTitle:@"➕ Añadir a la cola" action:@selector(ctxAppendQueue:) keyEquivalent:@""];
    [ctxMenu addItemWithTitle:@"★ Alternar Favorito" action:@selector(ctxToggleFavorite:) keyEquivalent:@""];
    [ctxMenu addItemWithTitle:@"📑 Añadir a Playlist..." action:@selector(ctxAddToPlaylist:) keyEquivalent:@""];
    [ctxMenu addItemWithTitle:@"📂 Mostrar en Finder" action:@selector(ctxRevealInFinder:) keyEquivalent:@""];
    [ctxMenu addItem:[NSMenuItem separatorItem]];
    [ctxMenu addItemWithTitle:@"🗑 Borrar canción (Papelera)" action:@selector(ctxDeleteSong:) keyEquivalent:@""];
    for (NSMenuItem *mi in ctxMenu.itemArray) mi.target = self;
    _songsTable.menu = ctxMenu;

    scroll.documentView = _songsTable;
    [_libraryView addSubview:scroll];
}

#pragma mark - Section 3: Playlists

- (void)buildPlaylistsSection {
    NSRect b = _contentContainer.bounds;
    _playlistsView = [[NSView alloc] initWithFrame:b];
    _playlistsView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSTextField *hdr = [self makeLabel:@"Playlists" font:[NSFont boldSystemFontOfSize:22] color:[NSColor whiteColor] frame:NSMakeRect(20, b.size.height - 46, 260, 28)];
    hdr.autoresizingMask = NSViewMinYMargin;
    [_playlistsView addSubview:hdr];

    NSButton *newPl = [self makeButton:@"+ Nueva Playlist" frame:NSMakeRect(20, b.size.height - 84, 130, 30) action:@selector(onCreatePlaylist:)];
    newPl.autoresizingMask = NSViewMinYMargin;
    [_playlistsView addSubview:newPl];

    NSButton *delPl = [self makeButton:@"Borrar Playlist" frame:NSMakeRect(156, b.size.height - 84, 118, 30) action:@selector(onDeletePlaylist:)];
    delPl.autoresizingMask = NSViewMinYMargin;
    [_playlistsView addSubview:delPl];

    NSButton *playPl = [self makeButton:@"▶ Reproducir Playlist" frame:NSMakeRect(290, b.size.height - 84, 160, 30) action:@selector(onPlayPlaylist:)];
    playPl.autoresizingMask = NSViewMinYMargin;
    [_playlistsView addSubview:playPl];

    NSButton *rmTrack = [self makeButton:@"Quitar canción" frame:NSMakeRect(458, b.size.height - 84, 126, 30) action:@selector(onRemoveTrackFromPlaylist:)];
    rmTrack.autoresizingMask = NSViewMinYMargin;
    [_playlistsView addSubview:rmTrack];

    NSScrollView *leftScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 16, 254, b.size.height - 112)];
    leftScroll.hasVerticalScroller = YES;
    leftScroll.borderType = NSBezelBorder;
    leftScroll.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;

    _playlistsTable = [[NSTableView alloc] initWithFrame:leftScroll.bounds];
    _playlistsTable.dataSource = self;
    _playlistsTable.delegate = self;
    _playlistsTable.rowHeight = 28.0;
    NSTableColumn *cPl = [[NSTableColumn alloc] initWithIdentifier:@"plName"];
    cPl.title = @"Tus Playlists";
    cPl.width = 230;
    [_playlistsTable addTableColumn:cPl];
    leftScroll.documentView = _playlistsTable;
    [_playlistsView addSubview:leftScroll];

    NSScrollView *rightScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(290, 16, b.size.width - 310, b.size.height - 112)];
    rightScroll.hasVerticalScroller = YES;
    rightScroll.borderType = NSBezelBorder;
    rightScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _playlistSongsTable = [[NSTableView alloc] initWithFrame:rightScroll.bounds];
    _playlistSongsTable.dataSource = self;
    _playlistSongsTable.delegate = self;
    _playlistSongsTable.rowHeight = 26.0;
    _playlistSongsTable.doubleAction = @selector(onPlaylistSongDoubleClicked:);
    _playlistSongsTable.target = self;

    NSTableColumn *cT = [[NSTableColumn alloc] initWithIdentifier:@"plTitle"];
    cT.title = @"Título";
    cT.width = 260;
    [_playlistSongsTable addTableColumn:cT];
    NSTableColumn *cA = [[NSTableColumn alloc] initWithIdentifier:@"plArtist"];
    cA.title = @"Artista";
    cA.width = 180;
    [_playlistSongsTable addTableColumn:cA];
    NSTableColumn *cD = [[NSTableColumn alloc] initWithIdentifier:@"plDur"];
    cD.title = @"Duración";
    cD.width = 70;
    [_playlistSongsTable addTableColumn:cD];
    rightScroll.documentView = _playlistSongsTable;
    [_playlistsView addSubview:rightScroll];
}

#pragma mark - Section 4: Downloader

- (void)buildDownloaderSection {
    NSRect b = _contentContainer.bounds;
    _downloaderView = [[NSView alloc] initWithFrame:b];
    _downloaderView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSTextField *hdr = [self makeLabel:@"Descargador de Música (YouTube / Spotify / Texto)" font:[NSFont boldSystemFontOfSize:20] color:[NSColor whiteColor] frame:NSMakeRect(20, b.size.height - 46, 620, 28)];
    hdr.autoresizingMask = NSViewMinYMargin;
    [_downloaderView addSubview:hdr];

    NSTextField *hint = [self makeLabel:@"Pega un enlace de YouTube, un enlace de Spotify (track) o escribe 'Artista - Canción'. Se guarda en ~/Music/Boumusic/Downloads." font:[NSFont systemFontOfSize:12] color:[NSColor lightGrayColor] frame:NSMakeRect(20, b.size.height - 68, b.size.width - 40, 18)];
    hint.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [_downloaderView addSubview:hint];

    _downloadInputField = [[NSTextField alloc] initWithFrame:NSMakeRect(20, b.size.height - 106, b.size.width - 280, 28)];
    _downloadInputField.placeholderString = @"https://open.spotify.com/track/... o https://youtu.be/... o Daft Punk - Get Lucky";
    _downloadInputField.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [_downloaderView addSubview:_downloadInputField];

    NSButton *dlBtn = [self makeButton:@"⬇ Descargar" frame:NSMakeRect(b.size.width - 248, b.size.height - 108, 114, 32) action:@selector(onStartDownload:)];
    dlBtn.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    [_downloaderView addSubview:dlBtn];

    NSButton *clrBtn = [self makeButton:@"Limpiar lista" frame:NSMakeRect(b.size.width - 128, b.size.height - 108, 108, 32) action:@selector(onClearDownloads:)];
    clrBtn.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    [_downloaderView addSubview:clrBtn];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 16, b.size.width - 40, b.size.height - 134)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _downloadsTable = [[NSTableView alloc] initWithFrame:scroll.bounds];
    _downloadsTable.dataSource = self;
    _downloadsTable.delegate = self;
    _downloadsTable.rowHeight = 28.0;

    NSTableColumn *cTitle = [[NSTableColumn alloc] initWithIdentifier:@"dlTitle"];
    cTitle.title = @"Pista / Búsqueda";
    cTitle.width = 320;
    [_downloadsTable addTableColumn:cTitle];

    NSTableColumn *cStatus = [[NSTableColumn alloc] initWithIdentifier:@"dlStatus"];
    cStatus.title = @"Estado";
    cStatus.width = 360;
    [_downloadsTable addTableColumn:cStatus];

    NSTableColumn *cProg = [[NSTableColumn alloc] initWithIdentifier:@"dlProg"];
    cProg.title = @"Progreso";
    cProg.width = 80;
    [_downloadsTable addTableColumn:cProg];

    scroll.documentView = _downloadsTable;
    [_downloaderView addSubview:scroll];
}

#pragma mark - Section 5: Servers (Tailscale Funnel, Subsonic, WebDAV, SMB)

- (void)buildServersSection {
    NSRect b = _contentContainer.bounds;
    _serversView = [[NSView alloc] initWithFrame:b];
    _serversView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSTextField *hdr = [self makeLabel:@"Servidores (FTP • Tailscale Funnel • Subsonic • WebDAV • SMB)" font:[NSFont boldSystemFontOfSize:20] color:[NSColor whiteColor] frame:NSMakeRect(20, b.size.height - 46, 720, 28)];
    hdr.autoresizingMask = NSViewMinYMargin;
    [_serversView addSubview:hdr];

    NSButton *addSrv = [self makeButton:@"+ Servidor" frame:NSMakeRect(20, b.size.height - 84, 102, 30) action:@selector(onAddServer:)];
    addSrv.autoresizingMask = NSViewMinYMargin;
    [_serversView addSubview:addSrv];

    NSButton *delSrv = [self makeButton:@"Eliminar" frame:NSMakeRect(128, b.size.height - 84, 84, 30) action:@selector(onDeleteServer:)];
    delSrv.autoresizingMask = NSViewMinYMargin;
    [_serversView addSubview:delSrv];

    NSButton *pingSrv = [self makeButton:@"Probar / Montar" frame:NSMakeRect(218, b.size.height - 84, 128, 30) action:@selector(onPingServer:)];
    pingSrv.autoresizingMask = NSViewMinYMargin;
    [_serversView addSubview:pingSrv];

    _remoteSearchField = [[NSSearchField alloc] initWithFrame:NSMakeRect(360, b.size.height - 82, 230, 26)];
    _remoteSearchField.placeholderString = @"Buscar en el servidor...";
    _remoteSearchField.target = self;
    _remoteSearchField.action = @selector(onRemoteSearch:);
    _remoteSearchField.autoresizingMask = NSViewMinYMargin;
    [_serversView addSubview:_remoteSearchField];

    NSButton *upBtn = [self makeButton:@"⬆ Subir" frame:NSMakeRect(598, b.size.height - 84, 82, 30) action:@selector(onRemoteGoUp:)];
    upBtn.autoresizingMask = NSViewMinYMargin;
    [_serversView addSubview:upBtn];

    NSButton *dlRemote = [self makeButton:@"⬇ Bajar al Mac" frame:NSMakeRect(686, b.size.height - 84, 124, 30) action:@selector(onDownloadSelectedRemote:)];
    dlRemote.autoresizingMask = NSViewMinYMargin;
    [_serversView addSubview:dlRemote];

    _serverStatusLabel = [self makeLabel:@"Añade un servidor FTP/FTPS, Tailscale Funnel, Subsonic, WebDAV o SMB para explorar y bajar tu música." font:[NSFont systemFontOfSize:11.5] color:BMColorCyan() frame:NSMakeRect(20, b.size.height - 108, b.size.width - 40, 18)];
    _serverStatusLabel.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [_serversView addSubview:_serverStatusLabel];

    NSScrollView *leftScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 16, 250, b.size.height - 134)];
    leftScroll.hasVerticalScroller = YES;
    leftScroll.borderType = NSBezelBorder;
    leftScroll.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;

    _serversListTable = [[NSTableView alloc] initWithFrame:leftScroll.bounds];
    _serversListTable.dataSource = self;
    _serversListTable.delegate = self;
    _serversListTable.rowHeight = 32.0;
    NSTableColumn *cSrv = [[NSTableColumn alloc] initWithIdentifier:@"srvName"];
    cSrv.title = @"Servidores guardados";
    cSrv.width = 230;
    [_serversListTable addTableColumn:cSrv];
    leftScroll.documentView = _serversListTable;
    [_serversView addSubview:leftScroll];

    NSScrollView *rightScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(284, 16, b.size.width - 304, b.size.height - 134)];
    rightScroll.hasVerticalScroller = YES;
    rightScroll.borderType = NSBezelBorder;
    rightScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _remoteItemsTable = [[NSTableView alloc] initWithFrame:rightScroll.bounds];
    _remoteItemsTable.dataSource = self;
    _remoteItemsTable.delegate = self;
    _remoteItemsTable.rowHeight = 26.0;
    _remoteItemsTable.doubleAction = @selector(onRemoteItemDoubleClicked:);
    _remoteItemsTable.target = self;

    NSTableColumn *cRName = [[NSTableColumn alloc] initWithIdentifier:@"rName"];
    cRName.title = @"Carpeta / Canción remota";
    cRName.width = 390;
    [_remoteItemsTable addTableColumn:cRName];

    NSTableColumn *cRSize = [[NSTableColumn alloc] initWithIdentifier:@"rSize"];
    cRSize.title = @"Tamaño";
    cRSize.width = 90;
    [_remoteItemsTable addTableColumn:cRSize];

    rightScroll.documentView = _remoteItemsTable;
    [_serversView addSubview:rightScroll];
}

#pragma mark - Section 6: Equalizer (10-Band AVAudioUnitEQ + Big Visualizer)

- (void)buildEqualizerSection {
    NSRect b = _contentContainer.bounds;
    _equalizerView = [[NSView alloc] initWithFrame:b];
    _equalizerView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSTextField *hdr = [self makeLabel:@"Ecualizador Gráfico de 10 Bandas (AVAudioUnitEQ)" font:[NSFont boldSystemFontOfSize:20] color:[NSColor whiteColor] frame:NSMakeRect(20, b.size.height - 46, 560, 28)];
    hdr.autoresizingMask = NSViewMinYMargin;
    [_equalizerView addSubview:hdr];

    _eqToggleCheck = [[NSButton alloc] initWithFrame:NSMakeRect(20, b.size.height - 84, 160, 24)];
    [_eqToggleCheck setButtonType:NSButtonTypeSwitch];
    _eqToggleCheck.title = @"Activar Ecualizador";
    _eqToggleCheck.state = [BMAudioEngine sharedEngine].eqEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    _eqToggleCheck.target = self;
    _eqToggleCheck.action = @selector(onEqToggle:);
    _eqToggleCheck.autoresizingMask = NSViewMinYMargin;
    [_equalizerView addSubview:_eqToggleCheck];

    _eqPresetPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(190, b.size.height - 86, 180, 28) pullsDown:NO];
    NSArray<NSString *> *presetOrder = @[@"Plano", @"Bass Boost", @"Electrónica", @"Rock", @"Pop", @"Vocal", @"Acústico"];
    [_eqPresetPopup addItemsWithTitles:presetOrder];
    [_eqPresetPopup selectItemWithTitle:[BMAudioEngine sharedEngine].currentEqPreset ?: @"Plano"];
    _eqPresetPopup.target = self;
    _eqPresetPopup.action = @selector(onEqPresetChanged:);
    _eqPresetPopup.autoresizingMask = NSViewMinYMargin;
    [_equalizerView addSubview:_eqPresetPopup];

    NSButton *resetEq = [self makeButton:@"Reset (0 dB)" frame:NSMakeRect(382, b.size.height - 86, 110, 28) action:@selector(onEqReset:)];
    resetEq.autoresizingMask = NSViewMinYMargin;
    [_equalizerView addSubview:resetEq];

    // 10 vertical sliders
    NSArray<NSString *> *freqLabels = @[@"32Hz", @"64Hz", @"125Hz", @"250Hz", @"500Hz", @"1kHz", @"2kHz", @"4kHz", @"8kHz", @"16kHz"];
    CGFloat startX = 32.0;
    CGFloat colStep = 78.0;
    CGFloat sliderY = b.size.height - 320.0;

    for (NSInteger i = 0; i < BM_EQ_BAND_COUNT; i++) {
        CGFloat x = startX + i * colStep;
        float gain = [[BMAudioEngine sharedEngine] gainForBand:i];

        NSTextField *valLbl = [self makeLabel:[NSString stringWithFormat:@"%+.1f dB", gain] font:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium] color:BMColorCyan() frame:NSMakeRect(x - 10, sliderY + 190, 64, 18)];
        valLbl.alignment = NSTextAlignmentCenter;
        valLbl.autoresizingMask = NSViewMinYMargin;
        [_equalizerView addSubview:valLbl];
        [_eqValueLabels addObject:valLbl];

        NSSlider *sl = [[NSSlider alloc] initWithFrame:NSMakeRect(x + 10, sliderY, 24, 184)];
        sl.minValue = -12.0;
        sl.maxValue = 12.0;
        sl.floatValue = gain;
        sl.tag = i;
        sl.target = self;
        sl.action = @selector(onEqBandSlider:);
        sl.autoresizingMask = NSViewMinYMargin;
        [_equalizerView addSubview:sl];
        [_eqSliders addObject:sl];

        NSTextField *fLbl = [self makeLabel:freqLabels[i] font:[NSFont boldSystemFontOfSize:11.5] color:[NSColor lightGrayColor] frame:NSMakeRect(x - 4, sliderY - 24, 52, 18)];
        fLbl.alignment = NSTextAlignmentCenter;
        fLbl.autoresizingMask = NSViewMinYMargin;
        [_equalizerView addSubview:fLbl];
    }

    // Large live visualizer below the EQ sliders
    _eqBigVisualizer = [[BMVisualizerView alloc] initWithFrame:NSMakeRect(20, 20, b.size.width - 40, MAX(120, sliderY - 56))];
    _eqBigVisualizer.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_equalizerView addSubview:_eqBigVisualizer];
}

#pragma mark - Section 7: Settings & Discord Rich Presence

- (void)buildSettingsSection {
    NSRect b = _contentContainer.bounds;
    _settingsView = [[NSView alloc] initWithFrame:b];
    _settingsView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    CGFloat y = b.size.height - 46;
    NSTextField *hdr = [self makeLabel:@"Ajustes, Discord Rich Presence y Temporizador" font:[NSFont boldSystemFontOfSize:20] color:[NSColor whiteColor] frame:NSMakeRect(20, y, 600, 28)];
    hdr.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:hdr];

    // Discord block
    y -= 44;
    NSTextField *dTitle = [self makeLabel:@"🎮 Discord Rich Presence (IPC nativo macOS)" font:[NSFont boldSystemFontOfSize:14] color:BMColorCyan() frame:NSMakeRect(20, y, 420, 22)];
    dTitle.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:dTitle];

    y -= 32;
    _discordCheck = [[NSButton alloc] initWithFrame:NSMakeRect(20, y, 300, 22)];
    [_discordCheck setButtonType:NSButtonTypeSwitch];
    _discordCheck.title = @"Mostrar canción actual en mi perfil de Discord";
    _discordCheck.state = [BMDiscordRPC sharedRPC].enabled ? NSControlStateValueOn : NSControlStateValueOff;
    _discordCheck.target = self;
    _discordCheck.action = @selector(onDiscordToggle:);
    _discordCheck.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:_discordCheck];

    y -= 36;
    NSTextField *idLbl = [self makeLabel:@"Discord Application ID:" font:[NSFont systemFontOfSize:12] color:[NSColor lightGrayColor] frame:NSMakeRect(20, y + 4, 150, 18)];
    idLbl.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:idLbl];

    _discordIdField = [[NSTextField alloc] initWithFrame:NSMakeRect(175, y, 220, 24)];
    _discordIdField.stringValue = [BMDiscordRPC sharedRPC].clientId ?: BMDiscordDefaultClientID;
    _discordIdField.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:_discordIdField];

    NSButton *saveRpc = [self makeButton:@"Aplicar ID" frame:NSMakeRect(405, y - 2, 100, 28) action:@selector(onSaveDiscordId:)];
    saveRpc.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:saveRpc];

    y -= 28;
    _discordStatusLabel = [self makeLabel:@"Estado: Esperando a Discord..." font:[NSFont systemFontOfSize:12] color:[NSColor lightGrayColor] frame:NSMakeRect(20, y, 520, 18)];
    _discordStatusLabel.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:_discordStatusLabel];

    // Sleep Timer block
    y -= 48;
    NSTextField *stTitle = [self makeLabel:@"🌙 Temporizador de apagado (Sleep Timer)" font:[NSFont boldSystemFontOfSize:14] color:BMColorPurple() frame:NSMakeRect(20, y, 420, 22)];
    stTitle.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:stTitle];

    y -= 36;
    NSArray<NSNumber *> *mins = @[@0, @15, @30, @45, @60];
    NSArray<NSString *> *lbls = @[@"Desactivar", @"15 min", @"30 min", @"45 min", @"60 min"];
    for (NSInteger i = 0; i < (NSInteger)mins.count; i++) {
        NSButton *tb = [self makeButton:lbls[i] frame:NSMakeRect(20 + i * 96, y, 88, 28) action:@selector(onSleepTimerButton:)];
        tb.tag = [mins[i] integerValue];
        tb.autoresizingMask = NSViewMinYMargin;
        [_settingsView addSubview:tb];
    }

    y -= 26;
    _sleepStatusLabel = [self makeLabel:@"Temporizador inactivo" font:[NSFont systemFontOfSize:12] color:[NSColor lightGrayColor] frame:NSMakeRect(20, y, 420, 18)];
    _sleepStatusLabel.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:_sleepStatusLabel];

    // Folders & Info block
    y -= 48;
    NSTextField *fTitle = [self makeLabel:@"📂 Carpetas monitorizadas y Descargas" font:[NSFont boldSystemFontOfSize:14] color:BMColorCyan() frame:NSMakeRect(20, y, 420, 22)];
    fTitle.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:fTitle];

    y -= 34;
    NSButton *openDlDir = [self makeButton:@"Abrir carpeta de Descargas en Finder" frame:NSMakeRect(20, y, 250, 28) action:@selector(onOpenDownloadsFolder:)];
    openDlDir.autoresizingMask = NSViewMinYMargin;
    [_settingsView addSubview:openDlDir];

    y -= 76;
    _foldersSummaryLabel = [self makeLabel:@"" font:[NSFont systemFontOfSize:11.5] color:[NSColor lightGrayColor] frame:NSMakeRect(20, y, b.size.width - 40, 68)];
    _foldersSummaryLabel.maximumNumberOfLines = 4;
    _foldersSummaryLabel.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [_settingsView addSubview:_foldersSummaryLabel];
}

#pragma mark - Navigation & Refresh

- (void)switchToSection:(BMSection)sec {
    _currentSection = sec;
    for (NSView *sub in [_contentContainer.subviews copy]) {
        [sub removeFromSuperview];
    }
    NSView *target = _libraryView;
    switch (sec) {
        case BMSectionLibrary:
            _libraryHeaderLabel.stringValue = @"Biblioteca";
            target = _libraryView;
            break;
        case BMSectionFavorites:
            _libraryHeaderLabel.stringValue = @"Favoritos";
            target = _libraryView;
            break;
        case BMSectionPlaylists: target = _playlistsView; break;
        case BMSectionDownloader: target = _downloaderView; break;
        case BMSectionServers: target = _serversView; break;
        case BMSectionEqualizer: target = _equalizerView; break;
        case BMSectionSettings: target = _settingsView; break;
    }
    target.frame = _contentContainer.bounds;
    [_contentContainer addSubview:target];

    for (NSButton *b in _navButtons) {
        b.state = (b.tag == sec) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [self refreshLibraryUI];
    [self refreshPlaylistsUI];
    [self refreshDownloadsUI];
    [self refreshServersUI];
    [self refreshSettingsUI];
}

- (void)onSelectNavButton:(NSButton *)sender {
    [self switchToSection:(BMSection)sender.tag];
}

- (void)registerNotifications {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(onLibraryUpdated:) name:BMLibraryDidUpdateNotification object:nil];
    [nc addObserver:self selector:@selector(onAudioStateChanged:) name:BMAudioEngineStateChangedNotification object:nil];
    [nc addObserver:self selector:@selector(onAudioSongChanged:) name:BMAudioEngineSongChangedNotification object:nil];
    [nc addObserver:self selector:@selector(onAudioProgress:) name:BMAudioEngineProgressNotification object:nil];
    [nc addObserver:self selector:@selector(onAudioSpectrum:) name:BMAudioEngineSpectrumNotification object:nil];
    [nc addObserver:self selector:@selector(onDownloadsUpdated:) name:BMDownloaderDidUpdateNotification object:nil];
    [nc addObserver:self selector:@selector(onDiscordStatusUpdated:) name:BMDiscordRPCStatusChangedNotification object:nil];
}

- (void)onLibraryUpdated:(NSNotification *)n { (void)n; [self refreshLibraryUI]; [self refreshPlaylistsUI]; [self refreshServersUI]; [self refreshSettingsUI]; }
- (void)onDownloadsUpdated:(NSNotification *)n { (void)n; [self refreshDownloadsUI]; }
- (void)onDiscordStatusUpdated:(NSNotification *)n { (void)n; [self refreshDiscordUI]; }

- (void)onAudioSongChanged:(NSNotification *)n {
    (void)n;
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    if (eng.currentSong) {
        [[BMLibraryManager sharedManager] incrementPlayCountForSong:eng.currentSong];
    }
    [self refreshPlayerBar];
    [[BMDiscordRPC sharedRPC] updateWithSong:eng.currentSong isPlaying:eng.isPlaying currentTime:eng.currentTime duration:eng.duration];
}

- (void)onAudioStateChanged:(NSNotification *)n {
    (void)n;
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    [self refreshPlayerBar];
    if (!eng.isPlaying) {
        _miniVisualizer.active = NO;
        _eqBigVisualizer.active = NO;
    }
    [[BMDiscordRPC sharedRPC] updateWithSong:eng.currentSong isPlaying:eng.isPlaying currentTime:eng.currentTime duration:eng.duration];
}

- (void)onAudioProgress:(NSNotification *)n {
    (void)n;
    if (_isSeeking) return;
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    _elapsedLabel.stringValue = BMFormatTime(eng.currentTime);
    _durationLabel.stringValue = BMFormatTime(eng.duration);
    if (eng.duration > 0) {
        _progressSlider.doubleValue = eng.currentTime / eng.duration;
    }
    if (eng.sleepTimerRemaining > 0) {
        _sleepStatusLabel.stringValue = [NSString stringWithFormat:@"Pausa automática en %@", BMFormatTime(eng.sleepTimerRemaining)];
    } else {
        _sleepStatusLabel.stringValue = @"Temporizador inactivo";
    }
}

- (void)onAudioSpectrum:(NSNotification *)n {
    NSArray<NSNumber *> *bands = n.userInfo[@"bands"];
    if (!bands) return;
    [_miniVisualizer updateBands:bands];
    if (_currentSection == BMSectionEqualizer) {
        [_eqBigVisualizer updateBands:bands];
    }
}

- (void)refreshLibraryUI {
    BOOL favOnly = (_currentSection == BMSectionFavorites);
    _displayedSongs = [[BMLibraryManager sharedManager] songsMatchingQuery:_searchField.stringValue onlyFavorites:favOnly];
    NSString *prefix = favOnly ? @"Favoritos" : @"Biblioteca";
    _libraryHeaderLabel.stringValue = [NSString stringWithFormat:@"%@ (%lu)", prefix, (unsigned long)_displayedSongs.count];
    [_songsTable reloadData];
}

- (void)refreshPlaylistsUI {
    [_playlistsTable reloadData];
    if (_selectedPlaylist) {
        _selectedPlaylistSongs = [[BMLibraryManager sharedManager] songsInPlaylist:_selectedPlaylist];
    } else {
        _selectedPlaylistSongs = @[];
    }
    [_playlistSongsTable reloadData];
}

- (void)refreshDownloadsUI {
    _displayedDownloads = [BMDownloader sharedDownloader].tasks;
    [_downloadsTable reloadData];
}

- (void)refreshServersUI {
    [_serversListTable reloadData];
    [_remoteItemsTable reloadData];
}

- (void)refreshSettingsUI {
    NSArray<NSString *> *folders = [BMLibraryManager sharedManager].watchedFolders;
    _foldersSummaryLabel.stringValue = [NSString stringWithFormat:@"Carpetas activas:\n%@", [folders componentsJoinedByString:@"\n"]];
}

- (void)refreshDiscordUI {
    BMDiscordRPC *rpc = [BMDiscordRPC sharedRPC];
    _discordStatusLabel.stringValue = [NSString stringWithFormat:@"Estado: %@", rpc.statusText ?: @""];
    _discordStatusLabel.textColor = rpc.isConnected ? BMColorCyan() : [NSColor lightGrayColor];
}

- (void)refreshPlayerBar {
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    BMSong *s = eng.currentSong;
    if (s) {
        _nowTitleLabel.stringValue = s.title ?: @"Boumusic";
        _nowArtistLabel.stringValue = s.artist ?: @"Artista desconocido";
        NSImage *art = s.artworkData ? [[NSImage alloc] initWithData:s.artworkData] : nil;
        _coverView.image = art ?: [self defaultArtworkImage];
    } else {
        _nowTitleLabel.stringValue = @"Sin reproducción";
        _nowArtistLabel.stringValue = @"Arrastra una carpeta o descarga música";
        _coverView.image = [self defaultArtworkImage];
    }
    _playPauseBtn.title = eng.isPlaying ? @"⏸" : @"▶";
    _shuffleBtn.title = eng.shuffleEnabled ? @"🔀✓" : @"🔀";
    if (eng.repeatMode == BMRepeatModeOne) _repeatBtn.title = @"🔂";
    else if (eng.repeatMode == BMRepeatModeAll) _repeatBtn.title = @"🔁✓";
    else _repeatBtn.title = @"🔁";

    _elapsedLabel.stringValue = BMFormatTime(eng.currentTime);
    _durationLabel.stringValue = BMFormatTime(eng.duration);
    _progressSlider.doubleValue = (eng.duration > 0) ? (eng.currentTime / eng.duration) : 0.0;
}

#pragma mark - Library Actions & Context Menu

- (void)openAddFolderPanel {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = YES;
    panel.prompt = @"Añadir carpeta";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK) {
            for (NSURL *u in panel.URLs) {
                [[BMLibraryManager sharedManager] addFolderAndScan:u.path completion:nil];
            }
        }
    }];
}

- (void)focusSearchField {
    [self switchToSection:BMSectionLibrary];
    [self.window makeFirstResponder:_searchField];
}

- (void)onAddFolderClicked:(id)sender { (void)sender; [self openAddFolderPanel]; }
- (void)onRescanClicked:(id)sender { (void)sender; [[BMLibraryManager sharedManager] rescanAllFoldersWithCompletion:nil]; }

- (void)onShuffleLibrary:(id)sender {
    (void)sender;
    if (_displayedSongs.count == 0) return;
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    eng.shuffleEnabled = YES;
    NSInteger idx = (NSInteger)arc4random_uniform((uint32_t)_displayedSongs.count);
    [eng playQueue:_displayedSongs startingAtIndex:idx];
}

- (void)onSongDoubleClicked:(id)sender {
    (void)sender;
    NSInteger row = _songsTable.clickedRow;
    if (row < 0 || row >= (NSInteger)_displayedSongs.count) return;
    [[BMAudioEngine sharedEngine] playQueue:_displayedSongs startingAtIndex:row];
}

- (BMSong *)contextTargetSong {
    NSInteger row = _songsTable.clickedRow;
    if (row < 0) row = _songsTable.selectedRow;
    if (row < 0 || row >= (NSInteger)_displayedSongs.count) return nil;
    return _displayedSongs[row];
}

- (void)onShowSelectedSongMenu:(NSButton *)sender {
    if (![self contextTargetSong]) return;
    [NSMenu popUpContextMenu:_songsTable.menu withEvent:[NSApp currentEvent] forView:sender];
}

- (void)ctxPlaySong:(id)sender {
    (void)sender;
    BMSong *s = [self contextTargetSong];
    if (!s) return;
    NSUInteger idx = [_displayedSongs indexOfObject:s];
    [[BMAudioEngine sharedEngine] playQueue:_displayedSongs startingAtIndex:(idx == NSNotFound ? 0 : (NSInteger)idx)];
}

- (void)ctxPlayNext:(id)sender { (void)sender; BMSong *s = [self contextTargetSong]; if (s) [[BMAudioEngine sharedEngine] playNextInQueue:s]; }
- (void)ctxAppendQueue:(id)sender { (void)sender; BMSong *s = [self contextTargetSong]; if (s) [[BMAudioEngine sharedEngine] appendToQueue:s]; }
- (void)ctxToggleFavorite:(id)sender { (void)sender; BMSong *s = [self contextTargetSong]; if (s) [[BMLibraryManager sharedManager] toggleFavoriteForSong:s]; }

- (void)ctxRevealInFinder:(id)sender {
    (void)sender;
    BMSong *s = [self contextTargetSong];
    if (s && s.filePath.length > 0) {
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:s.filePath]]];
    }
}

- (void)ctxAddToPlaylist:(id)sender {
    (void)sender;
    BMSong *s = [self contextTargetSong];
    if (!s) return;
    NSArray<BMPlaylist *> *pls = [BMLibraryManager sharedManager].playlists;
    if (pls.count == 0) {
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = @"No hay playlists todavía";
        a.informativeText = @"Crea primero una playlist en la sección Playlists.";
        [a runModal];
        return;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"Añadir '%@' a playlist", s.title];
    [alert addButtonWithTitle:@"Añadir"];
    [alert addButtonWithTitle:@"Cancelar"];
    NSPopUpButton *pop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 260, 26) pullsDown:NO];
    for (BMPlaylist *p in pls) [pop addItemWithTitle:p.name];
    alert.accessoryView = pop;
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        NSInteger idx = pop.indexOfSelectedItem;
        if (idx >= 0 && idx < (NSInteger)pls.count) {
            [[BMLibraryManager sharedManager] addSong:s toPlaylist:pls[idx]];
        }
    }
}

- (void)ctxDeleteSong:(id)sender {
    (void)sender;
    BMSong *s = [self contextTargetSong];
    if (!s) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"¿Borrar canción?";
    alert.informativeText = [NSString stringWithFormat:@"Se enviará a la Papelera de macOS:\n%@", s.title];
    alert.alertStyle = NSAlertStyleWarning;
    [alert addButtonWithTitle:@"Mover a la Papelera"];
    [alert addButtonWithTitle:@"Cancelar"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        BMAudioEngine *eng = [BMAudioEngine sharedEngine];
        if ([eng.currentSong.songId isEqualToString:s.songId]) {
            [eng stop];
        }
        [[BMLibraryManager sharedManager] deleteSongFromDisk:s error:nil];
    }
}

- (void)controlTextDidChange:(NSNotification *)obj {
    if (obj.object == _searchField) {
        [self refreshLibraryUI];
    }
}

#pragma mark - Playlists Actions

- (void)onCreatePlaylist:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Nueva Playlist";
    [alert addButtonWithTitle:@"Crear"];
    [alert addButtonWithTitle:@"Cancelar"];
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    input.placeholderString = @"Nombre de la playlist";
    alert.accessoryView = input;
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        NSString *name = [input.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length > 0) {
            _selectedPlaylist = [[BMLibraryManager sharedManager] createPlaylistWithName:name];
            [self refreshPlaylistsUI];
        }
    }
}

- (void)onDeletePlaylist:(id)sender {
    (void)sender;
    if (!_selectedPlaylist) return;
    [[BMLibraryManager sharedManager] deletePlaylist:_selectedPlaylist];
    _selectedPlaylist = nil;
    [self refreshPlaylistsUI];
}

- (void)onPlayPlaylist:(id)sender {
    (void)sender;
    if (_selectedPlaylistSongs.count > 0) {
        [[BMAudioEngine sharedEngine] playQueue:_selectedPlaylistSongs startingAtIndex:0];
    }
}

- (void)onPlaylistSongDoubleClicked:(id)sender {
    (void)sender;
    NSInteger row = _playlistSongsTable.clickedRow;
    if (row >= 0 && row < (NSInteger)_selectedPlaylistSongs.count) {
        [[BMAudioEngine sharedEngine] playQueue:_selectedPlaylistSongs startingAtIndex:row];
    }
}

- (void)onRemoveTrackFromPlaylist:(id)sender {
    (void)sender;
    NSInteger row = _playlistSongsTable.selectedRow;
    if (_selectedPlaylist && row >= 0 && row < (NSInteger)_selectedPlaylistSongs.count) {
        BMSong *s = _selectedPlaylistSongs[row];
        [[BMLibraryManager sharedManager] removeSongId:s.songId fromPlaylist:_selectedPlaylist];
        [self refreshPlaylistsUI];
    }
}

#pragma mark - Downloader Actions

- (void)onStartDownload:(id)sender {
    (void)sender;
    NSString *text = _downloadInputField.stringValue;
    if ([[BMDownloader sharedDownloader] enqueueDownloadForInput:text]) {
        _downloadInputField.stringValue = @"";
    }
}

- (void)onClearDownloads:(id)sender { (void)sender; [[BMDownloader sharedDownloader] clearFinishedTasks]; }

#pragma mark - Servers Actions

- (void)onAddServer:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Añadir Servidor de Música";
    [alert addButtonWithTitle:@"Guardar"];
    [alert addButtonWithTitle:@"Cancelar"];

    NSView *form = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, 148)];
    NSTextField *nameF = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 120, 360, 24)];
    nameF.placeholderString = @"Nombre (ej: Casa Funnel, Navidrome, NAS...)";

    NSPopUpButton *typeP = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 88, 360, 26) pullsDown:NO];
    [typeP addItemsWithTitles:@[@"Tailscale Funnel / Boumusic", @"Subsonic / Navidrome", @"WebDAV", @"SMB (Carpeta Red macOS)", @"FTP / FTPS"]];

    NSTextField *urlF = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 58, 360, 24)];
    urlF.placeholderString = @"ftp://192.168.1.x:21 o https://tu-pc.tailnet.ts.net";

    NSTextField *userF = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 29, 360, 24)];
    userF.placeholderString = @"Usuario (FTP/Subsonic/WebDAV; vacío = anonymous)";

    NSSecureTextField *secF = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 360, 24)];
    secF.placeholderString = @"Token secreto o Contraseña";

    [form addSubview:nameF];
    [form addSubview:typeP];
    [form addSubview:urlF];
    [form addSubview:userF];
    [form addSubview:secF];
    alert.accessoryView = form;

    if ([alert runModal] == NSAlertFirstButtonReturn) {
        if (urlF.stringValue.length == 0) return;
        BMServerConfig *cfg = [[BMServerConfig alloc] init];
        cfg.serverId = [[NSUUID UUID] UUIDString];
        cfg.name = nameF.stringValue.length > 0 ? nameF.stringValue : @"Mi Servidor";
        cfg.type = (BMServerType)typeP.indexOfSelectedItem;
        cfg.url = urlF.stringValue;
        cfg.username = userF.stringValue;
        cfg.secret = secF.stringValue;
        [[BMLibraryManager sharedManager] saveServer:cfg];
        _selectedServer = cfg;
        _remoteCurrentPath = @"";
        [self loadRemoteItemsWithQuery:nil];
    }
}

- (void)onDeleteServer:(id)sender {
    (void)sender;
    if (!_selectedServer) return;
    [[BMLibraryManager sharedManager] deleteServer:_selectedServer];
    _selectedServer = nil;
    _displayedRemoteItems = @[];
    [self refreshServersUI];
}

- (void)onPingServer:(id)sender {
    (void)sender;
    if (!_selectedServer) return;
    _serverStatusLabel.stringValue = @"Conectando...";
    [[BMServerClient sharedClient] pingServer:_selectedServer completion:^(BOOL ok, NSString *message) {
        self->_serverStatusLabel.stringValue = [NSString stringWithFormat:@"%@: %@", ok ? @"OK" : @"Error", message ?: @""];
        if (ok) [self loadRemoteItemsWithQuery:nil];
    }];
}

- (void)loadRemoteItemsWithQuery:(NSString *)q {
    if (!_selectedServer) return;
    _serverStatusLabel.stringValue = @"Cargando catálogo remoto...";
    [[BMServerClient sharedClient] listItemsForServer:_selectedServer path:_remoteCurrentPath query:q completion:^(NSArray<BMRemoteItem *> *items, NSString *errorMessage) {
        if (errorMessage) {
            self->_serverStatusLabel.stringValue = [NSString stringWithFormat:@"Error: %@", errorMessage];
        } else {
            self->_displayedRemoteItems = items ?: @[];
            self->_serverStatusLabel.stringValue = [NSString stringWithFormat:@"%@ — %lu elementos (%@)", self->_selectedServer.name, (unsigned long)self->_displayedRemoteItems.count, self->_remoteCurrentPath.length > 0 ? self->_remoteCurrentPath : @"/"];
            [self->_remoteItemsTable reloadData];
        }
    }];
}

- (void)onRemoteSearch:(id)sender { (void)sender; [self loadRemoteItemsWithQuery:_remoteSearchField.stringValue]; }

- (void)onRemoteGoUp:(id)sender {
    (void)sender;
    if (_remoteCurrentPath.length == 0) return;
    _remoteCurrentPath = [_remoteCurrentPath stringByDeletingLastPathComponent];
    if ([_remoteCurrentPath isEqualToString:@"/"]) _remoteCurrentPath = @"";
    [self loadRemoteItemsWithQuery:nil];
}

- (void)onRemoteItemDoubleClicked:(id)sender {
    (void)sender;
    NSInteger row = _remoteItemsTable.clickedRow;
    if (row < 0 || row >= (NSInteger)_displayedRemoteItems.count) return;
    BMRemoteItem *it = _displayedRemoteItems[row];
    if (it.isDirectory) {
        _remoteCurrentPath = it.relativePath ?: @"";
        [self loadRemoteItemsWithQuery:nil];
    } else {
        [self downloadRemoteItem:it andPlay:YES];
    }
}

- (void)onDownloadSelectedRemote:(id)sender {
    (void)sender;
    NSInteger row = _remoteItemsTable.selectedRow;
    if (row < 0 || row >= (NSInteger)_displayedRemoteItems.count) return;
    BMRemoteItem *it = _displayedRemoteItems[row];
    if (!it.isDirectory) [self downloadRemoteItem:it andPlay:NO];
}

- (void)downloadRemoteItem:(BMRemoteItem *)it andPlay:(BOOL)playWhenDone {
    if (!_selectedServer || !it) return;
    _serverStatusLabel.stringValue = [NSString stringWithFormat:@"Descargando '%@'...", it.name];
    [[BMServerClient sharedClient] downloadRemoteItem:it fromServer:_selectedServer progress:nil completion:^(NSString *savedFilePath, NSString *errorMessage) {
        if (savedFilePath) {
            self->_serverStatusLabel.stringValue = [NSString stringWithFormat:@"Guardado en Biblioteca: %@", it.name];
            if (playWhenDone) {
                BMSong *s = [[BMLibraryManager sharedManager] importSingleAudioFile:savedFilePath];
                if (s) [[BMAudioEngine sharedEngine] playSong:s];
            }
        } else {
            self->_serverStatusLabel.stringValue = [NSString stringWithFormat:@"Error bajando %@: %@", it.name, errorMessage ?: @""];
        }
    }];
}

#pragma mark - Transport, EQ & Settings Actions

- (void)onPlayPause:(id)sender {
    (void)sender;
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    if (!eng.currentSong && _displayedSongs.count > 0) {
        NSInteger row = _songsTable.selectedRow;
        if (row < 0 || row >= (NSInteger)_displayedSongs.count) row = 0;
        [eng playQueue:_displayedSongs startingAtIndex:row];
        return;
    }
    [eng togglePlayPause];
}
- (void)onNext:(id)sender { (void)sender; [[BMAudioEngine sharedEngine] nextTrack]; }
- (void)onPrev:(id)sender { (void)sender; [[BMAudioEngine sharedEngine] previousTrack]; }

- (void)onToggleShuffle:(id)sender {
    (void)sender;
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    eng.shuffleEnabled = !eng.shuffleEnabled;
    [self refreshPlayerBar];
}

- (void)onToggleRepeat:(id)sender {
    (void)sender;
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    eng.repeatMode = (BMRepeatMode)((eng.repeatMode + 1) % 3);
    [self refreshPlayerBar];
}

- (void)onSeekSlider:(NSSlider *)sender {
    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    if (eng.duration <= 0) return;
    NSEvent *ev = [NSApp currentEvent];
    _isSeeking = (ev.type == NSEventTypeLeftMouseDragged || ev.type == NSEventTypeLeftMouseDown);
    NSTimeInterval target = sender.doubleValue * eng.duration;
    _elapsedLabel.stringValue = BMFormatTime(target);
    if (!_isSeeking) {
        [eng seekToTime:target];
    }
}

- (void)onVolumeSlider:(NSSlider *)sender {
    [BMAudioEngine sharedEngine].volume = sender.floatValue;
}

- (void)onEqToggle:(NSButton *)sender {
    [BMAudioEngine sharedEngine].eqEnabled = (sender.state == NSControlStateValueOn);
}

- (void)onEqPresetChanged:(NSPopUpButton *)sender {
    NSString *title = sender.titleOfSelectedItem;
    [[BMAudioEngine sharedEngine] applyEqPreset:title];
    for (NSInteger i = 0; i < BM_EQ_BAND_COUNT; i++) {
        float g = [[BMAudioEngine sharedEngine] gainForBand:i];
        _eqSliders[i].floatValue = g;
        _eqValueLabels[i].stringValue = [NSString stringWithFormat:@"%+.1f dB", g];
    }
}

- (void)onEqReset:(id)sender {
    (void)sender;
    [_eqPresetPopup selectItemWithTitle:@"Plano"];
    [self onEqPresetChanged:_eqPresetPopup];
}

- (void)onEqBandSlider:(NSSlider *)sender {
    NSInteger idx = sender.tag;
    float g = sender.floatValue;
    [[BMAudioEngine sharedEngine] setGain:g forBand:idx];
    if (idx >= 0 && idx < (NSInteger)_eqValueLabels.count) {
        _eqValueLabels[idx].stringValue = [NSString stringWithFormat:@"%+.1f dB", g];
    }
}

- (void)onDiscordToggle:(NSButton *)sender {
    [BMDiscordRPC sharedRPC].enabled = (sender.state == NSControlStateValueOn);
}

- (void)onSaveDiscordId:(id)sender {
    (void)sender;
    [BMDiscordRPC sharedRPC].clientId = _discordIdField.stringValue;
}

- (void)onSleepTimerButton:(NSButton *)sender {
    [[BMAudioEngine sharedEngine] setSleepTimerMinutes:sender.tag];
    if (sender.tag <= 0) {
        _sleepStatusLabel.stringValue = @"Temporizador inactivo";
    } else {
        _sleepStatusLabel.stringValue = [NSString stringWithFormat:@"Temporizador fijado en %ld min", (long)sender.tag];
    }
}

- (void)onOpenDownloadsFolder:(id)sender {
    (void)sender;
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:[BMLibraryManager sharedManager].downloadsDirectory]];
}

#pragma mark - NSTableViewDataSource & Delegate

- (BOOL)tableView:(NSTableView *)tableView shouldEditTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    (void)tableView; (void)tableColumn; (void)row;
    return NO;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    if (tableView == _songsTable) return (NSInteger)_displayedSongs.count;
    if (tableView == _playlistsTable) return (NSInteger)[BMLibraryManager sharedManager].playlists.count;
    if (tableView == _playlistSongsTable) return (NSInteger)_selectedPlaylistSongs.count;
    if (tableView == _downloadsTable) return (NSInteger)_displayedDownloads.count;
    if (tableView == _serversListTable) return (NSInteger)[BMLibraryManager sharedManager].servers.count;
    if (tableView == _remoteItemsTable) return (NSInteger)_displayedRemoteItems.count;
    return 0;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    NSString *cid = tableColumn.identifier;
    if (tableView == _songsTable && row < (NSInteger)_displayedSongs.count) {
        BMSong *s = _displayedSongs[row];
        if ([cid isEqualToString:@"fav"]) return s.isFavorite ? @"★" : @"";
        if ([cid isEqualToString:@"title"]) return s.title ?: @"";
        if ([cid isEqualToString:@"artist"]) return s.artist ?: @"";
        if ([cid isEqualToString:@"album"]) return s.album ?: @"";
        if ([cid isEqualToString:@"duration"]) return [s formattedDuration];
    } else if (tableView == _playlistsTable) {
        NSArray<BMPlaylist *> *pls = [BMLibraryManager sharedManager].playlists;
        if (row < (NSInteger)pls.count) {
            BMPlaylist *p = pls[row];
            return [NSString stringWithFormat:@"%@ (%lu)", p.name, (unsigned long)p.songIds.count];
        }
    } else if (tableView == _playlistSongsTable && row < (NSInteger)_selectedPlaylistSongs.count) {
        BMSong *s = _selectedPlaylistSongs[row];
        if ([cid isEqualToString:@"plTitle"]) return s.title ?: @"";
        if ([cid isEqualToString:@"plArtist"]) return s.artist ?: @"";
        if ([cid isEqualToString:@"plDur"]) return [s formattedDuration];
    } else if (tableView == _downloadsTable && row < (NSInteger)_displayedDownloads.count) {
        BMDownloadItem *it = _displayedDownloads[row];
        if ([cid isEqualToString:@"dlTitle"]) return it.title ?: it.query;
        if ([cid isEqualToString:@"dlStatus"]) return it.statusText ?: @"";
        if ([cid isEqualToString:@"dlProg"]) return [NSString stringWithFormat:@"%d%%", (int)(it.progress * 100.0)];
    } else if (tableView == _serversListTable) {
        NSArray<BMServerConfig *> *srvs = [BMLibraryManager sharedManager].servers;
        if (row < (NSInteger)srvs.count) {
            BMServerConfig *c = srvs[row];
            return [NSString stringWithFormat:@"%@ (%@)", c.name, [c typeDisplayName]];
        }
    } else if (tableView == _remoteItemsTable && row < (NSInteger)_displayedRemoteItems.count) {
        BMRemoteItem *it = _displayedRemoteItems[row];
        if ([cid isEqualToString:@"rName"]) return it.isDirectory ? [NSString stringWithFormat:@"📁 %@", it.name] : [NSString stringWithFormat:@"🎵 %@", it.name];
        if ([cid isEqualToString:@"rSize"]) {
            if (it.isDirectory || it.fileSize == 0) return @"";
            return [NSString stringWithFormat:@"%.1f MB", (double)it.fileSize / (1024.0 * 1024.0)];
        }
    }
    return @"";
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    NSTableView *tv = notification.object;
    if (tv == _playlistsTable) {
        NSInteger r = tv.selectedRow;
        NSArray<BMPlaylist *> *pls = [BMLibraryManager sharedManager].playlists;
        _selectedPlaylist = (r >= 0 && r < (NSInteger)pls.count) ? pls[r] : nil;
        [self refreshPlaylistsUI];
    } else if (tv == _serversListTable) {
        NSInteger r = tv.selectedRow;
        NSArray<BMServerConfig *> *srvs = [BMLibraryManager sharedManager].servers;
        _selectedServer = (r >= 0 && r < (NSInteger)srvs.count) ? srvs[r] : nil;
        _remoteCurrentPath = @"";
        if (_selectedServer) [self loadRemoteItemsWithQuery:nil];
    }
}

@end
