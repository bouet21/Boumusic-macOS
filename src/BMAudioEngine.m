#import "BMAudioEngine.h"
#import <AVFoundation/AVFoundation.h>
#import <Accelerate/Accelerate.h>
#import <MediaPlayer/MediaPlayer.h>
#import <AppKit/AppKit.h>

NSString * const BMAudioEngineStateChangedNotification = @"BMAudioEngineStateChangedNotification";
NSString * const BMAudioEngineProgressNotification     = @"BMAudioEngineProgressNotification";
NSString * const BMAudioEngineSpectrumNotification     = @"BMAudioEngineSpectrumNotification";
NSString * const BMAudioEngineSongChangedNotification  = @"BMAudioEngineSongChangedNotification";

static const float kEQFrequencies[BM_EQ_BAND_COUNT] = {
    32.0f, 64.0f, 125.0f, 250.0f, 500.0f, 1000.0f, 2000.0f, 4000.0f, 8000.0f, 16000.0f
};

@interface BMAudioEngine () <AVAudioPlayerDelegate> {
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_playerNode;
    AVAudioUnitEQ *_eqUnit;
    AVAudioFile *_currentAudioFile;
    AVAudioFramePosition _seekFrameOffset;
    AVAudioFramePosition _totalFrames;
    double _fileSampleRate;
    uint64_t _scheduleGeneration;

    AVAudioPlayer *_fallbackPlayer;
    BOOL _usingFallback;

    float _eqGains[BM_EQ_BAND_COUNT];
    float _smoothedSpectrum[BM_SPECTRUM_BANDS];
    dispatch_queue_t _spectrumQueue;
    NSTimer *_progressTimer;
    NSDate *_sleepTimerEndDate;
    BOOL _tapInstalled;
}
@property (nonatomic, strong, readwrite) BMSong *currentSong;
@property (nonatomic, strong) NSMutableArray<BMSong *> *mutableQueue;
@property (nonatomic, assign, readwrite) NSInteger currentIndex;
@property (nonatomic, assign, readwrite) BOOL isPlaying;
@property (nonatomic, assign, readwrite) NSTimeInterval currentTime;
@property (nonatomic, assign, readwrite) NSTimeInterval duration;
@property (nonatomic, copy, readwrite) NSString *currentEqPreset;
@property (nonatomic, assign, readwrite) NSTimeInterval sleepTimerRemaining;
@end

@implementation BMAudioEngine

+ (instancetype)sharedEngine {
    static BMAudioEngine *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[BMAudioEngine alloc] init];
    });
    return instance;
}

+ (NSArray<NSNumber *> *)eqFrequencies {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:BM_EQ_BAND_COUNT];
    for (int i = 0; i < BM_EQ_BAND_COUNT; i++) {
        [arr addObject:@(kEQFrequencies[i])];
    }
    return arr;
}

+ (NSDictionary<NSString *, NSArray<NSNumber *> *> *)eqPresets {
    return @{
        @"Plano":       @[@0, @0, @0, @0, @0, @0, @0, @0, @0, @0],
        @"Bass Boost":  @[@7, @6, @4.5, @2, @0, @0, @0.5, @1.5, @2, @1.5],
        @"Electrónica": @[@5.5, @4.5, @2, @0, @-1.5, @1.5, @3, @4.5, @5, @4],
        @"Rock":        @[@4.5, @3, @1.5, @-1, @-1.5, @0.5, @2.5, @4, @4.5, @4],
        @"Pop":         @[@-1, @1.5, @3.5, @4, @2.5, @0, @-1, @1.5, @2.5, @3],
        @"Vocal":       @[@-2, @-1.5, @0, @2.5, @4.5, @4.5, @3, @1.5, @0, @-1],
        @"Acústico":    @[@3, @2.5, @1, @0.5, @1.5, @2, @2.5, @3, @2, @1.5]
    };
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _mutableQueue = [NSMutableArray array];
        _currentIndex = -1;
        _volume = 0.85f;
        _eqEnabled = YES;
        _currentEqPreset = @"Plano";
        _spectrumQueue = dispatch_queue_create("com.boumusic.macos.spectrum", DISPATCH_QUEUE_SERIAL);
        memset(_eqGains, 0, sizeof(_eqGains));
        memset(_smoothedSpectrum, 0, sizeof(_smoothedSpectrum));

        [self loadSavedSettings];
        [self setupAudioGraph];
        [self setupRemoteCommands];
        [self startProgressTimer];
    }
    return self;
}

