#pragma once
#import <Foundation/Foundation.h>
// WebDAV 备份核心（Foundation only，iOS 15+ / macOS 可编译）。
// 配置 cfg：@{@"url": 服务器地址(可含路径), @"username": ..., @"password": ...,
//             @"folder": 远程文件夹(可空/多级)}。
// 密码只用于 NSURLSession 认证 challenge，绝不进 URL / 请求头 / 日志 / 错误文案；
// cfg.url 里若误带 userinfo 也会剥掉。证书走系统默认校验，不绕过。
// 注意：本头含 @implementation，只能被一个 .m 引入（与项目其它单 TU 头一致）。

static NSString *LCUCWDStr(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }

// 逐分量 percent-encode：只放行 unreserved，中文/空格/#/? 等一律编码。
static NSString *LCUCWDEncodeComp(NSString *c) {
    static NSCharacterSet *allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    });
    return [c stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}
// 路径拆分量：丢空/./..（防逃逸出配置目录）。decode=YES 时先解码再编码，
// 使已编码与未编码的中文路径都归一、不会二次编码。
static NSArray<NSString *> *LCUCWDComponents(NSString *path, BOOL decode) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *c in [LCUCWDStr(path) componentsSeparatedByString:@"/"]) {
        if (!c.length || [c isEqual:@"."] || [c isEqual:@".."]) continue;
        NSString *v = decode ? (c.stringByRemovingPercentEncoding ?: c) : c;
        if (v.length) [out addObject:v];
    }
    return out;
}
// 解析 cfg.url -> scheme/authority/base 路径分量。无 scheme 时按 https 补。
static BOOL LCUCWDParseBase(NSDictionary *cfg, NSString **schemeOut,
                            NSString **authorityOut, NSArray **baseOut) {
    NSString *url = [LCUCWDStr(cfg[@"url"])
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!url.length) return NO;
    if (![url containsString:@"://"]) url = [@"https://" stringByAppendingString:url];
    NSRange sep = [url rangeOfString:@"://"];
    NSString *scheme = [url substringToIndex:sep.location].lowercaseString;
    if (![scheme isEqual:@"http"] && ![scheme isEqual:@"https"]) return NO;
    NSString *rest = [url substringFromIndex:sep.location + 3];
    NSRange slash = [rest rangeOfString:@"/"];
    NSString *authority = slash.location == NSNotFound ? rest : [rest substringToIndex:slash.location];
    NSString *path = slash.location == NSNotFound ? @"" : [rest substringFromIndex:slash.location];
    // 剥 userinfo（防密码进 URL）与 query/fragment（服务器地址不应带）
    NSRange at = [authority rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location != NSNotFound) authority = [authority substringFromIndex:at.location + 1];
    for (NSString *mark in @[@"?", @"#"]) {
        NSRange r = [path rangeOfString:mark];
        if (r.location != NSNotFound) path = [path substringToIndex:r.location];
    }
    authority = [authority stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSString *host = authority;
    if ([host hasPrefix:@"["]) { // IPv6
        NSRange close = [host rangeOfString:@"]"];
        if (close.location == NSNotFound) return NO;
        host = [host substringWithRange:NSMakeRange(1, close.location - 1)];
    } else {
        NSRange colon = [host rangeOfString:@":"];
        if (colon.location != NSNotFound) host = [host substringToIndex:colon.location];
    }
    if (!host.length || [authority containsString:@" "]) return NO;
    if (schemeOut) *schemeOut = scheme;
    if (authorityOut) *authorityOut = authority;
    if (baseOut) *baseOut = LCUCWDComponents(path, YES);
    return YES;
}
static NSURL *LCUCWDBuildURL(NSString *scheme, NSString *authority,
                             NSArray<NSString *> *comps, BOOL trailingSlash) {
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@://%@", scheme, authority];
    for (NSString *c in comps) [s appendFormat:@"/%@", LCUCWDEncodeComp(c)];
    if (trailingSlash || !comps.count) [s appendString:@"/"];
    return [NSURL URLWithString:s];
}
// filename nil = 文件夹 URL（尾斜杠）；非 nil = 文件 URL。地址无效返回 nil。
static NSURL *LCUCWebDAVURL(NSDictionary *cfg, NSString *filename) {
    NSString *scheme, *authority; NSArray *base;
    if (!LCUCWDParseBase(cfg, &scheme, &authority, &base)) return nil;
    NSMutableArray *comps = [base mutableCopy];
    [comps addObjectsFromArray:LCUCWDComponents(cfg[@"folder"], YES)];
    if (!filename) return LCUCWDBuildURL(scheme, authority, comps, YES);
    NSArray *fileComps = LCUCWDComponents(filename, NO);
    if (!fileComps.count) return nil;
    [comps addObjectsFromArray:fileComps];
    return LCUCWDBuildURL(scheme, authority, comps, NO);
}
// MKCOL 逐级 URL：只建 folder 分量（base 路径视为服务器既有端点，不动它）。
static NSArray<NSURL *> *LCUCWDFolderLevelURLs(NSDictionary *cfg) {
    NSString *scheme, *authority; NSArray *base;
    if (!LCUCWDParseBase(cfg, &scheme, &authority, &base)) return @[];
    NSMutableArray *comps = [base mutableCopy], *out = [NSMutableArray array];
    for (NSString *c in LCUCWDComponents(cfg[@"folder"], YES)) {
        [comps addObject:c];
        [out addObject:LCUCWDBuildURL(scheme, authority, comps, YES)];
    }
    return out;
}
static NSMutableURLRequest *LCUCWDRequestWithURL(NSURL *url, NSString *method) {
    if (!url) return nil;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = method.uppercaseString;
    req.timeoutInterval = 30; // 空闲超时；大文件传输中数据流动会续期
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [req setValue:@"*/*" forHTTPHeaderField:@"Accept"];
    if ([req.HTTPMethod isEqual:@"PROPFIND"]) {
        [req setValue:@"1" forHTTPHeaderField:@"Depth"];
        [req setValue:@"application/xml; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
        req.HTTPBody = [@"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            "<propfind xmlns=\"DAV:\"><prop><resourcetype/>"
            "<getcontentlength/><getlastmodified/><displayname/></prop></propfind>"
            dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([req.HTTPMethod isEqual:@"PUT"]) {
        [req setValue:@"application/octet-stream" forHTTPHeaderField:@"Content-Type"];
    }
    // 不预置 Authorization：走 challenge，兼容 Basic/Digest，密码不落请求头
    return req;
}
static NSMutableURLRequest *LCUCWebDAVRequest(NSDictionary *cfg, NSString *method, NSString *filename) {
    return LCUCWDRequestWithURL(LCUCWebDAVURL(cfg, filename), method);
}

// ---- PROPFIND 解析 ----
static long long LCUCWDParseDate(NSString *s) {
    s = [LCUCWDStr(s) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!s.length) return 0;
    if ([s rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound)
        return s.longLongValue; // 个别服务器直接给 epoch
    static NSArray<NSDateFormatter *> *formatters;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *fs = [NSMutableArray array];
        for (NSString *fmt in @[@"EEE, dd MMM yyyy HH:mm:ss zzz",   // RFC 1123
                                @"EEEE, dd-MMM-yy HH:mm:ss zzz",    // RFC 850
                                @"EEE MMM d HH:mm:ss yyyy",         // asctime
                                @"yyyy-MM-dd'T'HH:mm:ssZZZZZ",      // ISO 8601
                                @"yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ"]) {
            NSDateFormatter *df = [NSDateFormatter new];
            df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            df.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"GMT"];
            df.dateFormat = fmt;
            [fs addObject:df];
        }
        formatters = fs;
    });
    for (NSDateFormatter *df in formatters) {
        NSDate *d = [df dateFromString:s];
        if (d) return (long long)d.timeIntervalSince1970;
    }
    return 0;
}
@interface LCUCWebDAVXMLParser : NSObject <NSXMLParserDelegate>
@property (nonatomic) NSMutableArray<NSDictionary *> *entries;
@property (nonatomic) NSMutableDictionary *cur;
@property (nonatomic) NSMutableString *text;
@end
@implementation LCUCWebDAVXMLParser
- (instancetype)init {
    if ((self = [super init])) { _entries = [NSMutableArray array]; _text = [NSMutableString string]; }
    return self;
}
- (NSString *)local:(NSString *)name { return [name componentsSeparatedByString:@":"].lastObject.lowercaseString; }
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)el namespaceURI:(NSString *)ns
    qualifiedName:(NSString *)q attributes:(NSDictionary *)attrs {
    NSString *name = [self local:el]; // 兼容 d:/D:/无前缀
    if ([name isEqual:@"response"]) self.cur = [NSMutableDictionary dictionary];
    else if ([name isEqual:@"collection"] && self.cur) self.cur[@"isDir"] = @YES;
    [self.text setString:@""];
}
- (void)parser:(NSXMLParser *)p foundCharacters:(NSString *)s { [self.text appendString:s]; }
- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)el namespaceURI:(NSString *)ns qualifiedName:(NSString *)q {
    NSString *name = [self local:el];
    NSString *value = [self.text stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([name isEqual:@"response"] && self.cur) {
        NSString *href = LCUCWDStr(self.cur[@"href"]);
        NSString *decoded = href.stringByRemovingPercentEncoding ?: href;
        NSString *trimmed = decoded;
        while ([trimmed hasSuffix:@"/"] && trimmed.length > 1)
            trimmed = [trimmed substringToIndex:trimmed.length - 1];
        NSString *entryName = trimmed.lastPathComponent;
        if (!entryName.length || [entryName isEqual:@"/"]) entryName = LCUCWDStr(self.cur[@"displayname"]);
        BOOL isDir = [self.cur[@"isDir"] boolValue] || [href hasSuffix:@"/"];
        long long size = [LCUCWDStr(self.cur[@"getcontentlength"]) longLongValue];
        [self.entries addObject:@{
            @"name": entryName ?: @"", @"href": href,
            @"size": @(size > 0 ? (unsigned long long)size : 0ULL),
            @"modified": @(LCUCWDParseDate(self.cur[@"getlastmodified"])),
            @"isDir": @(isDir)}];
        self.cur = nil;
    } else if (self.cur && [@[@"href", @"displayname", @"getcontentlength", @"getlastmodified"]
                             containsObject:name] && value.length) {
        if (!self.cur[name]) self.cur[name] = value; // 多 propstat 时取首个非空
    }
    [self.text setString:@""];
}
@end
// 返回 nil = XML 解析失败（与空目录区分，防拿残缺列表做删除决策）。
static NSArray<NSDictionary *> *LCUCWDParsePropfindChecked(NSData *xml) {
    if (!xml.length) return nil;
    LCUCWebDAVXMLParser *delegate = [LCUCWebDAVXMLParser new];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:xml];
    parser.delegate = delegate;
    parser.shouldProcessNamespaces = NO;
    parser.shouldResolveExternalEntities = NO;
    return [parser parse] ? [delegate.entries copy] : nil;
}
// 条目 @{name,href,size,modified(epoch秒),isDir}；href 保留服务器原样（编码态），
// name 已 percent-decode。解析失败返回空数组。
static NSArray<NSDictionary *> *LCUCWebDAVParsePropfind(NSData *xml) {
    return LCUCWDParsePropfindChecked(xml) ?: @[];
}
// 文件名时间戳排序键（yyyyMMdd-HHmmss 数值序即时间序，与本地最新包口径一致）。
static long long LCUCWDNameTimestampKey(NSString *name) {
    NSUInteger n = name.length;
    for (NSUInteger i = 0; i + 15 <= n; i++) {
        NSString *d = [name substringWithRange:NSMakeRange(i, 8)];
        NSString *t = [name substringWithRange:NSMakeRange(i + 9, 6)];
        if ([name characterAtIndex:i + 8] != '-') continue;
        NSCharacterSet *nonDigit = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
        if ([d rangeOfCharacterFromSet:nonDigit].location != NSNotFound ||
            [t rangeOfCharacterFromSet:nonDigit].location != NSNotFound) continue;
        int mo = [d substringWithRange:NSMakeRange(4, 2)].intValue;
        int day = [d substringWithRange:NSMakeRange(6, 2)].intValue;
        int hh = [t substringToIndex:2].intValue, mm = [t substringWithRange:NSMakeRange(2, 2)].intValue;
        int ss = [t substringFromIndex:4].intValue;
        if (mo < 1 || mo > 12 || day < 1 || day > 31 || hh > 23 || mm > 59 || ss > 60) return 0;
        return d.longLongValue * 1000000LL + t.longLongValue;
    }
    return 0;
}
// 只留 SideStoreLiveContainerBackup-*.zip / LiveContainerBackup-*.zip（排除 -incomplete 与目录），
// 按文件名时间戳 > modified > 名称 新->旧。
static NSArray *LCUCWebDAVBackupEntries(NSArray *entries) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *e in entries ?: @[]) {
        if (![e isKindOfClass:NSDictionary.class]) continue;
        NSString *name = LCUCWDStr(e[@"name"]);
        if ([e[@"isDir"] boolValue]) continue;
        if (![name hasPrefix:@"SideStoreLiveContainerBackup-"] && ![name hasPrefix:@"LiveContainerBackup-"]) continue;
        if (![name.lowercaseString hasSuffix:@".zip"]) continue;
        if ([name.lowercaseString containsString:@"-incomplete"]) continue;
        [out addObject:e];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        long long ta = LCUCWDNameTimestampKey(LCUCWDStr(a[@"name"]));
        long long tb = LCUCWDNameTimestampKey(LCUCWDStr(b[@"name"]));
        if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
        long long ma = [a[@"modified"] longLongValue], mb = [b[@"modified"] longLongValue];
        if (ma != mb) return ma > mb ? NSOrderedAscending : NSOrderedDescending;
        return [LCUCWDStr(b[@"name"]) compare:LCUCWDStr(a[@"name"])];
    }];
    return out;
}

