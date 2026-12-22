// WebDAV 真协议联调 harness（macOS 编译，直接 import 同一份 LCUCWebDAV.h）。
// 用法: webdav_integration <baseURL> <username> <password> <folder>
// 依次: 错误密码 401 / testConnection / list / upload ~50MB / list /
//       verifySize(含错误大小应失败) / download 比对 SHA-256 / delete(+重复删)。
// 每步打印 PASS/FAIL 与进度回调次数，退出码 0=全过。
// 环境变量: LCUC_WEBDAV_MODE=cert-error 只验自签证书被拒；=timeout 只验超时报错。
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import "../LCUCWebDAV.h"

static int fails = 0;
static void Report(BOOL ok, NSString *step, NSString *detail) {
    printf("%s %s%s%s\n", ok ? "PASS" : "FAIL", step.UTF8String,
           detail.length ? " — " : "", detail.UTF8String ?: "");
    fflush(stdout);
    if (!ok) fails++;
}
// done 回调在主线程：泵 runloop 等待，不能阻塞主线程等信号量。
static BOOL WaitDone(BOOL *done, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!*done && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return *done;
}
static NSString *SHA256OfFile(NSString *path) {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return nil;
    CC_SHA256_CTX ctx; CC_SHA256_Init(&ctx);
    while (YES) { @autoreleasepool {
        NSData *chunk = [fh readDataOfLength:1 << 20];
        if (!chunk.length) break;
        CC_SHA256_Update(&ctx, chunk.bytes, (CC_LONG)chunk.length);
    } }
    [fh closeFile];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}
// 生成 ~50MB 确定性伪随机文件（不可压缩，进度/传输真实）。
static BOOL GenerateFile(NSString *path, unsigned long long size) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createFileAtPath:path contents:nil attributes:nil];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) return NO;
    NSMutableData *chunk = [NSMutableData dataWithLength:1 << 20];
    unsigned long long state = 0x9E3779B97F4A7C15ULL, written = 0;
    while (written < size) { @autoreleasepool {
        unsigned char *bytes = chunk.mutableBytes;
        for (NSUInteger i = 0; i < chunk.length; i += 8) {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17;
            memcpy(bytes + i, &state, 8);
        }
        NSUInteger n = (NSUInteger)MIN((unsigned long long)chunk.length, size - written);
        [fh writeData:[chunk subdataWithRange:NSMakeRange(0, n)]];
        written += n;
    } }
    [fh closeFile];
    return [fm attributesOfItemAtPath:path error:nil].fileSize == size;
}