- (void)dealloc {
    [_progressTimer invalidate];
    if (_tapInstalled && _eqUnit) {
        [_eqUnit removeTapOnBus:0];
    }
    [_engine stop];
}

- (void)loadSavedSettings {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:@"BMVolume"]) {
        _volume = [ud floatForKey:@"BMVolume"];
    }
    if ([ud objectForKey:@"BMEQEnabled"]) {
        _eqEnabled = [ud boolForKey:@"BMEQEnabled"];
    }
    NSString *preset = [ud stringForKey:@"BMEQPreset"];
    if (preset.length > 0) {
        _currentEqPreset = preset;
    }
    NSArray *savedGains = [ud arrayForKey:@"BMEQGains"];
    if (savedGains.count == BM_EQ_BAND_COUNT) {
        for (int i = 0; i < BM_EQ_BAND_COUNT; i++) {
            float g = [savedGains[i] floatValue];
            if (g < -12.0f) g = -12.0f;
            if (g > 12.0f) g = 12.0f;
            _eqGains[i] = g;
        }
    }
}

- (void)saveEqSettings {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:_eqEnabled forKey:@"BMEQEnabled"];
    [ud setObject:_currentEqPreset ?: @"Personalizado" forKey:@"BMEQPreset"];
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:BM_EQ_BAND_COUNT];
    for (int i = 0; i < BM_EQ_BAND_COUNT; i++) {
        [arr addObject:@(_eqGains[i])];
    }
    [ud setObject:arr forKey:@"BMEQGains"];
    [ud synchronize];
}

- (void)applyEqParametersToUnit {
    if (!_eqUnit) return;
    for (NSUInteger i = 0; i < BM_EQ_BAND_COUNT; i++) {
        AVAudioUnitEQFilterParameters *band = _eqUnit.bands[i];
        band.filterType = AVAudioUnitEQFilterTypeParametric;
        band.frequency = kEQFrequencies[i];
        band.bandwidth = 1.0f;
        band.gain = _eqEnabled ? _eqGains[i] : 0.0f;
        band.bypass = !_eqEnabled;
    }
}

- (void)setupAudioGraph {
    @try {
        _engine = [[AVAudioEngine alloc] init];
        _playerNode = [[AVAudioPlayerNode alloc] init];
        _eqUnit = [[AVAudioUnitEQ alloc] initWithNumberOfBands:BM_EQ_BAND_COUNT];

        [self applyEqParametersToUnit];

        [_engine attachNode:_playerNode];
        [_engine attachNode:_eqUnit];

        AVAudioMixerNode *mixer = _engine.mainMixerNode;
        mixer.outputVolume = _volume;

        [_engine connect:_playerNode to:_eqUnit format:nil];
        [_engine connect:_eqUnit to:mixer format:nil];
    } @catch (NSException *ex) {
        fprintf(stderr, "[Boumusic] Aviso inicializando AVAudioEngine: %s - %s\n", ex.name.UTF8String, ex.reason.UTF8String);
    }
}

- (void)removeSpectrumTap {
    if (_tapInstalled && _eqUnit) {
        @try {
            [_eqUnit removeTapOnBus:0];
        } @catch (NSException *ex) {
            (void)ex;
        }
        _tapInstalled = NO;
    }
}

