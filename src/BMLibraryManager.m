#import "BMLibraryManager.h"
#import <AVFoundation/AVFoundation.h>

NSString * const BMLibraryDidUpdateNotification = @"BMLibraryDidUpdateNotification";

@interface BMLibraryManager ()
@property (nonatomic, copy) NSString *storageDir;
@property (nonatomic, copy, readwrite) NSString *downloadsDirectory;
@property (nonatomic, strong) NSMutableArray<BMSong *> *mutableSongs;
@property (nonatomic, strong) NSMutableArray<BMPlaylist *> *mutablePlaylists;
@property (nonatomic, strong) NSMutableArray<BMServerConfig *> *mutableServers;
@property (nonatomic, strong) NSMutableArray<NSString *> *mutableFolders;
@property (nonatomic, strong) dispatch_queue_t scanQueue;
@end

@implementation BMLibraryManager

+ (instancetype)sharedManager {
    static BMLibraryManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSString *> *appSupport = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
        NSString *base = appSupport.firstObject ?: NSTemporaryDirectory();
        NSString *dir = [base stringByAppendingPathComponent:@"Boumusic"];
        instance = [[BMLibraryManager alloc] initWithStorageDirectory:dir];
    });
    return instance;
}

- (instancetype)initWithStorageDirectory:(NSString *)storageDir {
    self = [super init];
    if (self) {
        _storageDir = [storageDir copy];
        _mutableSongs = [NSMutableArray array];
        _mutablePlaylists = [NSMutableArray array];
        _mutableServers = [NSMutableArray array];
        _mutableFolders = [NSMutableArray array];
        _scanQueue = dispatch_queue_create("com.boumusic.macos.scan", DISPATCH_QUEUE_SERIAL);

        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:_storageDir withIntermediateDirectories:YES attributes:nil error:nil];

        NSArray<NSString *> *musicDirs = NSSearchPathForDirectoriesInDomains(NSMusicDirectory, NSUserDomainMask, YES);
        NSString *musicBase = musicDirs.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Music"];
        _downloadsDirectory = [[musicBase stringByAppendingPathComponent:@"Boumusic"] stringByAppendingPathComponent:@"Downloads"];
        [fm createDirectoryAtPath:_downloadsDirectory withIntermediateDirectories:YES attributes:nil error:nil];

        [self loadState];
        if (![_mutableFolders containsObject:_downloadsDirectory]) {
            [_mutableFolders insertObject:_downloadsDirectory atIndex:0];
        }
    }
    return self;
}

+ (BOOL)isSupportedAudioExtension:(NSString *)ext {
    if (!ext) return NO;
    NSString *lower = ext.lowercaseString;
    static NSSet *supported = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        supported = [NSSet setWithObjects:@"mp3", @"m4a", @"flac", @"wav", @"aiff", @"aif", @"aac", @"caf", @"alac", nil];
    });
    return [supported containsObject:lower];
}

- (NSArray<BMSong *> *)songs {
    @synchronized (self) {
        return [_mutableSongs copy];
    }
}

- (NSArray<BMPlaylist *> *)playlists {
    @synchronized (self) {
        return [_mutablePlaylists copy];
    }
}

- (NSArray<BMServerConfig *> *)servers {
    @synchronized (self) {
        return [_mutableServers copy];
    }
}

- (NSArray<NSString *> *)watchedFolders {
    @synchronized (self) {
        return [_mutableFolders copy];
    }
}

#pragma mark - Metadata Extraction

