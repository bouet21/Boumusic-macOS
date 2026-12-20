#import "BMDiscordRPC.h"
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

NSString * const BMDiscordRPCStatusChangedNotification = @"BMDiscordRPCStatusChangedNotification";
NSString * const BMDiscordDefaultClientID = @"1580709355861442592";

@interface BMDiscordRPC () {
    int _sockFd;
    dispatch_queue_t _rpcQueue;
    NSTimer *_reconnectTimer;
    BMSong *_lastSong;
    BOOL _lastPlaying;
    NSTimeInterval _lastCurrentTime;
    NSTimeInterval _lastDuration;
}
@property (nonatomic, copy, readwrite) NSString *statusText;
@property (nonatomic, assign, readwrite) BOOL isConnected;
@end

@implementation BMDiscordRPC

+ (instancetype)sharedRPC {
    static BMDiscordRPC *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[BMDiscordRPC alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _sockFd = -1;
        _rpcQueue = dispatch_queue_create("com.boumusic.macos.discord", DISPATCH_QUEUE_SERIAL);
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        _enabled = [ud objectForKey:@"BMDiscordEnabled"] ? [ud boolForKey:@"BMDiscordEnabled"] : YES;
        NSString *savedId = [ud stringForKey:@"BMDiscordClientId"];
        _clientId = (savedId.length > 0) ? savedId : BMDiscordDefaultClientID;
        _statusText = _enabled ? @"Esperando a Discord..." : @"Desactivado";

        _reconnectTimer = [NSTimer scheduledTimerWithTimeInterval:12.0
                                                           target:self
                                                         selector:@selector(reconnectTick)
                                                         userInfo:nil
                                                          repeats:YES];
    }
    return self;
}

- (void)dealloc {
    [_reconnectTimer invalidate];
    [self disconnect];
}

- (void)setEnabled:(BOOL)enabled {
    _enabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:@"BMDiscordEnabled"];
    if (!enabled) {
        [self disconnect];
        [self publishStatus:@"Desactivado" connected:NO];
    } else {
        [self updateWithSong:_lastSong isPlaying:_lastPlaying currentTime:_lastCurrentTime duration:_lastDuration];
    }
}

- (void)setClientId:(NSString *)clientId {
    NSString *clean = [clientId stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clean.length == 0) clean = BMDiscordDefaultClientID;
    BOOL changed = ![clean isEqualToString:_clientId];
    _clientId = [clean copy];
    [[NSUserDefaults standardUserDefaults] setObject:_clientId forKey:@"BMDiscordClientId"];
    if (changed && _enabled) {
        [self disconnect];
        [self updateWithSong:_lastSong isPlaying:_lastPlaying currentTime:_lastCurrentTime duration:_lastDuration];
    }
}

- (void)publishStatus:(NSString *)text connected:(BOOL)connected {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.statusText = text;
        self.isConnected = connected;
        [[NSNotificationCenter defaultCenter] postNotificationName:BMDiscordRPCStatusChangedNotification object:self];
    });
}

+ (NSData *)encodeFrameWithOpcode:(uint32_t)opcode jsonObject:(NSDictionary *)obj {
    if (!obj) return nil;
    NSData *payload = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (!payload) return nil;
    uint32_t opLE = OSSwapHostToLittleInt32(opcode);
    uint32_t lenLE = OSSwapHostToLittleInt32((uint32_t)payload.length);
    NSMutableData *frame = [NSMutableData dataWithCapacity:8 + payload.length];
    [frame appendBytes:&opLE length:4];
    [frame appendBytes:&lenLE length:4];
    [frame appendData:payload];
    return frame;
}

