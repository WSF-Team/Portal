//
//  PortalAppBackupManager.m
//  Portal
//
//  App container backup/restore built on the WQFiles access layer
//  (worse_query / hotd0g). GPL-3.0-or-later components are vendored under
//  Portal/WQFiles.
//

#import "PortalAppBackupManager.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQAppsSupport.h"
#import "WQCore.h"
#import "WQHotdog.h"
#import "WQLocalization.h"
#import <UIKit/UIKit.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

#pragma mark - Backup model

@implementation PortalAppBackup
@end

#pragma mark - Constants

static NSString *const kBackupManifest = @".wqbackup.plist";
static NSString *const kBackupListing = @".wqbackup-files.plist";
static NSString *const kBackupStagingPrefix = @".incomplete-";
static NSString *const kBackupReasonBeforeRestore = @"Before restore";
static NSString *const kBackupReasonUser = @"Backup";
static NSString *const kBackupTakenWhileChanging = @"TakenWhileChanging";
static NSString *const kPendingRestoresFilename = @"PortalPendingRestores.plist";
static NSString *const kRestoreJournalFilename = @"active-restore.plist";

static NSString *wq_portal_error_text(NSString *message)
{
    return message.length ? message : WQLocalized(@"Unknown error");
}

static NSError *wq_portal_error(NSString *message)
{
    return [NSError errorWithDomain:@"Portal.AppBackups" code:1
                           userInfo:@{NSLocalizedDescriptionKey: wq_portal_error_text(message)}];
}

#pragma mark - Paths and manifests

static NSString *wq_portal_part_path(NSString *container, NSString *part)
{
    return [part isEqualToString:kWQGroupBackupPart] ? container : [container stringByAppendingPathComponent:part];
}

static NSString *wq_portal_app_backup_root_for_bundle(NSString *bundleID)
{
    if (!WQAppsSupportBundleIDValid(bundleID)) return nil;
    return [wq_app_backup_root() stringByAppendingPathComponent:bundleID];
}

static NSDictionary *wq_portal_backup_manifest(NSString *backup)
{
    struct stat st;
    NSString *path = [backup stringByAppendingPathComponent:kBackupManifest];
    if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return nil;
    NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:path];
    return [manifest isKindOfClass:NSDictionary.class] ? manifest : nil;
}

static BOOL wq_portal_backup_root_child(NSString *path, NSString *bundleID)
{
    NSString *root = [wq_portal_app_backup_root_for_bundle(bundleID) stringByStandardizingPath];
    if (!root.length) return NO;
    NSString *parent = [path.stringByDeletingLastPathComponent stringByStandardizingPath];
    NSString *name = path.lastPathComponent;
    return [parent isEqualToString:root] && name.length && ![name hasPrefix:@"."];
}

static BOOL wq_portal_backup_parts_on_disk(NSString *backup, NSString *bundleID, NSArray<NSString *> *expectedParts,
                                           BOOL hasManifest, NSString **error)
{
    NSArray<NSString *> *allowed = WQAppsSupportBackupParts(bundleID);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *listError = nil;
    NSArray *children = [fm contentsOfDirectoryAtPath:backup error:&listError];
    if (!children) {
        if (error) *error = listError.localizedDescription ?: WQLocalized(@"The backup folder cannot be read");
        return NO;
    }
    NSMutableSet *actual = [NSMutableSet set];
    for (NSString *name in children) {
        if (hasManifest && [name isEqualToString:kBackupManifest]) continue;
        if (hasManifest && [name isEqualToString:kBackupListing]) {
            struct stat listingStat;
            if (lstat([backup stringByAppendingPathComponent:name].fileSystemRepresentation, &listingStat) == 0 &&
                S_ISREG(listingStat.st_mode)) continue;
            if (error) *error = WQLocalizedFormat(@"The backup contains an unexpected item: %@", name);
            return NO;
        }
        if (![allowed containsObject:name]) {
            if (error) *error = WQLocalizedFormat(@"The backup contains an unexpected item: %@", name);
            return NO;
        }
        NSString *part = [backup stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(part.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) {
            if (error) *error = WQLocalizedFormat(@"The backup part %@ is not a directory", name);
            return NO;
        }
        NSError *partError = nil;
        if (![fm contentsOfDirectoryAtPath:part error:&partError]) {
            if (error) *error = WQLocalizedFormat(@"The backup part %@ cannot be read: %@", name,
                                 partError.localizedDescription ?: WQLocalized(@"unknown error"));
            return NO;
        }
        [actual addObject:name];
    }
    if (![actual isEqualToSet:[NSSet setWithArray:expectedParts]]) {
        if (error) *error = WQLocalized(@"The backup manifest does not match the on-disk parts");
        return NO;
    }
    return YES;
}

static BOOL wq_portal_validate_backup(NSString *backup, NSString *bundleID, BOOL allowLegacy,
                                      NSArray<NSString *> **partsOut, NSDictionary **manifestOut,
                                      BOOL *verifiedOut, NSString **error)
{
    if (!wq_portal_backup_root_child(backup, bundleID)) {
        if (error) *error = WQLocalized(@"The backup path is outside this app's backup folder");
        return NO;
    }
    struct stat backupStat;
    if (lstat(backup.fileSystemRepresentation, &backupStat) != 0 || !S_ISDIR(backupStat.st_mode)) {
        if (error) *error = WQLocalized(@"The backup folder is missing");
        return NO;
    }
    NSString *manifestPath = [backup stringByAppendingPathComponent:kBackupManifest];
    struct stat manifestStat;
    int manifestResult = lstat(manifestPath.fileSystemRepresentation, &manifestStat);
    if (manifestResult != 0 && errno != ENOENT) {
        if (error) *error = WQLocalizedFormat(@"Cannot inspect the backup manifest (errno %d)", errno);
        return NO;
    }
    BOOL hasManifest = manifestResult == 0;
    if (hasManifest && !S_ISREG(manifestStat.st_mode)) {
        if (error) *error = WQLocalized(@"The backup manifest is not a regular file");
        return NO;
    }
    NSDictionary *manifest = hasManifest ? wq_portal_backup_manifest(backup) : nil;
    NSArray<NSString *> *parts = nil;
    BOOL verified = NO;
    if (hasManifest) {
        NSString *manifestError = nil;
        if (!WQAppsSupportManifestFields(manifest, bundleID, &parts, &manifestError)) {
            if (error) *error = manifestError ? WQLocalized(manifestError) : WQLocalized(@"The backup manifest is invalid");
            return NO;
        }
        verified = YES;
    } else {
        if (!allowLegacy || WQAppsSupportIsGroupID(bundleID)) {
            if (error) *error = WQLocalized(@"The safety backup has no typed manifest");
            return NO;
        }
        NSMutableArray *legacyParts = [NSMutableArray new];
        NSError *listError = nil;
        NSArray *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:backup error:&listError];
        if (!children) {
            if (error) *error = listError.localizedDescription ?: WQLocalized(@"The legacy backup cannot be read");
            return NO;
        }
        for (NSString *name in children) {
            if (![(@[@"Documents", @"Library"]) containsObject:name]) {
                if (error) *error = WQLocalizedFormat(@"The legacy backup contains an unexpected item: %@", name);
                return NO;
            }
            [legacyParts addObject:name];
        }
        parts = [legacyParts sortedArrayUsingSelector:@selector(compare:)];
    }
    if (!wq_portal_backup_parts_on_disk(backup, bundleID, parts, hasManifest, error)) return NO;
    if (partsOut) *partsOut = parts;
    if (manifestOut) *manifestOut = manifest;
    if (verifiedOut) *verifiedOut = verified;
    return YES;
}

static BOOL wq_portal_validate_container(NSString *container, NSString *bundleID, dev_t expectedDevice,
                                         ino_t expectedInode, NSString **error)
{
    struct stat st;
    if (lstat(container.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) {
        if (error) *error = WQLocalized(@"The app container no longer exists or is not a directory");
        return NO;
    }
    if (expectedDevice && expectedInode && (st.st_dev != expectedDevice || st.st_ino != expectedInode)) {
        if (error) *error = WQLocalized(@"The app container was replaced after it was scanned");
        return NO;
    }
    NSString *label = wq_container_label(container);
    if (!label.length || ![label isEqualToString:bundleID]) {
        if (error) *error = WQLocalized(@"The app container identity no longer matches the selected app");
        return NO;
    }
    return YES;
}

#pragma mark - Installed app discovery

static NSDictionary *wq_portal_app_info_for_bundle(NSString *bundleID)
{
    NSString *bundlePath = wq_bundle_path_for_id(bundleID);
    if (!bundlePath.length) return nil;
    NSString *plistPath = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:plistPath];
    if (![plist isKindOfClass:NSDictionary.class]) return nil;
    return plist;
}

