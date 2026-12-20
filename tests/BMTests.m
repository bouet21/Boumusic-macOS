#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonCryptor.h>
#import <math.h>
#import "BMModels.h"
#import "BMAudioEngine.h"
#import "BMLibraryManager.h"
#import "BMDownloader.h"
#import "BMServerClient.h"
#import "BMDiscordRPC.h"

static int gPassed = 0;
static int gFailed = 0;

#define BM_ASSERT(cond, msg) do { \
    if (cond) { \
        gPassed++; \
    } else { \
        gFailed++; \
        fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); \
    } \
} while (0)

static void testModelsAndSanitization(void) {
    BM_ASSERT([BMFormatTime(0) isEqualToString:@"0:00"], "format 0s");
    BM_ASSERT([BMFormatTime(185) isEqualToString:@"3:05"], "format 185s");
    BM_ASSERT([BMFormatTime(-5) isEqualToString:@"0:00"], "format negative");

    NSString *san = BMSanitizeFilename(@"AC/DC: Back * In \"Black\"?.mp3");
    BM_ASSERT([san rangeOfString:@"/"].location == NSNotFound, "no slash in sanitized filename");
    BM_ASSERT([san rangeOfString:@":"].location == NSNotFound, "no colon in sanitized filename");
    BM_ASSERT([san rangeOfString:@"?"].location == NSNotFound, "no question mark");
}

static void testLibraryAndPlaylistsPersistence(void) {
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    BMLibraryManager *mgr = [[BMLibraryManager alloc] initWithStorageDirectory:tmpDir];

    BM_ASSERT([BMLibraryManager isSupportedAudioExtension:@"mp3"], "mp3 supported");
    BM_ASSERT([BMLibraryManager isSupportedAudioExtension:@"FLAC"], "FLAC supported");
    BM_ASSERT([BMLibraryManager isSupportedAudioExtension:@"m4a"], "m4a supported");
    BM_ASSERT(![BMLibraryManager isSupportedAudioExtension:@"exe"], "exe not supported");

    BMPlaylist *pl = [mgr createPlaylistWithName:@"Roadtrip"];
    BM_ASSERT(mgr.playlists.count == 1, "playlist created");
    BM_ASSERT([pl.name isEqualToString:@"Roadtrip"], "playlist name matches");

    BMServerConfig *srv = [[BMServerConfig alloc] init];
    srv.serverId = @"srv-1";
    srv.name = @"Casa Funnel";
    srv.type = BMServerTypeFunnel;
    srv.url = @"https://casa.tail1234.ts.net";
    srv.secret = @"token123";
    [mgr saveServer:srv];
    BM_ASSERT(mgr.servers.count == 1, "server saved");

    // Reload from disk
    BMLibraryManager *mgr2 = [[BMLibraryManager alloc] initWithStorageDirectory:tmpDir];
    BM_ASSERT(mgr2.playlists.count == 1, "playlist persisted");
    BM_ASSERT(mgr2.servers.count == 1, "server persisted");
    BM_ASSERT([mgr2.servers.firstObject.url isEqualToString:@"https://casa.tail1234.ts.net"], "server url persisted");

    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
}

