#import "BMDownloader.h"
#import "BMLibraryManager.h"
#import <CommonCrypto/CommonCryptor.h>

NSString * const BMDownloaderDidUpdateNotification = @"BMDownloaderDidUpdateNotification";

@interface BMDownloader ()
@property (nonatomic, strong) NSMutableArray<BMDownloadItem *> *mutableTasks;
@property (nonatomic, strong) NSOperationQueue *workQueue;
@property (nonatomic, strong) NSURLSession *session;
@end

@implementation BMDownloader

+ (instancetype)sharedDownloader {
    static BMDownloader *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[BMDownloader alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _mutableTasks = [NSMutableArray array];
        _workQueue = [[NSOperationQueue alloc] init];
        _workQueue.maxConcurrentOperationCount = 2;
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 20.0;
        cfg.timeoutIntervalForResource = 180.0;
        _session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return self;
}

- (NSArray<BMDownloadItem *> *)tasks {
    @synchronized (self) {
        return [_mutableTasks copy];
    }
}

- (void)clearFinishedTasks {
    @synchronized (self) {
        NSMutableArray *keep = [NSMutableArray array];
        for (BMDownloadItem *t in _mutableTasks) {
            if (!t.isCompleted && !t.isFailed) [keep addObject:t];
        }
        _mutableTasks = keep;
    }
    [self notifyChange];
}

- (void)notifyChange {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:BMDownloaderDidUpdateNotification object:self];
    });
}

#pragma mark - Pure Helpers

+ (BOOL)isSpotifyTrackURL:(NSString *)text {
    if (!text) return NO;
    return ([text rangeOfString:@"open.spotify.com/track/" options:NSCaseInsensitiveSearch].location != NSNotFound) ||
           ([text rangeOfString:@"spotify:track:" options:NSCaseInsensitiveSearch].location != NSNotFound);
}

+ (NSString *)extractYouTubeVideoId:(NSString *)urlOrText {
    if (!urlOrText || urlOrText.length == 0) return nil;
    NSArray<NSString *> *patterns = @[
        @"(?:v=|youtu\\.be/|/embed/|/shorts/)([A-Za-z0-9_-]{11})"
    ];
    for (NSString *pat in patterns) {
        NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:pat options:NSRegularExpressionCaseInsensitive error:nil];
        NSTextCheckingResult *m = [rx firstMatchInString:urlOrText options:0 range:NSMakeRange(0, urlOrText.length)];
        if (m && m.numberOfRanges >= 2) {
            return [urlOrText substringWithRange:[m rangeAtIndex:1]];
        }
    }
    return nil;
}

+ (NSString *)decryptDESECBBase64:(NSString *)base64Cipher key:(NSString *)key8 {
    if (!base64Cipher || !key8 || key8.length < 8) return nil;
    NSData *cipherData = [[NSData alloc] initWithBase64EncodedString:base64Cipher options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!cipherData || cipherData.length == 0) return nil;

    NSData *keyData = [key8 dataUsingEncoding:NSUTF8StringEncoding];
    size_t outCapacity = cipherData.length + kCCBlockSizeDES;
    NSMutableData *outData = [NSMutableData dataWithLength:outCapacity];
    size_t outLength = 0;

    CCCryptorStatus status = CCCrypt(
        kCCDecrypt,
        kCCAlgorithmDES,
        kCCOptionECBMode | kCCOptionPKCS7Padding,
        keyData.bytes,
        kCCKeySizeDES,
        NULL,
        cipherData.bytes,
        cipherData.length,
        outData.mutableBytes,
        outCapacity,
        &outLength
    );
    if (status != kCCSuccess) return nil;
    outData.length = outLength;
    return [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding];
}