// 只留账户备份 SideStoreInfoBackup-*.json（排除 pre-restore 与目录），排序同本体包。
static NSArray *LCUCWebDAVSideloadEntries(NSArray *entries) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *e in entries ?: @[]) {
        if (![e isKindOfClass:NSDictionary.class]) continue;
        NSString *name = LCUCWDStr(e[@"name"]);
        if ([e[@"isDir"] boolValue]) continue;
        if (![name hasPrefix:@"SideStoreInfoBackup-"]) continue;
        if (![name.lowercaseString hasSuffix:@".json"]) continue;
        [out addObject:e];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        long long ta = LCUCWDNameTimestampKey(LCUCWDStr(a[@"name"]));
        long long tb = LCUCWDNameTimestampKey(LCUCWDStr(b[@"name"]));
        if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
        long long ma = [a[@"modified"] longLongValue], mb = [b[@"modified"] longLongValue];
        if (ma != mb) return ma > mb ? NSOrderedAscending : NSOrderedDescending;
        return [LCUCWDStr(b[@"name"]) compare:LCUCWDStr(a[@"name"])];
    }];
    return out;
}

// 校验不分模式：本体包与账户包合并按同一口径新->旧，取最新一份自动识别。
static NSArray *LCUCWebDAVAllBackupEntries(NSArray *entries) {
    NSMutableArray *out = [NSMutableArray arrayWithArray:LCUCWebDAVBackupEntries(entries)];
    [out addObjectsFromArray:LCUCWebDAVSideloadEntries(entries)];
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        long long ta = LCUCWDNameTimestampKey(LCUCWDStr(a[@"name"]));
        long long tb = LCUCWDNameTimestampKey(LCUCWDStr(b[@"name"]));
        if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
        long long ma = [a[@"modified"] longLongValue], mb = [b[@"modified"] longLongValue];
        if (ma != mb) return ma > mb ? NSOrderedAscending : NSOrderedDescending;
        return [LCUCWDStr(b[@"name"]) compare:LCUCWDStr(a[@"name"])];
    }];
    return out;
}