static void testEqualizerAndSpectrumFFT(void) {
    NSArray<NSNumber *> *freqs = [BMAudioEngine eqFrequencies];
    BM_ASSERT(freqs.count == BM_EQ_BAND_COUNT, "10 EQ bands");
    BM_ASSERT([freqs.firstObject floatValue] == 32.0f, "first EQ band 32Hz");
    BM_ASSERT([freqs.lastObject floatValue] == 16000.0f, "last EQ band 16kHz");

    NSDictionary *presets = [BMAudioEngine eqPresets];
    BM_ASSERT(presets[@"Bass Boost"] != nil, "Bass Boost preset exists");
    BM_ASSERT([presets[@"Plano"] count] == BM_EQ_BAND_COUNT, "Plano has 10 bands");

    // Silence -> all zeros
    float zeros[1024];
    memset(zeros, 0, sizeof(zeros));
    NSArray<NSNumber *> *silentBands = [BMAudioEngine computeSpectrumBandsFromSamples:zeros count:1024 sampleRate:44100.0];
    BM_ASSERT(silentBands.count == BM_SPECTRUM_BANDS, "24 spectrum bands");
    float maxSilent = 0.0f;
    for (NSNumber *n in silentBands) {
        if (n.floatValue > maxSilent) maxSilent = n.floatValue;
    }
    BM_ASSERT(maxSilent < 0.05f, "silent input produces near-zero spectrum");

    // 440 Hz sine wave -> strong non-zero peak
    float sine[1024];
    for (int i = 0; i < 1024; i++) {
        sine[i] = 0.8f * sinf(2.0f * (float)M_PI * 440.0f * (float)i / 44100.0f);
    }
    NSArray<NSNumber *> *sineBands = [BMAudioEngine computeSpectrumBandsFromSamples:sine count:1024 sampleRate:44100.0];
    float maxPeak = 0.0f;
    for (NSNumber *n in sineBands) {
        if (n.floatValue > maxPeak) maxPeak = n.floatValue;
    }
    BM_ASSERT(maxPeak > 0.4f, "440Hz sine produces strong FFT peak");

    // Real WAV playback smoke test (generates 0.5s 440Hz PCM WAV and tests load/play/seek/stop)
    NSString *wavPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bm_test_tone.wav"];
    uint32_t sampleRate = 44100;
    uint16_t channels = 2;
    uint16_t bitsPerSample = 16;
    uint32_t numFrames = sampleRate / 2;
    uint32_t dataBytes = numFrames * channels * (bitsPerSample / 8);
    uint32_t riffSize = 36 + dataBytes;
    uint32_t byteRate = sampleRate * channels * (bitsPerSample / 8);
    uint16_t blockAlign = channels * (bitsPerSample / 8);
    uint16_t audioFormat = 1;
    uint32_t fmtSize = 16;

    NSMutableData *wav = [NSMutableData dataWithCapacity:44 + dataBytes];
    [wav appendBytes:"RIFF" length:4];
    [wav appendBytes:&riffSize length:4];
    [wav appendBytes:"WAVEfmt " length:8];
    [wav appendBytes:&fmtSize length:4];
    [wav appendBytes:&audioFormat length:2];
    [wav appendBytes:&channels length:2];
    [wav appendBytes:&sampleRate length:4];
    [wav appendBytes:&byteRate length:4];
    [wav appendBytes:&blockAlign length:2];
    [wav appendBytes:&bitsPerSample length:2];
    [wav appendBytes:"data" length:4];
    [wav appendBytes:&dataBytes length:4];
    for (uint32_t i = 0; i < numFrames; i++) {
        int16_t s = (int16_t)(8000.0f * sinf(2.0f * (float)M_PI * 440.0f * (float)i / (float)sampleRate));
        [wav appendBytes:&s length:2];
        [wav appendBytes:&s length:2];
    }
    [wav writeToFile:wavPath atomically:YES];

    BMSong *testSong = [[BMSong alloc] init];
    testSong.songId = @"wav-test-1";
    testSong.title = @"Test Tone";
    testSong.artist = @"Boumusic";
    testSong.filePath = wavPath;

    BMAudioEngine *eng = [BMAudioEngine sharedEngine];
    [eng playSong:testSong];
    BM_ASSERT(eng.currentSong != nil && eng.duration >= 0.45, "BMAudioEngine loaded real WAV and parsed duration");
    [eng seekToTime:0.2];
    BM_ASSERT(eng.currentTime >= 0.15, "BMAudioEngine seek updated currentTime");
    [eng stop];
    BM_ASSERT(!eng.isPlaying, "BMAudioEngine stopped cleanly");
    [[NSFileManager defaultManager] removeItemAtPath:wavPath error:nil];
}

