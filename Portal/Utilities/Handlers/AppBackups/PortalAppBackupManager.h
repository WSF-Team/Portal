#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface PortalAppBackup : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy, nullable) NSString *name;
@property (nonatomic, copy, nullable) NSString *version;
@property (nonatomic, strong) NSDate *created;
@property (nonatomic) unsigned long long bytes;
@property (nonatomic) BOOL sizeKnown;
@property (nonatomic) BOOL verified;
@property (nonatomic, copy, nullable) NSString *reason;
@property (nonatomic) BOOL changing;
@property (nonatomic) NSUInteger sequence;
@end

@interface PortalAppBackupManager : NSObject
+ (instancetype)shared;

// Returns dictionaries with keys BundleID, Name, Version, Build and Container.
- (NSArray<NSDictionary<NSString *, id> *> *)installedApps;

// Backup discovery is synchronous; call off the main thread for large stores.
- (NSArray<PortalAppBackup *> *)backupsForBundleID:(NSString *)bundleID;
- (NSArray<PortalAppBackup *> *)allBackups;

- (void)backupAppWithBundleID:(NSString *)bundleID
                         name:(nullable NSString *)name
                       version:(nullable NSString *)version
                    completion:(void (^)(NSString * _Nullable path, NSError * _Nullable error))completion
    NS_SWIFT_NAME(backupApp(withBundleID:name:version:completion:));

- (void)restoreBackupAtPath:(NSString *)backupPath
              targetBundleID:(NSString *)targetBundleID
                  completion:(void (^)(BOOL restored, NSString * _Nullable title, NSString * _Nullable message, NSError * _Nullable error))completion;

- (void)scheduleRestoreForBackupPath:(NSString *)backupPath targetBundleID:(NSString *)targetBundleID;
- (nullable NSDictionary<NSString *, id> *)pendingRestoreForBundleID:(NSString *)bundleID;
- (NSArray<NSString *> *)pendingRestoreBundleIDs;
- (void)clearPendingRestoreForBundleID:(NSString *)bundleID;
- (void)performPendingRestoreForBundleID:(NSString *)bundleID
                              completion:(void (^)(BOOL restored, NSString * _Nullable message))completion;
- (void)performPendingRestores;

- (void)recoverInterruptedRestores;
- (BOOL)deleteBackupAtPath:(NSString *)path NS_SWIFT_NAME(deleteBackup(atPath:));
@end

NS_ASSUME_NONNULL_END