// ---- 错误文案（中文、可直接显示、含状态码、绝不含密码）----
static NSString *LCUCWDHTTPError(NSInteger status, NSString *action) {
    NSString *reason;
    switch (status) {
        case 401: reason = @"认证失败：用户名或密码不正确"; break;
        case 403: reason = @"权限不足：账号无权访问该路径"; break;
        case 404: reason = @"远程文件夹或文件不存在"; break;
        case 405: reason = @"服务器不支持该 WebDAV 操作"; break;
        case 409: reason = @"父文件夹不存在或路径冲突"; break;
        case 413: reason = @"文件过大，服务器拒绝接收"; break;
        case 423: reason = @"文件被服务器锁定"; break;
        case 507: reason = @"服务器存储空间不足"; break;
        default: reason = status >= 500 ? @"服务器内部错误，请稍后重试" : @"服务器拒绝了请求"; break;
    }
    return [NSString stringWithFormat:@"%@失败：%@（HTTP %ld）", action, reason, (long)status];
}
static NSString *LCUCWDTransportError(NSError *error, BOOL authFailed, NSString *action) {
    if (authFailed || error.code == NSURLErrorUserCancelledAuthentication)
        return [NSString stringWithFormat:@"%@失败：认证失败，用户名或密码不正确（HTTP 401）", action];
    NSString *reason;
    switch (error.code) {
        case NSURLErrorTimedOut: reason = @"连接超时，请检查服务器地址与网络"; break;
        case NSURLErrorCannotFindHost: case NSURLErrorDNSLookupFailed:
            reason = @"找不到服务器，请检查服务器地址"; break;
        case NSURLErrorCannotConnectToHost: case NSURLErrorNotConnectedToInternet:
        case NSURLErrorNetworkConnectionLost:
            reason = @"无法连接服务器，请检查网络与服务器状态"; break;
        case NSURLErrorSecureConnectionFailed: case NSURLErrorServerCertificateHasBadDate:
        case NSURLErrorServerCertificateUntrusted: case NSURLErrorServerCertificateHasUnknownRoot:
        case NSURLErrorServerCertificateNotYetValid: case NSURLErrorClientCertificateRejected:
        case NSURLErrorClientCertificateRequired:
            reason = @"证书错误：无法验证服务器证书（自签名、过期或域名不符），已取消连接"; break;
        case NSURLErrorCancelled: reason = @"操作已取消"; break;
        case NSURLErrorBadURL: case NSURLErrorUnsupportedURL: reason = @"服务器地址无效"; break;
        case NSURLErrorHTTPTooManyRedirects: reason = @"服务器重定向次数过多"; break;
        default: reason = @"网络请求失败"; break;
    }
    return [NSString stringWithFormat:@"%@失败：%@（错误 %ld）", action, reason, (long)error.code];
}

