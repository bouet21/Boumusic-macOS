#import "BMServerClient.h"
#import "BMLibraryManager.h"
#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>
#include <sys/socket.h>
#include <netdb.h>
#include <unistd.h>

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

#pragma mark - Native FTP / FTPS Helpers

+ (BOOL)parseFTPPasvResponse:(NSString *)response outHost:(NSString **)outHost outPort:(int *)outPort {
    if (!response) return NO;
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:@"\\((\\d+),(\\d+),(\\d+),(\\d+),(\\d+),(\\d+)\\)" options:0 error:nil];
    NSTextCheckingResult *m = [rx firstMatchInString:response options:0 range:NSMakeRange(0, response.length)];
    if (!m || m.numberOfRanges < 7) return NO;
    int h1 = [[response substringWithRange:[m rangeAtIndex:1]] intValue];
    int h2 = [[response substringWithRange:[m rangeAtIndex:2]] intValue];
    int h3 = [[response substringWithRange:[m rangeAtIndex:3]] intValue];
    int h4 = [[response substringWithRange:[m rangeAtIndex:4]] intValue];
    int p1 = [[response substringWithRange:[m rangeAtIndex:5]] intValue];
    int p2 = [[response substringWithRange:[m rangeAtIndex:6]] intValue];
    if (outHost) *outHost = [NSString stringWithFormat:@"%d.%d.%d.%d", h1, h2, h3, h4];
    if (outPort) *outPort = (p1 * 256) + p2;
    return YES;
}