static BOOL wq_portal_container_candidate(NSString *path, NSString *bundleID)
{
    if (![path hasPrefix:@"/private/var/mobile/Containers/Data/Application/"]) return NO;
    NSString *label = wq_bundle_id_for_container(path);
    if (!label.length) label = wq_container_label(path);
    return [label isEqualToString:bundleID];
}

static NSString *wq_portal_find_container(NSString *bundleID, dev_t *device, ino_t *inode, NSString **error)
{
    if (!WQAppsSupportBundleIDValid(bundleID)) {
        if (error) *error = WQLocalized(@"The app identifier is not a valid bundle identifier");
        return nil;
    }
    if (!wq_display_names_loaded()) wq_load_display_names();

    NSMutableArray<NSString *> *candidates = [NSMutableArray new];
    for (NSString *path in wq_ls_container_paths(nil) ?: @[]) {
        if (wq_portal_container_candidate(path, bundleID)) [candidates addObject:path];
    }

    if (!candidates.count) {
        NSString *root = @"/private/var/mobile/Containers/Data/Application";
        wq_grant(root);
        NSString *listError = nil;
        NSArray<NSString *> *children = wq_list(root, &listError);
        for (NSString *child in children ?: @[]) {
            if (wq_portal_container_candidate(child, bundleID)) [candidates addObject:child];
        }
    }

    [candidates sortUsingSelector:@selector(compare:)];
    NSString *container = candidates.firstObject;
    if (!container.length) {
        NSString *hint = wq_hotdog_status();
        if (error) *error = WQLocalizedFormat(@"The app is not installed, or Portal cannot reach its data right now (%@).", hint);
        return nil;
    }

    struct stat st;
    if (!wq_stat(container, &st) || !S_ISDIR(st.st_mode)) {
        if (error) *error = WQLocalized(@"The app container could not be inspected");
        return nil;
    }
    if (device) *device = st.st_dev;
    if (inode) *inode = st.st_ino;
    return container;
}

#pragma mark - Backup creation

static BOOL wq_portal_copy_part_and_verify_noting(NSString *src, NSString *dst, NSUInteger *omitted,
                                                  BOOL *sourceChanged, NSString **error)
{
    if (omitted) *omitted = 0;
    if (sourceChanged) *sourceChanged = NO;
    BOOL sourceBeforeExists = NO;
    NSString *sourceBefore = WQAppsSupportTreeSignature(src, YES, &sourceBeforeExists, error);
    if (!sourceBefore) return NO;
    if (!wq_copy_contents(src, dst, error)) {
        if (sourceChanged) {
            NSString *now = WQAppsSupportTreeSignature(src, YES, NULL, NULL);
            if (now && ![now isEqualToString:sourceBefore]) *sourceChanged = YES;
        }
        return NO;
    }
    BOOL srcExists = NO, dstExists = NO;
    NSString *sourceAfter = WQAppsSupportTreeSignature(src, YES, &srcExists, error);
    NSUInteger sourceOmitted = 0;
    NSString *sourceShape = WQAppsSupportTreeSignatureOmitting(src, NO, NULL, &sourceOmitted, error);
    NSString *destinationShape = WQAppsSupportTreeSignature(dst, NO, &dstExists, error);
    if (!sourceAfter || !sourceShape || !destinationShape || !sourceBeforeExists || !srcExists || !dstExists ||
        ![sourceBefore isEqualToString:sourceAfter] ||
        ![sourceShape isEqualToString:destinationShape]) {
        if (error && *error) return NO;
        if (sourceAfter && sourceShape && destinationShape && ![sourceBefore isEqualToString:sourceAfter] &&
            [sourceShape isEqualToString:destinationShape]) {
            wq_log(@"copy %@: the source changed while it was copied (the copy itself matches)", src);
            if (sourceChanged) *sourceChanged = YES;
            if (error) *error = WQLocalized(@"The source changed while it was being copied");
            return NO;
        }
        NSUInteger total = 0;
        NSArray<NSString *> *differences = WQAppsSupportTreeShapeDifferences(src, dst, 20, &total);
        wq_log(@"copy %@ -> %@: the copy doesn't match (%lu difference(s)%@)", src, dst, (unsigned long)total,
               [sourceBefore isEqualToString:sourceAfter ?: @""] ? @"" : @"; the source also changed meanwhile");
        for (NSString *line in differences) wq_log(@"  %@", line);
        if (total > differences.count) wq_log(@"  … and %lu more", (unsigned long)(total - differences.count));
        if (sourceChanged && sourceAfter && ![sourceBefore isEqualToString:sourceAfter]) *sourceChanged = YES;
        NSString *first = differences.firstObject;
        if (error) *error = first.length
            ? WQLocalizedFormat(@"The copy doesn't match the original (%@); the Log lists every difference", first)
            : WQLocalized(@"The copied tree could not be verified (the source changed or the copy is incomplete)");
        return NO;
    }
    if (sourceOmitted) wq_log(@"copy %@: %lu sockets, pipes or device files left out", src, (unsigned long)sourceOmitted);
    if (omitted) *omitted = sourceOmitted;
    return YES;
}

static BOOL wq_portal_copy_part_and_verify(NSString *src, NSString *dst, NSUInteger *omitted, NSString **error)
{
    return wq_portal_copy_part_and_verify_noting(src, dst, omitted, NULL, error);
}

static BOOL wq_portal_purge_and_verify(NSString *dir, unsigned long long *freed, NSString **error)
{
    if (!wq_purge_contents_keeping_metadata(dir, freed)) return NO;
    struct stat st;
    if (!wq_stat(dir, &st)) return YES;
    if (!S_ISDIR(st.st_mode)) {
        if (error) *error = WQLocalizedFormat(@"%@ is not a directory", dir.lastPathComponent);
        return NO;
    }
    NSError *listError = nil;
    NSArray *remaining = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:&listError]
                          filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF != %@", kWQContainerMetadataName]];
    if (!remaining) {
        if (error) *error = listError.localizedDescription ?: WQLocalizedFormat(@"Cannot read %@", dir.lastPathComponent);
        return NO;
    }
    if (remaining.count) {
        if (error) *error = WQLocalizedFormat(@"Some items remain in %@; keep the app closed and try again", dir.lastPathComponent);
        return NO;
    }
    return YES;
}