// ---- Client ----
typedef void (^LCUCWDProgress)(unsigned long long done, unsigned long long total);
typedef void (^LCUCWDPerformDone)(NSData *data, NSInteger status, NSDictionary *headers, NSString *error);

@interface LCUCWebDAVClient : NSObject <NSURLSessionTaskDelegate, NSURLSessionDataDelegate, NSURLSessionDownloadDelegate>
- (instancetype)initWithConfig:(NSDictionary *)cfg;
// entries 为已过滤排序的备份包（LCUCWebDAVBackupEntries 口径）；error 为中文原因。
- (void)listBackups:(void (^)(NSArray *entries, NSString *error))done;
- (void)listEntries:(void (^)(NSArray *entries, NSString *error))done; // 原始条目，账户备份过滤用
- (void)testConnection:(void (^)(BOOL ok, NSString *error))done;
- (void)uploadFile:(NSString *)path filename:(NSString *)name
          progress:(void (^)(unsigned long long sent, unsigned long long total))progress
              done:(void (^)(BOOL ok, NSString *error))done;
- (void)downloadFile:(NSString *)name toPath:(NSString *)dest
            progress:(void (^)(unsigned long long got, unsigned long long total))progress
                done:(void (^)(BOOL ok, NSString *error))done;
- (void)deleteFile:(NSString *)name done:(void (^)(BOOL ok, NSString *error))done;
- (void)verifyRemoteSize:(NSString *)name expected:(unsigned long long)size
                    done:(void (^)(BOOL ok, NSString *error))done;
@end

@interface LCUCWebDAVClient ()
@property (nonatomic, copy) NSDictionary *cfg;
@property (nonatomic) NSURLSession *session;
@property (nonatomic) NSMutableDictionary<NSString *, NSMutableDictionary *> *contexts;
@property (nonatomic) NSInteger busy;
@end

@implementation LCUCWebDAVClient
- (instancetype)initWithConfig:(NSDictionary *)cfg {
    if ((self = [super init])) {
        _cfg = [cfg copy] ?: @{};
        _contexts = [NSMutableDictionary dictionary];
    }
    return self;
}
// session 懒建、全部操作结束后 invalidate：session 强引用 delegate，不释放会
// 连带把含密码的 cfg 永久留在内存里。
- (NSURLSession *)ensureSession {
    @synchronized (self) {
        if (!_session) {
            NSURLSessionConfiguration *conf = NSURLSessionConfiguration.ephemeralSessionConfiguration;
            conf.timeoutIntervalForRequest = 30;
            conf.timeoutIntervalForResource = 7 * 24 * 3600; // 大文件不设死超时
            conf.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
            conf.URLCache = nil;
            NSOperationQueue *queue = [NSOperationQueue new];
            queue.maxConcurrentOperationCount = 1;
            _session = [NSURLSession sessionWithConfiguration:conf delegate:self delegateQueue:queue];
        }
        return _session;
    }
}
- (void)beginOp { @synchronized (self) { _busy++; } }
// done 一律主线程；先做收尾再回调，回调里再发新操作会拿到新 session。
- (void)complete:(dispatch_block_t)block {
    NSURLSession *toInvalidate = nil;
    @synchronized (self) {
        if (--_busy <= 0) { _busy = 0; toInvalidate = _session; _session = nil; }
    }
    [toInvalidate finishTasksAndInvalidate];
    if (block) dispatch_async(dispatch_get_main_queue(), block);
}
- (void)emitProgress:(LCUCWDProgress)progress done:(unsigned long long)done total:(unsigned long long)total {
    if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(done, total); });
}