- (void)installSpectrumTapWithFormat:(AVAudioFormat *)format {
    [self removeSpectrumTap];
    if (!_eqUnit) return;
    @try {
        __weak typeof(self) weakSelf = self;
        // Tap BEFORE mainMixerNode.outputVolume so the visualizer stays responsive at any volume!
        [_eqUnit installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
            (void)when;
            BMAudioEngine *strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.isPlaying) return;
            if (!buffer || buffer.frameLength == 0 || !buffer.floatChannelData) return;

            NSUInteger frameCount = buffer.frameLength;
            NSUInteger channels = buffer.format.channelCount;
            double sampleRate = buffer.format.sampleRate;
            if (sampleRate <= 0) sampleRate = 44100.0;

            float mono[1024];
            NSUInteger n = frameCount < 1024 ? frameCount : 1024;
            float *ch0 = buffer.floatChannelData[0];
            float *ch1 = (channels > 1) ? buffer.floatChannelData[1] : NULL;
            for (NSUInteger i = 0; i < n; i++) {
                mono[i] = ch1 ? 0.5f * (ch0[i] + ch1[i]) : ch0[i];
            }

            NSArray<NSNumber *> *bands = [BMAudioEngine computeSpectrumBandsFromSamples:mono count:n sampleRate:sampleRate];
            dispatch_async(strongSelf->_spectrumQueue, ^{
                NSMutableArray<NSNumber *> *smoothed = [NSMutableArray arrayWithCapacity:BM_SPECTRUM_BANDS];
                for (int i = 0; i < BM_SPECTRUM_BANDS; i++) {
                    float target = (i < (int)bands.count) ? [bands[i] floatValue] : 0.0f;
                    float prev = strongSelf->_smoothedSpectrum[i];
                    float alpha = (target > prev) ? 0.58f : 0.24f;
                    float val = prev + alpha * (target - prev);
                    if (val < 0.005f) val = 0.0f;
                    strongSelf->_smoothedSpectrum[i] = val;
                    [smoothed addObject:@(val)];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineSpectrumNotification
                                                                        object:strongSelf
                                                                      userInfo:@{@"bands": smoothed}];
                });
            });
        }];
        _tapInstalled = YES;
    } @catch (NSException *ex) {
        fprintf(stderr, "[Boumusic] Aviso instalando tap FFT: %s - %s\n", ex.name.UTF8String, ex.reason.UTF8String);
    }
}

+ (NSArray<NSNumber *> *)computeSpectrumBandsFromSamples:(const float *)samples
                                                   count:(NSUInteger)count
                                              sampleRate:(double)sampleRate {
    NSMutableArray<NSNumber *> *result = [NSMutableArray arrayWithCapacity:BM_SPECTRUM_BANDS];
    if (!samples || count < 64) {
        for (int i = 0; i < BM_SPECTRUM_BANDS; i++) [result addObject:@0.0f];
        return result;
    }

    const vDSP_Length log2n = 10; // 1024-point FFT
    const NSUInteger fftSize = 1 << log2n;
    const NSUInteger halfSize = fftSize / 2;

    float windowed[1024];
    memset(windowed, 0, sizeof(windowed));
    NSUInteger copyCount = count < fftSize ? count : fftSize;

    // Hann window
    for (NSUInteger i = 0; i < copyCount; i++) {
        float w = 0.5f * (1.0f - cosf(2.0f * (float)M_PI * (float)i / (float)(copyCount - 1)));
        windowed[i] = samples[i] * w;
    }

    float realp[512];
    float imagp[512];
    DSPSplitComplex splitComplex = { realp, imagp };

    FFTSetup setup = vDSP_create_fftsetup(log2n, kFFTRadix2);
    if (!setup) {
        for (int i = 0; i < BM_SPECTRUM_BANDS; i++) [result addObject:@0.0f];
        return result;
    }

    vDSP_ctoz((const DSPComplex *)windowed, 2, &splitComplex, 1, halfSize);
    vDSP_fft_zrip(setup, &splitComplex, 1, log2n, kFFTDirection_Forward);

    float mags[512];
    vDSP_zvmags(&splitComplex, 1, mags, 1, halfSize);
    vDSP_destroy_fftsetup(setup);

    // Logarithmic frequency bands from 55 Hz to 13,500 Hz
    double minFreq = 55.0;
    double maxFreq = fmin(13500.0, sampleRate * 0.48);
    if (maxFreq <= minFreq) maxFreq = 10000.0;
    double binWidth = sampleRate / (double)fftSize;

    for (int b = 0; b < BM_SPECTRUM_BANDS; b++) {
        double f0 = minFreq * pow(maxFreq / minFreq, (double)b / (double)BM_SPECTRUM_BANDS);
        double f1 = minFreq * pow(maxFreq / minFreq, (double)(b + 1) / (double)BM_SPECTRUM_BANDS);
        NSInteger k0 = (NSInteger)floor(f0 / binWidth);
        NSInteger k1 = (NSInteger)ceil(f1 / binWidth);
        if (k0 < 1) k0 = 1;
        if (k1 >= (NSInteger)halfSize) k1 = (NSInteger)halfSize - 1;
        if (k1 < k0) k1 = k0;

        float peak = 0.0f;
        for (NSInteger k = k0; k <= k1; k++) {
            float m = sqrtf(mags[k]) / (float)fftSize;
            if (m > peak) peak = m;
        }

        // Perceptual tilt + dB scaling (-55 dB .. -4 dB -> 0..1)
        float tilt = 1.0f + ((float)b / (float)BM_SPECTRUM_BANDS) * 1.4f;
        float db = 20.0f * log10f(peak * tilt + 1e-6f);
        float norm = (db + 54.0f) / 48.0f;
        if (norm < 0.0f) norm = 0.0f;
        if (norm > 1.0f) norm = 1.0f;
        [result addObject:@(norm)];
    }

    return result;
}