static NSString *wq_portal_make_backup_tolerating(NSString *bundleID, NSString *container, NSString *reason,
                                                  NSDictionary *extraManifest, BOOL tolerant, BOOL *keptChanging,
                                                  BOOL (^stillValid)(NSString **error), NSString **error)
{
    if (keptChanging) *keptChanging = NO;
    if (!WQAppsSupportBundleIDValid(bundleID)) {
        if (error) *error = WQLocalized(@"The app identifier is not a valid bundle identifier");
        return nil;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    if (stillValid && !stillValid(error)) return nil;
    NSString *root = wq_portal_app_backup_root_for_bundle(bundleID);
    if (!root.length) {
        if (error) *error = WQLocalized(@"Cannot locate the app backup folder");
        return nil;
    }
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *name in [fm contentsOfDirectoryAtPath:root error:nil])
        if ([name hasPrefix:kBackupStagingPrefix]) [fm removeItemAtPath:[root stringByAppendingPathComponent:name] error:nil];

    NSString *staging = [root stringByAppendingPathComponent:
                         [kBackupStagingPrefix stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (![fm createDirectoryAtPath:staging withIntermediateDirectories:NO attributes:nil error:nil]) {
        if (error) *error = WQLocalized(@"Cannot create the backup folder");
        return nil;
    }
    wq_grant(container);
    NSString *listError = nil;
    NSArray<NSString *> *top = wq_list(container, &listError);
    if (!top) {
        [fm removeItemAtPath:staging error:nil];
        if (error) *error = WQLocalizedFormat(@"Portal has no access to the app's data right now (%@). Nothing was backed up; try again.",
                                              listError ?: @"no token");
        return nil;
    }
    BOOL group = WQAppsSupportIsGroupID(bundleID);
    NSArray<NSString *> *backupParts = WQAppsSupportBackupParts(bundleID);
    if (!group && ![top containsObject:@"Documents"] && ![top containsObject:@"Library"]) {
        [fm removeItemAtPath:staging error:nil];
        if (error) *error = WQLocalized(@"The app's data folder holds neither Documents nor Library, so there is nothing to back up.");
        return nil;
    }
    NSMutableArray *parts = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSString *> *partHashes = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSDictionary *> *partListings = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSNumber *> *omittedSpecial = [NSMutableDictionary new];
    BOOL ok = YES;
    static const NSUInteger kAttempts = 3;
    NSMutableDictionary<NSString *, NSDictionary *> *changedState = nil;
    BOOL takenWhileChanging = NO;
    const NSUInteger strictAttempts = tolerant ? 1 : kAttempts;
    for (NSUInteger attempt = 1; attempt <= strictAttempts + (tolerant ? 1 : 0); attempt++) {
        BOOL changed = NO;
        BOOL lenient = attempt > strictAttempts;
        ok = YES;
        NSArray<NSString *> *listedNow = attempt > 1 ? wq_list(container, NULL) : nil;
        if (listedNow) top = listedNow;
        if (error) *error = nil;
        [parts removeAllObjects]; [partHashes removeAllObjects];
        [partListings removeAllObjects]; [omittedSpecial removeAllObjects];
        for (NSString *name in [fm contentsOfDirectoryAtPath:staging error:nil])
            [fm removeItemAtPath:[staging stringByAppendingPathComponent:name] error:nil];
        NSMutableDictionary<NSString *, NSString *> *sourceStates = [NSMutableDictionary new];
        for (NSString *part in backupParts) {
            NSString *src = wq_portal_part_path(container, part);
            struct stat st;
            if (!group && ![top containsObject:part]) continue;
            if (!wq_stat(src, &st)) { ok = NO; if (error) *error = WQLocalizedFormat(@"Cannot access %@", part); break; }
            BOOL sourceExists = NO;
            NSString *sourceState = WQAppsSupportTreeSignature(src, YES, &sourceExists, error);
            if (!sourceState) { ok = NO; break; }
            sourceStates[part] = sourceState;
            NSString *stagedPart = [staging stringByAppendingPathComponent:part];
            NSUInteger omitted = 0;
            if (lenient ? !wq_copy_contents(src, stagedPart, error)
                        : !wq_portal_copy_part_and_verify_noting(src, stagedPart, &omitted, &changed, error)) { ok = NO; break; }
            if (omitted) omittedSpecial[part] = @(omitted);
            BOOL stagedExists = NO;
            NSMutableDictionary<NSString *, NSString *> *listing = [NSMutableDictionary new];
            NSString *contentHash = WQAppsSupportTreeContentSignatureListing(stagedPart, &stagedExists, listing, error);
            if (!contentHash || !stagedExists) {
                ok = NO;
                if (error && !*error) *error = WQLocalized(@"Cannot hash the staged backup part");
                break;
            }
            partHashes[part] = contentHash;
            partListings[part] = listing;
            [parts addObject:part];
        }
        if (ok && lenient) {
            takenWhileChanging = YES;
            wq_log(@"app backup %@: taken while the data was changing; files written during the copy may be incomplete", bundleID);
            break;
        }
        if (ok) {
            for (NSString *part in backupParts) {
                NSString *src = wq_portal_part_path(container, part);
                BOOL sourceExists = NO;
                NSString *sourceState = WQAppsSupportTreeSignature(src, YES, &sourceExists, error);
                NSString *before = sourceStates[part] ?: @"<missing>";
                if (!sourceState || ![before isEqualToString:sourceState]) {
                    ok = NO;
                    changed = sourceState != nil;
                    if (error && !*error) *error = WQLocalized(@"The app data changed while it was being backed up; no snapshot-consistent copy was made");
                    break;
                }
            }
        }
        if (ok || !changed) break;
        NSMutableDictionary<NSString *, NSDictionary *> *now = [NSMutableDictionary new];
        for (NSString *part in backupParts) {
            NSDictionary *items = WQAppsSupportTreeIdentityItems(wq_portal_part_path(container, part));
            if (items) now[part] = items;
        }
        if (changedState) {
            for (NSString *part in backupParts) {
                if (!changedState[part] || !now[part]) continue;
                NSUInteger total = 0;
                NSArray<NSString *> *lines = WQAppsSupportItemDifferences(changedState[part], now[part],
                                                                          @"removed", @"added", 10, &total);
                if (!total) continue;
                wq_log(@"app backup %@: %@ changed during the copy, %lu item(s):", bundleID, part, (unsigned long)total);
                for (NSString *line in lines) wq_log(@"  %@", line);
                if (total > lines.count) wq_log(@"  … and %lu more", (unsigned long)(total - lines.count));
            }
        }
        changedState = now;
        if (attempt < strictAttempts) {
            wq_log(@"app backup %@: the data changed during the copy (attempt %lu of %lu); trying again",
                   bundleID, (unsigned long)attempt, (unsigned long)strictAttempts);
            [NSThread sleepForTimeInterval:2.0 * attempt];
        } else if (attempt == strictAttempts) {
            if (tolerant) continue;
            if (keptChanging) *keptChanging = YES;
            if (error) *error = WQLocalized(@"The app kept changing its files while they were copied. Close it (swipe it away in the app switcher), wait a moment and try again");
        }
    }
    NSDate *created = NSDate.date;
    NSDateFormatter *fmt = [NSDateFormatter new];
    fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    fmt.dateFormat = @"yyyy-MM-dd HH.mm.ss";
    NSString *stamp = [fmt stringFromDate:created];
    NSString *final = [root stringByAppendingPathComponent:stamp];
    NSUInteger sequence = 1;
    for (NSUInteger n = 2; [fm fileExistsAtPath:final]; n++) {
        sequence = n;
        final = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ (%lu)", stamp, (unsigned long)n]];
    }
    NSMutableDictionary *manifest = [NSMutableDictionary dictionaryWithDictionary:extraManifest ?: @{}];
    [manifest addEntriesFromDictionary:@{ @"Complete": @YES, @"BundleID": bundleID, @"Created": created,
                                          @"Parts": parts, @"PartHashes": partHashes,
                                          @"Reason": reason ?: @"", @"Format": @1,
                                          @"Sequence": @(sequence) }];
    if (omittedSpecial.count) manifest[@"OmittedSpecialFiles"] = omittedSpecial;
    if (group) manifest[@"Kind"] = @"AppGroup";
    if (takenWhileChanging) manifest[kBackupTakenWhileChanging] = @YES;
    if (ok) {
        NSError *listingError = nil;
        NSData *listingData = [NSPropertyListSerialization dataWithPropertyList:partListings
                                                                         format:NSPropertyListBinaryFormat_v1_0
                                                                        options:0 error:&listingError];
        if (!listingData || ![listingData writeToFile:[staging stringByAppendingPathComponent:kBackupListing]
                                              options:NSDataWritingAtomic error:&listingError])
            wq_log(@"app backup %@: file listing not written (%@)", bundleID, listingError.localizedDescription ?: @"?");
    }
    if (ok && ![manifest writeToFile:[staging stringByAppendingPathComponent:kBackupManifest] atomically:YES]) {
        ok = NO;
        if (error) *error = WQLocalized(@"Cannot write the backup manifest");
    }
    BOOL published = NO;
    if (ok) {
        if (stillValid && !stillValid(error)) ok = NO;
    }
    if (ok) {
        if (rename(staging.fileSystemRepresentation, final.fileSystemRepresentation) != 0) {
            ok = NO;
            if (error) *error = WQLocalizedFormat(@"Cannot finish the backup (errno %d)", errno);
        } else {
            published = YES;
            NSString *validationError = nil;
            if (!wq_portal_validate_backup(final, bundleID, NO, NULL, NULL, NULL, &validationError) ||
                (stillValid && !stillValid(&validationError))) {
                ok = NO;
                if (error) *error = validationError ?: WQLocalized(@"The app container changed while the backup was being finalized");
            }
        }
    }
    if (!ok) {
        [fm removeItemAtPath:published ? final : staging error:nil];
        wq_log(@"app backup %@: FAILED (%@)", bundleID, error && *error ? *error : @"?");
        return nil;
    }

    unsigned long long bytes = 0;
    WQMeasureResult measured = wq_measure_tree(final, nil, &bytes);
    if (measured != WQMeasureResultCancelled) {
        NSMutableDictionary *stored = [wq_portal_backup_manifest(final) mutableCopy] ?: [NSMutableDictionary new];
        stored[@"TotalBytes"] = @(bytes);
        stored[@"SizeKnown"] = @(measured == WQMeasureResultKnown);
        [stored writeToFile:[final stringByAppendingPathComponent:kBackupManifest] atomically:YES];
    }

    wq_log(@"app backup %@ -> %@ (%@)", bundleID, final.lastPathComponent, [parts componentsJoinedByString:@", "]);
    return final;
}

#pragma mark - Backup discovery

static PortalAppBackup *wq_portal_backup_item(NSString *path, NSString *bundleID, BOOL measure)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return nil;
    if ([path.lastPathComponent hasPrefix:@"."]) return nil;
    NSString *manifestPath = [path stringByAppendingPathComponent:kBackupManifest];
    BOOL hasManifest = lstat(manifestPath.fileSystemRepresentation, &st) == 0;
    if (!hasManifest && [[path lastPathComponent] hasPrefix:@".incomplete-"]) return nil;

    NSArray<NSString *> *parts = nil;
    NSDictionary *manifest = nil;
    BOOL verified = NO;
    NSString *validationError = nil;
    BOOL valid = wq_portal_validate_backup(path, bundleID, YES, &parts, &manifest, &verified, &validationError);
    if (!valid && !hasManifest) return nil;

    PortalAppBackup *item = [PortalAppBackup new];
    item.path = path;
    item.bundleID = bundleID;
    item.verified = valid && verified;
    item.reason = valid ? (manifest[@"Reason"] ?: @"") : (validationError ?: WQLocalized(@"invalid manifest"));
    item.changing = valid && [manifest[kBackupTakenWhileChanging] isEqual:@YES];
    item.created = [manifest[@"Created"] isKindOfClass:NSDate.class] ? manifest[@"Created"] :
        [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate ?: NSDate.distantPast;

    item.sequence = WQAppsSupportBackupSequence(path.lastPathComponent);
    if (WQAppsSupportIsInteger(manifest[@"Sequence"]) && [manifest[@"Sequence"] unsignedIntegerValue])
        item.sequence = [manifest[@"Sequence"] unsignedIntegerValue];

    id appName = manifest[@"AppName"];
    id appVersion = manifest[@"AppVersion"];
    if (![appName isKindOfClass:NSString.class] || ![(NSString *)appName length]) {
        appName = wq_display_name(bundleID);
    }
    if (![appVersion isKindOfClass:NSString.class] || ![(NSString *)appVersion length]) {
        NSDictionary *info = wq_portal_app_info_for_bundle(bundleID);
        appVersion = info[@"CFBundleShortVersionString"];
    }
    item.name = [appName isKindOfClass:NSString.class] ? appName : bundleID;
    item.version = [appVersion isKindOfClass:NSString.class] ? appVersion : nil;

    id total = manifest[@"TotalBytes"];
    if (WQAppsSupportIsInteger(total)) {
        item.bytes = [total unsignedLongLongValue];
        item.sizeKnown = [manifest[@"SizeKnown"] isEqual:@NO] ? NO : YES;
    }
    if (measure) {
        unsigned long long measured = 0;
        WQMeasureResult result = wq_measure_tree(path, nil, &measured);
        item.bytes = measured;
        item.sizeKnown = result == WQMeasureResultKnown;
    }
    return item;
}

static NSArray<PortalAppBackup *> *wq_portal_backups_in_root(NSString *root, NSString *bundleID, BOOL measure)
{
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil];
    NSMutableArray<PortalAppBackup *> *out = [NSMutableArray new];
    for (NSString *name in names) {
        if ([name hasPrefix:@"."]) continue;
        PortalAppBackup *item = wq_portal_backup_item([root stringByAppendingPathComponent:name], bundleID, measure);
        if (item) [out addObject:item];
    }
    [out sortUsingComparator:^NSComparisonResult(PortalAppBackup *a, PortalAppBackup *b) {
        return WQAppsSupportCompareBackupMetadata(b.created, b.sequence, b.path.lastPathComponent,
                                                  a.created, a.sequence, a.path.lastPathComponent);
    }];
    return out;
}

#pragma mark - Restore helpers

static BOOL wq_portal_validate_backup_hashes_accepting(NSString *backup, NSArray<NSString *> *parts,
                                                      NSDictionary *manifest, NSDictionary<NSString *, NSString *> *accepted,
                                                      NSString **error)
{
    NSDictionary *hashes = manifest[@"PartHashes"];
    if (!hashes && !accepted) return YES;
    if (accepted && ![[NSSet setWithArray:accepted.allKeys] isEqualToSet:[NSSet setWithArray:parts]]) {
        if (error) *error = WQLocalized(@"The selected backup changed before restore");
        return NO;
    }
    for (NSString *part in parts) {
        NSString *expected = accepted[part] ?: hashes[part];
        if (![expected isKindOfClass:NSString.class] || !expected.length) {
            if (error) *error = WQLocalizedFormat(@"The backup has no hash for %@", part);
            return NO;
        }
        BOOL exists = NO;
        NSString *actual = WQAppsSupportTreeContentSignature([backup stringByAppendingPathComponent:part],
                                                              &exists, error);
        if (!actual || !exists || ![actual isEqualToString:expected]) {
            if (error) *error = WQLocalizedFormat(@"The backup's %@ contents changed after it was created", part);
            return NO;
        }
    }
    return YES;
}

static BOOL wq_portal_validate_backup_hashes(NSString *backup, NSArray<NSString *> *parts,
                                             NSDictionary *manifest, NSString **error)
{
    return wq_portal_validate_backup_hashes_accepting(backup, parts, manifest, nil, error);
}

static BOOL wq_portal_install_part(NSString *src, NSString *dst, BOOL lenient, NSString **error)
{
    unsigned long long ignored = 0;
    if (!lenient) return wq_portal_purge_and_verify(dst, &ignored, error) && wq_portal_copy_part_and_verify(src, dst, NULL, error);
    if (!wq_purge_contents_keeping_metadata(dst, &ignored))
        wq_log(@"restore: some items in %@ could not be removed; continuing (the app is writing)", dst);
    if (!wq_copy_contents(src, dst, error)) return NO;
    NSUInteger total = 0;
    NSArray<NSString *> *differences = WQAppsSupportTreeShapeDifferences(src, dst, 10, &total);
    if (total) {
        wq_log(@"restore: %@ differs from the backup in %lu item(s) right after the copy (the app is writing):", dst, (unsigned long)total);
        for (NSString *line in differences) wq_log(@"  %@", line);
    }
    return YES;
}

static BOOL wq_portal_empty_part(NSString *dst, BOOL lenient, NSString **error)
{
    unsigned long long ignored = 0;
    if (!lenient) return wq_portal_purge_and_verify(dst, &ignored, error);
    if (!wq_purge_contents_keeping_metadata(dst, &ignored))
        wq_log(@"restore: some items in %@ could not be removed; continuing (the app is writing)", dst);
    return YES;
}

static BOOL wq_portal_replace_part(NSString *src, NSString *dst, BOOL lenient, NSString **error)
{
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"PortalRestore-%@", NSUUID.UUID.UUIDString]];
    BOOL staged = wq_portal_copy_part_and_verify(src, staging, NULL, error);
    if (!staged) {
        [NSFileManager.defaultManager removeItemAtPath:staging error:nil];
        return NO;
    }
    BOOL ok = wq_portal_install_part(staging, dst, NO, error);
    if (!ok && lenient) {
        wq_log(@"restore: putting %@ back strictly failed (%@); trying again without requiring it to hold still",
               dst.lastPathComponent, error && *error ? *error : @"no reason");
        if (error) *error = nil;
        ok = wq_portal_install_part(staging, dst, YES, error);
    }
    if (!ok && error && !*error) *error = WQLocalizedFormat(@"Could not restore %@", dst.lastPathComponent);
    [NSFileManager.defaultManager removeItemAtPath:staging error:nil];
    return ok;
}

