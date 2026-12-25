//
//  UniversalBridge.m
//  Win97
//
//  纯 C 小包装：把通用档的 ObjC 接口包成 JSON 字符串进出，Swift 侧用
//  @_silgen_name 直接调（照 DirectWriteShim 的规矩，不进桥接头）。
//  通用档本体在 UniversalShim.m/.h（GPL-3.0，原样未改）。
//
//  约定：所有返回值指向静态缓冲，**下次调用前有效**；本通道只在
//  单个后台任务里顺序调用，不做跨线程并发。
//

#import "UniversalShim.h"
#import <Foundation/Foundation.h>

// Swift 侧提供的直写入口（UniversalChannel.swift 里 @_cdecl 导出）：
// 通用档的日志行不经缓冲直接进安装日志文件，进程崩在领权里时
// 已打的行也还在文件里，能定位崩在哪一句。
extern void win97_install_log_append(const char *line);

#pragma mark - 日志缓冲

// 通用档的 logger block 可能在 XPC 线程回调，加锁攒进静态串，
// Swift 侧用 hd0_drain_logs 取走新行（取走即清空）。
static NSMutableString *gLogBuf = nil;
static NSLock *gLogLock = nil;

static void HDLogEnsure(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLogBuf = [NSMutableString new];
        gLogLock = [NSLock new];
        hd_set_logger(^(NSString *line) {
            [gLogLock lock];
            [gLogBuf appendFormat:@"%@\n", line ?: @""];
            [gLogLock unlock];
            win97_install_log_append(
                [NSString stringWithFormat:@"win97: %@", line ?: @""].UTF8String);
        });
    });
}

__attribute__((visibility("default"), used))
const char *hd0_drain_logs(void) {
    HDLogEnsure();
    [gLogLock lock];
    static NSString *keep = nil;
    keep = ([gLogBuf length] ? [gLogBuf copy] : @"");
    [gLogBuf setString:@""];
    [gLogLock unlock];
    return keep.UTF8String ?: "";
}

#pragma mark - JSON 出入口

// NSData 不是合法 JSON 值，先递归转成 base64 字符串再序列化。
static id HDJSONSafe(id v) {
    if ([v isKindOfClass:NSData.class]) {
        return [v base64EncodedStringWithOptions:0];
    }
    if ([v isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        [v enumerateKeysAndObjectsUsingBlock:^(id k, id obj, BOOL *stop) {
            if ([k isKindOfClass:NSString.class]) m[k] = HDJSONSafe(obj);
        }];
        return m;
    }
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *a = [NSMutableArray array];
        for (id obj in v) [a addObject:HDJSONSafe(obj)];
        return a;
    }
    return v;
}

// 返回值指向静态 NSString 的内部缓冲，下次调用前有效。
static const char *HDJSONOut(id obj) {
    static NSString *keep = nil;
    @try {
        id safe = HDJSONSafe(obj);
        if (safe && [NSJSONSerialization isValidJSONObject:safe]) {
            NSData *d = [NSJSONSerialization dataWithJSONObject:safe options:0 error:nil];
            keep = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        } else {
            keep = nil;
        }
    } @catch (NSException *e) {
        keep = nil;
    }
    if (!keep) keep = @"{\"ok\":false,\"error\":\"bridge: 结果序列化失败\"}";
    return keep.UTF8String ?: "{}";
}

static const char *HDJSONPath(NSDictionary *(*fn)(NSString *), const char *path) {
    @try {
        return HDJSONOut(fn(@(path ?: "")));
    } @catch (NSException *e) {
        return HDJSONOut(@{ @"ok": @NO, @"error": [NSString stringWithFormat:@"bridge exception: %@", e.reason] });
    }
}

#pragma mark - C 接口

// 每个入口先确保 logger 已接上：否则首次 connect 期间产生的诊断行
// （dlopen 结果、连接建立、断开、代理错误）只进 stdout，进不了日志缓冲，
// Swift 侧 drainLogs 永远取不到——上一轮真机日志全黑就是这个原因。
__attribute__((visibility("default"), used))
const char *hd0_connect(void) {
    HDLogEnsure();
    @try {
        return HDJSONOut(hd_connect());
    } @catch (NSException *e) {
        return HDJSONOut(@{ @"ok": @NO, @"error": [NSString stringWithFormat:@"bridge exception: %@", e.reason] });
    }
}

__attribute__((visibility("default"), used))
const char *hd0_canary(void) {
    HDLogEnsure();
    @try {
        // 堆体检：现造几个对象按 %@ 格式化一遍。领权崩溃是格式化堆对象时
        // isa 校验失败（PAC trap）；如果这里也崩，说明堆在进通道前就坏了
        // （嫌疑落在备料/导入段）；这里活着而领权崩，嫌疑收敛到领权的
        // XPC 回复对象本身。
        NSArray *a = @[@"canary-a", @"canary-b"];
        NSString *s = [NSString stringWithFormat:@"%@|%@|%lu|%@",
                       @"canary", a, (unsigned long)a.count, [NSDate date]];
        NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
        return HDJSONOut(@{ @"ok": @YES, @"echoLen": @(d.length) });
    } @catch (NSException *e) {
        return HDJSONOut(@{ @"ok": @NO, @"error": [NSString stringWithFormat:@"canary: %@", e.reason] });
    }
}

__attribute__((visibility("default"), used))
const char *hd0_reset_connection(void) {
    HDLogEnsure();
    hd_reset_connection();
    return HDJSONOut(@{ @"ok": @YES });
}

__attribute__((visibility("default"), used))
const char *hd0_signing_info(void) {
    HDLogEnsure();
    @try {
        return HDJSONOut(hd_signing_info());
    } @catch (NSException *e) {
        return HDJSONOut(@{ @"ok": @NO, @"error": [NSString stringWithFormat:@"bridge exception: %@", e.reason] });
    }
}

__attribute__((visibility("default"), used))
const char *hd0_grant(const char *path) {
    HDLogEnsure();
    return HDJSONPath(hd_grant, path);
}

__attribute__((visibility("default"), used))
const char *hd0_photos_grant(const char *path) {
    HDLogEnsure();
    return HDJSONPath(hd_photos_grant, path);
}

__attribute__((visibility("default"), used))
const char *hd0_fid_grant(const char *path) {
    HDLogEnsure();
    return HDJSONPath(hd_fid_grant, path);
}

__attribute__((visibility("default"), used))
const char *hd0_status(const char *path) {
    return HDJSONPath(hd_status, path);
}

__attribute__((visibility("default"), used))
const char *hd0_export_token(const char *path) {
    HDLogEnsure();
    return HDJSONPath(hd_export_token, path);
}

__attribute__((visibility("default"), used))
const char *hd0_export_token_route(const char *path, const char *route) {
    HDLogEnsure();
    @try {
        return HDJSONOut(hd_export_token_route(@(path ?: ""), @(route ?: "")));
    } @catch (NSException *e) {
        return HDJSONOut(@{ @"ok": @NO, @"error": [NSString stringWithFormat:@"bridge exception: %@", e.reason] });
    }
}

__attribute__((visibility("default"), used))
const char *hd0_import_token(const char *path, const char *token) {
    HDLogEnsure();
    @try {
        return HDJSONOut(hd_import_token(@(path ?: ""), @(token ?: "")));
    } @catch (NSException *e) {
        return HDJSONOut(@{ @"ok": @NO, @"error": [NSString stringWithFormat:@"bridge exception: %@", e.reason] });
    }
}

__attribute__((visibility("default"), used))
const char *hd0_issue_token(const char *path) {
    HDLogEnsure();
    return HDJSONPath(hd_issue_token, path);
}