+ (BOOL)decodeFrameData:(NSData *)data opcode:(uint32_t *)outOpcode jsonObject:(NSDictionary **)outObj {
    if (!data || data.length < 8) return NO;
    uint32_t opLE = 0, lenLE = 0;
    [data getBytes:&opLE range:NSMakeRange(0, 4)];
    [data getBytes:&lenLE range:NSMakeRange(4, 4)];
    uint32_t op = OSSwapLittleToHostInt32(opLE);
    uint32_t len = OSSwapLittleToHostInt32(lenLE);
    if (data.length < 8 + len) return NO;
    NSData *jsonData = [data subdataWithRange:NSMakeRange(8, len)];
    id obj = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return NO;
    if (outOpcode) *outOpcode = op;
    if (outObj) *outObj = obj;
    return YES;
}

- (BOOL)writeFrameOpcode:(uint32_t)opcode json:(NSDictionary *)dict {
    if (_sockFd < 0) return NO;
    NSData *frame = [BMDiscordRPC encodeFrameWithOpcode:opcode jsonObject:dict];
    if (!frame) return NO;
    const uint8_t *bytes = frame.bytes;
    size_t remaining = frame.length;
    while (remaining > 0) {
        ssize_t written = send(_sockFd, bytes, remaining, 0);
        if (written <= 0) return NO;
        bytes += written;
        remaining -= (size_t)written;
    }
    return YES;
}

- (NSDictionary *)readFrameWithOpcode:(uint32_t *)outOpcode {
    if (_sockFd < 0) return nil;
    uint8_t header[8];
    size_t got = 0;
    while (got < 8) {
        ssize_t n = recv(_sockFd, header + got, 8 - got, 0);
        if (n <= 0) return nil;
        got += (size_t)n;
    }
    uint32_t opLE = 0, lenLE = 0;
    memcpy(&opLE, header, 4);
    memcpy(&lenLE, header + 4, 4);
    uint32_t op = OSSwapLittleToHostInt32(opLE);
    uint32_t len = OSSwapLittleToHostInt32(lenLE);
    if (len > 1024 * 1024) return nil;

    NSMutableData *body = [NSMutableData dataWithLength:len];
    uint8_t *buf = body.mutableBytes;
    got = 0;
    while (got < len) {
        ssize_t n = recv(_sockFd, buf + got, len - got, 0);
        if (n <= 0) return nil;
        got += (size_t)n;
    }
    if (outOpcode) *outOpcode = op;
    id parsed = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : nil;
}

- (BOOL)connectIfNeeded {
    if (_sockFd >= 0) return YES;

    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    NSString *tmpDir = NSTemporaryDirectory();
    if (tmpDir.length > 0) [dirs addObject:tmpDir];
    const char *envTmp = getenv("TMPDIR");
    if (envTmp && strlen(envTmp) > 0) {
        NSString *s = [NSString stringWithUTF8String:envTmp];
        if (![dirs containsObject:s]) [dirs addObject:s];
    }
    [dirs addObject:@"/tmp"];

    for (NSString *dir in dirs) {
        for (int i = 0; i < 10; i++) {
            NSString *path = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"discord-ipc-%d", i]];
            if (path.length >= sizeof(((struct sockaddr_un *)0)->sun_path)) continue;
            int fd = socket(AF_UNIX, SOCK_STREAM, 0);
            if (fd < 0) continue;

            struct timeval tv;
            tv.tv_sec = 2;
            tv.tv_usec = 0;
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

            struct sockaddr_un addr;
            memset(&addr, 0, sizeof(addr));
            addr.sun_family = AF_UNIX;
            strlcpy(addr.sun_path, path.UTF8String, sizeof(addr.sun_path));

            if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
                _sockFd = fd;
                NSDictionary *handshake = @{@"v": @1, @"client_id": _clientId ?: BMDiscordDefaultClientID};
                if ([self writeFrameOpcode:0 json:handshake]) {
                    uint32_t op = 0;
                    NSDictionary *resp = [self readFrameWithOpcode:&op];
                    if (resp && [resp[@"evt"] isEqualToString:@"READY"]) {
                        NSString *user = resp[@"data"][@"user"][@"username"];
                        NSString *msg = user.length > 0 ? [NSString stringWithFormat:@"Conectado como %@", user] : @"Conectado a Discord";
                        [self publishStatus:msg connected:YES];
                        return YES;
                    }
                }
                close(_sockFd);
                _sockFd = -1;
            } else {
                close(fd);
            }
        }
    }

    [self publishStatus:@"Esperando a Discord..." connected:NO];
    return NO;
}