#pragma mark - Restore journal

static NSString *wq_portal_restore_journal_path(void)
{
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    NSString *directory = [support stringByAppendingPathComponent:@"PortalAppBackups"];
    return [directory stringByAppendingPathComponent:kRestoreJournalFilename];
}

static BOOL wq_portal_read_restore_journal(NSMutableDictionary **journalOut, BOOL *existsOut, NSString **error)
{
    if (journalOut) *journalOut = nil;
    if (existsOut) *existsOut = NO;
    NSString *path = wq_portal_restore_journal_path();
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return YES;
    NSDictionary *journal = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![journal isKindOfClass:NSDictionary.class]) {
        if (error) *error = WQLocalized(@"The restore recovery journal is unreadable");
        return NO;
    }
    if (existsOut) *existsOut = YES;
    if (journalOut) *journalOut = [journal mutableCopy];
    return YES;
}

static BOOL wq_portal_write_restore_journal(NSDictionary *journal, NSString **error)
{
    NSString *path = wq_portal_restore_journal_path();
    if (![NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                  withIntermediateDirectories:YES attributes:nil error:nil]) {
        if (error) *error = WQLocalized(@"Cannot create the restore recovery folder");
        return NO;
    }
    if (![journal writeToFile:path atomically:YES]) {
        if (error) *error = WQLocalized(@"Cannot write the restore recovery journal");
        return NO;
    }
    return YES;
}