+ (NSString *)normalizeForMatch:(NSString *)text {
    if (!text) return @"";
    NSString *s = text;
    s = [s stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
    s = [s stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    s = [s stringByReplacingOccurrencesOfString:@"&#039;" withString:@"'"];
    s = [s stringByReplacingOccurrencesOfString:@"&apos;" withString:@"'"];
    s = [s stringByFoldingWithOptions:(NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch) locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];

    NSRegularExpression *parens = [NSRegularExpression regularExpressionWithPattern:@"\\([^)]*\\)|\\[[^\\]]*\\]" options:0 error:nil];
    s = [parens stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];

    NSRegularExpression *nonAlnum = [NSRegularExpression regularExpressionWithPattern:@"[^a-z0-9\\s]" options:0 error:nil];
    s = [nonAlnum stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];

    NSRegularExpression *spaces = [NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:nil];
    s = [spaces stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

+ (BOOL)isTrackMatchReqArtist:(NSString *)reqArtist
                     reqTitle:(NSString *)reqTitle
                   candArtist:(NSString *)candArtist
                    candTitle:(NSString *)candTitle {
    NSString *reqT = [self normalizeForMatch:reqTitle];
    NSString *candT = [self normalizeForMatch:candTitle];
    if (reqT.length == 0 || candT.length == 0) return NO;

    NSArray<NSString *> *rawTokens = [reqT componentsSeparatedByString:@" "];
    NSMutableArray<NSString *> *reqTokens = [NSMutableArray array];
    for (NSString *tok in rawTokens) {
        if (tok.length >= 2) [reqTokens addObject:tok];
    }
    NSSet<NSString *> *candSet = [NSSet setWithArray:[candT componentsSeparatedByString:@" "]];

    BOOL titleOk = NO;
    if (reqTokens.count == 0) {
        titleOk = ([candT containsString:reqT] || [reqT containsString:candT]);
    } else {
        NSInteger matched = 0;
        for (NSString *tok in reqTokens) {
            if ([candSet containsObject:tok]) matched++;
        }
        titleOk = ((double)matched / (double)reqTokens.count >= 0.7) || [candT containsString:reqT] || [reqT containsString:candT];
    }
    if (!titleOk) return NO;

    NSString *reqA = [self normalizeForMatch:reqArtist];
    if (reqA.length == 0 || [reqA isEqualToString:@"desconocido"] || [reqA isEqualToString:@"artista"]) {
        return YES;
    }
    NSString *candA = [self normalizeForMatch:candArtist];
    if (candA.length == 0) return NO;

    NSMutableArray<NSString *> *aTokens = [NSMutableArray array];
    for (NSString *tok in [reqA componentsSeparatedByString:@" "]) {
        if (tok.length >= 2) [aTokens addObject:tok];
    }
    NSSet<NSString *> *candASet = [NSSet setWithArray:[candA componentsSeparatedByString:@" "]];
    if (aTokens.count == 0) {
        return ([candA containsString:reqA] || [reqA containsString:candA]);
    }
    NSInteger aMatched = 0;
    for (NSString *tok in aTokens) {
        if ([candASet containsObject:tok]) aMatched++;
    }
    return (aMatched >= 1) && (((double)aMatched / (double)aTokens.count >= 0.5) || [candA containsString:reqA] || [reqA containsString:candA]);
}

#pragma mark - Synchronous HTTP Helpers

- (NSData *)syncRequest:(NSURLRequest *)request statusCode:(NSInteger *)outStatus {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSData *resultData = nil;
    __block NSInteger status = 0;

    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        (void)error;
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
            status = ((NSHTTPURLResponse *)response).statusCode;
        }
        resultData = data;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)));
    if (outStatus) *outStatus = status;
    return resultData;
}

- (BOOL)downloadURL:(NSString *)urlStr toFile:(NSString *)destPath item:(BMDownloadItem *)item {
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return NO;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15" forHTTPHeaderField:@"User-Agent"];

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL ok = NO;

    NSURLSessionDownloadTask *dl = [_session downloadTaskWithRequest:req completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (!error && location && code >= 200 && code < 300) {
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm removeItemAtPath:destPath error:nil];
            NSError *moveErr = nil;
            if ([fm moveItemAtURL:location toURL:[NSURL fileURLWithPath:destPath] error:&moveErr]) {
                NSDictionary *attrs = [fm attributesOfItemAtPath:destPath error:nil];
                if ([attrs fileSize] > 4096) {
                    ok = YES;
                }
            }
        }
        dispatch_semaphore_signal(sem);
    }];
    item.progress = 0.35;
    [self notifyChange];
    [dl resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(180 * NSEC_PER_SEC)));
    return ok;
}

