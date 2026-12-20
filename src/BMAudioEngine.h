#import <Foundation/Foundation.h>
#import "BMModels.h"

extern NSString * const BMAudioEngineStateChangedNotification;
extern NSString * const BMAudioEngineProgressNotification;
extern NSString * const BMAudioEngineSpectrumNotification;
extern NSString * const BMAudioEngineSongChangedNotification;

#define BM_EQ_BAND_COUNT 10
#define BM_SPECTRUM_BANDS 24

@interface BMAudioEngine : NSObject

@property (nonatomic, strong, readonly) BMSong *currentSong;
@property (nonatomic, strong, readonly) NSArray<BMSong *> *queue;
@property (nonatomic, assign, readonly) NSInteger currentIndex;
@property (nonatomic, assign, readonly) BOOL isPlaying;
@property (nonatomic, assign, readonly) NSTimeInterval currentTime;
@property (nonatomic, assign, readonly) NSTimeInterval duration;
@property (nonatomic, assign) float volume; // 0.0 to 1.0
@property (nonatomic, assign) BOOL shuffleEnabled;
@property (nonatomic, assign) BMRepeatMode repeatMode;
@property (nonatomic, assign) BOOL eqEnabled;
@property (nonatomic, copy, readonly) NSString *currentEqPreset;
@property (nonatomic, assign, readonly) NSTimeInterval sleepTimerRemaining;

+ (instancetype)sharedEngine;

// Playback & Queue
- (void)playQueue:(NSArray<BMSong *> *)songs startingAtIndex:(NSInteger)index;
- (void)playSong:(BMSong *)song;
- (void)appendToQueue:(BMSong *)song;
- (void)playNextInQueue:(BMSong *)song;
- (void)removeFromQueueAtIndex:(NSInteger)index;
- (void)togglePlayPause;
- (void)pause;
- (void)resume;
- (void)stop;
- (void)nextTrack;
- (void)previousTrack;
- (void)seekToTime:(NSTimeInterval)seconds;

// 10-Band Equalizer
+ (NSArray<NSNumber *> *)eqFrequencies;
+ (NSDictionary<NSString *, NSArray<NSNumber *> *> *)eqPresets;
- (float)gainForBand:(NSInteger)bandIndex;
- (void)setGain:(float)gainDb forBand:(NSInteger)bandIndex;
- (void)applyEqPreset:(NSString *)presetName;

// Sleep Timer
- (void)setSleepTimerMinutes:(NSInteger)minutes; // 0 = cancel

// Spectrum Data (24 floats in 0.0..1.0)
- (NSArray<NSNumber *> *)latestSpectrumBands;

// Pure helper exposed for unit testing
+ (NSArray<NSNumber *> *)computeSpectrumBandsFromSamples:(const float *)samples
                                                   count:(NSUInteger)count
                                              sampleRate:(double)sampleRate;

@end