- (void)setupRemoteCommands {
    @try {
        Class centerClass = NSClassFromString(@"MPRemoteCommandCenter");
        if (!centerClass) return;
        MPRemoteCommandCenter *center = [centerClass sharedCommandCenter];
        __weak typeof(self) weakSelf = self;

        [center.playCommand setEnabled:YES];
        [center.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
            (void)event;
            [weakSelf resume];
            return MPRemoteCommandHandlerStatusSuccess;
        }];

        [center.pauseCommand setEnabled:YES];
        [center.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
            (void)event;
            [weakSelf pause];
            return MPRemoteCommandHandlerStatusSuccess;
        }];

        [center.togglePlayPauseCommand setEnabled:YES];
        [center.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
            (void)event;
            [weakSelf togglePlayPause];
            return MPRemoteCommandHandlerStatusSuccess;
        }];

        [center.nextTrackCommand setEnabled:YES];
        [center.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
            (void)event;
            [weakSelf nextTrack];
            return MPRemoteCommandHandlerStatusSuccess;
        }];

        [center.previousTrackCommand setEnabled:YES];
        [center.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
            (void)event;
            [weakSelf previousTrack];
            return MPRemoteCommandHandlerStatusSuccess;
        }];
    } @catch (NSException *ex) {
        fprintf(stderr, "[Boumusic] Aviso MediaPlayer remote: %s\n", ex.reason.UTF8String);
    }
}

- (void)updateNowPlayingInfo {
    @try {
        Class infoClass = NSClassFromString(@"MPNowPlayingInfoCenter");
        if (!infoClass) return;
        MPNowPlayingInfoCenter *center = [MPNowPlayingInfoCenter defaultCenter];
        if (!self.currentSong) {
            center.nowPlayingInfo = nil;
            return;
        }
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        if (&MPMediaItemPropertyTitle != NULL) {
            info[MPMediaItemPropertyTitle] = self.currentSong.title ?: @"Boumusic";
        }
        if (&MPMediaItemPropertyArtist != NULL) {
            info[MPMediaItemPropertyArtist] = self.currentSong.artist ?: @"Artista desconocido";
        }
        if (self.currentSong.album.length > 0 && &MPMediaItemPropertyAlbumTitle != NULL) {
            info[MPMediaItemPropertyAlbumTitle] = self.currentSong.album;
        }
        if (&MPMediaItemPropertyPlaybackDuration != NULL) {
            info[MPMediaItemPropertyPlaybackDuration] = @(self.duration);
        }
        if (&MPNowPlayingInfoPropertyElapsedPlaybackTime != NULL) {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(self.currentTime);
        }
        if (&MPNowPlayingInfoPropertyPlaybackRate != NULL) {
            info[MPNowPlayingInfoPropertyPlaybackRate] = @(self.isPlaying ? 1.0 : 0.0);
        }
        center.nowPlayingInfo = info;
        if ([center respondsToSelector:@selector(setPlaybackState:)]) {
            if (@available(macOS 10.12.2, *)) {
                center.playbackState = self.isPlaying ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused;
            }
        }
    } @catch (NSException *ex) {
        fprintf(stderr, "[Boumusic] Aviso NowPlaying: %s\n", ex.reason.UTF8String);
    }
}

- (void)startProgressTimer {
    _progressTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                      target:self
                                                    selector:@selector(onProgressTick)
                                                    userInfo:nil
                                                     repeats:YES];
}

