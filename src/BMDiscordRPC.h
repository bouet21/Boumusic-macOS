#import <Foundation/Foundation.h>
#import "BMModels.h"

extern NSString * const BMDiscordRPCStatusChangedNotification;
extern NSString * const BMDiscordDefaultClientID;

@interface BMDiscordRPC : NSObject

@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, copy) NSString *clientId;
@property (nonatomic, copy, readonly) NSString *statusText;
@property (nonatomic, assign, readonly) BOOL isConnected;

+ (instancetype)sharedRPC;

- (void)updateWithSong:(BMSong *)song
             isPlaying:(BOOL)isPlaying
           currentTime:(NSTimeInterval)currentTime
              duration:(NSTimeInterval)duration;
- (void)clearPresence;
- (void)disconnect;

// Exposed for unit testing
+ (NSData *)encodeFrameWithOpcode:(uint32_t)opcode jsonObject:(NSDictionary *)obj;
+ (BOOL)decodeFrameData:(NSData *)data opcode:(uint32_t *)outOpcode jsonObject:(NSDictionary **)outObj;

@end