static BOOL wq_portal_remove_restore_journal(NSString **error)
{
    NSString *path = wq_portal_restore_journal_path();
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:path]) return YES;
    NSError *removeError = nil;
    if (![fm removeItemAtPath:path error:&removeError]) {
        if (error) *error = removeError.localizedDescription ?: WQLocalized(@"Cannot remove the restore recovery journal");
        return NO;
    }
    return YES;
}

static BOOL wq_portal_set_restore_journal_aside(void)
{
    NSString *path = wq_portal_restore_journal_path();
    NSString *aside = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                       [NSString stringWithFormat:@"restore-journal-set-aside-%@.plist", NSUUID.UUID.UUIDString]];
    BOOL moved = [NSFileManager.defaultManager moveItemAtPath:path toPath:aside error:nil];
    wq_log(@"restore recovery: unusable journal %@", moved ? [@"set aside as " stringByAppendingString:aside.lastPathComponent]
                                                           : @"could not be set aside");
    return moved;
}

static BOOL wq_portal_restore_journal_refuses(NSString **error)
{
    BOOL exists = NO;
    NSMutableDictionary *existing = nil;
    NSString *readError = nil;
    if (!wq_portal_read_restore_journal(&existing, &exists, &readError)) {
        if (error) *error = readError;
        return YES;
    }
    if (!exists) return NO;
    WQAppsSupportJournalState state = WQAppsSupportJournalStateForDictionary(existing);
    NSString *policyError = nil;
    if (WQAppsSupportJournalAllowsNewRestore(state, &policyError)) return NO;
    if (error) *error = policyError ? WQLocalized(policyError) : nil;
    return YES;
}

static BOOL wq_portal_begin_restore_journal(NSString *targetBundleID, NSString *backupBundleID, NSString *container,
                                            NSString *backup, NSString *safety, dev_t device, ino_t inode,
                                            NSString **error)
{
    if (!wq_portal_backup_root_child(backup, backupBundleID) || !wq_portal_backup_root_child(safety, targetBundleID)) {
        if (error) *error = WQLocalized(@"The restore paths are not inside the backup folders");
        return NO;
    }
    BOOL exists = NO;
    NSMutableDictionary *existing = nil;
    NSString *readError = nil;
    if (!wq_portal_read_restore_journal(&existing, &exists, &readError)) {
        if (error) *error = readError;
        return NO;
    }
    if (exists) {
        WQAppsSupportJournalState state = WQAppsSupportJournalStateForDictionary(existing);
        NSString *policyError = nil;
        if (!WQAppsSupportJournalAllowsNewRestore(state, &policyError)) {
            if (error) *error = policyError ? WQLocalized(policyError) : nil;
            return NO;
        }
        if (state == WQAppsSupportJournalCommitted && !wq_portal_remove_restore_journal(&readError)) {
            if (error) *error = readError ?: WQLocalized(@"Cannot remove the completed restore journal");
            return NO;
        }
    }
    NSDictionary *journal = @{ @"Format": @2, @"State": @"Active", @"TargetBundleID": targetBundleID,
                               @"BackupBundleID": backupBundleID, @"Container": container,
                               @"Backup": backup, @"Safety": safety,
                               @"ContainerDevice": @(device), @"ContainerInode": @(inode),
                               @"Started": NSDate.date };
    return wq_portal_write_restore_journal(journal, error);
}

static BOOL wq_portal_mark_restore_journal_committed(NSString **error)
{
    BOOL exists = NO;
    NSMutableDictionary *journal = nil;
    NSString *readError = nil;
    if (!wq_portal_read_restore_journal(&journal, &exists, &readError)) {
        if (error) *error = readError;
        return NO;
    }
    if (!exists) return YES;
    journal[@"State"] = @"Committed";
    return wq_portal_write_restore_journal(journal, error);
}

static BOOL wq_portal_finish_restore_journal(NSString **error)
{
    if (!wq_portal_mark_restore_journal_committed(error)) return NO;
    return wq_portal_remove_restore_journal(error);
}

static BOOL wq_portal_rollback_safety(NSString *container, NSString *targetBundleID, NSString *safety,
                                      dev_t expectedDevice, ino_t expectedInode, NSString **error)
{
    NSArray<NSString *> *parts = nil;
    NSDictionary *safetyManifest = nil;
    if (!wq_portal_validate_container(container, targetBundleID, expectedDevice, expectedInode, error) ||
        !wq_portal_validate_backup(safety, targetBundleID, NO, &parts, &safetyManifest, NULL, error) ||
        !wq_portal_validate_backup_hashes(safety, parts, safetyManifest, error)) return NO;
    if (!wq_portal_validate_container(container, targetBundleID, expectedDevice, expectedInode, error) ||
        !wq_portal_validate_backup(safety, targetBundleID, NO, &parts, &safetyManifest, NULL, error) ||
        !wq_portal_validate_backup_hashes(safety, parts, safetyManifest, error)) return NO;
    BOOL ok = YES;
    BOOL lenient = [safetyManifest[kBackupTakenWhileChanging] isEqual:@YES];
    for (NSString *part in WQAppsSupportBackupParts(targetBundleID)) {
        NSString *saved = [safety stringByAppendingPathComponent:part];
        NSString *dst = wq_portal_part_path(container, part);
        if (!wq_portal_validate_container(container, targetBundleID, expectedDevice, expectedInode, error)) {
            ok = NO;
            break;
        }
        if ([parts containsObject:part]) {
            if (!wq_portal_replace_part(saved, dst, lenient, error)) ok = NO;
        } else if (!wq_portal_empty_part(dst, NO, error)) {
            if (lenient) { if (error) *error = nil; ok = wq_portal_empty_part(dst, YES, error); }
            else ok = NO;
        }
        if (!ok) break;
    }
    if (ok && !wq_portal_validate_container(container, targetBundleID, expectedDevice, expectedInode, error)) ok = NO;
    return ok;
}