- (void)onProgressTick {
    // Check sleep timer
    if (_sleepTimerEndDate) {
        NSTimeInterval rem = [_sleepTimerEndDate timeIntervalSinceNow];
        if (rem <= 0) {
            _sleepTimerEndDate = nil;
            self.sleepTimerRemaining = 0;
            [self pause];
        } else {
            self.sleepTimerRemaining = rem;
        }
    }

    if (!self.isPlaying) return;

    if (_usingFallback && _fallbackPlayer) {
        self.currentTime = _fallbackPlayer.currentTime;
        [_fallbackPlayer updateMeters];
        float avgDb = [_fallbackPlayer averagePowerForChannel:0];
        float norm = (avgDb + 50.0f) / 45.0f;
        if (norm < 0.0f) norm = 0.0f;
        if (norm > 1.0f) norm = 1.0f;
        NSMutableArray<NSNumber *> *bands = [NSMutableArray arrayWithCapacity:BM_SPECTRUM_BANDS];
        for (int i = 0; i < BM_SPECTRUM_BANDS; i++) {
            float shape = 0.45f + 0.55f * sinf((float)i * 0.35f + (float)self.currentTime * 6.0f);
            float v = norm * shape;
            if (v < 0.0f) v = 0.0f;
            if (v > 1.0f) v = 1.0f;
            [bands addObject:@(v)];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineSpectrumNotification
                                                            object:self
                                                          userInfo:@{@"bands": bands}];
        [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineProgressNotification object:self];
        return;
    }

    if (!_playerNode || _fileSampleRate <= 0) return;

    AVAudioTime *nodeTime = _playerNode.lastRenderTime;
    if (nodeTime && nodeTime.isSampleTimeValid) {
        AVAudioTime *playerTime = [_playerNode playerTimeForNodeTime:nodeTime];
        if (playerTime && playerTime.isSampleTimeValid) {
            AVAudioFramePosition currentFrame = _seekFrameOffset + playerTime.sampleTime;
            if (currentFrame < 0) currentFrame = 0;
            if (_totalFrames > 0 && currentFrame > _totalFrames) currentFrame = _totalFrames;
            self.currentTime = (double)currentFrame / _fileSampleRate;
            [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineProgressNotification object:self];
        }
    }
}

#pragma mark - Queue & Playback

- (NSArray<BMSong *> *)queue {
    return [_mutableQueue copy];
}

- (void)playQueue:(NSArray<BMSong *> *)songs startingAtIndex:(NSInteger)index {
    if (songs.count == 0) return;
    [_mutableQueue removeAllObjects];
    [_mutableQueue addObjectsFromArray:songs];
    if (index < 0 || index >= (NSInteger)_mutableQueue.count) index = 0;
    self.currentIndex = index;
    [self loadAndPlaySong:_mutableQueue[index]];
}

- (void)playSong:(BMSong *)song {
    if (!song) return;
    [self playQueue:@[song] startingAtIndex:0];
}

- (void)appendToQueue:(BMSong *)song {
    if (!song) return;
    [_mutableQueue addObject:song];
    if (!self.currentSong) {
        self.currentIndex = 0;
        [self loadAndPlaySong:song];
    } else {
        [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
    }
}

- (void)playNextInQueue:(BMSong *)song {
    if (!song) return;
    if (_mutableQueue.count == 0) {
        [self playSong:song];
        return;
    }
    NSInteger insertIdx = self.currentIndex + 1;
    if (insertIdx < 0 || insertIdx > (NSInteger)_mutableQueue.count) {
        insertIdx = _mutableQueue.count;
    }
    [_mutableQueue insertObject:song atIndex:insertIdx];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
}

- (void)removeFromQueueAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)_mutableQueue.count) return;
    BOOL removingCurrent = (index == self.currentIndex);
    [_mutableQueue removeObjectAtIndex:index];
    if (_mutableQueue.count == 0) {
        [self stop];
        self.currentIndex = -1;
        return;
    }
    if (index < self.currentIndex) {
        self.currentIndex -= 1;
    } else if (removingCurrent) {
        if (self.currentIndex >= (NSInteger)_mutableQueue.count) {
            self.currentIndex = 0;
        }
        [self loadAndPlaySong:_mutableQueue[self.currentIndex]];
        return;
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
}

