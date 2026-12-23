#pragma once
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>
// 侧载信息单独备份：只取 SideStore 相关钥匙串项（service/access group 含
// SideStore/AltStore）+ Anisette 偏好键，单 JSON 文件。分类按 account 名：
// adiPb/anisette -> anisette；signingCertificate/importedCert_*/证书密钥类
// -> cert；其余（appleIDEmail/appleIDPassword 等）-> account。
// 恢复时重新分类过滤：文件里混入的非 SideStore 项一律丢弃，不导入任意钥匙串项；
// 偏好恢复只写 anisette 相关键且路径须落在已知备份根内，防构造文件任意写。
static NSString *const LCUCSideloadCatAccount = @"account";
static NSString *const LCUCSideloadCatCert = @"cert";
static NSString *const LCUCSideloadCatAnisette = @"anisette";

static inline NSString *LCUCSideloadCategoryForItem(NSDictionary *item) {
    if (![item isKindOfClass:NSDictionary.class]) return nil;
    NSString *service = [item[(id)kSecAttrService] isKindOfClass:NSString.class]
        ? [item[(id)kSecAttrService] lowercaseString] : @"";
    NSString *group = [item[(id)kSecAttrAccessGroup] isKindOfClass:NSString.class]
        ? [item[(id)kSecAttrAccessGroup] lowercaseString] : @"";
    NSString *account = [item[(id)kSecAttrAccount] isKindOfClass:NSString.class]
        ? [item[(id)kSecAttrAccount] lowercaseString] : @"";
    // SideStore 源码 Keychain.swift：service=Bundle.Info.appbundleIdentifier，
    // LC 二合一里该值未必含 SideStore（真机登录后侧载备份 0 项）；account
    // 是源码写死的专有键名，按键名识别不依赖 service/group。
    static NSSet *known = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ known = [NSSet setWithObjects:
        @"appleidemailaddress", @"appleidemail", @"appleidpassword",
        @"appleidadsid", @"appleidxcodetoken", @"signingcertificate",
        @"signingcertificatepassword", @"signingcertificateprivatekey",
        @"signingcertificateserialnumber", @"adipb", nil]; });
    BOOL sideStore = [service containsString:@"sidestore"] || [service containsString:@"altstore"]
        || [group containsString:@"sidestore"] || [group containsString:@"altstore"]
        || [known containsObject:account]
        || [account hasPrefix:@"importedcert_"] || [account hasPrefix:@"importedcert"];
    if (!sideStore) return nil;
    if ([account containsString:@"anisette"] || [account containsString:@"adipb"]
        || [account containsString:@"adi_pb"] || [account isEqual:@"adi"])
        return LCUCSideloadCatAnisette;
    NSString *cls = item[@"class"];
    if ([account containsString:@"certificate"] || [account containsString:@"importedcert"]
        || [cls isEqual:(id)kSecClassCertificate] || [cls isEqual:(id)kSecClassKey])
        return LCUCSideloadCatCert;
    return LCUCSideloadCatAccount;
}
// keep: {account:@YES, cert:@YES, anisette:@YES}；缺失按不保留
static inline NSArray *LCUCSideloadFilterItems(NSArray *items, NSDictionary *keep) {
    NSMutableArray *out = [NSMutableArray array];
    for (id item in [items isKindOfClass:NSArray.class] ? items : @[]) {
        NSString *cat = LCUCSideloadCategoryForItem(item);
        if (cat && [keep[cat] boolValue]) [out addObject:item];
    }
    return out;
}
static inline NSDictionary *LCUCSideloadCounts(NSArray *items) {
    NSUInteger a = 0, c = 0, n = 0;
    for (id item in [items isKindOfClass:NSArray.class] ? items : @[]) {
        NSString *cat = LCUCSideloadCategoryForItem(item);
        if ([cat isEqual:LCUCSideloadCatAccount]) a++;
        else if ([cat isEqual:LCUCSideloadCatCert]) c++;
        else if ([cat isEqual:LCUCSideloadCatAnisette]) n++;
    }
    return @{LCUCSideloadCatAccount: @(a), LCUCSideloadCatCert: @(c),
             LCUCSideloadCatAnisette: @(n)};
}
// 空包判定：账户/证书/Anisette 三类全 0 即无效。anisettePrefs 配置项
// （含旧包误收的插件自身开关）不算内容，不能让空包校验通过/可恢复。
static inline BOOL LCUCSideloadCountsAreEmpty(NSDictionary *counts) {
    return ![counts[LCUCSideloadCatAccount] unsignedIntegerValue]
        && ![counts[LCUCSideloadCatCert] unsignedIntegerValue]
        && ![counts[LCUCSideloadCatAnisette] unsignedIntegerValue];
}