// 通用执行：kind = data/upload/download。error 非 nil = 传输/认证层失败；
// HTTP 状态原样回传，由调用方判定可接受状态。
- (void)perform:(NSURLRequest *)req kind:(NSString *)kind file:(NSString *)filePath
           dest:(NSString *)dest total:(unsigned long long)total
       progress:(LCUCWDProgress)progress action:(NSString *)action done:(LCUCWDPerformDone)done {
    [self perform:req kind:kind file:filePath dest:dest total:total
         progress:progress action:action redirects:0 done:done];
}
- (void)perform:(NSURLRequest *)req kind:(NSString *)kind file:(NSString *)filePath
           dest:(NSString *)dest total:(unsigned long long)total
       progress:(LCUCWDProgress)progress action:(NSString *)action
      redirects:(NSInteger)redirects done:(LCUCWDPerformDone)done {
    if (!req) { done(nil, 0, nil, [NSString stringWithFormat:@"%@失败：服务器地址无效", action]); return; }
    NSURLSession *session = [self ensureSession];
    NSURLSessionTask *task;
    if ([kind isEqual:@"upload"])
        task = [session uploadTaskWithRequest:req fromFile:[NSURL fileURLWithPath:filePath]];
    else if ([kind isEqual:@"download"])
        task = [session downloadTaskWithRequest:req];
    else
        task = [session dataTaskWithRequest:req];
    NSString *key = NSUUID.UUID.UUIDString;
    task.taskDescription = key;
    NSMutableDictionary *ctx = [@{
        @"kind": kind, @"data": [NSMutableData data], @"action": action,
        @"total": @(total), @"lastProgress": @0ULL, @"redirects": @(redirects),
    } mutableCopy];
    if (progress) ctx[@"progress"] = [progress copy];
    if (done) ctx[@"done"] = [done copy];
    if (dest) ctx[@"dest"] = dest;
    if (filePath) ctx[@"file"] = filePath;
    @synchronized (self) { _contexts[key] = ctx; }
    [task resume];
}
- (NSMutableDictionary *)contextForTask:(NSURLSessionTask *)task remove:(BOOL)remove {
    @synchronized (self) {
        NSMutableDictionary *ctx = _contexts[task.taskDescription ?: @""];
        if (remove && ctx) [_contexts removeObjectForKey:task.taskDescription];
        return ctx;
    }
}
- (void)reportProgress:(NSMutableDictionary *)ctx done:(unsigned long long)done total:(unsigned long long)total {
    unsigned long long last = [ctx[@"lastProgress"] unsignedLongLongValue];
    if (done != total && done < last + 262144) return; // 节流：每 256KB 或完成时
    ctx[@"lastProgress"] = @(done);
    [self emitProgress:ctx[@"progress"] done:done total:total];
}