static NSString *wq_portal_recover_interrupted_restore(void)
{
    NSString *path = wq_portal_restore_journal_path();
    NSDictionary *journal = [NSDictionary dictionaryWithContentsOfFile:path];
    if (!journal) return nil;
    NSString *state = [journal[@"State"] isKindOfClass:NSString.class] ? journal[@"State"] : nil;
    if ([state isEqualToString:@"Committed"]) {
        NSString *removeError = nil;
        if (!wq_portal_remove_restore_journal(&removeError)) {
            wq_log(@"restore recovery: committed journal cleanup failed: %@", removeError);
        }
        return nil;
    }
    if (![state isEqualToString:@"Active"]) {
        wq_log(@"restore recovery: unknown journal state at %@", path);
        wq_portal_set_restore_journal_aside();
        return WQLocalized(@"An interrupted restore was found with an unknown recovery state. The journal was retained for manual recovery.");
    }
    NSString *targetBundleID = journal[@"TargetBundleID"], *backupBundleID = journal[@"BackupBundleID"];
    NSString *container = journal[@"Container"], *safety = journal[@"Safety"], *backup = journal[@"Backup"];
    id deviceValue = journal[@"ContainerDevice"];
    id inodeValue = journal[@"ContainerInode"];
    NSString *journalError = nil;
    BOOL stringFields = [targetBundleID isKindOfClass:NSString.class] && [backupBundleID isKindOfClass:NSString.class] &&
        [container isKindOfClass:NSString.class] && [safety isKindOfClass:NSString.class] && [backup isKindOfClass:NSString.class];
    BOOL identityFields = WQAppsSupportIsInteger(deviceValue) && WQAppsSupportIsInteger(inodeValue) &&
        [deviceValue compare:@1] != NSOrderedAscending && [inodeValue compare:@1] != NSOrderedAscending;
    dev_t device = identityFields ? (dev_t)[deviceValue unsignedLongLongValue] : 0;
    ino_t inode = identityFields ? (ino_t)[inodeValue unsignedLongLongValue] : 0;
    BOOL fieldsValid = stringFields && WQAppsSupportIsInteger(journal[@"Format"]) && [journal[@"Format"] unsignedIntegerValue] == 2 &&
        identityFields && targetBundleID.length && backupBundleID.length && container.length && safety.length && backup.length && device && inode &&
        wq_portal_backup_root_child(backup, backupBundleID) && wq_portal_backup_root_child(safety, targetBundleID);
    struct stat containerStat, safetyStat;
    BOOL containerGone = NO, safetyMissing = NO;
    if (fieldsValid) {
        int rc = lstat(container.fileSystemRepresentation, &containerStat);
        if (rc != 0 && errno == ENOENT) {
            if (!wq_grant(container)) wq_grant(container.stringByDeletingLastPathComponent);
            rc = lstat(container.fileSystemRepresentation, &containerStat);
        }
        if (rc != 0) containerGone = errno == ENOENT;
        else containerGone = S_ISDIR(containerStat.st_mode) && (containerStat.st_dev != device || containerStat.st_ino != inode);
        safetyMissing = lstat(safety.fileSystemRepresentation, &safetyStat) != 0 && errno == ENOENT;
    }
    WQAppsSupportJournalFate fate = WQAppsSupportJournalFateFor(fieldsValid, containerGone, safetyMissing);
    if (fate == WQAppsSupportJournalCloseNoContainer || fate == WQAppsSupportJournalCloseNoSafety) {
        NSString *closeError = nil;
        if (wq_portal_remove_restore_journal(&closeError)) {
            wq_log(@"restore recovery for %@: closed without a rollback (%@)", targetBundleID,
                   fate == WQAppsSupportJournalCloseNoContainer ? @"the container is gone or was replaced" : @"the safety backup is gone");
            return fate == WQAppsSupportJournalCloseNoContainer
                ? [NSString stringWithFormat:WQLocalized(@"An interrupted restore of %@ was closed because the app was removed or reinstalled since. The data from before the restore is kept as backup %@."),
                   targetBundleID, safety.lastPathComponent]
                : [NSString stringWithFormat:WQLocalized(@"An interrupted restore of %@ could not be undone because its safety backup %@ no longer exists. The recovery was closed; check the app's data and restore a backup if needed."),
                   targetBundleID, safety.lastPathComponent];
        }
        wq_log(@"restore recovery for %@: the journal could not be removed (%@)", targetBundleID, closeError);
    }
    if (fate == WQAppsSupportJournalSetAside) wq_portal_set_restore_journal_aside();
    BOOL journalTyped = fieldsValid && wq_portal_validate_container(container, targetBundleID, device, inode, &journalError);
    if (!journalTyped) {
        wq_log(@"restore recovery: invalid journal or incomplete safety backup at %@", path);
        return [NSString stringWithFormat:WQLocalized(@"An interrupted restore was found, but its recovery journal is invalid. The journal was retained for manual recovery%@."),
                journalError.length ? [NSString stringWithFormat:@" (%@)", journalError] : @""];
    }
    NSString *error = nil;
    if (!wq_portal_rollback_safety(container, targetBundleID, safety, device, inode, &error)) {
        wq_log(@"restore recovery for %@: FAILED (%@)", targetBundleID, error);
        return [NSString stringWithFormat:WQLocalized(@"Automatic recovery of %@ failed: %@. The safety backup is %@; see Log."),
                targetBundleID, error ?: WQLocalized(@"unknown error"), safety.lastPathComponent];
    }
    NSString *commitError = nil;
    NSString *removeError = nil;
    if (!wq_portal_mark_restore_journal_committed(&commitError)) {
        wq_log(@"restore recovery for %@: recovered, journal commit failed (%@)", targetBundleID, commitError);
        return [NSString stringWithFormat:WQLocalized(@"An interrupted restore of %@ was recovered, but its journal could not be committed (%@). It will be checked again at the next launch."),
                targetBundleID, commitError ?: WQLocalized(@"unknown error")];
    }
    if (!wq_portal_remove_restore_journal(&removeError)) {
        wq_log(@"restore recovery for %@: recovered, cleanup pending (%@)", targetBundleID, removeError);
        return [NSString stringWithFormat:WQLocalized(@"An interrupted restore of %@ was recovered. Its committed journal will be cleaned up at the next launch (%@)."),
                targetBundleID, removeError ?: WQLocalized(@"cleanup failed")];
    }
    wq_log(@"restore recovery for %@: OK", targetBundleID);
    return [NSString stringWithFormat:WQLocalized(@"An interrupted restore of %@ was recovered from its safety backup."), targetBundleID];
}

