#import <Foundation/Foundation.h>
#import "BMModels.h"

extern NSString * const BMLibraryDidUpdateNotification;

@interface BMLibraryManager : NSObject

@property (nonatomic, strong, readonly) NSArray<BMSong *> *songs;
@property (nonatomic, strong, readonly) NSArray<BMPlaylist *> *playlists;
@property (nonatomic, strong, readonly) NSArray<BMServerConfig *> *servers;
@property (nonatomic, strong, readonly) NSArray<NSString *> *watchedFolders;
@property (nonatomic, copy, readonly) NSString *downloadsDirectory;

+ (instancetype)sharedManager;
- (instancetype)initWithStorageDirectory:(NSString *)storageDir;

// Folders & Scanning
- (void)addFolderAndScan:(NSString *)folderPath completion:(void (^)(NSInteger addedCount))completion;
- (void)removeFolder:(NSString *)folderPath;
- (void)rescanAllFoldersWithCompletion:(void (^)(NSInteger totalCount))completion;
- (BMSong *)importSingleAudioFile:(NSString *)filePath;
+ (BOOL)isSupportedAudioExtension:(NSString *)ext;

// Song actions
- (void)toggleFavoriteForSong:(BMSong *)song;
- (void)incrementPlayCountForSong:(BMSong *)song;
- (BOOL)deleteSongFromDisk:(BMSong *)song error:(NSError **)error;
- (NSArray<BMSong *> *)songsMatchingQuery:(NSString *)query onlyFavorites:(BOOL)onlyFavorites;
- (BMSong *)songWithId:(NSString *)songId;

// Playlists
- (BMPlaylist *)createPlaylistWithName:(NSString *)name;
- (void)deletePlaylist:(BMPlaylist *)playlist;
- (void)addSong:(BMSong *)song toPlaylist:(BMPlaylist *)playlist;
- (void)removeSongId:(NSString *)songId fromPlaylist:(BMPlaylist *)playlist;
- (NSArray<BMSong *> *)songsInPlaylist:(BMPlaylist *)playlist;

// Servers
- (void)saveServer:(BMServerConfig *)server;
- (void)deleteServer:(BMServerConfig *)server;

// Persistence
- (void)saveState;

@end