- (BMSong *)buildSongFromFilePath:(NSString *)filePath existingSong:(BMSong *)existing {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:filePath error:nil];
    unsigned long long fsize = [attrs fileSize];

    BMSong *song = existing ? [existing copy] : [[BMSong alloc] init];
    if (!existing) {
        song.songId = [[NSUUID UUID] UUIDString];
    }
    song.filePath = filePath;
    song.fileSize = fsize;
    song.isRemote = NO;

    NSString *filenameNoExt = [[filePath lastPathComponent] stringByDeletingPathExtension];
    NSString *defaultTitle = filenameNoExt ?: @"Sin título";
    NSString *defaultArtist = @"Artista desconocido";

    NSRange dashRange = [filenameNoExt rangeOfString:@" - "];
    if (dashRange.location != NSNotFound) {
        NSString *p1 = [[filenameNoExt substringToIndex:dashRange.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSString *p2 = [[filenameNoExt substringFromIndex:NSMaxRange(dashRange)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (p1.length > 0 && p2.length > 0) {
            defaultTitle = p1;
            defaultArtist = p2;
        }
    }

    NSURL *url = [NSURL fileURLWithPath:filePath];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @NO}];
    CMTime cmDuration = asset.duration;
    if (CMTIME_IS_NUMERIC(cmDuration) && cmDuration.timescale > 0) {
        double secs = CMTimeGetSeconds(cmDuration);
        if (!isnan(secs) && secs > 0) {
            song.duration = secs;
        }
    }

    NSString *metaTitle = nil;
    NSString *metaArtist = nil;
    NSString *metaAlbum = nil;
    NSData *metaArt = nil;

    for (AVMetadataItem *item in asset.commonMetadata) {
        NSString *key = item.commonKey;
        if ([key isEqualToString:AVMetadataCommonKeyTitle] && item.stringValue.length > 0) {
            metaTitle = item.stringValue;
        } else if ([key isEqualToString:AVMetadataCommonKeyArtist] && item.stringValue.length > 0) {
            metaArtist = item.stringValue;
        } else if ([key isEqualToString:AVMetadataCommonKeyAlbumName] && item.stringValue.length > 0) {
            metaAlbum = item.stringValue;
        } else if ([key isEqualToString:AVMetadataCommonKeyArtwork] && !metaArt) {
            if ([item.value isKindOfClass:[NSData class]]) {
                metaArt = (NSData *)item.value;
            } else if ([item.value isKindOfClass:[NSDictionary class]]) {
                NSData *d = ((NSDictionary *)item.value)[@"data"];
                if ([d isKindOfClass:[NSData class]]) metaArt = d;
            }
        }
    }

    song.title = metaTitle.length > 0 ? metaTitle : defaultTitle;
    song.artist = metaArtist.length > 0 ? metaArtist : defaultArtist;
    song.album = metaAlbum ?: @"";
    song.artworkData = metaArt;
    return song;
}

#pragma mark - Scanning

- (void)addFolderAndScan:(NSString *)folderPath completion:(void (^)(NSInteger addedCount))completion {
    if (folderPath.length == 0) {
        if (completion) completion(0);
        return;
    }
    @synchronized (self) {
        if (![_mutableFolders containsObject:folderPath]) {
            [_mutableFolders addObject:folderPath];
        }
    }
    [self saveState];
    [self rescanAllFoldersWithCompletion:completion];
}

- (void)removeFolder:(NSString *)folderPath {
    if (!folderPath) return;
    @synchronized (self) {
        [_mutableFolders removeObject:folderPath];
    }
    [self saveState];
}

- (void)rescanAllFoldersWithCompletion:(void (^)(NSInteger totalCount))completion {
    NSArray<NSString *> *folders = self.watchedFolders;
    dispatch_async(_scanQueue, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSMutableDictionary<NSString *, BMSong *> *existingByPath = [NSMutableDictionary dictionary];
        @synchronized (self) {
            for (BMSong *s in self->_mutableSongs) {
                if (s.filePath.length > 0) existingByPath[s.filePath] = s;
            }
        }

        NSMutableArray<BMSong *> *scanned = [NSMutableArray array];
        NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];

        for (NSString *folder in folders) {
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:folder isDirectory:&isDir] || !isDir) continue;
            NSDirectoryEnumerator *en = [fm enumeratorAtPath:folder];
            NSString *rel = nil;
            while ((rel = [en nextObject])) {
                if ([rel.lastPathComponent hasPrefix:@"."]) continue;
                if (![BMLibraryManager isSupportedAudioExtension:rel.pathExtension]) continue;
                NSString *fullPath = [folder stringByAppendingPathComponent:rel];
                if ([seenPaths containsObject:fullPath]) continue;
                [seenPaths addObject:fullPath];

                BMSong *existing = existingByPath[fullPath];
                BMSong *song = [self buildSongFromFilePath:fullPath existingSong:existing];
                if (song) [scanned addObject:song];
            }
        }

        [scanned sortUsingComparator:^NSComparisonResult(BMSong *a, BMSong *b) {
            return [a.title localizedCaseInsensitiveCompare:b.title];
        }];

        @synchronized (self) {
            self->_mutableSongs = scanned;
        }
        [self saveState];

        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
            if (completion) completion(scanned.count);
        });
    });
}