- (BOOL)startFallbackPlayerForURL:(NSURL *)url song:(BMSong *)song {
    NSError *fbErr = nil;
    AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:&fbErr];
    if (!player || fbErr) {
        fprintf(stderr, "[Boumusic] AVAudioPlayer fallback fallo para %s: %s\n",
                song.filePath.UTF8String, fbErr.localizedDescription.UTF8String);
        return NO;
    }
    player.delegate = self;
    player.volume = _volume;
    player.meteringEnabled = YES;
    [player prepareToPlay];
    if (![player play]) {
        return NO;
    }
    _fallbackPlayer = player;
    _usingFallback = YES;
    self.currentSong = song;
    self.duration = player.duration > 0 ? player.duration : song.duration;
    self.currentTime = 0.0;
    self.isPlaying = YES;
    [self updateNowPlayingInfo];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineSongChangedNotification object:self];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
    return YES;
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    (void)player;
    if (flag && _usingFallback) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self handleTrackFinished];
        });
    }
}

- (void)loadAndPlaySong:(BMSong *)song {
    if (!song || song.filePath.length == 0) return;

    NSURL *url = [NSURL fileURLWithPath:song.filePath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:song.filePath]) {
        fprintf(stderr, "[Boumusic] Archivo no encontrado: %s\n", song.filePath.UTF8String);
        return;
    }

    // Stop any previous playback cleanly
    _scheduleGeneration++;
    if (_fallbackPlayer) {
        [_fallbackPlayer stop];
        _fallbackPlayer.delegate = nil;
        _fallbackPlayer = nil;
    }
    _usingFallback = NO;

    BOOL engineSuccess = NO;
    @try {
        NSError *err = nil;
        AVAudioFile *audioFile = [[AVAudioFile alloc] initForReading:url error:&err];
        if (audioFile && !err && audioFile.length > 0 && _engine && _playerNode && _eqUnit) {
            [_playerNode stop];
            [self removeSpectrumTap];
            if (_engine.isRunning) {
                [_engine stop];
            }

            _currentAudioFile = audioFile;
            _totalFrames = audioFile.length;
            _fileSampleRate = audioFile.processingFormat.sampleRate > 0 ? audioFile.processingFormat.sampleRate : 44100.0;
            _seekFrameOffset = 0;

            AVAudioFormat *fmt = audioFile.processingFormat;
            [_engine disconnectNodeOutput:_playerNode];
            [_engine disconnectNodeOutput:_eqUnit];
            [_engine connect:_playerNode to:_eqUnit format:fmt];
            [_engine connect:_eqUnit to:_engine.mainMixerNode format:fmt];
            _engine.mainMixerNode.outputVolume = _volume;
            [self applyEqParametersToUnit];

            NSError *startErr = nil;
            [_engine prepare];
            if ([_engine startAndReturnError:&startErr]) {
                [self installSpectrumTapWithFormat:fmt];

                self.currentSong = song;
                self.duration = (_totalFrames > 0) ? ((double)_totalFrames / _fileSampleRate) : song.duration;
                self.currentTime = 0.0;

                [self scheduleFromFrame:0];
                [_playerNode play];
                self.isPlaying = YES;
                engineSuccess = YES;

                [self updateNowPlayingInfo];
                [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineSongChangedNotification object:self];
                [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
            } else {
                fprintf(stderr, "[Boumusic] Error iniciando AVAudioEngine: %s\n", startErr.localizedDescription.UTF8String);
            }
        }
    } @catch (NSException *ex) {
        fprintf(stderr, "[Boumusic] Excepcion AVAudioEngine (usando fallback AVAudioPlayer): %s - %s\n",
                ex.name.UTF8String, ex.reason.UTF8String);
    }

    if (!engineSuccess) {
        [self removeSpectrumTap];
        if (_engine.isRunning) {
            [_engine stop];
        }
        [self startFallbackPlayerForURL:url song:song];
    }
}

