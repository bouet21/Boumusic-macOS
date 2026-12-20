#import "BMServerClient.h"
#import "BMLibraryManager.h"
#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>

@interface BMWebDAVXMLParser : NSObject <NSXMLParserDelegate>
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *entries;
@property (nonatomic, strong) NSMutableString *currentText;
@property (nonatomic, copy) NSString *curHref;
@property (nonatomic, assign) BOOL curIsCollection;
@property (nonatomic, assign) unsigned long long curLength;
@property (nonatomic, assign) BOOL inResponse;
@end

@implementation BMWebDAVXMLParser
- (instancetype)init {
    self = [super init];
    if (self) {
        _entries = [NSMutableArray array];
        _currentText = [NSMutableString string];
    }
    return self;
}
- (NSString *)localName:(NSString *)el {
    NSRange r = [el rangeOfString:@":"];
    return (r.location != NSNotFound) ? [[el substringFromIndex:r.location + 1] lowercaseString] : el.lowercaseString;
}
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)elementName namespaceURI:(NSString *)namespaceURI qualifiedName:(NSString *)qName attributes:(NSDictionary<NSString *,NSString *> *)attributeDict {
    (void)parser; (void)namespaceURI; (void)qName; (void)attributeDict;
    NSString *loc = [self localName:elementName];
    [_currentText setString:@""];
    if ([loc isEqualToString:@"response"]) {
        _inResponse = YES;
        _curHref = nil;
        _curIsCollection = NO;
        _curLength = 0;
    } else if (_inResponse && [loc isEqualToString:@"collection"]) {
        _curIsCollection = YES;
    }
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
    (void)parser;
    [_currentText appendString:string];
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)elementName namespaceURI:(NSString *)namespaceURI qualifiedName:(NSString *)qName {
    (void)parser; (void)namespaceURI; (void)qName;
    NSString *loc = [self localName:elementName];
    NSString *trimmed = [_currentText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (_inResponse) {
        if ([loc isEqualToString:@"href"]) {
            _curHref = trimmed;
        } else if ([loc isEqualToString:@"getcontentlength"]) {
            _curLength = (unsigned long long)[trimmed longLongValue];
        } else if ([loc isEqualToString:@"response"]) {
            if (_curHref.length > 0) {
                [_entries addObject:@{
                    @"href": _curHref,
                    @"isDir": @(_curIsCollection),
                    @"size": @(_curLength)
                }];
            }
            _inResponse = NO;
        }
    }
}
@end

@interface BMServerClient ()
@property (nonatomic, strong) NSURLSession *session;
@end

@implementation BMServerClient

+ (instancetype)sharedClient {
    static BMServerClient *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[BMServerClient alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 15.0;
        cfg.timeoutIntervalForResource = 300.0;
        _session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return self;
}

+ (NSString *)md5Hex:(NSString *)input {
    const char *cStr = (input ?: @"").UTF8String;
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5(cStr, (CC_LONG)strlen(cStr), digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

- (NSString *)cleanBaseURL:(NSString *)raw {
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([s hasSuffix:@"/"]) {
        s = [s substringToIndex:s.length - 1];
    }
    return s;
}

- (NSString *)subsonicAuthQueryForServer:(BMServerConfig *)server {
    NSString *salt = [NSString stringWithFormat:@"bm%u", arc4random_uniform(999999)];
    NSString *token = [BMServerClient md5Hex:[NSString stringWithFormat:@"%@%@", server.secret ?: @"", salt]];
    NSString *u = [(server.username ?: @"") stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    return [NSString stringWithFormat:@"u=%@&t=%@&s=%@&v=1.16.1&c=BoumusicMac&f=json", u, token, salt];
}

- (void)applyBasicAuth:(BMServerConfig *)server toRequest:(NSMutableURLRequest *)req {
    if (server.username.length > 0 || server.secret.length > 0) {
        NSString *cred = [NSString stringWithFormat:@"%@:%@", server.username ?: @"", server.secret ?: @""];
        NSString *b64 = [[cred dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
        [req setValue:[NSString stringWithFormat:@"Basic %@", b64] forHTTPHeaderField:@"Authorization"];
    }
}

#pragma mark - Pure Parsers

+ (NSArray<BMRemoteItem *> *)parseFunnelListJSON:(NSData *)jsonData baseURL:(NSString *)baseURL token:(NSString *)token {
    if (!jsonData) return @[];
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
    if (![json isKindOfClass:[NSDictionary class]]) return @[];

    NSMutableArray<BMRemoteItem *> *out = [NSMutableArray array];
    NSArray *dirs = [json[@"dirs"] isKindOfClass:[NSArray class]] ? json[@"dirs"] : @[];
    for (NSDictionary *d in dirs) {
        BMRemoteItem *it = [[BMRemoteItem alloc] init];
        it.name = d[@"name"] ?: @"Carpeta";
        it.relativePath = d[@"path"] ?: it.name;
        it.isDirectory = YES;
        [out addObject:it];
    }

    NSArray *tracks = [json[@"tracks"] isKindOfClass:[NSArray class]] ? json[@"tracks"] : ([json[@"results"] isKindOfClass:[NSArray class]] ? json[@"results"] : @[]);
    for (NSDictionary *t in tracks) {
        BMRemoteItem *it = [[BMRemoteItem alloc] init];
        it.name = t[@"name"] ?: @"Pista";
        it.relativePath = t[@"path"] ?: it.name;
        it.fileSize = [t[@"size"] unsignedLongLongValue];
        it.isDirectory = NO;
        NSString *encPath = [it.relativePath stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
        NSString *dl = [NSString stringWithFormat:@"%@/api/download?path=%@", baseURL ?: @"", encPath];
        if (token.length > 0) {
            NSString *encTok = [token stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
            dl = [dl stringByAppendingFormat:@"&token=%@", encTok];
        }
        it.downloadURL = dl;
        [out addObject:it];
    }
    return out;
}

+ (NSArray<BMRemoteItem *> *)parseWebDAVXML:(NSData *)xmlData baseURL:(NSString *)baseURL currentPath:(NSString *)currentPath {
    if (!xmlData) return @[];
    BMWebDAVXMLParser *delegate = [[BMWebDAVXMLParser alloc] init];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:xmlData];
    parser.delegate = delegate;
    [parser parse];

    NSURL *bURL = [NSURL URLWithString:baseURL ?: @""];
    NSString *origin = (bURL.scheme && bURL.host) ?
        (bURL.port ? [NSString stringWithFormat:@"%@://%@:%@", bURL.scheme, bURL.host, bURL.port] : [NSString stringWithFormat:@"%@://%@", bURL.scheme, bURL.host]) : baseURL;

    NSString *normCur = [[currentPath ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]] lowercaseString];

    NSMutableArray<BMRemoteItem *> *items = [NSMutableArray array];
    for (NSDictionary *entry in delegate.entries) {
        NSString *href = entry[@"href"];
        BOOL isDir = [entry[@"isDir"] boolValue];
        unsigned long long sz = [entry[@"size"] unsignedLongLongValue];

        NSString *decodedHref = [href stringByRemovingPercentEncoding] ?: href;
        NSString *trimmedHref = [decodedHref stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
        if (trimmedHref.length == 0 || [trimmedHref.lowercaseString isEqualToString:normCur]) continue;
        if (bURL.path.length > 1) {
            NSString *basePathTrim = [bURL.path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
            if ([trimmedHref.lowercaseString isEqualToString:basePathTrim.lowercaseString]) continue;
        }

        NSString *name = [trimmedHref lastPathComponent];
        if (!isDir && ![BMLibraryManager isSupportedAudioExtension:name.pathExtension]) continue;

        BMRemoteItem *it = [[BMRemoteItem alloc] init];
        it.name = name;
        it.isDirectory = isDir;
        it.fileSize = sz;
        it.relativePath = decodedHref;
        if ([href hasPrefix:@"http://"] || [href hasPrefix:@"https://"]) {
            it.downloadURL = href;
        } else if ([href hasPrefix:@"/"]) {
            it.downloadURL = [NSString stringWithFormat:@"%@%@", origin, href];
        } else {
            it.downloadURL = [NSString stringWithFormat:@"%@/%@", baseURL, href];
        }
        [items addObject:it];
    }
    return items;
}

#pragma mark - Ping

- (void)pingServer:(BMServerConfig *)server completion:(void (^)(BOOL ok, NSString *message))completion {
    NSString *base = [self cleanBaseURL:server.url];
    if (base.length == 0) {
        if (completion) completion(NO, @"Introduce una URL válida");
        return;
    }

    if (server.type == BMServerTypeSMB) {
        if ([base hasPrefix:@"/"] && [[NSFileManager defaultManager] fileExistsAtPath:base]) {
            if (completion) completion(YES, @"Carpeta SMB montada y accesible");
            return;
        }
        if ([base hasPrefix:@"smb://"]) {
            NSURL *smbUrl = [NSURL URLWithString:base];
            BOOL opened = smbUrl ? [[NSWorkspace sharedWorkspace] openURL:smbUrl] : NO;
            if (completion) completion(opened, opened ? @"Montando recurso SMB en Finder (/Volumes/)..." : @"No se pudo abrir la URL smb://");
            return;
        }
        if (completion) completion(NO, @"Usa smb://ip/carpeta o la ruta montada /Volumes/...");
        return;
    }

    NSMutableURLRequest *req = nil;
    if (server.type == BMServerTypeFunnel) {
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"%@/api/ping", base]];
        req = [NSMutableURLRequest requestWithURL:u];
        if (server.secret.length > 0) [req setValue:server.secret forHTTPHeaderField:@"X-Boumusic-Token"];
    } else if (server.type == BMServerTypeSubsonic) {
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"%@/rest/ping.view?%@", base, [self subsonicAuthQueryForServer:server]]];
        req = [NSMutableURLRequest requestWithURL:u];
    } else if (server.type == BMServerTypeWebDAV) {
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"%@/", base]];
        req = [NSMutableURLRequest requestWithURL:u];
        req.HTTPMethod = @"PROPFIND";
        [req setValue:@"0" forHTTPHeaderField:@"Depth"];
        [self applyBasicAuth:server toRequest:req];
    }

    if (!req) {
        if (completion) completion(NO, @"URL mal formada");
        return;
    }

    [[_session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        BOOL ok = NO;
        NSString *msg = nil;

        if (error) {
            msg = error.localizedDescription;
        } else if (code == 401 || code == 403) {
            msg = @"Autenticación rechazada (revisa usuario/token)";
        } else if (code >= 200 && code < 300) {
            if (server.type == BMServerTypeSubsonic && data) {
                NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                NSDictionary *sr = j[@"subsonic-response"];
                if ([sr[@"status"] isEqualToString:@"ok"]) {
                    ok = YES;
                    msg = [NSString stringWithFormat:@"Subsonic OK (v%@)", sr[@"version"] ?: @"1.16"];
                } else {
                    msg = sr[@"error"][@"message"] ?: @"Error Subsonic";
                }
            } else {
                ok = YES;
                msg = [NSString stringWithFormat:@"Conectado OK (HTTP %ld)", (long)code];
            }
        } else {
            msg = [NSString stringWithFormat:@"HTTP %ld", (long)code];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(ok, msg);
        });
    }] resume];
}

#pragma mark - List & Search

- (void)listItemsForServer:(BMServerConfig *)server
                      path:(NSString *)relativePath
                     query:(NSString *)searchQuery
                completion:(void (^)(NSArray<BMRemoteItem *> *items, NSString *errorMessage))completion {
    NSString *base = [self cleanBaseURL:server.url];
    NSString *q = [searchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    // SMB local /Volumes scan
    if (server.type == BMServerTypeSMB) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSString *rootPath = base;
            if ([base hasPrefix:@"smb://"]) {
                NSString *shareName = [[NSURL URLWithString:base] lastPathComponent];
                rootPath = shareName.length > 0 ? [@"/Volumes" stringByAppendingPathComponent:shareName] : @"/Volumes";
            }
            NSString *targetDir = (relativePath.length > 0) ? [rootPath stringByAppendingPathComponent:relativePath] : rootPath;
            NSFileManager *fm = [NSFileManager defaultManager];
            if (![fm fileExistsAtPath:targetDir]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(@[], [NSString stringWithFormat:@"Recurso SMB no montado en %@. Pulsa Probar/Montar primero.", targetDir]);
                });
                return;
            }
            NSArray<NSString *> *contents = [fm contentsOfDirectoryAtPath:targetDir error:nil];
            NSMutableArray<BMRemoteItem *> *res = [NSMutableArray array];
            for (NSString *name in contents) {
                if ([name hasPrefix:@"."]) continue;
                if (q.length > 0 && [name rangeOfString:q options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
                NSString *full = [targetDir stringByAppendingPathComponent:name];
                BOOL isDir = NO;
                [fm fileExistsAtPath:full isDirectory:&isDir];
                if (!isDir && ![BMLibraryManager isSupportedAudioExtension:name.pathExtension]) continue;
                BMRemoteItem *it = [[BMRemoteItem alloc] init];
                it.name = name;
                it.isDirectory = isDir;
                it.relativePath = relativePath.length > 0 ? [relativePath stringByAppendingPathComponent:name] : name;
                it.downloadURL = full;
                NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
                it.fileSize = [attrs fileSize];
                [res addObject:it];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(res, nil);
            });
        });
        return;
    }

    NSMutableURLRequest *req = nil;
    if (server.type == BMServerTypeFunnel) {
        NSString *urlStr = nil;
        if (q.length > 0) {
            NSString *enc = [q stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
            urlStr = [NSString stringWithFormat:@"%@/api/search?q=%@", base, enc];
        } else {
            NSString *enc = [(relativePath ?: @"") stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
            urlStr = [NSString stringWithFormat:@"%@/api/list?path=%@", base, enc];
        }
        req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
        if (server.secret.length > 0) [req setValue:server.secret forHTTPHeaderField:@"X-Boumusic-Token"];
    } else if (server.type == BMServerTypeSubsonic) {
        NSString *auth = [self subsonicAuthQueryForServer:server];
        NSString *urlStr = nil;
        if (q.length > 0) {
            NSString *enc = [q stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
            urlStr = [NSString stringWithFormat:@"%@/rest/search3.view?%@&query=%@&songCount=80", base, auth, enc];
        } else {
            urlStr = [NSString stringWithFormat:@"%@/rest/getRandomSongs.view?%@&size=80", base, auth];
        }
        req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    } else if (server.type == BMServerTypeWebDAV) {
        NSString *targetURL = base;
        if (relativePath.length > 0) {
            if ([relativePath hasPrefix:@"http"]) {
                targetURL = relativePath;
            } else if ([relativePath hasPrefix:@"/"]) {
                NSURL *bURL = [NSURL URLWithString:base];
                NSString *origin = bURL.port ? [NSString stringWithFormat:@"%@://%@:%@", bURL.scheme, bURL.host, bURL.port] : [NSString stringWithFormat:@"%@://%@", bURL.scheme, bURL.host];
                targetURL = [origin stringByAppendingString:[relativePath stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]]];
            } else {
                targetURL = [NSString stringWithFormat:@"%@/%@", base, [relativePath stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]]];
            }
        }
        req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:targetURL]];
        req.HTTPMethod = @"PROPFIND";
        [req setValue:@"1" forHTTPHeaderField:@"Depth"];
        [self applyBasicAuth:server toRequest:req];
    }

    if (!req) {
        if (completion) completion(@[], @"URL inválida");
        return;
    }

    [[_session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (error || code < 200 || code >= 300 || !data) {
            NSString *errMsg = error ? error.localizedDescription : [NSString stringWithFormat:@"Error HTTP %ld", (long)code];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(@[], errMsg);
            });
            return;
        }

        NSArray<BMRemoteItem *> *items = @[];
        if (server.type == BMServerTypeFunnel) {
            items = [BMServerClient parseFunnelListJSON:data baseURL:base token:server.secret];
        } else if (server.type == BMServerTypeSubsonic) {
            NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSDictionary *sr = j[@"subsonic-response"];
            NSArray *songs = q.length > 0 ? sr[@"searchResult3"][@"song"] : sr[@"randomSongs"][@"song"];
            NSMutableArray *arr = [NSMutableArray array];
            if ([songs isKindOfClass:[NSArray class]]) {
                NSString *auth = [self subsonicAuthQueryForServer:server];
                for (NSDictionary *s in songs) {
                    BMRemoteItem *it = [[BMRemoteItem alloc] init];
                    NSString *suffix = s[@"suffix"] ?: @"mp3";
                    NSString *t = s[@"title"] ?: @"Pista";
                    NSString *a = s[@"artist"] ?: @"";
                    it.name = a.length > 0 ? [NSString stringWithFormat:@"%@ - %@.%@", t, a, suffix] : [NSString stringWithFormat:@"%@.%@", t, suffix];
                    it.artist = a;
                    it.album = s[@"album"] ?: @"";
                    it.relativePath = s[@"id"] ?: @"";
                    it.fileSize = [s[@"size"] unsignedLongLongValue];
                    it.duration = [s[@"duration"] doubleValue];
                    it.downloadURL = [NSString stringWithFormat:@"%@/rest/download.view?%@&id=%@", base, auth, it.relativePath];
                    [arr addObject:it];
                }
            }
            items = arr;
        } else if (server.type == BMServerTypeWebDAV) {
            items = [BMServerClient parseWebDAVXML:data baseURL:base currentPath:relativePath];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(items, nil);
        });
    }] resume];
}

