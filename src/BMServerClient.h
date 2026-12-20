#import <Foundation/Foundation.h>
#import "BMModels.h"

@interface BMServerClient : NSObject

+ (instancetype)sharedClient;

- (void)pingServer:(BMServerConfig *)server
        completion:(void (^)(BOOL ok, NSString *message))completion;

- (void)listItemsForServer:(BMServerConfig *)server
                      path:(NSString *)relativePath
                     query:(NSString *)searchQuery
                completion:(void (^)(NSArray<BMRemoteItem *> *items, NSString *errorMessage))completion;

- (void)downloadRemoteItem:(BMRemoteItem *)item
                fromServer:(BMServerConfig *)server
                  progress:(void (^)(double progress))progressBlock
                completion:(void (^)(NSString *savedFilePath, NSString *errorMessage))completion;

// Pure helpers exposed for unit tests
+ (NSString *)md5Hex:(NSString *)input;
+ (NSArray<BMRemoteItem *> *)parseFunnelListJSON:(NSData *)jsonData baseURL:(NSString *)baseURL token:(NSString *)token;
+ (NSArray<BMRemoteItem *> *)parseWebDAVXML:(NSData *)xmlData baseURL:(NSString *)baseURL currentPath:(NSString *)currentPath;
+ (BOOL)parseFTPPasvResponse:(NSString *)response outHost:(NSString **)outHost outPort:(int *)outPort;
+ (NSArray<BMRemoteItem *> *)parseFTPListOutput:(NSString *)listing currentPath:(NSString *)currentPath;

@end