- (void)scheduleFromFrame:(AVAudioFramePosition)startFrame {
    if (!_currentAudioFile || _totalFrames <= 0) return;
    if (startFrame < 0) startFrame = 0;
    if (startFrame >= _totalFrames) startFrame = _totalFrames - 1;

    AVAudioFrameCount remaining = (AVAudioFrameCount)(_totalFrames - startFrame);
    if (remaining == 0) return;

    _seekFrameOffset = startFrame;
    uint64_t gen = ++_scheduleGeneration;

    __weak typeof(self) weakSelf = self;
    [_playerNode scheduleSegment:_currentAudioFile
                   startingFrame:startFrame
                      frameCount:remaining
                          atTime:nil
               completionHandler:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            BMAudioEngine *strongSelf = weakSelf;
            if (!strongSelf) return;
            if (strongSelf->_scheduleGeneration != gen) return;
            if (!strongSelf.isPlaying) return;
            [strongSelf handleTrackFinished];
        });
    }];
}

- (void)handleTrackFinished {
    if (self.repeatMode == BMRepeatModeOne && self.currentSong) {
        [self seekToTime:0.0];
        return;
    }
    if (_mutableQueue.count == 0) {
        [self stop];
        return;
    }
    if (self.shuffleEnabled && _mutableQueue.count > 1) {
        NSInteger nextIdx = self.currentIndex;
        for (int tries = 0; tries < 8 && nextIdx == self.currentIndex; tries++) {
            nextIdx = (NSInteger)arc4random_uniform((uint32_t)_mutableQueue.count);
        }
        self.currentIndex = nextIdx;
        [self loadAndPlaySong:_mutableQueue[nextIdx]];
        return;
    }
    NSInteger nextIdx = self.currentIndex + 1;
    if (nextIdx >= (NSInteger)_mutableQueue.count) {
        if (self.repeatMode == BMRepeatModeAll) {
            nextIdx = 0;
        } else {
            self.isPlaying = NO;
            self.currentTime = self.duration;
            [self updateNowPlayingInfo];
            [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
            return;
        }
    }
    self.currentIndex = nextIdx;
    [self loadAndPlaySong:_mutableQueue[nextIdx]];
}

- (void)togglePlayPause {
    if (self.isPlaying) {
        [self pause];
    } else {
        [self resume];
    }
}

- (void)pause {
    if (!self.isPlaying) return;
    if (_usingFallback && _fallbackPlayer) {
        [_fallbackPlayer pause];
    } else {
        [_playerNode pause];
    }
    self.isPlaying = NO;
    [self updateNowPlayingInfo];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
}

- (void)resume {
    if (self.isPlaying) return;
    if (!self.currentSong) {
        if (_mutableQueue.count > 0) {
            self.currentIndex = 0;
            [self loadAndPlaySong:_mutableQueue[0]];
        }
        return;
    }
    if (_usingFallback && _fallbackPlayer) {
        [_fallbackPlayer play];
    } else {
        if (!_engine.isRunning) {
            [_engine startAndReturnError:nil];
        }
        [_playerNode play];
    }
    self.isPlaying = YES;
    [self updateNowPlayingInfo];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
}

- (void)stop {
    _scheduleGeneration++;
    if (_fallbackPlayer) {
        [_fallbackPlayer stop];
    }
    [_playerNode stop];
    self.isPlaying = NO;
    self.currentTime = 0;
    [self updateNowPlayingInfo];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
}

- (void)nextTrack {
    if (_mutableQueue.count == 0) return;
    NSInteger nextIdx = 0;
    if (self.shuffleEnabled && _mutableQueue.count > 1) {
        nextIdx = self.currentIndex;
        for (int tries = 0; tries < 8 && nextIdx == self.currentIndex; tries++) {
            nextIdx = (NSInteger)arc4random_uniform((uint32_t)_mutableQueue.count);
        }
    } else {
        nextIdx = (self.currentIndex + 1) % (NSInteger)_mutableQueue.count;
    }
    self.currentIndex = nextIdx;
    [self loadAndPlaySong:_mutableQueue[nextIdx]];
}

- (void)previousTrack {
    if (_mutableQueue.count == 0) return;
    if (self.currentTime > 3.5) {
        [self seekToTime:0.0];
        return;
    }
    NSInteger prevIdx = self.currentIndex - 1;
    if (prevIdx < 0) prevIdx = (NSInteger)_mutableQueue.count - 1;
    self.currentIndex = prevIdx;
    [self loadAndPlaySong:_mutableQueue[prevIdx]];
}

- (void)seekToTime:(NSTimeInterval)seconds {
    if (seconds < 0) seconds = 0;
    if (seconds > self.duration) seconds = self.duration;

    if (_usingFallback && _fallbackPlayer) {
        _fallbackPlayer.currentTime = seconds;
        self.currentTime = seconds;
        [self updateNowPlayingInfo];
        [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineProgressNotification object:self];
        return;
    }

    if (!_currentAudioFile || _fileSampleRate <= 0) return;

    BOOL wasPlaying = self.isPlaying;
    _scheduleGeneration++;
    [_playerNode stop];

    AVAudioFramePosition targetFrame = (AVAudioFramePosition)(seconds * _fileSampleRate);
    [self scheduleFromFrame:targetFrame];
    self.currentTime = seconds;

    if (wasPlaying) {
        if (!_engine.isRunning) {
            [_engine startAndReturnError:nil];
        }
        [_playerNode play];
    }
    [self updateNowPlayingInfo];
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineProgressNotification object:self];
}