+ (NSArray<BMRemoteItem *> *)parseFTPListOutput:(NSString *)listing currentPath:(NSString *)currentPath {
    if (!listing || listing.length == 0) return @[];
    NSString *normCur = [currentPath ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    NSMutableArray<BMRemoteItem *> *items = [NSMutableArray array];
    NSArray<NSString *> *lines = [listing componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];

    for (NSString *rawLine in lines) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r\n"]];
        if (line.length == 0) continue;
        if ([line hasPrefix:@"total "]) continue;

        BOOL isDir = NO;
        unsigned long long fileSize = 0;
        NSString *name = nil;

        // 1. MLSD format: "type=dir;modify=...; Folder Name" or "type=file;size=12345; Song.mp3"
        NSRange spaceAfterSemi = [line rangeOfString:@"; "];
        if (spaceAfterSemi.location != NSNotFound &&
            ([line.lowercaseString containsString:@"type="] || [line.lowercaseString containsString:@"size="])) {
            NSString *facts = [[line substringToIndex:spaceAfterSemi.location] lowercaseString];
            name = [line substringFromIndex:NSMaxRange(spaceAfterSemi)];
            if ([facts containsString:@"type=cdir"] || [facts containsString:@"type=pdir"]) continue;
            isDir = [facts containsString:@"type=dir"];
            NSRegularExpression *szRx = [NSRegularExpression regularExpressionWithPattern:@"size=(\\d+)" options:NSRegularExpressionCaseInsensitive error:nil];
            NSTextCheckingResult *szM = [szRx firstMatchInString:facts options:0 range:NSMakeRange(0, facts.length)];
            if (szM && szM.numberOfRanges >= 2) {
                fileSize = (unsigned long long)[[facts substringWithRange:[szM rangeAtIndex:1]] longLongValue];
            }
        }
        // 2. Unix LIST format: "drwxr-xr-x 2 user group 4096 Dec 20 12:00 Folder Name"
        else if (line.length > 10 && ([line hasPrefix:@"d"] || [line hasPrefix:@"-"] || [line hasPrefix:@"l"])) {
            isDir = [line hasPrefix:@"d"];
            NSRegularExpression *uRx = [NSRegularExpression regularExpressionWithPattern:@"^[d\\-l][rwxstST\\-]{9}\\s+\\d+\\s+\\S+\\s+\\S+\\s+(\\d+)\\s+\\S+\\s+\\S+\\s+\\S+\\s+(.+)$" options:0 error:nil];
            NSTextCheckingResult *m = [uRx firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
            if (m && m.numberOfRanges >= 3) {
                fileSize = (unsigned long long)[[line substringWithRange:[m rangeAtIndex:1]] longLongValue];
                name = [line substringWithRange:[m rangeAtIndex:2]];
                if ([line hasPrefix:@"l"]) {
                    NSRange arrow = [name rangeOfString:@" -> "];
                    if (arrow.location != NSNotFound) name = [name substringToIndex:arrow.location];
                }
            }
        }
        // 3. Windows / DOS FTP LIST format: "12-20-26 10:00AM <DIR> Music" or "12-20-26 10:00AM 5123456 Song.mp3"
        else {
            NSRegularExpression *wRx = [NSRegularExpression regularExpressionWithPattern:@"^\\d{2}[-/]\\d{2}[-/]\\d{2,4}\\s+\\d{2}:\\d{2}(?:AM|PM)?\\s+(<DIR>|\\d+)\\s+(.+)$" options:NSRegularExpressionCaseInsensitive error:nil];
            NSTextCheckingResult *m = [wRx firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
            if (m && m.numberOfRanges >= 3) {
                NSString *tok = [line substringWithRange:[m rangeAtIndex:1]];
                isDir = ([tok caseInsensitiveCompare:@"<DIR>"] == NSOrderedSame);
                if (!isDir) fileSize = (unsigned long long)[tok longLongValue];
                name = [line substringWithRange:[m rangeAtIndex:2]];
            }
        }

        if (!name || name.length == 0 || [name isEqualToString:@"."] || [name isEqualToString:@".."] || [name hasPrefix:@"."]) {
            continue;
        }
        if (!isDir && ![BMLibraryManager isSupportedAudioExtension:name.pathExtension]) {
            continue;
        }

        BMRemoteItem *it = [[BMRemoteItem alloc] init];
        it.name = name;
        it.isDirectory = isDir;
        it.fileSize = fileSize;
        it.relativePath = normCur.length > 0 ? [NSString stringWithFormat:@"%@/%@", normCur, name] : name;
        it.downloadURL = it.relativePath;
        [items addObject:it];
    }

    [items sortUsingComparator:^NSComparisonResult(BMRemoteItem *a, BMRemoteItem *b) {
        if (a.isDirectory != b.isDirectory) return a.isDirectory ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    return items;
}

- (void)parseFTPServerURL:(BMServerConfig *)server
                  outHost:(NSString **)outHost
                  outPort:(int *)outPort
              outBasePath:(NSString **)outBasePath
                outIsFTPS:(BOOL *)outIsFTPS {
    NSString *raw = [self cleanBaseURL:server.url];
    BOOL isFTPS = [raw.lowercaseString hasPrefix:@"ftps://"];
    if (![raw.lowercaseString hasPrefix:@"ftp://"] && !isFTPS) {
        raw = [NSString stringWithFormat:@"ftp://%@", raw];
    }
    NSURL *u = [NSURL URLWithString:raw];
    if (outHost) *outHost = u.host ?: @"";
    if (outPort) *outPort = u.port ? [u.port intValue] : (isFTPS ? 990 : 21);
    NSString *p = [u.path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    if (outBasePath) *outBasePath = p ?: @"";
    if (outIsFTPS) *outIsFTPS = isFTPS;
}

- (int)openTCPHost:(NSString *)host port:(int)port timeoutSec:(int)timeoutSec {
    if (host.length == 0 || port <= 0) return -1;
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    char portBuf[16];
    snprintf(portBuf, sizeof(portBuf), "%d", port);
    if (getaddrinfo(host.UTF8String, portBuf, &hints, &res) != 0 || !res) return -1;

    int sock = -1;
    for (struct addrinfo *p = res; p != NULL; p = p->ai_next) {
        int fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (fd < 0) continue;
        struct timeval tv;
        tv.tv_sec = timeoutSec;
        tv.tv_usec = 0;
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        if (connect(fd, p->ai_addr, p->ai_addrlen) == 0) {
            sock = fd;
            break;
        }
        close(fd);
    }
    freeaddrinfo(res);
    return sock;
}

- (NSString *)ftpReadResponse:(int)fd outCode:(int *)outCode {
    NSMutableString *full = [NSMutableString string];
    NSMutableData *lineBuf = [NSMutableData data];
    int finalCode = 0;
    char ch = 0;

    for (int guard = 0; guard < 128; guard++) {
        [lineBuf setLength:0];
        while (1) {
            ssize_t n = recv(fd, &ch, 1, 0);
            if (n <= 0) break;
            if (ch == '\n') break;
            if (ch != '\r') [lineBuf appendBytes:&ch length:1];
            if (lineBuf.length > 4096) break;
        }
        if (lineBuf.length == 0) break;
        NSString *line = [[NSString alloc] initWithData:lineBuf encoding:NSUTF8StringEncoding] ?: @"";
        [full appendString:line];
        [full appendString:@"\n"];
        if (line.length >= 4 &&
            isdigit([line characterAtIndex:0]) &&
            isdigit([line characterAtIndex:1]) &&
            isdigit([line characterAtIndex:2]) &&
            [line characterAtIndex:3] == ' ') {
            finalCode = [[line substringToIndex:3] intValue];
            break;
        }
    }
    if (outCode) *outCode = finalCode;
    return [full stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (NSString *)ftpSendCommand:(NSString *)cmd onSocket:(int)fd outCode:(int *)outCode {
    NSString *wire = [NSString stringWithFormat:@"%@\r\n", cmd];
    NSData *d = [wire dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *bytes = d.bytes;
    size_t rem = d.length;
    while (rem > 0) {
        ssize_t w = send(fd, bytes, rem, 0);
        if (w <= 0) {
            if (outCode) *outCode = 0;
            return nil;
        }
        bytes += w;
        rem -= (size_t)w;
    }
    return [self ftpReadResponse:fd outCode:outCode];
}

- (int)ftpOpenAndLogin:(BMServerConfig *)server hostOut:(NSString **)hostOut basePathOut:(NSString **)basePathOut errorOut:(NSString **)errorOut {
    NSString *host = nil, *basePath = nil;
    int port = 21;
    BOOL isFTPS = NO;
    [self parseFTPServerURL:server outHost:&host outPort:&port outBasePath:&basePath outIsFTPS:&isFTPS];
    if (hostOut) *hostOut = host;
    if (basePathOut) *basePathOut = basePath;

    int fd = [self openTCPHost:host port:port timeoutSec:10];
    if (fd < 0) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"No se pudo conectar a %@:%d", host, port];
        return -1;
    }
    int code = 0;
    NSString *banner = [self ftpReadResponse:fd outCode:&code];
    if (code < 200 || code >= 300) {
        close(fd);
        if (errorOut) *errorOut = banner.length > 0 ? banner : @"El servidor FTP no respondió";
        return -1;
    }

    NSString *user = server.username.length > 0 ? server.username : @"anonymous";
    NSString *pass = server.secret.length > 0 ? server.secret : @"boumusic@local";
    NSString *uResp = [self ftpSendCommand:[NSString stringWithFormat:@"USER %@", user] onSocket:fd outCode:&code];
    if (code == 331) {
        NSString *pResp = [self ftpSendCommand:[NSString stringWithFormat:@"PASS %@", pass] onSocket:fd outCode:&code];
        if (code < 200 || code >= 300) {
            close(fd);
            if (errorOut) *errorOut = pResp.length > 0 ? pResp : @"Usuario o contraseña FTP incorrectos";
            return -1;
        }
    } else if (code < 200 || code >= 300) {
        close(fd);
        if (errorOut) *errorOut = uResp.length > 0 ? uResp : @"Error de login FTP";
        return -1;
    }

    [self ftpSendCommand:@"OPTS UTF8 ON" onSocket:fd outCode:&code];
    [self ftpSendCommand:@"TYPE I" onSocket:fd outCode:&code];
    return fd;
}

- (int)ftpOpenPassiveDataSocket:(int)ctrlFd controlHost:(NSString *)controlHost errorOut:(NSString **)errorOut {
    int code = 0;
    NSString *pasvResp = [self ftpSendCommand:@"PASV" onSocket:ctrlFd outCode:&code];
    NSString *pasvHost = nil;
    int pasvPort = 0;
    if (code != 227 || ![BMServerClient parseFTPPasvResponse:pasvResp outHost:&pasvHost outPort:&pasvPort] || pasvPort <= 0) {
        if (errorOut) *errorOut = pasvResp.length > 0 ? pasvResp : @"Error entrando en modo PASV";
        return -1;
    }
    // Prefer controlHost first (handles servers behind NAT advertising private LAN IPs), fallback to pasvHost
    int dataFd = [self openTCPHost:controlHost port:pasvPort timeoutSec:10];
    if (dataFd < 0 && pasvHost.length > 0 && ![pasvHost isEqualToString:controlHost]) {
        dataFd = [self openTCPHost:pasvHost port:pasvPort timeoutSec:10];
    }
    if (dataFd < 0 && errorOut) {
        *errorOut = [NSString stringWithFormat:@"No se pudo abrir canal de datos PASV (%@:%d)", controlHost, pasvPort];
    }
    return dataFd;
}

- (NSString *)runCurlFTPSArgs:(NSArray<NSString *> *)args errorOut:(NSString **)errorOut {
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/bin/curl";
    task.arguments = args;
    NSPipe *outPipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = errPipe;
    @try {
        [task launch];
        NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
        NSData *errData = [[errPipe fileHandleForReading] readDataToEndOfFile];
        [task waitUntilExit];
        if (task.terminationStatus == 0) {
            return [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"";
        }
        if (errorOut) {
            NSString *e = [[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding];
            *errorOut = e.length > 0 ? e : @"Error en conexión FTPS";
        }
    } @catch (NSException *ex) {
        if (errorOut) *errorOut = ex.reason;
    }
    return nil;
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

    if (server.type == BMServerTypeFTP) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSString *host = nil, *basePath = nil;
            int port = 21;
            BOOL isFTPS = NO;
            [self parseFTPServerURL:server outHost:&host outPort:&port outBasePath:&basePath outIsFTPS:&isFTPS];

            if (isFTPS) {
                NSString *cred = [NSString stringWithFormat:@"%@:%@", server.username.length > 0 ? server.username : @"anonymous", server.secret.length > 0 ? server.secret : @"boumusic@local"];
                NSString *target = [NSString stringWithFormat:@"ftp://%@:%d/%@", host, port, basePath.length > 0 ? [basePath stringByAppendingString:@"/"] : @""];
                NSString *err = nil;
                NSString *out = [self runCurlFTPSArgs:@[@"-sS", @"--ssl-reqd", @"-k", @"--ftp-pasv", @"--connect-timeout", @"10", @"-u", cred, @"--list-only", target] errorOut:&err];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(out != nil, out != nil ? @"FTPS conectado OK" : (err ?: @"Error FTPS"));
                });
                return;
            }

            NSString *err = nil;
            int fd = [self ftpOpenAndLogin:server hostOut:&host basePathOut:&basePath errorOut:&err];
            if (fd >= 0) {
                int code = 0;
                [self ftpSendCommand:@"QUIT" onSocket:fd outCode:&code];
                close(fd);
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(fd >= 0, fd >= 0 ? [NSString stringWithFormat:@"FTP conectado OK (%@:%d)", host, port] : (err ?: @"Error FTP"));
            });
        });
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

    if (server.type == BMServerTypeFTP) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSString *host = nil, *basePath = nil;
            int port = 21;
            BOOL isFTPS = NO;
            [self parseFTPServerURL:server outHost:&host outPort:&port outBasePath:&basePath outIsFTPS:&isFTPS];

            NSString *relClean = [relativePath ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
            NSString *fullDir = basePath;
            if (relClean.length > 0) {
                fullDir = fullDir.length > 0 ? [NSString stringWithFormat:@"%@/%@", fullDir, relClean] : relClean;
            }

            if (isFTPS) {
                NSString *cred = [NSString stringWithFormat:@"%@:%@", server.username.length > 0 ? server.username : @"anonymous", server.secret.length > 0 ? server.secret : @"boumusic@local"];
                NSString *encDir = [fullDir stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
                NSString *target = [NSString stringWithFormat:@"ftp://%@:%d/%@%@", host, port, encDir ?: @"", fullDir.length > 0 ? @"/" : @""];
                NSString *err = nil;
                NSString *listing = [self runCurlFTPSArgs:@[@"-sS", @"--ssl-reqd", @"-k", @"--ftp-pasv", @"--connect-timeout", @"10", @"-u", cred, target] errorOut:&err];
                NSArray<BMRemoteItem *> *items = listing ? [BMServerClient parseFTPListOutput:listing currentPath:relClean] : @[];
                if (q.length > 0 && items.count > 0) {
                    NSMutableArray *filtered = [NSMutableArray array];
                    for (BMRemoteItem *it in items) {
                        if ([it.name rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) [filtered addObject:it];
                    }
                    items = filtered;
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(items, listing ? nil : (err ?: @"Error listando FTPS"));
                });
                return;
            }

            NSString *err = nil;
            int fd = [self ftpOpenAndLogin:server hostOut:&host basePathOut:&basePath errorOut:&err];
            if (fd < 0) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(@[], err ?: @"Error conectando FTP");
                });
                return;
            }

            int code = 0;
            if (fullDir.length > 0) {
                [self ftpSendCommand:[NSString stringWithFormat:@"CWD /%@", fullDir] onSocket:fd outCode:&code];
                if (code < 200 || code >= 300) {
                    [self ftpSendCommand:[NSString stringWithFormat:@"CWD %@", fullDir] onSocket:fd outCode:&code];
                }
            }

            NSMutableData *listData = [NSMutableData data];
            NSArray<NSString *> *cmds = @[@"MLSD", @"LIST"];
            BOOL listOk = NO;
            for (NSString *cmd in cmds) {
                int dataFd = [self ftpOpenPassiveDataSocket:fd controlHost:host errorOut:&err];
                if (dataFd < 0) break;
                [self ftpSendCommand:cmd onSocket:fd outCode:&code];
                if (code >= 100 && code < 200) {
                    [listData setLength:0];
                    uint8_t buf[8192];
                    ssize_t n = 0;
                    while ((n = recv(dataFd, buf, sizeof(buf), 0)) > 0) {
                        [listData appendBytes:buf length:(NSUInteger)n];
                    }
                    close(dataFd);
                    [self ftpReadResponse:fd outCode:&code];
                    listOk = YES;
                    break;
                } else {
                    close(dataFd);
                }
            }
            [self ftpSendCommand:@"QUIT" onSocket:fd outCode:&code];
            close(fd);

            if (!listOk) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(@[], err ?: @"El servidor FTP no permitió listar la carpeta");
                });
                return;
            }

            NSString *listing = [[NSString alloc] initWithData:listData encoding:NSUTF8StringEncoding]
                ?: [[NSString alloc] initWithData:listData encoding:NSISOLatin1StringEncoding]
                ?: @"";
            NSArray<BMRemoteItem *> *items = [BMServerClient parseFTPListOutput:listing currentPath:relClean];
            if (q.length > 0) {
                NSMutableArray *filtered = [NSMutableArray array];
                for (BMRemoteItem *it in items) {
                    if ([it.name rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) [filtered addObject:it];
                }
                items = filtered;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(items, nil);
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

    if (server.type == BMServerTypeFTP) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSString *host = nil, *basePath = nil;
            int port = 21;
            BOOL isFTPS = NO;
            [self parseFTPServerURL:server outHost:&host outPort:&port outBasePath:&basePath outIsFTPS:&isFTPS];

            NSString *rel = [item.relativePath stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
            NSString *remoteFull = basePath.length > 0 ? [NSString stringWithFormat:@"%@/%@", basePath, rel] : rel;

            if (isFTPS) {
                NSString *cred = [NSString stringWithFormat:@"%@:%@", server.username.length > 0 ? server.username : @"anonymous", server.secret.length > 0 ? server.secret : @"boumusic@local"];
                NSString *encPath = [remoteFull stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
                NSString *target = [NSString stringWithFormat:@"ftp://%@:%d/%@", host, port, encPath ?: rel];
                NSString *err = nil;
                NSString *out = [self runCurlFTPSArgs:@[@"-sS", @"--ssl-reqd", @"-k", @"--ftp-pasv", @"--connect-timeout", @"15", @"-u", cred, @"-o", destPath, target] errorOut:&err];
                BOOL ok = (out != nil && [[NSFileManager defaultManager] fileExistsAtPath:destPath]);
                if (ok) [[BMLibraryManager sharedManager] importSingleAudioFile:destPath];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (progressBlock) progressBlock(ok ? 1.0 : 0.0);
                    if (completion) completion(ok ? destPath : nil, ok ? nil : (err ?: @"Error descargando por FTPS"));
                });
                return;
            }

            NSString *err = nil;
            int fd = [self ftpOpenAndLogin:server hostOut:&host basePathOut:&basePath errorOut:&err];
            if (fd < 0) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(nil, err ?: @"Error conectando FTP");
                });
                return;
            }

            int dataFd = [self ftpOpenPassiveDataSocket:fd controlHost:host errorOut:&err];
            if (dataFd < 0) {
                close(fd);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(nil, err ?: @"Error PASV FTP");
                });
                return;
            }

            int code = 0;
            NSString *retrResp = [self ftpSendCommand:[NSString stringWithFormat:@"RETR /%@", remoteFull] onSocket:fd outCode:&code];
            if (code < 100 || code >= 200) {
                retrResp = [self ftpSendCommand:[NSString stringWithFormat:@"RETR %@", remoteFull] onSocket:fd outCode:&code];
            }
            if (code < 100 || code >= 200) {
                close(dataFd);
                close(fd);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(nil, retrResp.length > 0 ? retrResp : @"No se pudo descargar el archivo FTP");
                });
                return;
            }

            NSString *partPath = [destPath stringByAppendingString:@".part"];
            FILE *fp = fopen(partPath.UTF8String, "wb");
            BOOL ok = NO;
            if (fp) {
                uint8_t buf[32768];
                ssize_t n = 0;
                unsigned long long totalRead = 0;
                while ((n = recv(dataFd, buf, sizeof(buf), 0)) > 0) {
                    fwrite(buf, 1, (size_t)n, fp);
                    totalRead += (unsigned long long)n;
                }
                fclose(fp);
                ok = (totalRead > 0);
            }
            close(dataFd);
            [self ftpReadResponse:fd outCode:&code];
            [self ftpSendCommand:@"QUIT" onSocket:fd outCode:&code];
            close(fd);

            if (ok) {
                NSFileManager *fm = [NSFileManager defaultManager];
                [fm removeItemAtPath:destPath error:nil];
                ok = [fm moveItemAtPath:partPath toPath:destPath error:nil];
                if (ok) [[BMLibraryManager sharedManager] importSingleAudioFile:destPath];
            } else {
                [[NSFileManager defaultManager] removeItemAtPath:partPath error:nil];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                if (progressBlock) progressBlock(ok ? 1.0 : 0.0);
                if (completion) completion(ok ? destPath : nil, ok ? nil : @"Error guardando archivo FTP");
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