// 偏好值 JSON 化：NSData/NSDate 打标，恢复时还原；其余不可序列化返回 nil 跳过
static inline id LCUCSideloadJSONSafeValue(id v) {
    if ([v isKindOfClass:NSString.class] || [v isKindOfClass:NSNumber.class]) return v;
    if ([v isKindOfClass:NSData.class])
        return @{@"__lcucDataB64": [v base64EncodedStringWithOptions:0]};
    if ([v isKindOfClass:NSDate.class])
        return @{@"__lcucDate": @([v timeIntervalSince1970])};
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *out = [NSMutableArray array];
        for (id e in v) { id s = LCUCSideloadJSONSafeValue(e); if (!s) return nil; [out addObject:s]; }
        return out;
    }
    if ([v isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        for (id k in v) {
            if (![k isKindOfClass:NSString.class]) return nil;
            id s = LCUCSideloadJSONSafeValue(v[k]); if (!s) return nil; out[k] = s;
        }
        return out;
    }
    return nil;
}
static inline id LCUCSideloadValueFromJSONSafe(id v) {
    if ([v isKindOfClass:NSDictionary.class]) {
        if ([v[@"__lcucDataB64"] isKindOfClass:NSString.class] && [(NSDictionary *)v count] == 1)
            return [[NSData alloc] initWithBase64EncodedString:v[@"__lcucDataB64"] options:0];
        if ([v[@"__lcucDate"] isKindOfClass:NSNumber.class] && [(NSDictionary *)v count] == 1)
            return [NSDate dateWithTimeIntervalSince1970:[v[@"__lcucDate"] doubleValue]];
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        for (id k in v) { id s = LCUCSideloadValueFromJSONSafe(v[k]); if (s) out[k] = s; }
        return out;
    }
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *out = [NSMutableArray array];
        for (id e in v) { id s = LCUCSideloadValueFromJSONSafe(e); if (s) [out addObject:s]; }
        return out;
    }
    return ([v isKindOfClass:NSString.class] || [v isKindOfClass:NSNumber.class]) ? v : nil;
}