#pragma mark - Volume & Equalizer

- (void)setVolume:(float)volume {
    if (volume < 0.0f) volume = 0.0f;
    if (volume > 1.0f) volume = 1.0f;
    _volume = volume;
    _engine.mainMixerNode.outputVolume = volume;
    if (_fallbackPlayer) _fallbackPlayer.volume = volume;
    [[NSUserDefaults standardUserDefaults] setFloat:volume forKey:@"BMVolume"];
}

- (void)setEqEnabled:(BOOL)eqEnabled {
    _eqEnabled = eqEnabled;
    for (NSUInteger i = 0; i < BM_EQ_BAND_COUNT; i++) {
        _eqUnit.bands[i].bypass = !eqEnabled;
        _eqUnit.bands[i].gain = eqEnabled ? _eqGains[i] : 0.0f;
    }
    [self saveEqSettings];
}

- (float)gainForBand:(NSInteger)bandIndex {
    if (bandIndex < 0 || bandIndex >= BM_EQ_BAND_COUNT) return 0.0f;
    return _eqGains[bandIndex];
}

- (void)setGain:(float)gainDb forBand:(NSInteger)bandIndex {
    if (bandIndex < 0 || bandIndex >= BM_EQ_BAND_COUNT) return;
    if (gainDb < -12.0f) gainDb = -12.0f;
    if (gainDb > 12.0f) gainDb = 12.0f;
    _eqGains[bandIndex] = gainDb;
    _eqUnit.bands[bandIndex].gain = _eqEnabled ? gainDb : 0.0f;
    self.currentEqPreset = @"Personalizado";
    [self saveEqSettings];
}

- (void)applyEqPreset:(NSString *)presetName {
    NSDictionary *presets = [BMAudioEngine eqPresets];
    NSArray<NSNumber *> *gains = presets[presetName];
    if (!gains || gains.count != BM_EQ_BAND_COUNT) return;
    for (NSInteger i = 0; i < BM_EQ_BAND_COUNT; i++) {
        float g = [gains[i] floatValue];
        _eqGains[i] = g;
        _eqUnit.bands[i].gain = _eqEnabled ? g : 0.0f;
    }
    self.currentEqPreset = presetName;
    [self saveEqSettings];
}

#pragma mark - Sleep Timer & Spectrum

- (void)setSleepTimerMinutes:(NSInteger)minutes {
    if (minutes <= 0) {
        _sleepTimerEndDate = nil;
        self.sleepTimerRemaining = 0;
    } else {
        _sleepTimerEndDate = [NSDate dateWithTimeIntervalSinceNow:(NSTimeInterval)(minutes * 60)];
        self.sleepTimerRemaining = (NSTimeInterval)(minutes * 60);
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:BMAudioEngineStateChangedNotification object:self];
}

- (NSArray<NSNumber *> *)latestSpectrumBands {
    __block NSMutableArray *arr = [NSMutableArray arrayWithCapacity:BM_SPECTRUM_BANDS];
    dispatch_sync(_spectrumQueue, ^{
        for (int i = 0; i < BM_SPECTRUM_BANDS; i++) {
            [arr addObject:@(_smoothedSpectrum[i])];
        }
    });
    return arr;
}

@end