#pragma mark - Resolvers

- (void)resolveSpotifyTrack:(NSString *)spotifyURL outTitle:(NSString **)outTitle outArtist:(NSString **)outArtist {
    NSString *encoded = [spotifyURL stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    NSString *oembedURL = [NSString stringWithFormat:@"https://open.spotify.com/oembed?url=%@", encoded];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:oembedURL]];
    [req setValue:@"Mozilla/5.0" forHTTPHeaderField:@"User-Agent"];
    NSInteger code = 0;
    NSData *data = [self syncRequest:req statusCode:&code];
    if (data && code == 200) {
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSString *t = [json[@"title"] isKindOfClass:[NSString class]] ? json[@"title"] : nil;
        if (t.length > 0 && outTitle) *outTitle = t;
    }

    // Try embed page for artist extraction
    NSString *embedUrl = [spotifyURL stringByReplacingOccurrencesOfString:@"open.spotify.com/track/" withString:@"open.spotify.com/embed/track/"];
    NSMutableURLRequest *ereq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:embedUrl]];
    [ereq setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)" forHTTPHeaderField:@"User-Agent"];
    NSData *htmlData = [self syncRequest:ereq statusCode:&code];
    if (htmlData && code == 200) {
        NSString *html = [[NSString alloc] initWithData:htmlData encoding:NSUTF8StringEncoding];
        if (html) {
            NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:@"\"artists\":\\[\\{\"name\":\"([^\"]+)\"" options:0 error:nil];
            NSTextCheckingResult *m = [rx firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
            if (m && m.numberOfRanges >= 2 && outArtist) {
                *outArtist = [html substringWithRange:[m rangeAtIndex:1]];
            }
        }
    }
}

- (NSDictionary *)resolveHighFidelityStreamForArtist:(NSString *)artist title:(NSString *)title {
    NSString *q = [[NSString stringWithFormat:@"%@ %@", [BMDownloader normalizeForMatch:title], [BMDownloader normalizeForMatch:artist]] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (q.length == 0) return nil;

    NSString *encoded = [q stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    NSString *searchUrl = [NSString stringWithFormat:@"https://www.jiosaavn.com/api.php?__call=autocomplete.get&_format=json&_marker=0&cc=in&includeMetaTags=1&query=%@", encoded];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:searchUrl]];
    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)" forHTTPHeaderField:@"User-Agent"];

    NSInteger code = 0;
    NSData *data = [self syncRequest:req statusCode:&code];
    if (!data || code != 200) return nil;

    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSArray *songs = json[@"songs"][@"data"];
    if (![songs isKindOfClass:[NSArray class]] || songs.count == 0) return nil;

    NSString *matchedPid = nil;
    for (NSDictionary *cand in songs) {
        NSString *pid = cand[@"id"];
        NSString *candTitle = cand[@"title"];
        NSDictionary *more = [cand[@"more_info"] isKindOfClass:[NSDictionary class]] ? cand[@"more_info"] : nil;
        NSString *candArtist = more[@"primary_artists"] ?: (more[@"singers"] ?: cand[@"description"]);
        if (pid.length > 0 && [BMDownloader isTrackMatchReqArtist:artist reqTitle:title candArtist:candArtist candTitle:candTitle]) {
            matchedPid = pid;
            break;
        }
    }
    if (!matchedPid) return nil;

    NSString *detUrl = [NSString stringWithFormat:@"https://www.jiosaavn.com/api.php?__call=song.getDetails&cc=in&_marker=0&_format=json&pids=%@", matchedPid];
    NSMutableURLRequest *dreq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:detUrl]];
    [dreq setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)" forHTTPHeaderField:@"User-Agent"];
    NSData *ddata = [self syncRequest:dreq statusCode:&code];
    if (!ddata || code != 200) return nil;

    NSDictionary *djson = [NSJSONSerialization JSONObjectWithData:ddata options:0 error:nil];
    NSDictionary *songObj = djson[matchedPid];
    if (![songObj isKindOfClass:[NSDictionary class]]) return nil;

    NSString *encUrl = songObj[@"encrypted_media_url"];
    NSString *rawUrl = [BMDownloader decryptDESECBBase64:encUrl key:@"38346591"];
    if (!rawUrl || ![rawUrl hasPrefix:@"http"]) return nil;

    NSString *bestUrl = rawUrl;
    if ([songObj[@"320kbps"] isEqual:@"true"] || [songObj[@"320kbps"] isEqual:@YES]) {
        bestUrl = [rawUrl stringByReplacingOccurrencesOfString:@"_96.mp4" withString:@"_320.mp4"];
    } else {
        bestUrl = [rawUrl stringByReplacingOccurrencesOfString:@"_96.mp4" withString:@"_160.mp4"];
    }
    return @{
        @"url": bestUrl,
        @"fallback": rawUrl,
        @"title": songObj[@"song"] ?: title,
        @"artist": songObj[@"primary_artists"] ?: artist,
        @"ext": ([bestUrl containsString:@".mp4"] || [bestUrl containsString:@".m4a"]) ? @"m4a" : @"mp3"
    };
}

