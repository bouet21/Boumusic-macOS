#import <Foundation/Foundation.h>
#import "BMModels.h"

extern NSString * const BMDownloaderDidUpdateNotification;

@interface BMDownloader : NSObject

@property (nonatomic, strong, readonly) NSArray<BMDownloadItem *> *tasks;

+ (instancetype)sharedDownloader;

- (BMDownloadItem *)enqueueDownloadForInput:(NSString *)inputText;
- (void)clearFinishedTasks;

// Pure helpers exposed for unit tests
+ (NSString *)extractYouTubeVideoId:(NSString *)urlOrText;
+ (BOOL)isSpotifyTrackURL:(NSString *)text;
+ (NSString *)decryptDESECBBase64:(NSString *)base64Cipher key:(NSString *)key8;
+ (NSString *)normalizeForMatch:(NSString *)text;
+ (BOOL)isTrackMatchReqArtist:(NSString *)reqArtist
                     reqTitle:(NSString *)reqTitle
                   candArtist:(NSString *)candArtist
                    candTitle:(NSString *)candTitle;

@end