// ---- NSURLSessionDelegate ----
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
      completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))handler {
    NSString *method = challenge.protectionSpace.authenticationMethod;
    BOOL isHTTPAuth = [method isEqual:NSURLAuthenticationMethodHTTPBasic] ||
                      [method isEqual:NSURLAuthenticationMethodHTTPDigest];
    if (!isHTTPAuth) { // ServerTrust 等走默认处理：证书错误如实报，不绕过
        handler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
        return;
    }
    NSString *scheme, *authority; NSArray *base;
    BOOL parsed = LCUCWDParseBase(_cfg, &scheme, &authority, &base);
    NSString *cfgHost = parsed ? LCUCWebDAVURL(_cfg, nil).host : nil;
    NSString *user = LCUCWDStr(_cfg[@"username"]);
    // 只给配置的 host 送密码（防重定向到第三方套凭据）；https 不降级到 http 送密码
    BOOL hostOK = cfgHost.length &&
        [challenge.protectionSpace.host.lowercaseString isEqual:cfgHost.lowercaseString];
    BOOL downgrade = [scheme isEqual:@"https"] &&
        [challenge.protectionSpace.protocol.lowercaseString isEqual:@"http"];
    if (!user.length || !hostOK || downgrade || challenge.previousFailureCount > 1) {
        NSMutableDictionary *ctx = [self contextForTask:task remove:NO];
        if (ctx) ctx[@"authFailed"] = @YES;
        handler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
        return;
    }
    NSURLCredential *cred = [NSURLCredential credentialWithUser:user
        password:LCUCWDStr(_cfg[@"password"]) persistence:NSURLCredentialPersistenceNone];
    handler(NSURLSessionAuthChallengeUseCredential, cred);
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
      completionHandler:(void (^)(NSURLRequest *))handler {
    NSMutableDictionary *ctx = [self contextForTask:task remove:NO];
    NSInteger redirects = [ctx[@"redirects"] integerValue] + 1;
    if (ctx) ctx[@"redirects"] = @(redirects);
    if (redirects > 10) { handler(nil); return; }
    NSString *method = task.originalRequest.HTTPMethod ?: @"GET";
    if (response.statusCode == 307 || response.statusCode == 308 ||
        [method isEqual:@"GET"] || [method isEqual:@"HEAD"]) {
        handler(request);
        return;
    }
    // 301/302 默认会把 PROPFIND/PUT 等降成 GET：保留原方法/头/body 只换 URL
    NSMutableURLRequest *next = [task.originalRequest mutableCopy];
    if ([ctx[@"kind"] isEqual:@"upload"]) {
        // uploadTask 重定向不重发文件 body（needNewBodyStream 也不回调）：
        // 取消本任务，didComplete 里用新 URL 重新 uploadTaskFromFile
        next.URL = request.URL;
        if (ctx) ctx[@"redirectRequest"] = next;
        handler(nil);
        return;
    }
    next.URL = request.URL;
    if (![request.URL.host.lowercaseString isEqual:task.originalRequest.URL.host.lowercaseString])
        [next setValue:nil forHTTPHeaderField:@"Authorization"];
    handler(next);
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    needNewBodyStream:(void (^)(NSInputStream *))handler {
    // 重定向/认证重试时 uploadTask 不自动重发文件 body：给新流，否则 PUT 空包
    NSMutableDictionary *ctx = [self contextForTask:task remove:NO];
    NSString *file = ctx[@"file"];
    handler(file.length ? [NSInputStream inputStreamWithFileAtPath:file] : nil);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    NSMutableDictionary *ctx = [self contextForTask:task remove:NO];
    [ctx[@"data"] appendData:data];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    didSendBodyData:(int64_t)bytesSent totalBytesSent:(int64_t)totalBytesSent
    totalBytesExpectedToSend:(int64_t)totalBytesExpectedToSend {
    NSMutableDictionary *ctx = [self contextForTask:task remove:NO];
    if (!ctx) return;
    unsigned long long total = totalBytesExpectedToSend > 0
        ? (unsigned long long)totalBytesExpectedToSend : [ctx[@"total"] unsignedLongLongValue];
    unsigned long long sent = (unsigned long long)MAX(totalBytesSent, 0);
    if (total && sent > total) sent = total;
    [self reportProgress:ctx done:sent total:total];
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
    didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten
    totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    NSMutableDictionary *ctx = [self contextForTask:task remove:NO];
    if (!ctx) return;
    unsigned long long total = totalBytesExpectedToWrite > 0
        ? (unsigned long long)totalBytesExpectedToWrite : 0; // 未知口径用 0
    ctx[@"got"] = @((unsigned long long)MAX(totalBytesWritten, 0));
    [self reportProgress:ctx done:[ctx[@"got"] unsignedLongLongValue] total:total];
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
    didFinishDownloadingToURL:(NSURL *)location {
    NSMutableDictionary *ctx = [self contextForTask:task remove:NO];
    if (!ctx) return;
    NSInteger status = [(NSHTTPURLResponse *)task.response statusCode];
    NSString *dest = ctx[@"dest"];
    if (status < 200 || status >= 300 || !dest) return; // 错误页不落 dest，临时文件由系统清
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:dest.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    [fm removeItemAtPath:dest error:nil];
    NSError *err = nil;
    if ([fm moveItemAtPath:location.path toPath:dest error:&err] ||
        [fm copyItemAtPath:location.path toPath:dest error:&err]) {
        ctx[@"moved"] = @YES;
        NSDictionary *attrs = [fm attributesOfItemAtPath:dest error:nil];
        ctx[@"got"] = @(attrs.fileSize);
    } else {
        ctx[@"fileError"] = [NSString stringWithFormat:@"下载失败：无法写入本地文件（%@）",
            err.localizedDescription ?: @"未知错误"];
    }
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    NSMutableDictionary *ctx = [self contextForTask:task remove:YES];
    if (!ctx) return;
    LCUCWDPerformDone done = ctx[@"done"];
    NSInteger status = [(NSHTTPURLResponse *)task.response statusCode];
    NSDictionary *headers = [(NSHTTPURLResponse *)task.response allHeaderFields];
    NSString *action = ctx[@"action"] ?: @"操作";
    if (ctx[@"redirectRequest"]) {
        [self perform:ctx[@"redirectRequest"] kind:@"upload" file:ctx[@"file"]
                 dest:nil total:[ctx[@"total"] unsignedLongLongValue]
             progress:ctx[@"progress"] action:action
            redirects:[ctx[@"redirects"] integerValue] done:done];
        return;
    }
    if (error) {
        if ([ctx[@"moved"] boolValue]) // 落盘后又报错：清掉不可信的 dest
            [NSFileManager.defaultManager removeItemAtPath:ctx[@"dest"] error:nil];
        done(nil, status, headers,
             LCUCWDTransportError(error, [ctx[@"authFailed"] boolValue], action));
        return;
    }
    if ([ctx[@"kind"] isEqual:@"download"] && status >= 200 && status < 300) {
        if (![ctx[@"moved"] boolValue]) {
            done(nil, status, headers, ctx[@"fileError"] ?: @"下载失败：无法写入本地文件");
            return;
        }
        unsigned long long got = [ctx[@"got"] unsignedLongLongValue];
        [self emitProgress:ctx[@"progress"] done:got total:got];
    }
    if ([ctx[@"kind"] isEqual:@"upload"] && status >= 200 && status < 300) {
        unsigned long long total = [ctx[@"total"] unsignedLongLongValue];
        if (total) [self emitProgress:ctx[@"progress"] done:total total:total];
    }
    done(ctx[@"data"], status, headers, nil);
}
- (void)URLSession:(NSURLSession *)session didBecomeInvalidWithError:(NSError *)error {
    @synchronized (self) { if (_session == session) _session = nil; }
}

// ---- 文件夹确保 / MKCOL ----
- (void)mkcolLevels:(NSArray<NSURL *> *)levels index:(NSUInteger)index
               done:(void (^)(BOOL ok, NSString *error))done {
    if (index >= levels.count) { done(YES, nil); return; }
    [self perform:LCUCWDRequestWithURL(levels[index], @"MKCOL") kind:@"data" file:nil dest:nil
            total:0 progress:nil action:@"创建远程文件夹"
             done:^(NSData *data, NSInteger status, NSDictionary *headers, NSString *error) {
        if (error) { done(NO, error); return; }
        // 201 新建；405/200/204/301/302 = 已存在（各家服务器口径不一）
        if (status == 201 || status == 200 || status == 204 || status == 405 ||
            status == 301 || status == 302) {
            [self mkcolLevels:levels index:index + 1 done:done];
        } else {
            done(NO, LCUCWDHTTPError(status, @"创建远程文件夹"));
        }
    }];
}
- (void)ensureFolder:(void (^)(BOOL ok, NSString *error))done {
    [self perform:LCUCWebDAVRequest(_cfg, @"PROPFIND", nil) kind:@"data" file:nil dest:nil
            total:0 progress:nil action:@"访问远程文件夹"
             done:^(NSData *data, NSInteger status, NSDictionary *headers, NSString *error) {
        if (error) { done(NO, error); return; }
        if (status == 207 || status == 200) { done(YES, nil); return; }
        if (status == 404) {
            NSArray *levels = LCUCWDFolderLevelURLs(_cfg);
            if (!levels.count) { done(NO, LCUCWDHTTPError(404, @"访问远程文件夹")); return; }
            [self mkcolLevels:levels index:0 done:done];
            return;
        }
        done(NO, LCUCWDHTTPError(status, @"访问远程文件夹"));
    }];
}
- (void)propfindFolder:(void (^)(NSArray *entries, NSInteger status, NSString *error))done {
    [self perform:LCUCWebDAVRequest(_cfg, @"PROPFIND", nil) kind:@"data" file:nil dest:nil
            total:0 progress:nil action:@"列出远程备份"
             done:^(NSData *data, NSInteger status, NSDictionary *headers, NSString *error) {
        if (error) { done(nil, status, error); return; }
        if (status != 207 && status != 200) { done(nil, status, nil); return; }
        NSArray *entries = LCUCWDParsePropfindChecked(data);
        if (!entries) { done(nil, status, @"列出远程备份失败：服务器返回的目录列表无法解析"); return; }
        if (entries.count == 1 && ![entries[0][@"isDir"] boolValue]) {
            done(nil, status, @"列出远程备份失败：远程路径不是文件夹");
            return;
        }
        done(entries, status, nil);
    }];
}

// ---- 公开操作 ----
- (void)listEntries:(void (^)(NSArray *entries, NSString *error))done {
    if (!done) return;
    [self beginOp];
    if (!LCUCWebDAVURL(_cfg, nil)) {
        [self complete:^{ done(nil, @"列出远程备份失败：服务器地址无效"); }];
        return;
    }
    [self propfindFolder:^(NSArray *entries, NSInteger status, NSString *error) {
        if (entries) {
            NSArray *backups = entries;
            [self complete:^{ done(backups, nil); }];
            return;
        }
        if (error) { [self complete:^{ done(nil, error); }]; return; }
        if (status != 404) {
            NSString *e = LCUCWDHTTPError(status, @"列出远程备份");
            [self complete:^{ done(nil, e); }];
            return;
        }
        NSArray *levels = LCUCWDFolderLevelURLs(_cfg);
        if (!levels.count) {
            NSString *e = LCUCWDHTTPError(404, @"列出远程备份");
            [self complete:^{ done(nil, e); }];
            return;
        }
        [self mkcolLevels:levels index:0 done:^(BOOL ok, NSString *mkError) {
            if (!ok) { [self complete:^{ done(nil, mkError); }]; return; }
            [self propfindFolder:^(NSArray *entries2, NSInteger status2, NSString *error2) {
                if (entries2) {
                    NSArray *backups = entries2;
                    [self complete:^{ done(backups, nil); }];
                } else {
                    NSString *e = error2 ?: LCUCWDHTTPError(status2, @"列出远程备份");
                    [self complete:^{ done(nil, e); }];
                }
            }];
        }];
    }];
}
- (void)listBackups:(void (^)(NSArray *entries, NSString *error))done {
    [self listEntries:^(NSArray *entries, NSString *error) {
        done(entries ? LCUCWebDAVBackupEntries(entries) : nil, error);
    }];
}
- (void)testConnection:(void (^)(BOOL ok, NSString *error))done {
    if (!done) return;
    [self listBackups:^(NSArray *entries, NSString *error) { done(error == nil, error); }];
}
- (void)uploadFile:(NSString *)path filename:(NSString *)name
          progress:(void (^)(unsigned long long, unsigned long long))progress
              done:(void (^)(BOOL, NSString *))done {
    if (!done) return;
    [self beginOp];
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (!attrs || [attrs.fileType isEqual:NSFileTypeDirectory]) {
        [self complete:^{ done(NO, @"上传失败：本地备份文件不存在"); }];
        return;
    }
    unsigned long long size = attrs.fileSize;
    [self ensureFolder:^(BOOL ok, NSString *error) {
        if (!ok) { [self complete:^{ done(NO, error); }]; return; }
        NSMutableURLRequest *req = LCUCWebDAVRequest(_cfg, @"PUT", name);
        if (!req) { [self complete:^{ done(NO, @"上传失败：服务器地址或文件名无效"); }]; return; }
        [req setValue:[NSString stringWithFormat:@"%llu", size] forHTTPHeaderField:@"Content-Length"];
        [self perform:req kind:@"upload" file:path dest:nil total:size progress:progress
               action:@"上传备份"
                 done:^(NSData *data, NSInteger status, NSDictionary *headers, NSString *err) {
            if (err) { [self complete:^{ done(NO, err); }]; return; }
            if (status >= 200 && status < 300) [self complete:^{ done(YES, nil); }];
            else {
                NSString *e = LCUCWDHTTPError(status, @"上传备份");
                [self complete:^{ done(NO, e); }];
            }
        }];
    }];
}
- (void)downloadFile:(NSString *)name toPath:(NSString *)dest
            progress:(void (^)(unsigned long long, unsigned long long))progress
                done:(void (^)(BOOL, NSString *))done {
    if (!done) return;
    [self beginOp];
    NSMutableURLRequest *req = LCUCWebDAVRequest(_cfg, @"GET", name);
    if (!req || !dest.length) {
        [self complete:^{ done(NO, @"下载失败：服务器地址、文件名或本地路径无效"); }];
        return;
    }
    [self perform:req kind:@"download" file:nil dest:dest total:0 progress:progress
           action:@"下载备份"
             done:^(NSData *data, NSInteger status, NSDictionary *headers, NSString *err) {
        if (err) { [self complete:^{ done(NO, err); }]; return; }
        if (status >= 200 && status < 300) [self complete:^{ done(YES, nil); }];
        else {
            // 失败不落 dest（错误页在临时文件里已清）；dest 原有文件不误删
            NSString *e = LCUCWDHTTPError(status, @"下载备份");
            [self complete:^{ done(NO, e); }];
        }
    }];
}
- (void)deleteFile:(NSString *)name done:(void (^)(BOOL, NSString *))done {
    if (!done) return;
    [self beginOp];
    NSMutableURLRequest *req = LCUCWebDAVRequest(_cfg, @"DELETE", name);
    if (!req) { [self complete:^{ done(NO, @"删除远程备份失败：服务器地址或文件名无效"); }]; return; }
    [self perform:req kind:@"data" file:nil dest:nil total:0 progress:nil action:@"删除远程备份"
             done:^(NSData *data, NSInteger status, NSDictionary *headers, NSString *err) {
        if (err) { [self complete:^{ done(NO, err); }]; return; }
        if ((status >= 200 && status < 300) || status == 404) [self complete:^{ done(YES, nil); }];
        else {
            NSString *e = LCUCWDHTTPError(status, @"删除远程备份");
            [self complete:^{ done(NO, e); }];
        }
    }];
}
- (void)verifyRemoteSize:(NSString *)name expected:(unsigned long long)size
                    done:(void (^)(BOOL, NSString *))done {
    if (!done) return;
    [self beginOp];
    NSMutableURLRequest *req = LCUCWebDAVRequest(_cfg, @"PROPFIND", name);
    if (!req) { [self complete:^{ done(NO, @"校验远程备份失败：服务器地址或文件名无效"); }]; return; }
    [self perform:req kind:@"data" file:nil dest:nil total:0 progress:nil action:@"校验远程备份"
             done:^(NSData *data, NSInteger status, NSDictionary *headers, NSString *err) {
        if (err) { [self complete:^{ done(NO, err); }]; return; }
        if (status == 404) {
            [self complete:^{ done(NO, @"校验远程备份失败：远程文件不存在（HTTP 404）"); }];
            return;
        }
        if (status == 207 || status == 200) {
            for (NSDictionary *e in LCUCWDParsePropfindChecked(data) ?: @[]) {
                if ([e[@"isDir"] boolValue]) continue;
                unsigned long long remote = [e[@"size"] unsignedLongLongValue];
                if (remote == size) { [self complete:^{ done(YES, nil); }]; return; }
                if (remote > 0) {
                    NSString *msg = [NSString stringWithFormat:
                        @"校验远程备份失败：远程文件大小不一致（远程 %llu 字节，本地 %llu 字节）",
                        remote, size];
                    [self complete:^{ done(NO, msg); }];
                    return;
                }
                break; // size 缺失（0 且期望 >0）：落到 HEAD 再确认
            }
        } else if (status == 401 || status == 403) {
            NSString *e = LCUCWDHTTPError(status, @"校验远程备份");
            [self complete:^{ done(NO, e); }];
            return;
        }
        // PROPFIND 没给出可信大小（或服务器不支持）：HEAD 比 Content-Length
        [self perform:LCUCWebDAVRequest(_cfg, @"HEAD", name) kind:@"data" file:nil dest:nil
                total:0 progress:nil action:@"校验远程备份"
                 done:^(NSData *d2, NSInteger status2, NSDictionary *headers2, NSString *err2) {
            if (err2) { [self complete:^{ done(NO, err2); }]; return; }
            if (status2 == 404) {
                [self complete:^{ done(NO, @"校验远程备份失败：远程文件不存在（HTTP 404）"); }];
                return;
            }
            if (status2 < 200 || status2 >= 300) {
                NSString *e = LCUCWDHTTPError(status2, @"校验远程备份");
                [self complete:^{ done(NO, e); }];
                return;
            }
            NSString *length = nil;
            for (NSString *k in headers2)
                if ([k.lowercaseString isEqual:@"content-length"]) length = headers2[k];
            if (!length) {
                [self complete:^{ done(NO, @"校验远程备份失败：服务器未返回文件大小，无法确认"); }];
                return;
            }
            unsigned long long remote = (unsigned long long)length.longLongValue;
            if (remote == size) [self complete:^{ done(YES, nil); }];
            else {
                NSString *msg = [NSString stringWithFormat:
                    @"校验远程备份失败：远程文件大小不一致（远程 %llu 字节，本地 %llu 字节）",
                    remote, size];
                [self complete:^{ done(NO, msg); }];
            }
        }];
    }];
}
@end