- (NSString *)searchYouTubeVideoIdForQuery:(NSString *)query {
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/search?prettyPrint=false"];
    NSDictionary *payload = @{
        @"context": @{
            @"client": @{
                @"clientName": @"WEB",
                @"clientVersion": @"2.20250101.00.00",
                @"hl": @"es",
                @"gl": @"ES"
            }
        },
        @"query": query
    };
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)" forHTTPHeaderField:@"User-Agent"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];

    NSInteger code = 0;
    NSData *data = [self syncRequest:req statusCode:&code];
    if (!data || code != 200) return nil;

    NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!body) return nil;
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:@"\"videoId\":\"([A-Za-z0-9_-]{11})\"" options:0 error:nil];
    NSTextCheckingResult *m = [rx firstMatchInString:body options:0 range:NSMakeRange(0, body.length)];
    if (m && m.numberOfRanges >= 2) {
        return [body substringWithRange:[m rangeAtIndex:1]];
    }
    return nil;
}

- (NSDictionary *)resolveYouTubeAudioStreamForVideoId:(NSString *)videoId {
    NSArray<NSDictionary *> *clients = @[
        @{@"clientName": @"ANDROID_VR", @"clientVersion": @"1.60.19", @"userAgent": @"com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"},
        @{@"clientName": @"IOS", @"clientVersion": @"19.45.4", @"userAgent": @"com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X;)"}
    ];

    for (NSDictionary *c in clients) {
        NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/player?prettyPrint=false"];
        NSDictionary *payload = @{
            @"videoId": videoId,
            @"contentCheckOk": @YES,
            @"racyCheckOk": @YES,
            @"context": @{
                @"client": @{
                    @"clientName": c[@"clientName"],
                    @"clientVersion": c[@"clientVersion"],
                    @"hl": @"es",
                    @"gl": @"ES"
                }
            }
        };
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
        req.HTTPMethod = @"POST";
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [req setValue:c[@"userAgent"] forHTTPHeaderField:@"User-Agent"];
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];

        NSInteger code = 0;
        NSData *data = [self syncRequest:req statusCode:&code];
        if (!data || code != 200) continue;

        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *adaptive = json[@"streamingData"][@"adaptiveFormats"];
        if (![adaptive isKindOfClass:[NSArray class]]) continue;

        NSString *bestM4aUrl = nil;
        NSInteger bestBitrate = 0;
        for (NSDictionary *fmt in adaptive) {
            NSString *mime = fmt[@"mimeType"];
            NSString *u = fmt[@"url"];
            NSInteger br = [fmt[@"bitrate"] integerValue];
            if (u.length > 0 && [mime containsString:@"audio/mp4"] && br >= bestBitrate) {
                bestM4aUrl = u;
                bestBitrate = br;
            }
        }
        if (bestM4aUrl) {
            NSString *vTitle = json[@"videoDetails"][@"title"] ?: videoId;
            NSString *vAuthor = json[@"videoDetails"][@"author"] ?: @"YouTube";
            return @{@"url": bestM4aUrl, @"title": vTitle, @"artist": vAuthor, @"ext": @"m4a"};
        }
    }
    return nil;
}