static void wq_portal_restore_backup(NSString *backupBundleID, NSString *targetBundleID, NSString *container,
                                     dev_t device, ino_t inode, NSString *backup, BOOL tolerateChanging,
                                     BOOL *keptChanging, BOOL *restored, NSString **title, NSString **message)
{
    if (restored) *restored = NO;
    if (keptChanging) *keptChanging = NO;
    NSArray<NSString *> *parts = nil;
    NSDictionary *manifest = nil;
    BOOL verified = NO;
    NSString *error = nil;
    if (!wq_portal_validate_backup(backup, backupBundleID, YES, &parts, &manifest, &verified, &error)) {
        *title = WQLocalized(@"Not restored");
        *message = WQLocalizedFormat(@"The backup is not safe to restore (%@). Nothing was changed.", error ?: WQLocalized(@"invalid manifest"));
        return;
    }
    if (!parts.count) {
        *title = WQLocalized(@"Not restored");
        *message = verified ? WQLocalized(@"This backup is empty (it was made while Portal had no access to the app). Restoring it would delete the app's data, so nothing was changed.")
                            : WQLocalized(@"The legacy backup is empty. Nothing was changed.");
        return;
    }
    if (!wq_portal_validate_container(container, targetBundleID, device, inode, &error)) {
        *title = WQLocalized(@"Not restored");
        *message = WQLocalizedFormat(@"The selected app container is no longer safe to use (%@). Nothing was changed.", error);
        return;
    }
    if (wq_portal_restore_journal_refuses(&error)) {
        *title = WQLocalized(@"Not restored");
        *message = WQLocalizedFormat(@"The backup is not safe to restore (%@). Nothing was changed.", error ?: WQLocalized(@"see Log"));
        return;
    }
    BOOL sourceKeptChanging = NO;
    NSString *safety = wq_portal_make_backup_tolerating(targetBundleID, container, kBackupReasonBeforeRestore, nil,
                                                        tolerateChanging, &sourceKeptChanging, ^BOOL(NSString **validationError) {
        return wq_portal_validate_container(container, targetBundleID, device, inode, validationError);
    }, &error);
    if (!safety) {
        if (keptChanging) *keptChanging = sourceKeptChanging;
        *title = WQLocalized(@"Not restored");
        *message = WQLocalizedFormat(@"The current data couldn't be backed up first (%@). Nothing was changed.", error ?: WQLocalized(@"see Log"));
        return;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [@"PortalRestore-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *stageError = nil;
    BOOL staged = [fm createDirectoryAtPath:staging withIntermediateDirectories:NO attributes:nil error:&stageError];
    for (NSString *part in parts) {
        if (!staged) break;
        staged = wq_portal_copy_part_and_verify([backup stringByAppendingPathComponent:part],
                                                [staging stringByAppendingPathComponent:part], NULL, &error);
    }
    if (!staged ||
        !wq_portal_validate_backup_hashes_accepting(staging, parts, manifest, nil, &error) ||
        !wq_portal_validate_container(container, targetBundleID, device, inode, &error) ||
        !wq_portal_begin_restore_journal(targetBundleID, backupBundleID, container, backup, safety, device, inode, &error)) {
        [fm removeItemAtPath:staging error:nil];
        NSString *unusedError = nil;
        if (!wq_delete_backup(safety, &unusedError))
            wq_log(@"restore %@: couldn't remove the unused before-restore backup %@ (%@)", targetBundleID,
                   safety.lastPathComponent, unusedError);
        *title = WQLocalized(@"Not restored");
        *message = WQLocalizedFormat(@"The backup is not safe to restore (%@). Nothing was changed.",
                                     error ?: stageError.localizedDescription ?: WQLocalized(@"The selected backup changed before restore"));
        return;
    }
    BOOL ok = YES;
    NSDictionary *restorePlan = WQRestorePlan([parts containsObject:@"Documents"], [parts containsObject:@"Library"]);
    BOOL purgeMissing = manifest != nil && WQAppsSupportRestorePurgesMissingPart(manifest[@"Reason"]);
    for (NSString *part in WQAppsSupportBackupParts(targetBundleID)) {
        if (!ok) break;
        NSString *src = [staging stringByAppendingPathComponent:part];
        NSString *dst = wq_portal_part_path(container, part);
        if (!wq_portal_validate_container(container, targetBundleID, device, inode, &error)) {
            ok = NO;
            break;
        }
        if ([restorePlan[part] boolValue]) {
            BOOL installed = wq_portal_install_part(src, dst, NO, &error);
            if (!installed && tolerateChanging) {
                wq_log(@"restore %@: %@ did not hold still (%@); installing the backup over it", targetBundleID, part, error ?: @"no reason");
                error = nil;
                installed = wq_portal_install_part(src, dst, YES, &error);
            }
            if (!installed) { ok = NO; break; }
        } else if (!purgeMissing) {
            wq_log(@"restore %@: the backup holds no %@; the app's %@ is left as it is", targetBundleID, part, part);
        } else if (!wq_portal_empty_part(dst, NO, &error)) {
            if (!tolerateChanging) { ok = NO; break; }
            error = nil;
            (void)wq_portal_empty_part(dst, YES, &error);
        }
    }
    [fm removeItemAtPath:staging error:nil];
    if (ok && !wq_portal_validate_container(container, targetBundleID, device, inode, &error)) ok = NO;
    if (ok) {
        NSString *commitError = nil;
        NSString *removeError = nil;
        if (wq_portal_mark_restore_journal_committed(&commitError)) {
            BOOL removed = wq_portal_remove_restore_journal(&removeError);
            if (!removed) wq_log(@"restore %@: journal cleanup pending (%@)", targetBundleID, removeError);
            wq_log(@"restore %@ from %@: OK", targetBundleID, backup.lastPathComponent);
            *title = WQLocalized(@"Restored");
            if (restored) *restored = YES;
            NSString *cleanup = removed ? @"" : WQLocalized(@" The recovery journal is committed and will be cleaned up at the next launch.");
            *message = WQLocalizedFormat(@"Open the app to use the restored Documents and Library. The data from before is kept as backup %@; tmp was not changed. Keep the app closed during this operation.%@",
                                         safety.lastPathComponent, cleanup);
            return;
        }
        error = WQLocalizedFormat(@"The restore finished, but its recovery journal could not be committed (%@)", commitError);
    }
    wq_log(@"restore %@ from %@: FAILED (%@), rolling back", targetBundleID, backup.lastPathComponent, error);
    NSString *rollbackError = nil;
    BOOL rolledBack = wq_portal_rollback_safety(container, targetBundleID, safety, device, inode, &rollbackError);
    NSString *cleanupError = nil;
    BOOL cleared = NO;
    if (rolledBack) cleared = wq_portal_finish_restore_journal(&cleanupError);
    if (!rolledBack) cleanupError = @"kept for recovery at the next launch";
    wq_log(@"restore %@: rollback %@, journal %@", targetBundleID,
           rolledBack ? @"OK" : @"FAILED", cleared ? @"cleared" : cleanupError);
    *title = WQLocalized(@"Restore failed");
    *message = rolledBack
        ? WQVerbatim(WQLocalizedFormat(@"%@. The previous data was put back.%@", error ?: WQLocalized(@"Some files couldn't be written"),
           cleared ? @"" : WQLocalized(@" Recovery will run again at the next launch because the journal could not be removed.")))
        : WQVerbatim(WQLocalizedFormat(@"%@, and putting the previous data back also failed (%@). It is in backup %@; see the Log.%@",
           error ?: WQLocalized(@"Some files couldn't be written"), rollbackError ?: WQLocalized(@"see Log"), safety.lastPathComponent,
           cleared ? @"" : WQLocalized(@" Recovery will run again at the next launch.")));
}

#pragma mark - Pending restores

static NSString *wq_portal_pending_restores_path(void)
{
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [[support stringByAppendingPathComponent:@"PortalAppBackups"] stringByAppendingPathComponent:kPendingRestoresFilename];
}

static NSMutableDictionary *wq_portal_load_pending_restores(void)
{
    NSString *path = wq_portal_pending_restores_path();
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfFile:path];
    return [stored isKindOfClass:NSDictionary.class] ? [stored mutableCopy] : [NSMutableDictionary new];
}

static BOOL wq_portal_save_pending_restores(NSDictionary *restores)
{
    NSString *path = wq_portal_pending_restores_path();
    if (![NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                  withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    return [restores writeToFile:path atomically:YES];
}

#pragma mark - Manager

@implementation PortalAppBackupManager {
    dispatch_queue_t _io;
}

+ (instancetype)shared
{
    static PortalAppBackupManager *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [PortalAppBackupManager new]; });
    return shared;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _io = dispatch_queue_create("com.wsfteam.portal.appbackups", DISPATCH_QUEUE_SERIAL);
        wq_set_container_label_resolver(wq_bundle_id_for_container);
        wq_set_group_label_resolver(wq_group_id_for_container);
        wq_set_container_list_provider(wq_ls_container_paths);
    }
    return self;
}

- (NSArray<NSDictionary<NSString *, id> *> *)installedApps
{
    if (!wq_display_names_loaded()) wq_load_display_names();
    NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, id> *> *apps = [NSMutableDictionary new];
    for (NSString *container in wq_ls_container_paths(nil) ?: @[]) {
        if (![container hasPrefix:@"/private/var/mobile/Containers/Data/Application/"]) continue;
        NSString *bundleID = wq_bundle_id_for_container(container);
        if (!bundleID.length) bundleID = wq_container_label(container);
        if (!WQAppsSupportBundleIDValid(bundleID)) continue;
        NSMutableDictionary<NSString *, id> *app = apps[bundleID];
        if (!app) {
            app = [NSMutableDictionary new];
            app[@"BundleID"] = bundleID;
            app[@"Container"] = container;
            NSDictionary *info = wq_portal_app_info_for_bundle(bundleID);
            NSString *name = wq_display_name(bundleID);
            if (![name isKindOfClass:NSString.class] || !name.length) name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"];
            if (![name isKindOfClass:NSString.class] || !name.length) name = bundleID;
            app[@"Name"] = name;
            app[@"Version"] = info[@"CFBundleShortVersionString"] ?: @"";
            app[@"Build"] = info[@"CFBundleVersion"] ?: @"";
            apps[bundleID] = app;
        } else if (![(NSString *)app[@"Container"] length]) {
            app[@"Container"] = container;
        }
    }
    return [apps.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary<NSString *, id> *a, NSDictionary<NSString *, id> *b) {
        return [a[@"Name"] localizedCaseInsensitiveCompare:b[@"Name"]];
    }];
}

- (NSArray<PortalAppBackup *> *)backupsForBundleID:(NSString *)bundleID
{
    NSString *root = wq_portal_app_backup_root_for_bundle(bundleID);
    if (!root.length) return @[];
    return wq_portal_backups_in_root(root, bundleID, NO);
}