int main(int argc, const char *argv[]) { @autoreleasepool {
    if (argc < 5) {
        fprintf(stderr, "usage: %s <baseURL> <username> <password> <folder>\n", argv[0]);
        return 2;
    }
    NSString *baseURL = @(argv[1]), *user = @(argv[2]), *pass = @(argv[3]), *folder = @(argv[4]);
    NSString *mode = NSProcessInfo.processInfo.environment[@"LCUC_WEBDAV_MODE"] ?: @"";
    NSDictionary *cfg = @{@"url": baseURL, @"username": user, @"password": pass, @"folder": folder};
    printf("WebDAV integration: %s folder=%s mode=%s\n", baseURL.UTF8String,
           folder.UTF8String, mode.length ? mode.UTF8String : "full");
    fflush(stdout);

    if ([mode isEqual:@"cert-error"] || [mode isEqual:@"timeout"]) {
        LCUCWebDAVClient *client = [[LCUCWebDAVClient alloc] initWithConfig:cfg];
        __block BOOL done = NO, ok = NO; __block NSString *error = nil;
        NSDate *start = [NSDate date];
        [client testConnection:^(BOOL o, NSString *e) { ok = o; error = e; done = YES; }];
        BOOL finished = WaitDone(&done, 90);
        NSTimeInterval elapsed = -start.timeIntervalSinceNow;
        BOOL expect = finished && !ok && error.length &&
            ([mode isEqual:@"cert-error"]
                ? [error containsString:@"证书"]
                : [error containsString:@"超时"]);
        Report(expect, mode, [NSString stringWithFormat:@"%.1fs error=%@",
            elapsed, error ?: @"(none)"]);
        printf("RESULT: %s\n", fails ? "FAIL" : "PASS");
        return fails ? 1 : 0;
    }

    // 1) 错误密码必须 401/认证失败（且错误文案不含真密码）
    {
        NSDictionary *badCfg = @{@"url": baseURL, @"username": user,
                                 @"password": @"wrong-password-xyz", @"folder": folder};
        LCUCWebDAVClient *bad = [[LCUCWebDAVClient alloc] initWithConfig:badCfg];
        __block BOOL done = NO, ok = YES; __block NSString *error = nil;
        [bad testConnection:^(BOOL o, NSString *e) { ok = o; error = e; done = YES; }];
        BOOL finished = WaitDone(&done, 60);
        Report(finished && !ok && error.length && ![error containsString:pass] &&
               ([error containsString:@"401"] || [error containsString:@"认证"]),
               @"wrong-password-401", error);
    }

    LCUCWebDAVClient *client = [[LCUCWebDAVClient alloc] initWithConfig:cfg];

    // 2) testConnection（文件夹不存在时应 MKCOL 多级建好，含中文/空格路径）
    {
        __block BOOL done = NO, ok = NO; __block NSString *error = nil;
        [client testConnection:^(BOOL o, NSString *e) { ok = o; error = e; done = YES; }];
        Report(WaitDone(&done, 60) && ok, @"testConnection(+MKCOL)", error);
        if (fails > 1) { printf("RESULT: FAIL (abort)\n"); return 1; }
    }
    // 3) list（初始）
    {
        __block BOOL done = NO; __block NSArray *entries = nil; __block NSString *error = nil;
        [client listBackups:^(NSArray *e, NSString *err) { entries = e; error = err; done = YES; }];
        BOOL ok = WaitDone(&done, 60) && !error && entries != nil;
        Report(ok, @"list-initial",
               [NSString stringWithFormat:@"count=%lu %@", (unsigned long)entries.count, error ?: @""]);
    }

    // 准备 ~50MB 本地文件，文件名带当前时间戳避免与旧包撞名
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"SideStoreLiveContainerBackup-%@.zip",
                      [df stringFromDate:[NSDate date]]];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lcuc-webdav-it-%d", NSProcessInfo.processInfo.processIdentifier]];
    NSString *localPath = [tmpDir stringByAppendingPathComponent:name];
    NSString *downloadPath = [tmpDir stringByAppendingPathComponent:@"downloaded.zip"];
    const unsigned long long fileSize = 50ULL * 1024 * 1024 + 12345;
    BOOL generated = GenerateFile(localPath, fileSize);
    NSString *localHash = generated ? SHA256OfFile(localPath) : nil;
    Report(generated && localHash.length == 64, @"generate-50MB",
           [NSString stringWithFormat:@"%llu bytes sha256=%@", fileSize, localHash ?: @"-"]);
    if (!generated) return 1;

    // 4) upload（进度回调必须有）
    {
        __block BOOL done = NO, ok = NO; __block NSString *error = nil;
        __block NSUInteger progressCount = 0;
        __block unsigned long long lastSent = 0, lastTotal = 0;
        NSDate *start = [NSDate date];
        [client uploadFile:localPath filename:name
            progress:^(unsigned long long sent, unsigned long long total) {
                progressCount++; lastSent = sent; lastTotal = total;
            }
            done:^(BOOL o, NSString *e) { ok = o; error = e; done = YES; }];
        BOOL finished = WaitDone(&done, 600);
        Report(finished && ok && progressCount > 0 && lastSent == fileSize && lastTotal == fileSize,
               @"upload-50MB",
               [NSString stringWithFormat:@"%.1fs progressCallbacks=%lu sent=%llu/%llu %@",
                   -start.timeIntervalSinceNow, (unsigned long)progressCount,
                   lastSent, lastTotal, error ?: @""]);
    }
    // 5) list 应包含刚上传的包且大小一致、排在最前（最新时间戳）
    {
        __block BOOL done = NO; __block NSArray *entries = nil; __block NSString *error = nil;
        [client listBackups:^(NSArray *e, NSString *err) { entries = e; error = err; done = YES; }];
        BOOL finished = WaitDone(&done, 60);
        NSDictionary *found = nil;
        for (NSDictionary *e in entries) if ([e[@"name"] isEqual:name]) found = e;
        Report(finished && !error && found &&
               [found[@"size"] unsignedLongLongValue] == fileSize &&
               [entries.firstObject[@"name"] isEqual:name],
               @"list-after-upload",
               [NSString stringWithFormat:@"count=%lu size=%@ modified=%@ %@",
                   (unsigned long)entries.count, found[@"size"], found[@"modified"], error ?: @""]);
    }
    // 6) verifyRemoteSize：正确大小通过、错误大小必须失败
    {
        __block BOOL done = NO, ok = NO; __block NSString *error = nil;
        [client verifyRemoteSize:name expected:fileSize
                            done:^(BOOL o, NSString *e) { ok = o; error = e; done = YES; }];
        Report(WaitDone(&done, 60) && ok, @"verifySize", error);
        __block BOOL done2 = NO, ok2 = YES; __block NSString *error2 = nil;
        [client verifyRemoteSize:name expected:fileSize + 1
                            done:^(BOOL o, NSString *e) { ok2 = o; error2 = e; done2 = YES; }];
        Report(WaitDone(&done2, 60) && !ok2 && error2.length, @"verifySize-mismatch-rejected", error2);
    }
    // 7) download + SHA-256 比对
    {
        __block BOOL done = NO, ok = NO; __block NSString *error = nil;
        __block NSUInteger progressCount = 0;
        __block unsigned long long lastGot = 0, lastTotal = 0;
        NSDate *start = [NSDate date];
        [client downloadFile:name toPath:downloadPath
            progress:^(unsigned long long got, unsigned long long total) {
                progressCount++; lastGot = got; lastTotal = total;
            }
            done:^(BOOL o, NSString *e) { ok = o; error = e; done = YES; }];
        BOOL finished = WaitDone(&done, 600);
        NSString *remoteHash = (finished && ok) ? SHA256OfFile(downloadPath) : nil;
        unsigned long long gotSize =
            [NSFileManager.defaultManager attributesOfItemAtPath:downloadPath error:nil].fileSize;
        Report(finished && ok && progressCount > 0 && gotSize == fileSize &&
               [remoteHash isEqual:localHash],
               @"download+sha256",
               [NSString stringWithFormat:@"%.1fs progressCallbacks=%lu got=%llu/%llu sha256=%@ %@",
                   -start.timeIntervalSinceNow, (unsigned long)progressCount,
                   lastGot, lastTotal, remoteHash ?: @"-", error ?: @""]);
    }
    // 8) delete + 重复 delete（404 视为成功）+ list 不再包含
    {
        __block BOOL done = NO, ok = NO; __block NSString *error = nil;
        [client deleteFile:name done:^(BOOL o, NSString *e) { ok = o; error = e; done = YES; }];
        Report(WaitDone(&done, 60) && ok, @"delete", error);
        __block BOOL done2 = NO, ok2 = NO; __block NSString *error2 = nil;
        [client deleteFile:name done:^(BOOL o, NSString *e) { ok2 = o; error2 = e; done2 = YES; }];
        Report(WaitDone(&done2, 60) && ok2, @"delete-again-404-ok", error2);
        __block BOOL done3 = NO; __block NSArray *entries = nil; __block NSString *error3 = nil;
        [client listBackups:^(NSArray *e, NSString *err) { entries = e; error3 = err; done3 = YES; }];
        BOOL finished = WaitDone(&done3, 60);
        BOOL stillThere = NO;
        for (NSDictionary *e in entries) if ([e[@"name"] isEqual:name]) stillThere = YES;
        Report(finished && !error3 && !stillThere, @"list-after-delete", error3);
    }

    [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
    printf("RESULT: %s (%d failure%s)\n", fails ? "FAIL" : "PASS", fails, fails == 1 ? "" : "s");
    return fails ? 1 : 0;
} }