#pragma mark - Download Remote Track

- (void)downloadRemoteItem:(BMRemoteItem *)item
                fromServer:(BMServerConfig *)server
                  progress:(void (^)(double progress))progressBlock
                completion:(void (^)(NSString *savedFilePath, NSString *errorMessage))completion {
    if (!item || item.downloadURL.length == 0) {
        if (completion) completion(nil, @"Elemento sin URL de descarga");
        return;
    }

    NSString *downloadsDir = [BMLibraryManager sharedManager].downloadsDirectory;
    NSString *ext = item.name.pathExtension.length > 0 ? item.name.pathExtension : @"mp3";
    NSString *baseName = BMSanitizeFilename([item.name stringByDeletingPathExtension]);
    NSString *destPath = [downloadsDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.%@", baseName, ext]];

    if (server.type == BMServerTypeSMB) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm removeItemAtPath:destPath error:nil];
            NSError *err = nil;
            BOOL ok = [fm copyItemAtPath:item.downloadURL toPath:destPath error:&err];
            if (ok) [[BMLibraryManager sharedManager] importSingleAudioFile:destPath];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (progressBlock) progressBlock(ok ? 1.0 : 0.0);
                if (completion) completion(ok ? destPath : nil, ok ? nil : err.localizedDescription);
            });
        });
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:item.downloadURL]];
    if (server.type == BMServerTypeFunnel && server.secret.length > 0) {
        [req setValue:server.secret forHTTPHeaderField:@"X-Boumusic-Token"];
    } else if (server.type == BMServerTypeWebDAV) {
        [self applyBasicAuth:server toRequest:req];
    }

    if (progressBlock) progressBlock(0.15);
    [[_session downloadTaskWithRequest:req completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (error || !location || code < 200 || code >= 300) {
            NSString *msg = error ? error.localizedDescription : [NSString stringWithFormat:@"Error HTTP %ld", (long)code];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(nil, msg);
            });
            return;
        }
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:destPath error:nil];
        NSError *moveErr = nil;
        BOOL ok = [fm moveItemAtURL:location toURL:[NSURL fileURLWithPath:destPath] error:&moveErr];
        if (ok) {
            [[BMLibraryManager sharedManager] importSingleAudioFile:destPath];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progressBlock) progressBlock(ok ? 1.0 : 0.0);
            if (completion) completion(ok ? destPath : nil, ok ? nil : moveErr.localizedDescription);
        });
    }] resume];
}

@end