- (BMSong *)importSingleAudioFile:(NSString *)filePath {
    if (!filePath || ![BMLibraryManager isSupportedAudioExtension:filePath.pathExtension]) return nil;
    if (![[NSFileManager defaultManager] fileExistsAtPath:filePath]) return nil;

    BMSong *existing = nil;
    @synchronized (self) {
        for (BMSong *s in _mutableSongs) {
            if ([s.filePath isEqualToString:filePath]) {
                existing = s;
                break;
            }
        }
    }
    BMSong *song = [self buildSongFromFilePath:filePath existingSong:existing];
    if (!song) return nil;

    @synchronized (self) {
        if (existing) {
            NSUInteger idx = [_mutableSongs indexOfObject:existing];
            if (idx != NSNotFound) _mutableSongs[idx] = song;
        } else {
            [_mutableSongs insertObject:song atIndex:0];
        }
    }
    [self saveState];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
    });
    return song;
}

#pragma mark - Song Queries & Mutations

- (void)toggleFavoriteForSong:(BMSong *)song {
    if (!song) return;
    @synchronized (self) {
        for (BMSong *s in _mutableSongs) {
            if ([s.songId isEqualToString:song.songId]) {
                s.isFavorite = !s.isFavorite;
                song.isFavorite = s.isFavorite;
                break;
            }
        }
    }
    [self saveState];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
}

- (void)incrementPlayCountForSong:(BMSong *)song {
    if (!song) return;
    @synchronized (self) {
        for (BMSong *s in _mutableSongs) {
            if ([s.songId isEqualToString:song.songId]) {
                s.playCount += 1;
                song.playCount = s.playCount;
                break;
            }
        }
    }
    [self saveState];
}