- (NSString *)findYtDlpPath {
    NSArray<NSString *> *candidates = @[
        @"/opt/homebrew/bin/yt-dlp",
        @"/usr/local/bin/yt-dlp",
        [NSHomeDirectory() stringByAppendingPathComponent:@".boumusic/bin/yt-dlp"]
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in candidates) {
        if ([fm isExecutableFileAtPath:p]) return p;
    }
    return nil;
}

- (NSString *)downloadViaYtDlp:(NSString *)target outputTemplate:(NSString *)outDir {
    NSString *ytdlp = [self findYtDlpPath];
    if (!ytdlp) return nil;

    NSTask *task = [[NSTask alloc] init];
    task.launchPath = ytdlp;
    NSString *tmpl = [outDir stringByAppendingPathComponent:@"%(title)s.%(ext)s"];
    task.arguments = @[@"-f", @"bestaudio[ext=m4a]/bestaudio", @"--no-playlist", @"-o", tmpl, @"--print", @"after_move:filepath", target];
    NSPipe *outPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = [NSPipe pipe];

    @try {
        [task launch];
        [task waitUntilExit];
        if (task.terminationStatus == 0) {
            NSData *d = [[outPipe fileHandleForReading] readDataToEndOfFile];
            NSString *path = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (path.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
                return path;
            }
        }
    } @catch (NSException *ex) {
        (void)ex;
    }
    return nil;
}

#pragma mark - Enqueue & Execute

- (BMDownloadItem *)enqueueDownloadForInput:(NSString *)inputText {
    NSString *clean = [inputText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clean.length == 0) return nil;

    BMDownloadItem *item = [[BMDownloadItem alloc] init];
    item.taskId = [[NSUUID UUID] UUIDString];
    item.query = clean;
    item.title = clean;
    item.artist = @"";
    item.statusText = @"En cola...";
    item.progress = 0.05;

    @synchronized (self) {
        [_mutableTasks insertObject:item atIndex:0];
    }
    [self notifyChange];

    [_workQueue addOperationWithBlock:^{
        [self runDownloadItem:item];
    }];
    return item;
}