- (NSArray<PortalAppBackup *> *)allBackups
{
    NSString *root = wq_app_backup_root();
    NSArray *bundleDirs = [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil] ?: @[];
    NSMutableArray<PortalAppBackup *> *out = [NSMutableArray new];
    for (NSString *bundleDirName in bundleDirs) {
        if ([bundleDirName hasPrefix:@"."]) continue;
        NSString *bundleRoot = [root stringByAppendingPathComponent:bundleDirName];
        [out addObjectsFromArray:wq_portal_backups_in_root(bundleRoot, bundleDirName, YES)];
    }
    [out sortUsingComparator:^NSComparisonResult(PortalAppBackup *a, PortalAppBackup *b) {
        return WQAppsSupportCompareBackupMetadata(b.created, b.sequence, b.path.lastPathComponent,
                                                  a.created, a.sequence, a.path.lastPathComponent);
    }];
    return out;
}

- (void)backupAppWithBundleID:(NSString *)bundleID
                         name:(nullable NSString *)name
                       version:(nullable NSString *)version
                    completion:(void (^)(NSString * _Nullable path, NSError * _Nullable error))completion
{
    dispatch_async(_io, ^{
        NSString *error = nil;
        dev_t device = 0;
        ino_t inode = 0;
        NSString *container = wq_portal_find_container(bundleID, &device, &inode, &error);
        NSString *path = nil;
        if (container) {
            NSDictionary *info = wq_portal_app_info_for_bundle(bundleID);
            NSString *appName = name.length ? name : (info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"]);
            NSString *appVersion = version.length ? version : info[@"CFBundleShortVersionString"];
            NSMutableDictionary *extra = [NSMutableDictionary new];
            if ([appName isKindOfClass:NSString.class] && [(NSString *)appName length]) extra[@"AppName"] = appName;
            if ([appVersion isKindOfClass:NSString.class] && [(NSString *)appVersion length]) extra[@"AppVersion"] = appVersion;
            if ([info[@"CFBundleVersion"] isKindOfClass:NSString.class]) extra[@"AppBuild"] = info[@"CFBundleVersion"];
            path = wq_portal_make_backup_tolerating(bundleID, container, kBackupReasonUser,
                                                    extra.count ? extra : nil, NO, NULL,
                                                    ^BOOL(NSString **validationError) {
                return wq_portal_validate_container(container, bundleID, device, inode, validationError);
            }, &error);
        }
        NSError *nsError = path ? nil : wq_portal_error(error);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(path, nsError); });
    });
}

- (void)restoreBackupAtPath:(NSString *)backupPath
              targetBundleID:(NSString *)targetBundleID
                  completion:(void (^)(BOOL restored, NSString * _Nullable title, NSString * _Nullable message, NSError * _Nullable error))completion
{
    dispatch_async(_io, ^{
        // The manifest declares which app the backup belongs to; the target is
        // the installed container it will be written into (they may differ
        // when a signed app uses a custom identifier).
        NSArray<NSString *> *parts = nil;
        NSDictionary *manifest = nil;
        BOOL verified = NO;
        NSString *validationError = nil;
        NSString *backupBundleID = nil;
        struct stat manifestStat;
        NSString *manifestFile = [backupPath stringByAppendingPathComponent:kBackupManifest];
        NSDictionary *rawManifest = lstat(manifestFile.fileSystemRepresentation, &manifestStat) == 0 && S_ISREG(manifestStat.st_mode)
            ? [NSDictionary dictionaryWithContentsOfFile:manifestFile] : nil;
        id declared = [rawManifest isKindOfClass:NSDictionary.class] ? rawManifest[@"BundleID"] : nil;
        if ([declared isKindOfClass:NSString.class] && WQAppsSupportBundleIDValid(declared)) {
            backupBundleID = declared;
        } else {
            backupBundleID = targetBundleID;
        }
        if (!wq_portal_validate_backup(backupPath, backupBundleID, YES, &parts, &manifest, &verified, &validationError)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, WQLocalized(@"Not restored"),
                           WQLocalizedFormat(@"The backup is not safe to restore (%@). Nothing was changed.", validationError ?: WQLocalized(@"invalid manifest")),
                           wq_portal_error(validationError));
            });
            return;
        }

        dev_t device = 0;
        ino_t inode = 0;
        NSString *findError = nil;
        NSString *container = wq_portal_find_container(targetBundleID, &device, &inode, &findError);
        if (!container) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, WQLocalized(@"Not restored"), findError, wq_portal_error(findError));
            });
            return;
        }

        BOOL restored = NO, keptChanging = NO;
        NSString *title = nil, *message = nil;
        wq_portal_restore_backup(backupBundleID, targetBundleID, container, device, inode, backupPath,
                                 NO, &keptChanging, &restored, &title, &message);
        NSError *error = restored ? nil : wq_portal_error(message);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(restored, title, message, error); });
    });
}

- (void)scheduleRestoreForBackupPath:(NSString *)backupPath targetBundleID:(NSString *)targetBundleID
{
    if (!backupPath.length || !WQAppsSupportBundleIDValid(targetBundleID)) return;
    NSMutableDictionary *restores = wq_portal_load_pending_restores();
    NSString *backupBundleID = targetBundleID;
    NSDictionary *manifest = wq_portal_backup_manifest(backupPath);
    id declared = manifest[@"BundleID"];
    if ([declared isKindOfClass:NSString.class]) backupBundleID = declared;
    restores[targetBundleID] = @{
        @"BackupPath": backupPath,
        @"BackupBundleID": backupBundleID,
        @"Created": NSDate.date
    };
    wq_portal_save_pending_restores(restores);
}

- (nullable NSDictionary<NSString *, id> *)pendingRestoreForBundleID:(NSString *)bundleID
{
    return wq_portal_load_pending_restores()[bundleID];
}

- (NSArray<NSString *> *)pendingRestoreBundleIDs
{
    return wq_portal_load_pending_restores().allKeys;
}

- (void)clearPendingRestoreForBundleID:(NSString *)bundleID
{
    NSMutableDictionary *restores = wq_portal_load_pending_restores();
    [restores removeObjectForKey:bundleID];
    wq_portal_save_pending_restores(restores);
}

- (void)performPendingRestoreForBundleID:(NSString *)bundleID
                              completion:(void (^)(BOOL restored, NSString * _Nullable message))completion
{
    NSDictionary *pending = [self pendingRestoreForBundleID:bundleID];
    NSString *backupPath = [pending[@"BackupPath"] isKindOfClass:NSString.class] ? pending[@"BackupPath"] : nil;
    if (!backupPath.length) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, nil); });
        return;
    }
    [self restoreBackupAtPath:backupPath targetBundleID:bundleID completion:^(BOOL restored, NSString *title, NSString *message, NSError *error) {
        if (restored) [self clearPendingRestoreForBundleID:bundleID];
        completion(restored, message ?: title);
    }];
}

- (void)performPendingRestores
{
    for (NSString *bundleID in [self pendingRestoreBundleIDs]) {
        [self performPendingRestoreForBundleID:bundleID completion:^(BOOL restored, NSString *message) {
            if (message.length) wq_log(@"pending restore %@: %@", bundleID, message);
        }];
    }
}

- (void)recoverInterruptedRestores
{
    dispatch_async(_io, ^{
        NSString *message = wq_portal_recover_interrupted_restore();
        if (message.length) {
            wq_log(@"%@", message);
            dispatch_async(dispatch_get_main_queue(), ^{
                UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQLocalized(@"Restore Recovery")
                                                                               message:message
                                                                        preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:WQLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                UIWindow *keyWindow = nil;
                for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                    if (![scene isKindOfClass:UIWindowScene.class]) continue;
                    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                        if (window.isKeyWindow) { keyWindow = window; break; }
                    }
                    if (keyWindow) break;
                }
                UIViewController *top = keyWindow.rootViewController;
                while (top.presentedViewController) top = top.presentedViewController;
                [top presentViewController:alert animated:YES completion:nil];
            });
        }
    });
}

- (BOOL)deleteBackupAtPath:(NSString *)path
{
    __block BOOL ok = NO;
    dispatch_sync(_io, ^{
        ok = wq_delete_backup(path, NULL);
    });
    return ok;
}
@end