// Anisette 偏好键判定：键名含 anisette；SideStore/AltStore 命名的 plist 里
// 含 server 的键也收（服务器地址类配置，恢复时同口径校验）。
static inline BOOL LCUCSideloadIsAnisettePrefKey(NSString *key, NSString *plistName) {
    if (![key isKindOfClass:NSString.class]) return NO;
    NSString *k = key.lowercaseString;
    if ([k hasPrefix:@"lcuc."]) return NO; // 插件自身开关（如 sideloadKeep.anisette）不是 SideStore 配置
    if ([k containsString:@"anisette"]) return YES;
    NSString *p = [plistName isKindOfClass:NSString.class] ? plistName.lowercaseString : @"";
    return ([p containsString:@"sidestore"] || [p containsString:@"altstore"])
        && [k containsString:@"server"];
}
// 从备份根（@[名称,路径]，同 LCUCBackupRoots）扫 Library/Preferences 与
// Preferences 下 plist 的 Anisette 键。source=根名/相对路径，恢复时按根名映射
// 回当前容器（重装后 UUID 变了也能落回对应位置）。
static inline NSArray *LCUCSideloadCollectPrefs(NSArray *roots) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSArray *root in roots) {
        if (![root isKindOfClass:NSArray.class] || root.count < 2) continue;
        for (NSString *sub in @[@"Library/Preferences", @"Preferences"]) {
            NSString *dir = [root[1] stringByAppendingPathComponent:sub];
            for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
                if (![name hasSuffix:@".plist"]) continue;
                NSDictionary *vals = [NSDictionary dictionaryWithContentsOfFile:
                    [dir stringByAppendingPathComponent:name]];
                if (![vals isKindOfClass:NSDictionary.class]) continue;
                for (NSString *key in vals) {
                    if (!LCUCSideloadIsAnisettePrefKey(key, name)) continue;
                    id safe = LCUCSideloadJSONSafeValue(vals[key]);
                    if (!safe) continue;
                    NSString *source = [NSString stringWithFormat:@"%@/%@/%@", root[0], sub, name];
                    NSString *dedupe = [NSString stringWithFormat:@"%@|%@", source, key];
                    if ([seen containsObject:dedupe]) continue;
                    [seen addObject:dedupe];
                    [out addObject:@{@"source": source, @"key": key, @"value": safe}];
                }
            }
        }
    }
    return out;
}
// 恢复偏好条目：source 首段须是已知根名、相对路径无 .. 且以 .plist 结尾、
// 键须过 Anisette 判定；不合规/根不存在的进 fallback（调用方写 defaults 兜底）。
// 返回 @{ok, failed, fallback:[条目]}
static inline NSDictionary *LCUCSideloadRestorePrefs(NSArray *entries, NSArray *roots) {
    NSMutableDictionary *rootByName = [NSMutableDictionary dictionary];
    for (NSArray *root in roots)
        if ([root isKindOfClass:NSArray.class] && root.count >= 2) rootByName[root[0]] = root[1];
    NSUInteger ok = 0, failed = 0;
    NSMutableArray *fallback = [NSMutableArray array];
    NSMutableDictionary *pending = [NSMutableDictionary dictionary]; // path -> 待写 dict
    NSMutableDictionary *pendingKeys = [NSMutableDictionary dictionary]; // path -> 键数
    for (NSDictionary *e in [entries isKindOfClass:NSArray.class] ? entries : @[]) {
        if (![e isKindOfClass:NSDictionary.class]) { failed++; continue; }
        NSString *source = e[@"source"], *key = e[@"key"];
        id value = LCUCSideloadValueFromJSONSafe(e[@"value"]);
        if (![source isKindOfClass:NSString.class] || ![key isKindOfClass:NSString.class] || !value) {
            failed++; continue;
        }
        if ([source isEqual:@"defaults"]) { // 备份时来自 defaults 扫描，交调用方写回
            if (LCUCSideloadIsAnisettePrefKey(key, nil)) [fallback addObject:e]; else failed++;
            continue;
        }
        NSArray *parts = [source componentsSeparatedByString:@"/"];
        NSString *rootPath = parts.count ? rootByName[parts[0]] : nil;
        BOOL badPath = !rootPath || parts.count < 2 || ![source hasSuffix:@".plist"]
            || [parts containsObject:@".."] || [parts containsObject:@"."]
            || [parts containsObject:@""];
        if (badPath || !LCUCSideloadIsAnisettePrefKey(key, parts.lastObject)) {
            // 路径不合规绝不写文件；键合规的交 defaults 兜底，键不合规直接失败
            if (LCUCSideloadIsAnisettePrefKey(key, parts.lastObject)) [fallback addObject:e];
            else failed++;
            continue;
        }
        NSString *rel = [[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)]
            componentsJoinedByString:@"/"];
        NSString *path = [rootPath stringByAppendingPathComponent:rel];
        NSMutableDictionary *dict = pending[path];
        if (!dict) {
            NSDictionary *cur = [NSDictionary dictionaryWithContentsOfFile:path];
            dict = [cur isKindOfClass:NSDictionary.class] ? [cur mutableCopy]
                : [NSMutableDictionary dictionary];
            pending[path] = dict;
        }
        dict[key] = value;
        pendingKeys[path] = @([pendingKeys[path] unsignedIntegerValue] + 1);
    }
    for (NSString *path in pending) {
        [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSUInteger keys = [pendingKeys[path] unsignedIntegerValue];
        if ([pending[path] writeToFile:path atomically:YES]) ok += keys; else failed += keys;
    }
    return @{@"ok": @(ok), @"failed": @(failed), @"fallback": fallback};
}

