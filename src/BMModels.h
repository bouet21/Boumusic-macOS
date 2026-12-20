#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, BMRepeatMode) {
    BMRepeatModeOff = 0,
    BMRepeatModeAll = 1,
    BMRepeatModeOne = 2
};

typedef NS_ENUM(NSInteger, BMServerType) {
    BMServerTypeFunnel = 0,
    BMServerTypeSubsonic = 1,
    BMServerTypeWebDAV = 2,
    BMServerTypeSMB = 3,
    BMServerTypeFTP = 4
};

@interface BMSong : NSObject <NSCopying>
@property (nonatomic, copy) NSString *songId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *album;
@property (nonatomic, copy) NSString *filePath; // Local file path OR remote stream URL
@property (nonatomic, assign) NSTimeInterval duration;
@property (nonatomic, assign) unsigned long long fileSize;
@property (nonatomic, assign) BOOL isRemote;
@property (nonatomic, assign) BOOL isFavorite;
@property (nonatomic, assign) NSInteger playCount;
@property (nonatomic, copy) NSString *remotePath; // Relative path or Subsonic ID
@property (nonatomic, strong) NSData *artworkData;

+ (instancetype)songFromDictionary:(NSDictionary *)dict;
- (NSDictionary *)toDictionary;
- (NSString *)formattedDuration;
@end

@interface BMPlaylist : NSObject
@property (nonatomic, copy) NSString *playlistId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) NSMutableArray<NSString *> *songIds;

+ (instancetype)playlistWithName:(NSString *)name;
+ (instancetype)playlistFromDictionary:(NSDictionary *)dict;
- (NSDictionary *)toDictionary;
@end

@interface BMServerConfig : NSObject
@property (nonatomic, copy) NSString *serverId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) BMServerType type;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *secret; // Token or Password

+ (instancetype)serverFromDictionary:(NSDictionary *)dict;
- (NSDictionary *)toDictionary;
- (NSString *)typeDisplayName;
@end

@interface BMRemoteItem : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *album;
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic, copy) NSString *downloadURL;
@property (nonatomic, assign) BOOL isDirectory;
@property (nonatomic, assign) unsigned long long fileSize;
@property (nonatomic, assign) NSTimeInterval duration;
@end

@interface BMDownloadItem : NSObject
@property (nonatomic, copy) NSString *taskId;
@property (nonatomic, copy) NSString *query;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, assign) double progress; // 0.0 to 1.0
@property (nonatomic, assign) BOOL isCompleted;
@property (nonatomic, assign) BOOL isFailed;
@property (nonatomic, copy) NSString *savedFilePath;
@end

NSString *BMFormatTime(NSTimeInterval seconds);
NSString *BMSanitizeFilename(NSString *raw);