- (void)runDownloadItem:(BMDownloadItem *)item {
    NSString *downloadsDir = [BMLibraryManager sharedManager].downloadsDirectory;
    NSString *input = item.query;
    NSString *searchTitle = input;
    NSString *searchArtist = @"";
    NSString *videoId = [BMDownloader extractYouTubeVideoId:input];

    if ([BMDownloader isSpotifyTrackURL:input]) {
        item.statusText = @"Resolviendo enlace de Spotify...";
        item.progress = 0.12;
        [self notifyChange];
        NSString *spTitle = nil, *spArtist = nil;
        [self resolveSpotifyTrack:input outTitle:&spTitle outArtist:&spArtist];
        if (spTitle.length > 0) searchTitle = spTitle;
        if (spArtist.length > 0) searchArtist = spArtist;
        item.title = searchTitle;
        item.artist = searchArtist;
        [self notifyChange];
    } else if (!videoId && [input rangeOfString:@" - "].location != NSNotFound) {
        NSArray *parts = [input componentsSeparatedByString:@" - "];
        if (parts.count >= 2) {
            searchArtist = [parts[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            searchTitle = [parts[1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            item.title = searchTitle;
            item.artist = searchArtist;
        }
    }

    // 1. High-Fidelity Direct Stream (for text queries and Spotify links)
    if (!videoId) {
        item.statusText = @"Buscando stream de alta fidelidad...";
        item.progress = 0.22;
        [self notifyChange];
        NSDictionary *hf = [self resolveHighFidelityStreamForArtist:searchArtist title:searchTitle];
        if (!hf && searchArtist.length > 0) {
            hf = [self resolveHighFidelityStreamForArtist:searchTitle title:searchArtist];
        }
        if (hf) {
            item.title = hf[@"title"] ?: searchTitle;
            item.artist = hf[@"artist"] ?: searchArtist;
            item.statusText = @"Descargando audio HD...";
            NSString *fileName = [NSString stringWithFormat:@"%@.%@", BMSanitizeFilename([NSString stringWithFormat:@"%@ - %@", item.title, item.artist]), hf[@"ext"] ?: @"m4a"];
            NSString *destPath = [downloadsDir stringByAppendingPathComponent:fileName];
            BOOL ok = [self downloadURL:hf[@"url"] toFile:destPath item:item];
            if (!ok && hf[@"fallback"]) {
                ok = [self downloadURL:hf[@"fallback"] toFile:destPath item:item];
            }
            if (ok) {
                [self finishItem:item withSavedFile:destPath];
                return;
            }
        }
    }

    // 2. Native YouTube InnerTube API
    item.statusText = @"Buscando audio en YouTube (nativo)...";
    item.progress = 0.30;
    [self notifyChange];

    if (!videoId) {
        NSString *ytQuery = searchArtist.length > 0 ? [NSString stringWithFormat:@"%@ %@ audio", searchArtist, searchTitle] : [NSString stringWithFormat:@"%@ audio", searchTitle];
        videoId = [self searchYouTubeVideoIdForQuery:ytQuery];
    }

    if (videoId) {
        NSDictionary *ytStream = [self resolveYouTubeAudioStreamForVideoId:videoId];
        if (ytStream) {
            item.title = ytStream[@"title"] ?: searchTitle;
            item.artist = ytStream[@"artist"] ?: searchArtist;
            item.statusText = @"Descargando M4A desde YouTube...";
            NSString *fileName = [NSString stringWithFormat:@"%@.m4a", BMSanitizeFilename(item.title)];
            NSString *destPath = [downloadsDir stringByAppendingPathComponent:fileName];
            if ([self downloadURL:ytStream[@"url"] toFile:destPath item:item]) {
                [self finishItem:item withSavedFile:destPath];
                return;
            }
        }
    }

    // 3. Optional yt-dlp fallback if installed on Mac
    NSString *ytdlp = [self findYtDlpPath];
    if (ytdlp) {
        item.statusText = @"Descargando con yt-dlp local...";
        item.progress = 0.50;
        [self notifyChange];
        NSString *target = videoId ? [NSString stringWithFormat:@"https://www.youtube.com/watch?v=%@", videoId] : [NSString stringWithFormat:@"ytsearch1:%@ %@", searchArtist, searchTitle];
        NSString *saved = [self downloadViaYtDlp:target outputTemplate:downloadsDir];
        if (saved) {
            [self finishItem:item withSavedFile:saved];
            return;
        }
    }

    item.isFailed = YES;
    item.progress = 0.0;
    item.statusText = @"No se pudo descargar (prueba otro título o instala yt-dlp con brew)";
    [self notifyChange];
}

- (void)finishItem:(BMDownloadItem *)item withSavedFile:(NSString *)destPath {
    item.savedFilePath = destPath;
    item.progress = 1.0;
    item.isCompleted = YES;
    item.statusText = @"Completado y añadido a la Biblioteca";
    [[BMLibraryManager sharedManager] importSingleAudioFile:destPath];
    [self notifyChange];
}

@end