- (void)closeSocketInternal {
    if (_sockFd >= 0) {
        close(_sockFd);
        _sockFd = -1;
    }
}

- (void)disconnect {
    dispatch_async(_rpcQueue, ^{
        [self closeSocketInternal];
    });
}

- (void)reconnectTick {
    if (!_enabled) return;
    dispatch_async(_rpcQueue, ^{
        if (self->_sockFd < 0) {
            if ([self connectIfNeeded] && self->_lastSong) {
                [self sendPresenceInternal:self->_lastSong
                                 isPlaying:self->_lastPlaying
                               currentTime:self->_lastCurrentTime
                                  duration:self->_lastDuration];
            }
        }
    });
}

- (void)updateWithSong:(BMSong *)song
             isPlaying:(BOOL)isPlaying
           currentTime:(NSTimeInterval)currentTime
              duration:(NSTimeInterval)duration {
    _lastSong = song;
    _lastPlaying = isPlaying;
    _lastCurrentTime = currentTime;
    _lastDuration = duration;
    if (!_enabled) return;

    dispatch_async(_rpcQueue, ^{
        if (![self connectIfNeeded]) return;
        [self sendPresenceInternal:song isPlaying:isPlaying currentTime:currentTime duration:duration];
    });
}

- (void)sendPresenceInternal:(BMSong *)song
                   isPlaying:(BOOL)isPlaying
                 currentTime:(NSTimeInterval)currentTime
                    duration:(NSTimeInterval)duration {
    NSMutableDictionary *args = [NSMutableDictionary dictionary];
    args[@"pid"] = @((int)getpid());

    if (song) {
        NSString *details = song.title.length >= 2 ? song.title : [NSString stringWithFormat:@"%@ ", song.title ?: @"Boumusic"];
        NSString *state = song.artist.length >= 2 ? song.artist : @"Boumusic macOS";
        if (!isPlaying) {
            state = [NSString stringWithFormat:@"%@ (En pausa)", state];
        }

        NSMutableDictionary *activity = [NSMutableDictionary dictionaryWithDictionary:@{
            @"type": @2, // Listening
            @"details": details,
            @"state": state,
            @"assets": @{
                @"large_image": @"boumusic_logo",
                @"large_text": @"Boumusic para macOS"
            }
        }];

        if (isPlaying && duration > 0) {
            long long nowMs = (long long)([[NSDate date] timeIntervalSince1970] * 1000.0);
            long long startMs = nowMs - (long long)(currentTime * 1000.0);
            long long endMs = startMs + (long long)(duration * 1000.0);
            activity[@"timestamps"] = @{
                @"start": @(startMs),
                @"end": @(endMs)
            };
        }
        args[@"activity"] = activity;
    }

    NSDictionary *cmd = @{
        @"cmd": @"SET_ACTIVITY",
        @"args": args,
        @"nonce": [[NSUUID UUID] UUIDString]
    };

    if (![self writeFrameOpcode:1 json:cmd]) {
        [self closeSocketInternal];
        [self publishStatus:@"Reconectando a Discord..." connected:NO];
        return;
    }
    uint32_t op = 0;
    NSDictionary *resp = [self readFrameWithOpcode:&op];
    if (!resp || op == 2) {
        [self closeSocketInternal];
        [self publishStatus:@"Esperando a Discord..." connected:NO];
    }
}

- (void)clearPresence {
    [self updateWithSong:nil isPlaying:NO currentTime:0 duration:0];
}

@end