- (BOOL)deleteSongFromDisk:(BMSong *)song error:(NSError **)error {
    if (!song || song.filePath.length == 0) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *fileURL = [NSURL fileURLWithPath:song.filePath];
    BOOL deleted = NO;
    if ([fm fileExistsAtPath:song.filePath]) {
        NSError *trashErr = nil;
        deleted = [fm trashItemAtURL:fileURL resultingItemURL:nil error:&trashErr];
        if (!deleted) {
            deleted = [fm removeItemAtPath:song.filePath error:error];
        }
    } else {
        deleted = YES;
    }

    if (deleted) {
        @synchronized (self) {
            NSMutableArray *toRemove = [NSMutableArray array];
            for (BMSong *s in _mutableSongs) {
                if ([s.songId isEqualToString:song.songId] || [s.filePath isEqualToString:song.filePath]) {
                    [toRemove addObject:s];
                }
            }
            [_mutableSongs removeObjectsInArray:toRemove];
            for (BMPlaylist *pl in _mutablePlaylists) {
                [pl.songIds removeObject:song.songId];
            }
        }
        [self saveState];
        [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
    }
    return deleted;
}

- (NSArray<BMSong *> *)songsMatchingQuery:(NSString *)query onlyFavorites:(BOOL)onlyFavorites {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<BMSong *> *res = [NSMutableArray array];
    @synchronized (self) {
        for (BMSong *s in _mutableSongs) {
            if (onlyFavorites && !s.isFavorite) continue;
            if (trimmed.length == 0) {
                [res addObject:s];
            } else {
                BOOL match = ([s.title rangeOfString:trimmed options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                             ([s.artist rangeOfString:trimmed options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                             ([s.album rangeOfString:trimmed options:NSCaseInsensitiveSearch].location != NSNotFound);
                if (match) [res addObject:s];
            }
        }
    }
    return res;
}

- (BMSong *)songWithId:(NSString *)songId {
    if (!songId) return nil;
    @synchronized (self) {
        for (BMSong *s in _mutableSongs) {
            if ([s.songId isEqualToString:songId]) return s;
        }
    }
    return nil;
}

#pragma mark - Playlists

- (BMPlaylist *)createPlaylistWithName:(NSString *)name {
    BMPlaylist *pl = [BMPlaylist playlistWithName:name];
    @synchronized (self) {
        [_mutablePlaylists addObject:pl];
    }
    [self saveState];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
    return pl;
}

- (void)deletePlaylist:(BMPlaylist *)playlist {
    if (!playlist) return;
    @synchronized (self) {
        [_mutablePlaylists removeObject:playlist];
    }
    [self saveState];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
}

- (void)addSong:(BMSong *)song toPlaylist:(BMPlaylist *)playlist {
    if (!song || !playlist) return;
    @synchronized (self) {
        if (![playlist.songIds containsObject:song.songId]) {
            [playlist.songIds addObject:song.songId];
        }
    }
    [self saveState];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
}

- (void)removeSongId:(NSString *)songId fromPlaylist:(BMPlaylist *)playlist {
    if (!songId || !playlist) return;
    @synchronized (self) {
        [playlist.songIds removeObject:songId];
    }
    [self saveState];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
}

- (NSArray<BMSong *> *)songsInPlaylist:(BMPlaylist *)playlist {
    if (!playlist) return @[];
    NSMutableArray<BMSong *> *res = [NSMutableArray array];
    @synchronized (self) {
        for (NSString *sid in playlist.songIds) {
            for (BMSong *s in _mutableSongs) {
                if ([s.songId isEqualToString:sid]) {
                    [res addObject:s];
                    break;
                }
            }
        }
    }
    return res;
}

#pragma mark - Servers

- (void)saveServer:(BMServerConfig *)server {
    if (!server) return;
    @synchronized (self) {
        NSInteger existingIdx = NSNotFound;
        for (NSUInteger i = 0; i < _mutableServers.count; i++) {
            if ([_mutableServers[i].serverId isEqualToString:server.serverId]) {
                existingIdx = (NSInteger)i;
                break;
            }
        }
        if (existingIdx != NSNotFound) {
            _mutableServers[existingIdx] = server;
        } else {
            [_mutableServers addObject:server];
        }
    }
    [self saveState];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
}

- (void)deleteServer:(BMServerConfig *)server {
    if (!server) return;
    @synchronized (self) {
        [_mutableServers removeObject:server];
    }
    [self saveState];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMLibraryDidUpdateNotification object:self];
}

#pragma mark - JSON Persistence

- (NSString *)stateFilePath {
    return [_storageDir stringByAppendingPathComponent:@"boumusic_library_v1.json"];
}

- (void)loadState {
    NSData *data = [NSData dataWithContentsOfFile:[self stateFilePath]];
    if (!data) return;
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:[NSDictionary class]]) return;

    NSArray *folders = root[@"folders"];
    if ([folders isKindOfClass:[NSArray class]]) {
        [_mutableFolders addObjectsFromArray:folders];
    }
    NSArray *songsArr = root[@"songs"];
    if ([songsArr isKindOfClass:[NSArray class]]) {
        for (NSDictionary *d in songsArr) {
            BMSong *s = [BMSong songFromDictionary:d];
            if (s && [[NSFileManager defaultManager] fileExistsAtPath:s.filePath]) {
                [_mutableSongs addObject:s];
            }
        }
    }
    NSArray *plArr = root[@"playlists"];
    if ([plArr isKindOfClass:[NSArray class]]) {
        for (NSDictionary *d in plArr) {
            BMPlaylist *p = [BMPlaylist playlistFromDictionary:d];
            if (p) [_mutablePlaylists addObject:p];
        }
    }
    NSArray *srvArr = root[@"servers"];
    if ([srvArr isKindOfClass:[NSArray class]]) {
        for (NSDictionary *d in srvArr) {
            BMServerConfig *c = [BMServerConfig serverFromDictionary:d];
            if (c) [_mutableServers addObject:c];
        }
    }
}

- (void)saveState {
    NSDictionary *root = nil;
    @synchronized (self) {
        NSMutableArray *songsArr = [NSMutableArray arrayWithCapacity:_mutableSongs.count];
        for (BMSong *s in _mutableSongs) [songsArr addObject:[s toDictionary]];
        NSMutableArray *plArr = [NSMutableArray arrayWithCapacity:_mutablePlaylists.count];
        for (BMPlaylist *p in _mutablePlaylists) [plArr addObject:[p toDictionary]];
        NSMutableArray *srvArr = [NSMutableArray arrayWithCapacity:_mutableServers.count];
        for (BMServerConfig *c in _mutableServers) [srvArr addObject:[c toDictionary]];

        root = @{
            @"folders": [_mutableFolders copy],
            @"songs": songsArr,
            @"playlists": plArr,
            @"servers": srvArr
        };
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:root options:NSJSONWritingPrettyPrinted error:nil];
    if (json) {
        [json writeToFile:[self stateFilePath] atomically:YES];
    }
}

@end