static void testDownloaderHelpers(void) {
    BM_ASSERT([BMDownloader isSpotifyTrackURL:@"https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT?si=abc"], "detect spotify track url");
    BM_ASSERT(![BMDownloader isSpotifyTrackURL:@"https://youtu.be/dQw4w9WgXcQ"], "non-spotify url");

    BM_ASSERT([[BMDownloader extractYouTubeVideoId:@"https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=123"] isEqualToString:@"dQw4w9WgXcQ"], "extract watch?v=");
    BM_ASSERT([[BMDownloader extractYouTubeVideoId:@"https://youtu.be/dQw4w9WgXcQ?t=42"] isEqualToString:@"dQw4w9WgXcQ"], "extract youtu.be");
    BM_ASSERT([[BMDownloader extractYouTubeVideoId:@"https://www.youtube.com/shorts/dQw4w9WgXcQ"] isEqualToString:@"dQw4w9WgXcQ"], "extract shorts");

    BM_ASSERT([BMDownloader isTrackMatchReqArtist:@"Daft Punk" reqTitle:@"Get Lucky" candArtist:@"Daft Punk, Pharrell" candTitle:@"Get Lucky (Radio Edit)"], "fuzzy match true");
    BM_ASSERT(![BMDownloader isTrackMatchReqArtist:@"Daft Punk" reqTitle:@"Get Lucky" candArtist:@"Metallica" candTitle:@"Enter Sandman"], "fuzzy match false");

    // DES-ECB round trip check
    NSString *plain = @"https://example.com/audio_96.mp4";
    NSData *plainData = [plain dataUsingEncoding:NSUTF8StringEncoding];
    NSData *keyData = [@"38346591" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *enc = [NSMutableData dataWithLength:plainData.length + kCCBlockSizeDES];
    size_t encLen = 0;
    CCCryptorStatus st = CCCrypt(kCCEncrypt, kCCAlgorithmDES, kCCOptionECBMode | kCCOptionPKCS7Padding,
                                 keyData.bytes, kCCKeySizeDES, NULL, plainData.bytes, plainData.length,
                                 enc.mutableBytes, enc.length, &encLen);
    BM_ASSERT(st == kCCSuccess, "DES encrypt ok");
    enc.length = encLen;
    NSString *b64 = [enc base64EncodedStringWithOptions:0];
    NSString *dec = [BMDownloader decryptDESECBBase64:b64 key:@"38346591"];
    BM_ASSERT([dec isEqualToString:plain], "DES decrypt matches plaintext");
}

static void testServerParsersAndMD5(void) {
    NSString *md5 = [BMServerClient md5Hex:@"sesamec19b2d"];
    BM_ASSERT([md5 isEqualToString:@"26719a1196d2a940705a59634eb18eab"], "Subsonic MD5 matches RFC test vector");

    NSString *funnelJson = @"{\"dirs\":[{\"name\":\"Rock\",\"path\":\"Rock\"}],\"tracks\":[{\"name\":\"Song.mp3\",\"path\":\"Rock/Song.mp3\",\"size\":4096}]}";
    NSArray<BMRemoteItem *> *fItems = [BMServerClient parseFunnelListJSON:[funnelJson dataUsingEncoding:NSUTF8StringEncoding]
                                                                  baseURL:@"https://pc.ts.net"
                                                                    token:@"tok"];
    BM_ASSERT(fItems.count == 2, "funnel parsed 1 dir + 1 track");
    BM_ASSERT(fItems[0].isDirectory, "first item is dir");
    BM_ASSERT(!fItems[1].isDirectory && [fItems[1].downloadURL containsString:@"token=tok"], "track download URL has token");

    NSString *davXml = @"<?xml version=\"1.0\"?><d:multistatus xmlns:d=\"DAV:\">"
                        "<d:response><d:href>/music/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>"
                        "<d:response><d:href>/music/Jazz/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>"
                        "<d:response><d:href>/music/Track%20One.flac</d:href><d:propstat><d:prop><d:getcontentlength>9999</d:getcontentlength></d:prop></d:propstat></d:response>"
                        "</d:multistatus>";
    NSArray<BMRemoteItem *> *davItems = [BMServerClient parseWebDAVXML:[davXml dataUsingEncoding:NSUTF8StringEncoding]
                                                               baseURL:@"https://nas.local/music"
                                                           currentPath:@""];
    BM_ASSERT(davItems.count == 2, "webdav parsed 1 subdir + 1 flac");
    BM_ASSERT(davItems[0].isDirectory && [davItems[0].name isEqualToString:@"Jazz"], "webdav subdir name");
    BM_ASSERT(!davItems[1].isDirectory && [davItems[1].name isEqualToString:@"Track One.flac"], "webdav decoded flac name");

    // FTP PASV + MLSD / Unix LIST / Windows DOS LIST parsers
    NSString *pasvHost = nil;
    int pasvPort = 0;
    BOOL pasvOk = [BMServerClient parseFTPPasvResponse:@"227 Entering Passive Mode (192,168,1,42,195,80)." outHost:&pasvHost outPort:&pasvPort];
    BM_ASSERT(pasvOk && [pasvHost isEqualToString:@"192.168.1.42"] && pasvPort == (195 * 256 + 80), "FTP PASV parsed host and port");

    NSString *mlsd = @"type=dir;modify=20261220; Rock 90s\r\ntype=file;size=5242880; Track 01.mp3\r\ntype=file;size=100; readme.txt\r\n";
    NSArray<BMRemoteItem *> *mlsdItems = [BMServerClient parseFTPListOutput:mlsd currentPath:@"Musica"];
    BM_ASSERT(mlsdItems.count == 2, "FTP MLSD parsed 1 dir + 1 mp3 (filtered txt)");
    BM_ASSERT(mlsdItems[0].isDirectory && [mlsdItems[0].name isEqualToString:@"Rock 90s"], "FTP MLSD dir with space");
    BM_ASSERT(!mlsdItems[1].isDirectory && [mlsdItems[1].relativePath isEqualToString:@"Musica/Track 01.mp3"] && mlsdItems[1].fileSize == 5242880, "FTP MLSD track path & size");

    NSString *unixList = @"drwxr-xr-x 2 bou staff 4096 Dec 20 12:00 Pop\r\n-rw-r--r-- 1 bou staff 3145728 Dec 20 12:01 Song Name.flac\r\n";
    NSArray<BMRemoteItem *> *unixItems = [BMServerClient parseFTPListOutput:unixList currentPath:@""];
    BM_ASSERT(unixItems.count == 2 && unixItems[0].isDirectory && [unixItems[1].name isEqualToString:@"Song Name.flac"], "FTP Unix LIST parsed");

    NSString *winList = @"12-20-26 10:00AM <DIR> Electronica\r\n12-20-26 10:01AM 4194304 Mix Final.m4a\r\n";
    NSArray<BMRemoteItem *> *winItems = [BMServerClient parseFTPListOutput:winList currentPath:@""];
    BM_ASSERT(winItems.count == 2 && winItems[0].isDirectory && [winItems[1].name isEqualToString:@"Mix Final.m4a"], "FTP Windows LIST parsed");
}

static void testDiscordRPCFrameCodec(void) {
    NSDictionary *payload = @{@"v": @1, @"client_id": BMDiscordDefaultClientID};
    NSData *frame = [BMDiscordRPC encodeFrameWithOpcode:0 jsonObject:payload];
    BM_ASSERT(frame.length > 8, "discord frame encoded");
    uint32_t op = 99;
    NSDictionary *decoded = nil;
    BOOL ok = [BMDiscordRPC decodeFrameData:frame opcode:&op jsonObject:&decoded];
    BM_ASSERT(ok && op == 0, "discord frame decoded opcode 0");
    BM_ASSERT([decoded[@"client_id"] isEqualToString:@"1580709355861442592"], "discord default Boumusic App ID matches");
}

int main(int argc, const char * argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        testModelsAndSanitization();
        testLibraryAndPlaylistsPersistence();
        testEqualizerAndSpectrumFFT();
        testDownloaderHelpers();
        testServerParsersAndMD5();
        testDiscordRPCFrameCodec();

        printf("=== Boumusic macOS Unit Tests: %d passed, %d failed ===\n", gPassed, gFailed);
        return (gFailed == 0) ? 0 : 1;
    }
}
