#import "BMModels.h"

NSString *BMFormatTime(NSTimeInterval seconds) {
    if (isnan(seconds) || isinf(seconds) || seconds < 0) seconds = 0;
    NSInteger total = (NSInteger)seconds;
    NSInteger mins = total / 60;
    NSInteger secs = total % 60;
    return [NSString stringWithFormat:@"%ld:%02ld", (long)mins, (long)secs];
}

NSString *BMSanitizeFilename(NSString *raw) {
    if (!raw || raw.length == 0) {
        return [NSString stringWithFormat:@"track_%lld", (long long)([[NSDate date] timeIntervalSince1970] * 1000)];
    }
    NSCharacterSet *illegal = [NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|\r\n\t"];
    NSArray<NSString *> *parts = [raw componentsSeparatedByCharactersInSet:illegal];
    NSString *joined = [parts componentsJoinedByString:@"_"];
    while ([joined rangeOfString:@"  "].location != NSNotFound) {
        joined = [joined stringByReplacingOccurrencesOfString:@"  " withString:@" "];
    }
    NSCharacterSet *trimSet = [NSCharacterSet characterSetWithCharactersInString:@" ."];
    joined = [joined stringByTrimmingCharactersInSet:trimSet];
    if (joined.length > 120) {
        joined = [[joined substringToIndex:120] stringByTrimmingCharactersInSet:trimSet];
    }
    if (joined.length == 0) {
        return [NSString stringWithFormat:@"track_%lld", (long long)([[NSDate date] timeIntervalSince1970] * 1000)];
    }
    return joined;
}

@implementation BMSong

- (id)copyWithZone:(NSZone *)zone {
    BMSong *c = [[BMSong allocWithZone:zone] init];
    c.songId = self.songId;
    c.title = self.title;
    c.artist = self.artist;
    c.album = self.album;
    c.filePath = self.filePath;
    c.duration = self.duration;
    c.fileSize = self.fileSize;
    c.isRemote = self.isRemote;
    c.isFavorite = self.isFavorite;
    c.playCount = self.playCount;
    c.remotePath = self.remotePath;
    c.artworkData = self.artworkData;
    return c;
}

+ (instancetype)songFromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    BMSong *s = [[BMSong alloc] init];
    s.songId = [dict[@"songId"] isKindOfClass:[NSString class]] ? dict[@"songId"] : [[NSUUID UUID] UUIDString];
    s.title = [dict[@"title"] isKindOfClass:[NSString class]] ? dict[@"title"] : @"Sin título";
    s.artist = [dict[@"artist"] isKindOfClass:[NSString class]] ? dict[@"artist"] : @"Artista desconocido";
    s.album = [dict[@"album"] isKindOfClass:[NSString class]] ? dict[@"album"] : @"";
    s.filePath = [dict[@"filePath"] isKindOfClass:[NSString class]] ? dict[@"filePath"] : @"";
    s.duration = [dict[@"duration"] respondsToSelector:@selector(doubleValue)] ? [dict[@"duration"] doubleValue] : 0.0;
    s.fileSize = [dict[@"fileSize"] respondsToSelector:@selector(unsignedLongLongValue)] ? [dict[@"fileSize"] unsignedLongLongValue] : 0ULL;
    s.isRemote = [dict[@"isRemote"] respondsToSelector:@selector(boolValue)] ? [dict[@"isRemote"] boolValue] : NO;
    s.isFavorite = [dict[@"isFavorite"] respondsToSelector:@selector(boolValue)] ? [dict[@"isFavorite"] boolValue] : NO;
    s.playCount = [dict[@"playCount"] respondsToSelector:@selector(integerValue)] ? [dict[@"playCount"] integerValue] : 0;
    s.remotePath = [dict[@"remotePath"] isKindOfClass:[NSString class]] ? dict[@"remotePath"] : @"";
    return s;
}

- (NSDictionary *)toDictionary {
    return @{
        @"songId": self.songId ?: @"",
        @"title": self.title ?: @"",
        @"artist": self.artist ?: @"",
        @"album": self.album ?: @"",
        @"filePath": self.filePath ?: @"",
        @"duration": @(self.duration),
        @"fileSize": @(self.fileSize),
        @"isRemote": @(self.isRemote),
        @"isFavorite": @(self.isFavorite),
        @"playCount": @(self.playCount),
        @"remotePath": self.remotePath ?: @""
    };
}

- (NSString *)formattedDuration {
    return BMFormatTime(self.duration);
}

@end

@implementation BMPlaylist

+ (instancetype)playlistWithName:(NSString *)name {
    BMPlaylist *p = [[BMPlaylist alloc] init];
    p.playlistId = [[NSUUID UUID] UUIDString];
    p.name = name ?: @"Nueva Playlist";
    p.songIds = [NSMutableArray array];
    return p;
}

+ (instancetype)playlistFromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    BMPlaylist *p = [[BMPlaylist alloc] init];
    p.playlistId = [dict[@"playlistId"] isKindOfClass:[NSString class]] ? dict[@"playlistId"] : [[NSUUID UUID] UUIDString];
    p.name = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : @"Playlist";
    NSArray *ids = [dict[@"songIds"] isKindOfClass:[NSArray class]] ? dict[@"songIds"] : @[];
    p.songIds = [ids mutableCopy];
    return p;
}

- (NSDictionary *)toDictionary {
    return @{
        @"playlistId": self.playlistId ?: @"",
        @"name": self.name ?: @"",
        @"songIds": self.songIds ?: @[]
    };
}

@end

@implementation BMServerConfig

+ (instancetype)serverFromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    BMServerConfig *c = [[BMServerConfig alloc] init];
    c.serverId = [dict[@"serverId"] isKindOfClass:[NSString class]] ? dict[@"serverId"] : [[NSUUID UUID] UUIDString];
    c.name = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : @"Servidor";
    c.type = [dict[@"type"] respondsToSelector:@selector(integerValue)] ? (BMServerType)[dict[@"type"] integerValue] : BMServerTypeFunnel;
    c.url = [dict[@"url"] isKindOfClass:[NSString class]] ? dict[@"url"] : @"";
    c.username = [dict[@"username"] isKindOfClass:[NSString class]] ? dict[@"username"] : @"";
    c.secret = [dict[@"secret"] isKindOfClass:[NSString class]] ? dict[@"secret"] : @"";
    return c;
}

- (NSDictionary *)toDictionary {
    return @{
        @"serverId": self.serverId ?: @"",
        @"name": self.name ?: @"",
        @"type": @(self.type),
        @"url": self.url ?: @"",
        @"username": self.username ?: @"",
        @"secret": self.secret ?: @""
    };
}

- (NSString *)typeDisplayName {
    switch (self.type) {
        case BMServerTypeFunnel: return @"Tailscale Funnel / Boumusic";
        case BMServerTypeSubsonic: return @"Subsonic / Navidrome";
        case BMServerTypeWebDAV: return @"WebDAV";
        case BMServerTypeSMB: return @"SMB (Carpeta Red macOS)";
        case BMServerTypeFTP: return @"FTP / FTPS";
    }
    return @"Servidor";
}

@end

@implementation BMRemoteItem
@end

@implementation BMDownloadItem
@end