// 私有文件写：O_EXCL+0600 创建（含私钥不给同组/其他读权限），已存在则失败不覆盖
static inline BOOL LCUCSideloadWritePrivateFile(NSString *path, NSData *data) {
    if (!path.length || !data) return NO;
    int fd = open(path.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
    if (fd < 0) return NO;
    const uint8_t *b = data.bytes; NSUInteger left = data.length; BOOL ok = YES;
    while (left > 0) {
        ssize_t w = write(fd, b, left);
        if (w <= 0) { ok = NO; break; }
        b += w; left -= (NSUInteger)w;
    }
    if (ok && fsync(fd) != 0) ok = NO;
    close(fd);
    if (!ok) unlink(path.fileSystemRepresentation);
    return ok;
}

// ---- 覆盖/保留两者（同本体备份）：同目录已有侧载包识别与安全删除 ----
// 只认所选文件夹直接子文件：SideStoreInfoBackup-*.json 且内容 format 合法；
// pre-restore 文件、同名前缀的无效 JSON、子目录里的包都不算、不动。
// 返回按创建时间新->旧排序的 @[@{path,name,created}]。
static inline BOOL LCUCSideloadIsBackupFileName(NSString *name) {
    return [name hasPrefix:@"SideStoreInfoBackup-"]
        && [name.lowercaseString hasSuffix:@".json"];
}
static inline NSDictionary *LCUCSideloadPayloadAtPath(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    id payload = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![payload isKindOfClass:NSDictionary.class]
        || ![payload[@"format"] isEqual:@"lcuc-sideload-1"]) return nil;
    return payload;
}
static inline NSString *LCUCSideloadCanon(NSString *p) {
    if (!p.length) return p;
    char buf[PATH_MAX];
    if (realpath(p.fileSystemRepresentation, buf))
        return [NSString stringWithUTF8String:buf];
    return p.stringByStandardizingPath;
}
static inline NSArray *LCUCSideloadExistingInFolder(NSString *folder) {
    NSMutableArray *out = [NSMutableArray array];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil] ?: @[]) {
        if (!LCUCSideloadIsBackupFileName(name)) continue;
        NSString *path = [folder stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) continue;
        NSDictionary *payload = LCUCSideloadPayloadAtPath(path);
        if (!payload) continue;
        long long created = (long long)[payload[@"created"] doubleValue];
        if (created <= 0) created = (long long)st.st_mtime;
        [out addObject:@{@"path": path, @"name": name, @"created": @(created)}];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        long long ca = [a[@"created"] longLongValue], cb = [b[@"created"] longLongValue];
        if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
        return [b[@"name"] compare:a[@"name"]];
    }];
    return out;
}
// 覆盖收尾：新包未成功写成/未自校验（succeeded=NO）绝不删旧；成功后只删
// 扫描到的旧包，删除前逐份再核对：直接子文件、侧载包命名、不是刚写好的
// dest 本身、内容 format 仍合法。返回没删掉的名称数组（空=全删净）。
static inline NSArray *LCUCSideloadFinishOverwrite(NSString *folder, NSArray *oldPaths,
                                                   NSString *dest, BOOL succeeded) {
    if (!succeeded || !oldPaths.count) return @[];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *failed = [NSMutableArray array];
    NSString *canonFolder = LCUCSideloadCanon(folder);
    NSString *canonDest = dest.length ? LCUCSideloadCanon(dest) : nil;
    for (NSString *path in oldPaths) {
        NSString *name = path.lastPathComponent;
        struct stat st;
        BOOL safe = LCUCSideloadIsBackupFileName(name)
            && lstat(path.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode)
            && [LCUCSideloadCanon(path.stringByDeletingLastPathComponent) isEqual:canonFolder]
            && !(canonDest && [LCUCSideloadCanon(path) isEqual:canonDest])
            && LCUCSideloadPayloadAtPath(path) != nil;
        if (!safe) { [failed addObject:name]; continue; }
        if (![fm removeItemAtPath:path error:nil] && [fm fileExistsAtPath:path])
            [failed addObject:name];
    }
    return failed;
}
