#pragma once
#import <Foundation/Foundation.h>
#import "LCUCStrings.h"
#import "LCUCZip.h"
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <stdlib.h>
#include <limits.h>
#include <fcntl.h>
#include <sys/xattr.h>
#include <sys/time.h>
#include <string.h>
#include <copyfile.h>
// 隐藏本地备份：全量拷贝 LC 容器 Documents + Library + tmp + AppGroup
// （设置/App/插件/账户文件/缓存）。钥匙串另见 LCUCKeychainBackup.h。
static NSDictionary *LCUCZipManifest(LCUCZipReader *r);
typedef void (^LCUCBackupProgress)(unsigned long long files, unsigned long long bytes, NSString *current);

// 路径规范化：realpath 解 /var -> /private/var 等符号链接前缀。文件选择器给的
// 路径与容器路径常差这一层，只做 stringByStandardizingPath 时 exclude 精确
// 匹配失效，备份目录选在 Documents 内会递归自拷到爆盘。仅用于比较，
// 实际文件操作仍用原路径（符号链接本身要原样保留）。
static NSString *LCUCBackupCanon(NSString *p) {
    if (!p.length) return p;
    char buf[PATH_MAX];
    if (realpath(p.fileSystemRepresentation, buf)) return [NSString stringWithUTF8String:buf];
    return p.stringByStandardizingPath;
}
static BOOL LCUCBackupPathInside(NSString *child, NSString *parent) {
    if (!child.length || !parent.length) return NO;
    NSString *c = LCUCBackupCanon(child), *par = LCUCBackupCanon(parent);
    return [c isEqual:par] || [c hasPrefix:[par stringByAppendingString:@"/"]];
}
// 目标文件尚不存在时 realpath 失败（计数阶段备份包还没建）：规范化父目录再拼名，
// 否则 /var 与 /private/var 对不上，exclude 判定失效会把包本身计入/拷入。
static NSString *LCUCBackupCanonLoose(NSString *p) {
    if (!p.length) return p;
    char buf[PATH_MAX];
    if (realpath(p.fileSystemRepresentation, buf)) return [NSString stringWithUTF8String:buf];
    NSString *parent = p.stringByDeletingLastPathComponent;
    if (realpath(parent.fileSystemRepresentation, buf))
        return [[NSString stringWithUTF8String:buf] stringByAppendingPathComponent:p.lastPathComponent];
    return p.stringByStandardizingPath;
}
// exclude 只在落在当前根目录内时才需要逐节点判定；不在根内（备份到容器外，
// 最常见）返回 nil，扫描/拷贝全程零 realpath。旧实现每文件两次 realpath，
// 2.5 万文件预扫描 17 秒的主因。根内时用 canonRoot+相对路径拼规范路径比较，
// 递归只进真实目录（符号链接不跟随），拼接即规范路径，无需逐文件 realpath。
static NSString *LCUCBackupExcludeCanon(NSString *root, NSString *exclude, NSString **canonRootOut) {
    NSString *canonRoot = LCUCBackupCanonLoose(root);
    if (canonRootOut) *canonRootOut = canonRoot;
    if (!exclude.length) return nil;
    NSString *canonExclude = LCUCBackupCanonLoose(exclude);
    if ([canonExclude isEqual:canonRoot] ||
        [canonExclude hasPrefix:[canonRoot stringByAppendingString:@"/"]])
        return canonExclude;
    return nil;
}
static BOOL LCUCBackupIsExcludedRel(NSString *canonRoot, NSString *rel, NSString *canonExclude) {
    if (!canonExclude) return NO;
    NSString *canonSrc = rel.length ? [canonRoot stringByAppendingPathComponent:rel] : canonRoot;
    return [canonSrc isEqual:canonExclude];
}
// exclude 判定：src 就是 exclude 本身必跳。src 在 exclude 子树内时分两种：
// 备份（dst 写进 src 子树，exclude=备份目录在源内）必须跳，否则递归自拷；
// 恢复（src 本就在备份文件夹内、dst 在容器）不能跳，否则什么都恢复不了。
// 嵌套备份目录（备份选在 Documents 内时旧备份也在源里）：拷贝/计数时跳过，
// 否则每次备份把旧备份整份吞进去指数膨胀；镜像删除时保护，恢复不能顺手
// 把容器里存的其他备份删了。
static BOOL LCUCBackupIsBackupDirName(NSString *name) {
    return [name hasPrefix:@"LiveContainerBackup-"] || [name hasPrefix:@"SideStoreLiveContainerBackup-"];
}
// 自适应命名：有 SideStore 才二合一；单 LiveContainer 显示 LiveContainer 备份。
static NSString *LCUCBackupPrefix(BOOL hasSideStore) {
    return hasSideStore ? @"SideStoreLiveContainerBackup-" : @"LiveContainerBackup-";
}
static NSString *LCUCBackupTitleKey(BOOL hasSideStore) {
    return hasSideStore ? @"SideStore+LiveContainer 备份" : @"LiveContainer 备份";
}
static BOOL LCUCBackupExcluded(NSString *src, NSString *dst, NSString *exclude) {
    if (!exclude.length) return NO;
    if ([LCUCBackupCanon(src) isEqual:LCUCBackupCanon(exclude)]) return YES;
    return LCUCBackupPathInside(dst, src) && LCUCBackupPathInside(src, exclude);
}
// 用户排除项（manifest[@"exclusions"]）：@{cache,tmp,prefixes,apps}，apps 仅
// 记录展示，判定只看 cache/tmp/prefixes。钥匙串/设置永不排除由 UI 保证，
// 核心不把 Preferences 等判排除（除非 prefixes 显式写了，那是用户选择）。
static BOOL LCUCExclFlag(NSDictionary *excl, NSString *key) {
    id v = [excl isKindOfClass:NSDictionary.class] ? excl[key] : nil;
    return [v respondsToSelector:@selector(boolValue)] && [v boolValue];
}
static NSArray *LCUCExclPrefixes(NSDictionary *excl) {
    id p = [excl isKindOfClass:NSDictionary.class] ? excl[@"prefixes"] : nil;
    return [p isKindOfClass:NSArray.class] ? p : nil;
}
// cache/tmp 分量判定：任一分量为 Caches/cache（或 tmp）即排除整棵，但
// .app 内部不排——App 本体里名为 Caches/tmp 的资源是本体的一部分，
// 排掉恢复出来 App 就残了。tmp 开时 tmp 根整根排除。
static BOOL LCUCBackupCacheTmpExcluded(NSString *rootName, NSString *rel, NSDictionary *excl) {
    BOOL cache = LCUCExclFlag(excl, @"cache"), tmp = LCUCExclFlag(excl, @"tmp");
    if (!cache && !tmp) return NO;
    if (tmp && [rootName isEqual:@"tmp"]) return YES;
    BOOL inApp = NO;
    for (NSString *c in (rel.length ? [rel componentsSeparatedByString:@"/"] : @[])) {
        if (!inApp && ((cache && ([c isEqual:@"Caches"] || [c isEqual:@"cache"])) ||
                       (tmp && [c isEqual:@"tmp"]))) return YES;
        if ([c.lowercaseString hasSuffix:@".app"]) inApp = YES;
    }
    return NO;
}
// 插件本体 dylib（Tweaks/LCUpdateChecker*.dylib）：备份里那份带备份时
// 安装的旧签名，恢复覆盖当前已签名本体后签名对不上、插件加载不了。
// 口径：新备份不入包（CurrentExclusions 恒加 prefix），恢复一律跳过
// 包内旧本体、镜像删除也不许删当前本体——本体保留当前签名版本。
// rel 可为根内相对（Tweaks/...）或带根名（Documents/Tweaks/...）。
static BOOL LCUCBackupIsSelfDylibRel(NSString *rel) {
    NSArray *parts = [rel componentsSeparatedByString:@"/"];
    if (parts.count < 2) return NO;
    NSString *name = parts.lastObject;
    return [parts[parts.count - 2] isEqual:@"Tweaks"] &&
           [name hasPrefix:@"LCUpdateChecker"] &&
           [name.lowercaseString hasSuffix:@".dylib"];
}
// rel 是根内相对路径（根本身 rel=@""）。prefix 形如 Documents/Applications/X.app，
// 等于或位于其下排除；兄弟同前缀名（X.app2）不误排。
// SideStore 本体（任意层级 SideStore.app）：包里那份带备份时旧签名，
// 恢复覆盖当前已签名本体后签名对不上（用户反馈）。只排本体，数据容器/
// 账户/钥匙串不排。备份由 excl[@"sidestore"] 开关控制（默认开）；
// 恢复旧包（manifest 无 sidestore 键）一律跳过不覆盖、镜像不删当前本体，
// 新包显式关开关（sidestore=@NO）才按用户选择恢复。
static BOOL LCUCBackupIsSideStoreAppRel(NSString *rel) {
    for (NSString *c in [rel componentsSeparatedByString:@"/"])
        if ([c caseInsensitiveCompare:@"SideStore.app"] == NSOrderedSame) return YES;
    return NO;
}
static BOOL LCUCBackupSkipSideStoreOnRestore(NSDictionary *excl) {
    id v = [excl isKindOfClass:NSDictionary.class] ? excl[@"sidestore"] : nil;
    return !([v respondsToSelector:@selector(boolValue)] && ![v boolValue] && v != nil);
}
static BOOL LCUCBackupIsExcluded(NSString *rootName, NSString *rel, NSDictionary *excl) {
    if (![excl isKindOfClass:NSDictionary.class] || !excl.count) return NO;
    rel = rel ?: @"";
    if (LCUCBackupIsSelfDylibRel(rel)) return YES; // 本体旧签名不入新备份（校验旧包走 nil excl 不受影响）
    if (LCUCExclFlag(excl, @"sidestore") && LCUCBackupIsSideStoreAppRel(rel)) return YES;
    if (LCUCBackupCacheTmpExcluded(rootName, rel, excl)) return YES;
    NSString *full = rel.length ? [NSString stringWithFormat:@"%@/%@", rootName ?: @"", rel]
                                : (rootName ?: @"");
    for (id p in LCUCExclPrefixes(excl))
        if ([p isKindOfClass:NSString.class] && [p length] &&
            ([full isEqual:p] || [full hasPrefix:[p stringByAppendingString:@"/"]])) return YES;
    return NO;
}
// 已删除 App 残留（孤儿数据容器）判定：宁可多备不可误删，只排能确证的。
// 全部条件同时成立才算孤儿，任一不确定保留：
// 1) 扫描可靠（现存 App 全部读出标识且至少一个；有 .app 读不出标识=不可靠）；
// 2) 位于非共享数据目录（Shared/Data 等共享容器永不排，扩展/群组可能共用）；
// 3) LCContainerInfo.plist 可解析且 appIdentifier 非空（无标识无法确证归属）；
// 4) appIdentifier 不在现存 App 标识集（原始 bid 与 CFBundleIdentifier 都算）；
// 5) 容器 UUID 未被任何现存 App 的 LCDataUUID/containers 引用；
// 6) 非 SideStore/LiveContainer 自身标识（账户/证书/共享数据永不排）。
// .app 本体、Library/Preferences、Tweaks、AppGroup 共享内容不在此口径内。
static BOOL LCUCBackupIsOrphanDataContainer(NSString *appIdentifier, NSString *uuid,
                                            NSSet *installedIds, NSSet *referencedUUIDs,
                                            BOOL scanReliable, BOOL sharedPath) {
    if (!scanReliable || sharedPath) return NO;
    if (![appIdentifier isKindOfClass:NSString.class] || !appIdentifier.length) return NO;
    if (![uuid isKindOfClass:NSString.class] || !uuid.length) return NO;
    NSString *low = appIdentifier.lowercaseString;
    if ([low containsString:@"sidestore"] || [low containsString:@"livecontainer"]) return NO;
    if ([installedIds containsObject:appIdentifier]) return NO;
    if ([referencedUUIDs containsObject:uuid]) return NO;
    return YES;
}
// 恢复镜像保护：备份时排除的，恢复时目标里现有的不许镜像删（没备进来
// 不等于该删）。prefix 的根名经 mapping（备份根->当前根）映射后与
// mappedRoot 一致、且 rel 在 prefix 相对部分之下即保护；cache/tmp 同口径。
// mapping 缺该根时按同名兜底（宁可多保护，不误删）。
static BOOL LCUCBackupRestoreProtected(NSString *mappedRoot, NSString *rel,
                                       NSDictionary *excl, NSDictionary *mapping) {
    rel = rel ?: @"";
    if (LCUCBackupIsSelfDylibRel(rel)) return YES; // 当前本体不许镜像删（旧备份无此 excl 也保护）
    if (LCUCBackupIsSideStoreAppRel(rel) && LCUCBackupSkipSideStoreOnRestore(excl)) return YES;
    if (![excl isKindOfClass:NSDictionary.class] || !excl.count) return NO;
    if (LCUCBackupCacheTmpExcluded(mappedRoot, rel, excl)) return YES;
    for (id p in LCUCExclPrefixes(excl)) {
        if (![p isKindOfClass:NSString.class] || ![p length]) continue;
        NSRange slash = [p rangeOfString:@"/"];
        NSString *pRoot = slash.location == NSNotFound ? p : [p substringToIndex:slash.location];
        NSString *pRel = slash.location == NSNotFound ? @"" : [p substringFromIndex:slash.location + 1];
        id mapped = [mapping isKindOfClass:NSDictionary.class] ? mapping[pRoot] : nil;
        if (![mapped isKindOfClass:NSString.class]) mapped = pRoot;
        if (![mapped isEqual:mappedRoot]) continue;
        if (!pRel.length || [rel isEqual:pRel] ||
            [rel hasPrefix:[pRel stringByAppendingString:@"/"]]) return YES;
    }
    return NO;
}
// rel 本身不受保护、但子树里有受保护项（prefix 的祖先目录、或含 Caches/tmp
// 的目录）：文件夹镜像删除时不能整棵删，要进去只清非保护的陈旧项。
static BOOL LCUCBackupRestoreHasProtectedDescendant(NSString *mappedRoot, NSString *rel,
                                                    NSDictionary *excl, NSDictionary *mapping,
                                                    NSString *dstPath) {
    for (id p in LCUCExclPrefixes(excl)) { // prefix 祖先：纯路径判定，不扫盘
        if (![p isKindOfClass:NSString.class] || ![p length]) continue;
        NSRange slash = [p rangeOfString:@"/"];
        if (slash.location == NSNotFound) continue;
        NSString *pRoot = [p substringToIndex:slash.location];
        NSString *pRel = [p substringFromIndex:slash.location + 1];
        id mapped = [mapping isKindOfClass:NSDictionary.class] ? mapping[pRoot] : nil;
        if (![mapped isKindOfClass:NSString.class]) mapped = pRoot;
        if ([mapped isEqual:mappedRoot] && pRel.length &&
            (!rel.length || [pRel hasPrefix:[rel stringByAppendingString:@"/"]])) return YES;
    }
    // cache/tmp/插件本体受保护节点靠名字，只能看目标子树里实际有没有；.app 内不排，剪枝不进。
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:@[rel ?: @"", dstPath]];
    while (stack.count) {
        NSArray *node = stack.lastObject; [stack removeLastObject];
        for (NSString *c in [fm contentsOfDirectoryAtPath:node[1] error:nil] ?: @[]) {
            NSString *childRel = [node[0] length] ? [node[0] stringByAppendingPathComponent:c] : c;
            if (LCUCBackupRestoreProtected(mappedRoot, childRel, excl, mapping)) return YES;
            if ([c.lowercaseString hasSuffix:@".app"]) continue;
            NSString *childPath = [node[1] stringByAppendingPathComponent:c];
            struct stat cst;
            if (lstat(childPath.fileSystemRepresentation, &cst) == 0 && S_ISDIR(cst.st_mode))
                [stack addObject:@[childRel, childPath]];
        }
    }
    return NO;
}
// 失败记录：相对路径（不露容器 UUID）+ 阶段 + errno，弹窗与全量日志共用。
// 旧版只记路径、弹窗只报个数，真机失败 1 个文件完全没法定位——这是诊断缺陷。
static NSDictionary *LCUCBackupErr(NSString *rel, NSString *stage, int err) {
    return @{@"path": rel ?: @"?", @"stage": stage ?: @"?", @"errno": @(err),
             @"reason": err ? [NSString stringWithUTF8String:strerror(err)] : @""};
}
static NSString *LCUCBackupErrText(NSDictionary *e) {
    if (![e isKindOfClass:NSDictionary.class]) return [NSString stringWithFormat:@"%@", e];
    return [NSString stringWithFormat:@"%@（%@, errno %d %@）", e[@"path"], e[@"stage"],
            [e[@"errno"] intValue], e[@"reason"]];
}
// 瞬时/可再生文件分类（保守）：只认明确可再生的位置与后缀，且只对
// 消失/锁定类 errno 降级；App 本体、App 数据、设置、账户文件一律致命。
static BOOL LCUCBackupIsTransient(NSString *rel, int err) {
    if (err != ENOENT && err != EACCES && err != EPERM && err != EBUSY) return NO;
    NSString *r = [NSString stringWithFormat:@"/%@/", rel ?: @""];
    if ([rel hasPrefix:@"tmp/"]) return YES;
    if ([r containsString:@"/Caches/"] || [r containsString:@"/cache/"] ||
        [r containsString:@"/tmp/"] || [r containsString:@"/.Trash/"]) return YES;
    NSString *name = rel.lastPathComponent;
    for (NSString *suf in @[@".lcuc-tmp"]) // wal/shm/journal 与 db 成组，跳过即不一致，按关键处理
        if ([name hasSuffix:suf]) return YES;
    return NO;
}
// 关键文件判定：被跳过时警告更醒目（但仍完成备份、不作废，决定权给用户）。
static BOOL LCUCBackupIsCritical(NSString *rel) {
    for (NSString *suf in @[@"-wal", @"-shm", @"-journal"])
        if ([rel hasSuffix:suf]) return YES;
    if (!rel.length) return NO;
    if ([rel containsString:@"Documents/Applications/"] || [rel containsString:@"Documents/Data/"]) return YES;
    if ([rel containsString:@"Library/Preferences/"]) return YES;
    if ([rel containsString:@"/SideStore/"] || [rel hasPrefix:@"AppGroup-SideStore/"]) return YES;
    NSString *name = rel.lastPathComponent;
    if ([name isEqual:@"LCAppInfo.plist"] || [name containsString:@"account"] ||
        [name containsString:@"keychain"] || [name hasSuffix:@".mobileprovision"]) return YES;
    return NO;
}
static BOOL LCUCBackupIsOurTmp(NSString *name) {
    return [name hasPrefix:@".lcuc-tmp-"];
}
// 只读目录（如 MinisManual/docs 0555）挡恢复建临时文件 errno13：
// 给父目录链补 owner 写权限后重试，原文件权限仍按包内 mode 落地。
static void LCUCBackupMakeParentWritable(NSString *path){
    NSString *dir=path.stringByDeletingLastPathComponent;
    for(int i=0;i<32&&dir.length>1;i++){
        struct stat st;
        if(stat(dir.fileSystemRepresentation,&st)==0&&S_ISDIR(st.st_mode)&&!(st.st_mode&0200))
            chmod(dir.fileSystemRepresentation,(st.st_mode&07777)|0700);
        dir=dir.stringByDeletingLastPathComponent;
    }
}
// 原子替换：先拷到同目录临时名再 rename 覆盖。拷贝中途失败/断电时旧文件
// 还在（恢复时插件自身 dylib 也走这条，不会被拷一半毁掉）；rename 同卷原子。
// 普通文件分块拷贝（1MB/块）报真实字节进度：整文件 copyItem 时大文件
// （App 本体/数据库）进度会假死几十秒。分块必须保住 copyItem 的语义：
// 权限位、atime/mtime、扩展属性都带过去，失败删临时文件不留半成品。
static BOOL LCUCBackupChunkCopy(NSString *src, NSString *tmp,
                                void (^chunk)(unsigned long long copiedInFile),
                                NSString **stageOut, int *errOut) {
    int in = open(src.fileSystemRepresentation, O_RDONLY);
    if (in < 0) { if (stageOut) *stageOut = @"open"; if (errOut) *errOut = errno; return NO; }
    struct stat st;
    if (fstat(in, &st) != 0) { if (stageOut) *stageOut = @"fstat"; if (errOut) *errOut = errno; close(in); return NO; }
    int out = open(tmp.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
    if (out < 0 && errno == EACCES) { LCUCBackupMakeParentWritable(tmp);
        out = open(tmp.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600); }
    if (out < 0) { if (stageOut) *stageOut = @"create"; if (errOut) *errOut = errno; close(in); return NO; }
    BOOL ok = YES;
    unsigned long long copied = 0;
    char *buf = malloc(1024 * 1024);
    if (!buf) { ok = NO; if (stageOut) *stageOut = @"malloc"; if (errOut) *errOut = ENOMEM; }
    while (ok) {
        ssize_t n = read(in, buf, 1024 * 1024);
        if (n < 0) { if (errno == EINTR) continue; ok = NO;
            if (stageOut) *stageOut = @"read"; if (errOut) *errOut = errno; break; }
        if (n == 0) break;
        ssize_t off = 0;
        while (off < n) {
            ssize_t w = write(out, buf + off, (size_t)(n - off));
            if (w < 0) { if (errno == EINTR) continue; ok = NO;
                if (stageOut) *stageOut = @"write"; if (errOut) *errOut = errno; break; }
            off += w;
        }
        if (!ok) break;
        copied += (unsigned long long)n;
        if (chunk) chunk(copied);
    }
    free(buf);
    if (ok) {
        // 扩展属性逐个带（失败不作废：个别 com.apple.* 系统属性拷不过去
        // 不该让整份备份失败，数据本体已完整）。
        ssize_t xlen = listxattr(src.fileSystemRepresentation, NULL, 0, 0);
        if (xlen > 0) {
            char *names = malloc((size_t)xlen);
            if (names && listxattr(src.fileSystemRepresentation, names, (size_t)xlen, 0) > 0) {
                for (char *name = names; name < names + xlen && *name; name += strlen(name) + 1) {
                    ssize_t vlen = getxattr(src.fileSystemRepresentation, name, NULL, 0, 0, 0);
                    if (vlen < 0) continue;
                    void *val = malloc(vlen > 0 ? (size_t)vlen : 1);
                    if (val && getxattr(src.fileSystemRepresentation, name, val, (size_t)vlen, 0, 0) >= 0)
                        setxattr(tmp.fileSystemRepresentation, name, val, (size_t)vlen, 0, 0);
                    free(val);
                }
            }
            free(names);
        }
        fchmod(out, st.st_mode & 07777);
        struct timespec ts[2] = { st.st_atimespec, st.st_mtimespec };
        futimens(out, ts);
    }
    close(in);
    if (close(out) != 0 && ok) { ok = NO; if (stageOut) *stageOut = @"close"; if (errOut) *errOut = errno; }
    return ok;
}
// 拷贝方式阶梯：分块 -> 协调读+分块 -> copyItem -> copyfile -> 读入内存写。
// 锁定/协调冲突/特殊文件系统各有一种能过；哪种成功用哪种，全失败才跳过。
typedef NS_ENUM(NSInteger, LCUCBackupMethod) {
    LCUCBackupMethodChunk = 0, LCUCBackupMethodCoordinated, LCUCBackupMethodCopyItem,
    LCUCBackupMethodCopyfile, LCUCBackupMethodMemory, LCUCBackupMethodCount
};
static BOOL LCUCBackupReplaceFileM(NSString *src, NSString *dst, BOOL isSymlink, NSString *linkTarget,
                                   void (^chunk)(unsigned long long copiedInFile),
                                   LCUCBackupMethod method, NSString **stageOut, int *errOut) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = dst.stringByDeletingLastPathComponent;
    NSError *de = nil;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&de]) {
        struct stat chk;
        if (lstat(dir.fileSystemRepresentation, &chk) != 0 || !S_ISDIR(chk.st_mode)) {
            if (stageOut) *stageOut = @"mkdir";
            if (errOut) *errOut = [de.domain isEqual:NSPOSIXErrorDomain] ? (int)de.code : EIO;
            return NO;
        }
    }
    // 临时名必须短：旧版 dst 全名拼后缀，长文件名（255 字节上限）直接
    // ENAMETOOLONG，整份备份因 1 个长名文件作废。短名放同目录，rename 同卷。
    static unsigned long counter;
    NSString *tmp = nil;
    for (int i = 0; i < 100; i++) {
        tmp = [dir stringByAppendingPathComponent:
            [NSString stringWithFormat:@".lcuc-tmp-%d-%lu", (int)getpid(), ++counter]];
        if (![fm fileExistsAtPath:tmp]) break;
    }
    BOOL ok = NO;
    if (isSymlink) {
        ok = symlink(linkTarget.fileSystemRepresentation, tmp.fileSystemRepresentation) == 0;
        if (!ok) { if (stageOut) *stageOut = @"symlink"; if (errOut) *errOut = errno; }
    } else if (method == LCUCBackupMethodChunk) {
        ok = LCUCBackupChunkCopy(src, tmp, chunk, stageOut, errOut);
    } else if (method == LCUCBackupMethodCoordinated) {
        NSFileCoordinator *coord = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        __block BOOL inner = NO; __block NSString *stg = nil; __block int err = 0;
        NSError *ce = nil;
        [coord coordinateReadingItemAtURL:[NSURL fileURLWithPath:src]
            options:NSFileCoordinatorReadingWithoutChanges error:&ce
            byAccessor:^(NSURL *url) {
                inner = LCUCBackupChunkCopy(url.path, tmp, chunk, &stg, &err);
            }];
        ok = inner;
        if (!ok) {
            if (stageOut) *stageOut = stg ?: @"coordinate";
            if (errOut) *errOut = err ?: ([ce.domain isEqual:NSPOSIXErrorDomain] ? (int)ce.code : EIO);
        }
    } else if (method == LCUCBackupMethodCopyItem) {
        NSError *ce = nil;
        ok = [fm copyItemAtPath:src toPath:tmp error:&ce];
        if (!ok) { if (stageOut) *stageOut = @"copyItem";
            if (errOut) *errOut = [ce.domain isEqual:NSPOSIXErrorDomain] ? (int)ce.code : EIO; }
    } else if (method == LCUCBackupMethodCopyfile) {
        ok = copyfile(src.fileSystemRepresentation, tmp.fileSystemRepresentation,
                      NULL, COPYFILE_ALL) == 0;
        if (!ok) { if (stageOut) *stageOut = @"copyfile"; if (errOut) *errOut = errno; }
    } else { // Memory：小文件读入再写，绕过流式读的锁定问题
        struct stat st;
        if (lstat(src.fileSystemRepresentation, &st) != 0 || st.st_size > 32 * 1024 * 1024) {
            if (stageOut) *stageOut = @"memory"; if (errOut) *errOut = errno ?: EFBIG;
            ok = NO;
        } else {
            NSError *re = nil;
            NSData *data = [NSData dataWithContentsOfFile:src options:NSDataReadingMappedIfSafe error:&re];
            if (!data) { if (stageOut) *stageOut = @"memory-read";
                if (errOut) *errOut = [re.domain isEqual:NSPOSIXErrorDomain] ? (int)re.code : EIO; }
            else {
                ok = [data writeToFile:tmp atomically:NO];
                if (!ok) { if (stageOut) *stageOut = @"memory-write"; if (errOut) *errOut = errno ?: EIO; }
                else {
                    chmod(tmp.fileSystemRepresentation, st.st_mode & 07777);
                    if (chunk) chunk((unsigned long long)data.length);
                }
            }
        }
    }
    if (!ok) { [fm removeItemAtPath:tmp error:nil]; return NO; }
    struct stat dstSt;
    if (lstat(dst.fileSystemRepresentation, &dstSt) == 0 && S_ISDIR(dstSt.st_mode))
        [fm removeItemAtPath:dst error:nil]; // 类型不一致（旧是目录）rename 盖不掉，先删
    if (rename(tmp.fileSystemRepresentation, dst.fileSystemRepresentation) != 0) {
        if (stageOut) *stageOut = @"rename"; if (errOut) *errOut = errno;
        [fm removeItemAtPath:tmp error:nil];
        return NO;
    }
    return YES;
}
static BOOL LCUCBackupReplaceFile(NSString *src, NSString *dst, BOOL isSymlink, NSString *linkTarget,
                                  void (^chunk)(unsigned long long copiedInFile),
                                  NSString **stageOut, int *errOut) {
    return LCUCBackupReplaceFileM(src, dst, isSymlink, linkTarget, chunk,
                                  LCUCBackupMethodChunk, stageOut, errOut);
}
static void LCUCBackupRecordFail(NSMutableArray *errors, NSMutableArray *skipped,
                                 NSString *rel, NSString *stage, int err) {
    NSDictionary *rec = LCUCBackupErr(rel, stage, err);
    if (skipped) [skipped addObject:rec]; else [errors addObject:rec];
}
// rel = 相对容器根的路径（Documents/…、Library/…），失败报告用它不露 UUID。
// skipped 非 nil 时瞬时文件失败降级进 skipped（备份用）；nil 时一律致命（恢复用）。
static NSSet *gLCUCBackupSkipNames = nil;
// 文件夹恢复是否跳过包内 SideStore.app（旧签名）：默认跳，调用方按
// manifest exclusions 设置（新包显式关开关才不跳）。
static BOOL gLCUCRestoreSkipSideStore = YES;
static void (^gLCUCBackupCheckpointBlock)(LCUCZipWriter*, unsigned long long,
    unsigned long long, NSMutableArray*) = nil;
static BOOL LCUCBackupCopyTreeR(NSString *src, NSString *dst, NSString *exclude, NSString *rel,
                                unsigned long long *files, unsigned long long *bytes,
                                NSMutableArray *errors, NSMutableArray *skipped,
                                LCUCBackupProgress progress) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (LCUCBackupIsOurTmp(src.lastPathComponent)) return YES; // 自家临时文件不拷不计
    if (LCUCBackupIsSelfDylibRel(rel)) return YES; // 旧签名本体不拷回，保留当前已签名本体
    if (gLCUCRestoreSkipSideStore && LCUCBackupIsSideStoreAppRel(rel)) return YES;
    struct stat st;
    if (lstat(src.fileSystemRepresentation, &st) != 0) {
        int err = errno;
        if (err == ENOENT) {
            // 列目录后、拷贝前消失：跳过继续并留痕，绝不作废整份。
            LCUCBackupRecordFail(errors, skipped, rel, @"disappeared", err);
            return YES;
        }
        LCUCBackupRecordFail(errors, skipped, rel, @"lstat", err);
        return skipped != nil;
    }
    if (LCUCBackupExcluded(src, dst, exclude)) return YES;
    if (S_ISLNK(st.st_mode)) {
        for (int attempt = 0; attempt < 2; attempt++) {
            char buf[4096]; ssize_t n = readlink(src.fileSystemRepresentation, buf, sizeof(buf) - 1);
            if (n <= 0) {
                if (attempt == 0) { usleep(200000); continue; }
                LCUCBackupRecordFail(errors, skipped, rel, @"readlink", errno);
                return skipped != nil;
            }
            buf[n] = 0;
            NSString *stage = nil; int err = 0;
            if (LCUCBackupReplaceFile(src, dst, YES, [NSString stringWithUTF8String:buf], nil, &stage, &err))
                return YES;
            if (attempt == 0) { usleep(200000); continue; }
            LCUCBackupRecordFail(errors, skipped, rel, stage, err);
            return skipped != nil;
        }
        return NO;
    }
    if (S_ISDIR(st.st_mode)) {
        // 备份时旧备份不在当前 dest(exclude) 内 -> 跳过防膨胀；恢复时嵌套
        // 备份在所选备份(exclude) 内 -> 正常拷回。
        if (LCUCBackupIsBackupDirName(src.lastPathComponent) &&
            !(exclude.length && LCUCBackupPathInside(src, exclude))) return YES;
        struct stat dstSt;
        if (lstat(dst.fileSystemRepresentation, &dstSt) == 0 && !S_ISDIR(dstSt.st_mode))
            [fm removeItemAtPath:dst error:nil]; // 旧是文件/链接，先清掉才能建目录
        NSError *ce = nil;
        if (![fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:&ce]) {
            struct stat chk;
            if (lstat(dst.fileSystemRepresentation, &chk) != 0 || !S_ISDIR(chk.st_mode)) {
                int err = [ce.domain isEqual:NSPOSIXErrorDomain] ? (int)ce.code : EIO;
                LCUCBackupRecordFail(errors, skipped, rel, @"mkdir", err);
                return skipped != nil;
            }
        }
        NSArray *children = nil; NSError *e = nil;
        for (int attempt = 0; attempt < 2 && !children; attempt++) {
            e = nil;
            children = [fm contentsOfDirectoryAtPath:src error:&e];
            if (!children && attempt == 0) usleep(200000);
        }
        if (!children) {
            int err = [e.domain isEqual:NSPOSIXErrorDomain] ? (int)e.code : EIO;
            LCUCBackupRecordFail(errors, skipped, rel, @"listdir", err);
            return skipped != nil;
        }
        BOOL ok = YES;
        for (NSString *c in children)
            ok = LCUCBackupCopyTreeR([src stringByAppendingPathComponent:c],
                                     [dst stringByAppendingPathComponent:c],
                                     exclude, [rel stringByAppendingPathComponent:c],
                                     files, bytes, errors, skipped, progress) && ok;
        return ok;
    }
    if (!S_ISREG(st.st_mode)) return YES; // socket/fifo 跳过
    if ([gLCUCBackupSkipNames containsObject:rel]) return YES; // 续备已完成（计数口径一致）
    unsigned long long baseFiles = *files, baseBytes = *bytes;
    NSString *stage = nil; int err = 0; BOOL ok = NO;
    // 尽量全备：五种拷贝方式依次试（间隔退避），文件消失/变化先 re-stat。
    // 全失败才跳过这一个继续，绝不因 1 个文件作废整份备份。
    for (NSInteger m = 0; m < LCUCBackupMethodCount && !ok; m++) {
        struct stat now;
        if (lstat(src.fileSystemRepresentation, &now) != 0) {
            stage = @"disappeared"; err = errno; break;
        }
        stage = nil; err = 0;
        ok = LCUCBackupReplaceFileM(src, dst, NO, nil,
            progress ? ^(unsigned long long inFile) {
                progress(baseFiles, baseBytes + inFile, src.lastPathComponent);
            } : nil, (LCUCBackupMethod)m, &stage, &err);
        if (!ok && m + 1 < LCUCBackupMethodCount)
            usleep((useconds_t)(100000 << m)); // 100/200/400/800ms 退避
    }
    if (ok) {
        // 字节数按落盘后的 dst 实数计：源文件拷贝中途被写大/写小（日志/wal）
        // 时 manifest 仍与备份实物对账，恢复校验不会误杀自家备份。
        struct stat dstSt;
        (*files)++;
        *bytes += (lstat(dst.fileSystemRepresentation, &dstSt) == 0)
            ? (unsigned long long)dstSt.st_size : (unsigned long long)st.st_size;
        if (progress) progress(*files, *bytes, src.lastPathComponent);
        return YES;
    }
    LCUCBackupRecordFail(errors, skipped, rel, stage, err);
    return skipped != nil;
}
static BOOL LCUCBackupCopyTree(NSString *src, NSString *dst, NSString *exclude,
                               unsigned long long *files, unsigned long long *bytes,
                               NSMutableArray *errors, LCUCBackupProgress progress) {
    return LCUCBackupCopyTreeR(src, dst, exclude, src.lastPathComponent,
                               files, bytes, errors, nil, progress);
}
// 总量构成分类：让用户看清 20 多 GB 是什么（App 本体/数据/缓存/tmp 各多少），
// 缓存全备是既定口径不擅自砍，只标占比供判断。
static NSString *LCUCBackupCategory(NSString *rootName, NSString *rel) {
    if ([rootName isEqual:@"tmp"]) return @"cacheTmp";
    NSString *r = [NSString stringWithFormat:@"/%@/", rel ?: @""];
    if ([r containsString:@"/Caches/"] || [r containsString:@"/cache/"]) return @"cacheTmp";
    if ([rootName isEqual:@"Documents"]) {
        NSString *first = rel.pathComponents.firstObject ?: @"";
        if ([first isEqual:@"Applications"]) return @"apps";
        if ([first isEqual:@"Data"]) return @"appData";
        if ([first isEqual:@"Tweaks"]) return @"tweaks";
        return @"other";
    }
    if ([rootName hasPrefix:@"AppGroup"]) return @"appGroup";
    if ([rootName isEqual:@"Library"]) return @"settings";
    return @"other";
}
static void LCUCBackupCatAdd(NSMutableDictionary *cats, NSString *key, unsigned long long v) {
    if (!cats || !v) return;
    cats[key] = @([cats[key] unsignedLongLongValue] + v);
}
// 只数不拷：备份前估空间、恢复前校验备份完整性。计数口径与 CopyTree 一致
// （只数普通文件，符号链接/socket 不计），两边才能对账。
// cats 非 nil 时顺带统计构成/实际占用/硬链接重复（总量真实性口径）：
// bytes 是逻辑大小 st_size（恢复要逐条还原，硬链接/克隆各占一份条目）；
// diskBytes 是 st_blocks 实际占用，稀疏/APFS 压缩/克隆时小于逻辑大小。
// tmp 顶层 UUID 目录里装着 .app = LC 安装/运行暂存（瞬时大文件，非用户数据）：
// 默认跳过并记跳过清单，免虚高总量与读中途变化。只认这一形态，保守不误排。
static BOOL LCUCBackupIsTransientTmpStaging(NSString *rootName, NSString *rel, NSString *src) {
    if (![rootName isEqual:@"tmp"] || !rel.length ||
        [rel containsString:@"/"] || rel.length != 36) return NO;
    for (NSUInteger i = 0; i < rel.length; i++) {
        unichar c = [rel characterAtIndex:i];
        BOOL ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
                  (c >= 'A' && c <= 'F') || c == '-';
        if (!ok) return NO;
    }
    for (NSString *c in [NSFileManager.defaultManager contentsOfDirectoryAtPath:src error:nil])
        if ([c hasSuffix:@".app"]) return YES;
    return NO;
}
static void LCUCBackupCountTreeR(NSString *src, NSString *rel, NSString *rootName,
                                 NSString *canonRoot, NSString *canonExclude,
                                 unsigned long long *files, unsigned long long *bytes,
                                 NSMutableArray *errors, LCUCBackupProgress progress,
                                 NSMutableDictionary *cats, NSMutableSet *seenInodes,
                                 NSDictionary *excl) {
    struct stat st;
    if (LCUCBackupIsOurTmp(src.lastPathComponent)) return;
    if (LCUCBackupIsExcluded(rootName, rel, excl)) return; // 排除整棵跳过，不递归不计数
    if (LCUCBackupIsTransientTmpStaging(rootName, rel, src)) return; // tmp 安装暂存不计数
    if (lstat(src.fileSystemRepresentation, &st) != 0) {
        if (errno != ENOENT && errors)
            [errors addObject:LCUCBackupErr(src.lastPathComponent, @"lstat", errno)];
        return;
    }
    if (LCUCBackupIsExcludedRel(canonRoot, rel, canonExclude)) return;
    if (S_ISDIR(st.st_mode)) {
        if (rel.length && LCUCBackupIsBackupDirName(src.lastPathComponent)) return;
        NSArray *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:src error:nil];
        if (!children) { if (errors) [errors addObject:LCUCBackupErr(src.lastPathComponent, @"listdir", EIO)]; return; }
        for (NSString *c in children)
            LCUCBackupCountTreeR([src stringByAppendingPathComponent:c],
                rel.length ? [rel stringByAppendingPathComponent:c] : c, rootName,
                canonRoot, canonExclude, files, bytes, errors, progress, cats, seenInodes, excl);
        return;
    }
    if (S_ISREG(st.st_mode)) {
        (*files)++; *bytes += (unsigned long long)st.st_size;
        if (cats) {
            LCUCBackupCatAdd(cats, LCUCBackupCategory(rootName, rel), (unsigned long long)st.st_size);
            LCUCBackupCatAdd(cats, @"diskBytes", (unsigned long long)st.st_blocks * 512);
            if (st.st_nlink > 1 && seenInodes) {
                NSString *ino = [NSString stringWithFormat:@"%llu:%llu",
                    (unsigned long long)st.st_dev, (unsigned long long)st.st_ino];
                if ([seenInodes containsObject:ino])
                    LCUCBackupCatAdd(cats, @"hardlinkDupBytes", (unsigned long long)st.st_size);
                else [seenInodes addObject:ino];
            }
        }
        if (progress && (*files % 500 == 0)) progress(*files, *bytes, src.lastPathComponent);
    }
}
static void LCUCBackupCountTreeP(NSString *src, NSString *exclude,
                                 unsigned long long *files, unsigned long long *bytes,
                                 NSMutableArray *errors, LCUCBackupProgress progress) {
    NSString *canonRoot = nil;
    NSString *canonExclude = LCUCBackupExcludeCanon(src, exclude, &canonRoot);
    LCUCBackupCountTreeR(src, @"", src.lastPathComponent, canonRoot, canonExclude,
                         files, bytes, errors, progress, nil, nil, nil);
}
// 备份预扫描专用：带根名与构成统计，计数/构成按排除后口径
static void LCUCBackupCountRoot(NSString *rootName, NSString *src, NSString *exclude,
                                unsigned long long *files, unsigned long long *bytes,
                                LCUCBackupProgress progress,
                                NSMutableDictionary *cats, NSMutableSet *seenInodes,
                                NSDictionary *excl) {
    NSString *canonRoot = nil;
    NSString *canonExclude = LCUCBackupExcludeCanon(src, exclude, &canonRoot);
    LCUCBackupCountTreeR(src, @"", rootName, canonRoot, canonExclude,
                         files, bytes, nil, progress, cats, seenInodes, excl);
}
static void LCUCBackupCountTree(NSString *src, NSString *exclude,
                                unsigned long long *files, unsigned long long *bytes,
                                NSMutableArray *errors) {
    LCUCBackupCountTreeP(src, exclude, files, bytes, errors, nil);
}
// 镜像删除：dst 中 src 没有的删掉，使恢复后与备份一致。
// exclude 保护是命门：备份文件夹若存在 Documents 内，dst 的子项就是备份
// 本身，src 里没有对应项就会被当垃圾删掉——恢复到一半把备份源删了。
// 子项等于 exclude 或是 exclude 的祖先目录时绝不删（祖先只递归进去清理）。
static void LCUCBackupMirrorDeleteR(NSString *src, NSString *dst, NSString *exclude,
                                    NSString *rootName, NSDictionary *excl,
                                    NSDictionary *mapping, NSString *rel) {
    NSFileManager *fm = NSFileManager.defaultManager;
    struct stat st;
    if (lstat(dst.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return;
    if (exclude.length && [LCUCBackupCanon(dst) isEqual:LCUCBackupCanon(exclude)]) return;
    id mappedRoot = [mapping isKindOfClass:NSDictionary.class] ? mapping[rootName ?: @""] : nil;
    if (![mappedRoot isKindOfClass:NSString.class]) mappedRoot = rootName;
    for (NSString *c in [fm contentsOfDirectoryAtPath:dst error:nil] ?: @[]) {
        NSString *s = [src stringByAppendingPathComponent:c];
        NSString *d = [dst stringByAppendingPathComponent:c];
        NSString *childRel = rel.length ? [rel stringByAppendingPathComponent:c] : c;
        // 排除保护：备份时没备进来的，现有的一律不删（整棵保留、不进去清）
        if (LCUCBackupRestoreProtected(mappedRoot, childRel, excl, mapping)) continue;
        BOOL protectedPath = (exclude.length && LCUCBackupPathInside(exclude, d)) ||
            LCUCBackupIsBackupDirName(c);
        struct stat sst;
        if (lstat(s.fileSystemRepresentation, &sst) != 0) {
            if (protectedPath) continue;
            struct stat dstSt;
            if (lstat(d.fileSystemRepresentation, &dstSt) == 0 && S_ISDIR(dstSt.st_mode) &&
                LCUCBackupRestoreHasProtectedDescendant(mappedRoot, childRel, excl, mapping, d)) {
                // 祖先目录：进去只清非保护陈旧项，保护子树保留；清空了才删本身
                LCUCBackupMirrorDeleteR(s, d, exclude, rootName, excl, mapping, childRel);
                if (![fm contentsOfDirectoryAtPath:d error:nil].count)
                    [fm removeItemAtPath:d error:nil];
            } else [fm removeItemAtPath:d error:nil];
            continue;
        }
        if (S_ISDIR(sst.st_mode))
            LCUCBackupMirrorDeleteR(s, d, exclude, rootName, excl, mapping, childRel);
    }
}
// 文件夹恢复镜像：rootName 是备份根名，excl=manifest[@"exclusions"]，
// mapping 备份根->当前根。整根被排除（如 tmp）时整根不动。
static void LCUCBackupMirrorDeleteExcl(NSString *src, NSString *dst, NSString *exclude,
                                       NSString *rootName, NSDictionary *excl,
                                       NSDictionary *mapping) {
    id mappedRoot = [mapping isKindOfClass:NSDictionary.class] ? mapping[rootName ?: @""] : nil;
    if (![mappedRoot isKindOfClass:NSString.class]) mappedRoot = rootName;
    if (LCUCBackupRestoreProtected(mappedRoot, @"", excl, mapping)) return;
    LCUCBackupMirrorDeleteR(src, dst, exclude, rootName, excl, mapping, @"");
}
static void LCUCBackupMirrorDelete(NSString *src, NSString *dst, NSString *exclude) {
    LCUCBackupMirrorDeleteExcl(src, dst, exclude, nil, nil, nil);
}
// 备份根名必须稳定：重装后 AppGroup 容器 UUID 必变，按 UUID 命名恢复时找不到。
static NSString *LCUCBackupGroupRootName(NSString *gid) {
    if ([gid containsString:@"SideStore"]) return @"AppGroup-SideStore";
    if ([gid containsString:@"livecontainer"]) return @"AppGroup-LiveContainer";
    return @"AppGroup-Shared";
}
// 恢复映射：备份里的根名 -> 当前根名。同名优先；AppGroup-* 旧备份（UUID 命名）
// 映射到当前唯一的 AppGroup 根；多个 AppGroup 时按 SideStore/LiveContainer 关键字对。
static NSString *LCUCBackupMapRoot(NSString *backupName, NSArray *currentNames) {
    if ([currentNames containsObject:backupName]) return backupName;
    if ([backupName hasPrefix:@"AppGroup"]) {
        NSMutableArray *groups = [NSMutableArray array];
        for (NSString *n in currentNames) if ([n hasPrefix:@"AppGroup"]) [groups addObject:n];
        for (NSString *n in groups)
            if (([backupName containsString:@"SideStore"] && [n containsString:@"SideStore"]) ||
                ([backupName containsString:@"LiveContainer"] && [n containsString:@"LiveContainer"])) return n;
        // 带 SideStore/LiveContainer 关键字却对不上：绝不猜进别的组（账户进错组）
        if ([backupName containsString:@"SideStore"] ||
            [backupName containsString:@"LiveContainer"]) return nil;
        return groups.count == 1 ? groups[0] : nil; // 旧 UUID 命名才单组兜底
    }
    return nil;
}
static BOOL LCUCBackupRootNameSafe(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    if ([name containsString:@"/"] || [name containsString:@".."]) return NO;
    return [name isEqual:@"Documents"] || [name isEqual:@"Library"] ||
           [name isEqual:@"tmp"] || [name hasPrefix:@"AppGroup"];
}
static NSDictionary *LCUCBackupManifest(NSString *backupDir) {
    NSData *d = [NSData dataWithContentsOfFile:[backupDir stringByAppendingPathComponent:@"manifest.json"]];
    id obj = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [obj isKindOfClass:NSDictionary.class] && [obj[@"format"] isEqual:@"lcuc-lc-backup-1"] ? obj : nil;
}
// 恢复前完整性校验：manifest 声明的根都在、文件数/总字节与实数对账、
// 备份时无致命错误、钥匙串文件可解析且条数对账。任一不过就拒绝恢复——
// 残缺备份若直接镜像恢复，会把当前数据删成残缺备份的样子。
// 返回 nil 表示通过，否则是拒绝原因（中文，可直接弹给用户）。
static NSString *LCUCBackupValidateP(NSString *backupDir, NSDictionary *manifest, LCUCBackupProgress progress) {
    if (!manifest) return LCUC_L(@"manifest.json 缺失或格式不对");
    if ([manifest[@"errors"] unsignedLongLongValue] > 0)
        return LCUC_L(@"这份备份在备份时就有文件失败，是残缺备份，不能用来恢复");
    for (id rn in manifest[@"roots"] ?: @[])
        if (!LCUCBackupRootNameSafe(rn)) return LCUC_L(@"备份根目录名异常，拒绝恢复");
    NSArray *roots = [manifest[@"roots"] isKindOfClass:NSArray.class] ? manifest[@"roots"] : nil;
    if (!roots.count) return LCUC_L(@"manifest 里没有备份根目录记录");
    unsigned long long files = 0, bytes = 0;
    NSMutableArray *errors = [NSMutableArray array];
    for (id name in roots) {
        if (![name isKindOfClass:NSString.class]) return LCUC_L(@"manifest 根目录记录损坏");
        NSString *p = [backupDir stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(p.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode))
            return [NSString stringWithFormat:LCUC_L(@"备份缺少 %@ 目录（可能没拷全）"), name];
        LCUCBackupCountTreeP(p, nil, &files, &bytes, errors, progress);
    }
    if (errors.count) return LCUC_L(@"备份里有读不了的目录（可能没拷全）");
    if (files != [manifest[@"files"] unsignedLongLongValue] ||
        bytes != [manifest[@"bytes"] unsignedLongLongValue])
        return [NSString stringWithFormat:LCUC_L(@"备份文件数/大小对不上（manifest %llu 个 · %llu 字节，实际 %llu 个 · %llu 字节），可能没拷全或已被改动"),
                [manifest[@"files"] unsignedLongLongValue], [manifest[@"bytes"] unsignedLongLongValue], files, bytes];
    unsigned long long kcItems = [manifest[@"keychainItems"] unsignedLongLongValue];
    NSData *kcd = [NSData dataWithContentsOfFile:[backupDir stringByAppendingPathComponent:@"keychain.json"]];
    if (kcItems > 0 && !kcd) return LCUC_L(@"备份缺少 keychain.json（账户/证书在里面）");
    if (kcd) {
        id dump = [NSJSONSerialization JSONObjectWithData:kcd options:0 error:nil];
        if (![dump isKindOfClass:NSDictionary.class] || ![dump[@"format"] isEqual:@"lcuc-keychain-1"])
            return LCUC_L(@"keychain.json 损坏");
        if ([dump[@"items"] count] != kcItems) return LCUC_L(@"keychain.json 条数对不上，可能没拷全");
    }
    return nil;
}

static NSString *LCUCBackupValidate(NSString *backupDir, NSDictionary *manifest) {
    return LCUCBackupValidateP(backupDir, manifest, nil);
}

// ---- 覆盖/保留两者（Files 式）：已有备份识别与安全删除 ----
// 只认所选文件夹的直接子目录：备份命名 + 有效 manifest；-incomplete 残缺
// 不算、不动；无 manifest 的同名前缀目录不算（可能是用户自己的文件夹）。
// 返回按创建时间新->旧排序的 @[@{path,name,created}]。
static NSArray *LCUCBackupExistingInFolder(NSString *folder) {
    NSMutableArray *out = [NSMutableArray array];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil] ?: @[]) {
        if (!LCUCBackupIsBackupDirName(name)) continue;
        if ([name containsString:@"-incomplete"]) continue;
        NSString *path = [folder stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0) continue;
        NSDictionary *manifest = nil;
        if (S_ISDIR(st.st_mode)) manifest = LCUCBackupManifest(path);
        else if (S_ISREG(st.st_mode) && [name.lowercaseString hasSuffix:@".zip"])
            manifest = LCUCZipManifest([LCUCZipReader readerWithPath:path]);
        if (!manifest) continue;
        long long created = [manifest[@"created"] longLongValue];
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
// 覆盖收尾：新备份未成功/未自校验通过（succeeded=NO）绝不删旧；成功后只删
// 扫描到的旧备份，且删除前逐份再核对：直接子目录、备份命名、非残缺、
// 不是刚写好的 dest 本身、manifest 仍在。返回没删掉的名称数组（空=全删净）。
static NSArray *LCUCBackupFinishOverwrite(NSString *folder, NSArray *oldPaths,
                                          NSString *dest, BOOL succeeded) {
    if (!succeeded || !oldPaths.count) return @[];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *failed = [NSMutableArray array];
    NSString *canonFolder = LCUCBackupCanon(folder);
    NSString *canonDest = dest.length ? LCUCBackupCanon(dest) : nil;
    for (NSString *path in oldPaths) {
        NSString *name = path.lastPathComponent;
        struct stat pst;
        BOOL isZip = lstat(path.fileSystemRepresentation, &pst) == 0 && S_ISREG(pst.st_mode) &&
            [name.lowercaseString hasSuffix:@".zip"];
        BOOL safe = LCUCBackupIsBackupDirName(name) &&
            ![name containsString:@"-incomplete"] &&
            [LCUCBackupCanon(path.stringByDeletingLastPathComponent) isEqual:canonFolder] &&
            !(canonDest && [LCUCBackupCanon(path) isEqual:canonDest]) &&
            (isZip ? LCUCZipManifest([LCUCZipReader readerWithPath:path]) != nil
                   : LCUCBackupManifest(path) != nil);
        if (!safe) { [failed addObject:name]; continue; }
        if (![fm removeItemAtPath:path error:nil] && [fm fileExistsAtPath:path])
            [failed addObject:name];
    }
    return failed;
}

// 断点续备：skipNames=checkpoint 已完成条目（文件/链接整条跳过，目录只跳
// 条目仍递归找未完成子项）；checkpointBlock 每完成一条回调（上层节流落盘）。
// ---- ZIP 备份：流式写包（不落地文件夹副本）、流式校验/恢复 ----
static BOOL LCUCZipBackupTreeR(LCUCZipWriter *zw, NSString *src, NSString *rel, NSString *relFromRoot,
                               NSString *canonRoot, NSString *canonExclude,
                               unsigned long long *files, unsigned long long *bytes,
                               NSMutableArray *skipped, LCUCBackupProgress progress,
                               NSString *rootName, NSDictionary *excl) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (LCUCBackupIsOurTmp(src.lastPathComponent)) return YES;
    if (LCUCBackupIsExcluded(rootName, relFromRoot, excl)) return YES; // 排除整棵不入包、不记 skipped
    if (LCUCBackupIsTransientTmpStaging(rootName, relFromRoot, src)) {
        LCUCBackupRecordFail(nil, skipped, rel, @"transient-tmp-staging", 0);
        return YES;
    }
    struct stat st;
    if (lstat(src.fileSystemRepresentation, &st) != 0) {
        LCUCBackupRecordFail(nil, skipped, rel, errno == ENOENT ? @"disappeared" : @"lstat", errno);
        return YES;
    }
    // 备份包选在源内时跳过包本身与旧备份，防递归膨胀（规范路径只在根上算一次）
    if (LCUCBackupIsExcludedRel(canonRoot, relFromRoot, canonExclude)) return YES;
    if (S_ISLNK(st.st_mode)) {
        if ([gLCUCBackupSkipNames containsObject:rel]) return YES;
        char buf[4096]; ssize_t n = readlink(src.fileSystemRepresentation, buf, sizeof(buf) - 1);
        if (n <= 0) { LCUCBackupRecordFail(nil, skipped, rel, @"readlink", errno); return YES; }
        buf[n] = 0;
        if (![zw addSymlink:rel target:[NSString stringWithUTF8String:buf] mtime:st.st_mtime])
            LCUCBackupRecordFail(nil, skipped, rel, @"zip-write", errno ?: EIO);
        return YES;
    }
    if (S_ISDIR(st.st_mode)) {
        if (LCUCBackupIsBackupDirName(src.lastPathComponent)) return YES;
        if (![gLCUCBackupSkipNames containsObject:[rel stringByAppendingString:@"/"]] &&
            ![zw addDir:rel mode:(uint32_t)st.st_mode mtime:st.st_mtime]) {
            LCUCBackupRecordFail(nil, skipped, rel, @"zip-write", errno ?: EIO);
            return YES;
        }
        NSArray *children = nil; NSError *e = nil;
        for (int attempt = 0; attempt < 2 && !children; attempt++) {
            e = nil; children = [fm contentsOfDirectoryAtPath:src error:&e];
            if (!children && attempt == 0) usleep(200000);
        }
        if (!children) {
            int err = [e.domain isEqual:NSPOSIXErrorDomain] ? (int)e.code : EIO;
            LCUCBackupRecordFail(nil, skipped, rel, @"listdir", err);
            return YES;
        }
        for (NSString *c in children)
            LCUCZipBackupTreeR(zw, [src stringByAppendingPathComponent:c],
                              [rel stringByAppendingPathComponent:c],
                              relFromRoot.length ? [relFromRoot stringByAppendingPathComponent:c] : c,
                              canonRoot, canonExclude,
                              files, bytes, skipped, progress, rootName, excl);
        return YES;
    }
    if (!S_ISREG(st.st_mode)) return YES; // socket/fifo 跳过
    unsigned long long baseFiles = *files, baseBytes = *bytes;
    NSString *stage = nil; int err = 0; BOOL ok = NO;
    // 尽量全备：直读 -> 协调读落临时文件再入包 -> copyItem 落临时 -> 内存
    for (int attempt = 0; attempt < 4 && !ok; attempt++) {
        struct stat now;
        if (lstat(src.fileSystemRepresentation, &now) != 0) { stage = @"disappeared"; err = errno; break; }
        stage = nil; err = 0;
        NSString *readPath = src; NSString *tmpCopy = nil;
        if (attempt == 1 || attempt == 2) {
            tmpCopy = [NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@".lcuc-tmp-%d-%@", (int)getpid(), NSUUID.UUID.UUIDString]];
            BOOL copied = NO;
            if (attempt == 1) {
                NSFileCoordinator *coord = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
                NSError *ce = nil; __block BOOL inner = NO;
                [coord coordinateReadingItemAtURL:[NSURL fileURLWithPath:src]
                    options:NSFileCoordinatorReadingWithoutChanges error:&ce
                    byAccessor:^(NSURL *url) {
                        inner = [fm copyItemAtPath:url.path toPath:tmpCopy error:nil];
                    }];
                copied = inner;
                if (!copied) { stage = @"coordinate"; err = EIO; }
            } else {
                NSError *ce = nil;
                copied = [fm copyItemAtPath:src toPath:tmpCopy error:&ce];
                if (!copied) { stage = @"copyItem";
                    err = [ce.domain isEqual:NSPOSIXErrorDomain] ? (int)ce.code : EIO; }
            }
            if (!copied) { usleep(100000 << attempt); continue; }
            readPath = tmpCopy;
        }
        ok = [zw addFile:readPath name:rel mode:(uint32_t)st.st_mode mtime:st.st_mtime
            progress:progress ? ^(unsigned long long inFile) {
                progress(baseFiles, baseBytes + inFile, src.lastPathComponent);
            } : nil stage:&stage err:&err];
        if (tmpCopy) [fm removeItemAtPath:tmpCopy error:nil];
        if (!ok && attempt < 3) usleep(100000 << attempt);
    }
    if (ok) {
        // manifest 字节以实际入包条目为准（源文件预扫描后变大小也不对不上账）
        (*files)++; *bytes += zw.entries.lastObject.size;
        if (gLCUCBackupCheckpointBlock)
            gLCUCBackupCheckpointBlock(zw, *files, *bytes, skipped);
        if (progress) progress(*files, *bytes, src.lastPathComponent);
    } else {
        LCUCBackupRecordFail(nil, skipped, rel, stage, err);
    }
    return YES;
}
static BOOL LCUCZipBackupTree(LCUCZipWriter *zw, NSString *src, NSString *rel, NSString *exclude,
                              unsigned long long *files, unsigned long long *bytes,
                              NSMutableArray *skipped, LCUCBackupProgress progress,
                              NSDictionary *excl) {
    NSString *canonRoot = nil;
    NSString *canonExclude = LCUCBackupExcludeCanon(src, exclude, &canonRoot);
    return LCUCZipBackupTreeR(zw, src, rel, @"", canonRoot, canonExclude,
                              files, bytes, skipped, progress,
                              rel.pathComponents.firstObject ?: rel, excl);
}
// zip 备份校验：中央目录 + manifest 对账 + 逐条 CRC（流式，不解压落地）
static NSDictionary *LCUCZipManifest(LCUCZipReader *r) {
    NSData *d = [r dataForEntry:[r entryNamed:@"manifest.json"] maxSize:1024 * 1024];
    id obj = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [obj isKindOfClass:NSDictionary.class] && [obj[@"format"] isEqual:@"lcuc-lc-backup-1"] ? obj : nil;
}
static NSString *LCUCZipValidate(LCUCZipReader *r, NSDictionary *manifest,
                                 LCUCBackupProgress progress) {
    if (!r) return LCUC_L(@"不是有效的备份包（中央目录读不了）");
    if (!manifest) return LCUC_L(@"manifest.json 缺失或格式不对");
    if ([manifest[@"errors"] unsignedLongLongValue] > 0)
        return LCUC_L(@"这份备份在备份时就有文件失败，是残缺备份，不能用来恢复");
    NSArray *roots = [manifest[@"roots"] isKindOfClass:NSArray.class] ? manifest[@"roots"] : nil;
    if (!roots.count) return LCUC_L(@"manifest 里没有备份根目录记录");
    unsigned long long files = 0, bytes = 0, doneBytes = 0;
    unsigned long long totalBytes = [manifest[@"bytes"] unsignedLongLongValue];
    for (LCUCZipEntry *e in r.entries) {
        BOOL isDir = [e.name hasSuffix:@"/"];
        BOOL isLink = (e.mode & 0170000) == 0120000;
        if (!isDir && !isLink && ![e.name isEqual:@"manifest.json"] && ![e.name isEqual:@"keychain.json"]) {
            files++; bytes += e.size;
        }
        unsigned long long base = doneBytes;
        if (![r verifyEntryCRC:e progress:progress ? ^(unsigned long long inEntry) {
                progress(files, base + inEntry, e.name.lastPathComponent);
            } : nil])
            return [NSString stringWithFormat:LCUC_L(@"备份包条目 %@ CRC 校验失败，包已损坏"), e.name];
        doneBytes += e.size;
        (void)totalBytes;
    }
    if (files != [manifest[@"files"] unsignedLongLongValue] ||
        bytes != [manifest[@"bytes"] unsignedLongLongValue])
        return [NSString stringWithFormat:LCUC_L(@"备份文件数/大小对不上（manifest %llu 个 · %llu 字节，实际 %llu 个 · %llu 字节），可能没拷全或已被改动"),
                [manifest[@"files"] unsignedLongLongValue], [manifest[@"bytes"] unsignedLongLongValue], files, bytes];
    unsigned long long kcItems = [manifest[@"keychainItems"] unsignedLongLongValue];
    LCUCZipEntry *kc = [r entryNamed:@"keychain.json"];
    if (kcItems > 0 && !kc) return LCUC_L(@"备份缺少 keychain.json（账户/证书在里面）");
    if (kc) {
        NSData *kcd = [r dataForEntry:kc maxSize:64 * 1024 * 1024];
        id dump = kcd ? [NSJSONSerialization JSONObjectWithData:kcd options:0 error:nil] : nil;
        if (![dump isKindOfClass:NSDictionary.class] || ![dump[@"format"] isEqual:@"lcuc-keychain-1"])
            return LCUC_L(@"keychain.json 损坏");
        if ([dump[@"items"] count] != kcItems) return LCUC_L(@"keychain.json 条数对不上，可能没拷全");
    }
    return nil;
}
// 备份收尾自校验（目录级）：条目 CRC/大小写入时已逐条对账（实际字节 CRC +
// 变化检出回滚），收尾只复核中央目录/manifest/keychain，不再整包重读——
// 22GB 包整包 CRC 复读要几分钟，用户时间成本不允许。恢复/校验仍全量 CRC。
static NSString *LCUCZipValidateDirectory(LCUCZipReader *r, NSDictionary *manifest) {
    if (!r) return LCUC_L(@"不是有效的备份包（中央目录读不了）");
    if (!manifest) return LCUC_L(@"manifest.json 缺失或格式不对");
    unsigned long long files = 0, bytes = 0;
    for (LCUCZipEntry *e in r.entries) {
        BOOL isDir = [e.name hasSuffix:@"/"];
        BOOL isLink = (e.mode & 0170000) == 0120000;
        if (!isDir && !isLink && ![e.name isEqual:@"manifest.json"] &&
            ![e.name isEqual:@"keychain.json"]) { files++; bytes += e.size; }
        if (e.offset > 0 && e.compSize > 0 && e.size == 0 && !isDir && !isLink)
            return [NSString stringWithFormat:LCUC_L(@"备份包条目 %@ CRC 校验失败，包已损坏"), e.name];
    }
    if (files != [manifest[@"files"] unsignedLongLongValue] ||
        bytes != [manifest[@"bytes"] unsignedLongLongValue])
        return [NSString stringWithFormat:LCUC_L(@"备份文件数/大小对不上（manifest %llu 个 · %llu 字节，实际 %llu 个 · %llu 字节），可能没拷全或已被改动"),
                [manifest[@"files"] unsignedLongLongValue], [manifest[@"bytes"] unsignedLongLongValue], files, bytes];
    if ([manifest[@"keychainItems"] unsignedLongLongValue] > 0 &&
        ![r entryNamed:@"keychain.json"])
        return LCUC_L(@"备份缺少 keychain.json（账户/证书在里面）");
    return nil;
}
// zip slip 防护：条目路径分量不许 .. / 绝对 / 空
static BOOL LCUCZipNameSafe(NSString *name) {
    if (!name.length || [name hasPrefix:@"/"]) return NO;
    for (NSString *c in [name componentsSeparatedByString:@"/"])
        if ([c isEqual:@".."]) return NO;
    return YES;
}
// zip 恢复：流式解压直达目标（不整份落地），符号链接最后建，
// 写文件前查父路径无符号链接（防链接逃逸），条目名先过 zip slip 检查。
static void LCUCZipRestore(LCUCZipReader *r, NSDictionary *manifest,
                           NSDictionary *curByName, NSDictionary *mapping, NSDictionary *mapCount,
                           NSString *protectPath,
                           unsigned long long *files, unsigned long long *bytes,
                           NSMutableArray *errors, NSMutableArray *restoredRoots,
                           LCUCBackupProgress progress) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableDictionary *entrySetByRoot = [NSMutableDictionary dictionary];
    NSMutableArray *links = [NSMutableArray array];
    NSMutableSet *rootsWithErrors = [NSMutableSet set];
    for (LCUCZipEntry *e in r.entries) {
        if ([e.name isEqual:@"manifest.json"] || [e.name isEqual:@"keychain.json"]) continue;
        if (!LCUCZipNameSafe(e.name)) {
            [errors addObject:LCUCBackupErr(e.name, @"zip-slip", EINVAL)];
            continue;
        }
        NSArray *parts = [e.name componentsSeparatedByString:@"/"];
        NSString *rootName = parts.firstObject;
        NSString *mapped = mapping[rootName];
        if (!mapped || !curByName[mapped]) continue;
        NSString *relInRoot = [[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)]
                               componentsJoinedByString:@"/"];
        if ([relInRoot hasSuffix:@"/"]) relInRoot = [relInRoot substringToIndex:relInRoot.length - 1];
        if (!entrySetByRoot[mapped]) entrySetByRoot[mapped] = [NSMutableSet set];
        if (relInRoot.length) [entrySetByRoot[mapped] addObject:relInRoot];
        // 包内本体是旧签名，跳过不覆盖当前已签名本体（entrySet 已记，镜像不删）
        if (LCUCBackupIsSelfDylibRel(relInRoot)) continue;
        if (LCUCBackupIsSideStoreAppRel(relInRoot) &&
            LCUCBackupSkipSideStoreOnRestore(
                [manifest[@"exclusions"] isKindOfClass:NSDictionary.class]
                    ? manifest[@"exclusions"] : nil)) continue;
        NSString *dst = relInRoot.length
            ? [curByName[mapped] stringByAppendingPathComponent:relInRoot] : curByName[mapped];
        BOOL isDir = [e.name hasSuffix:@"/"];
        BOOL isLink = (e.mode & 0170000) == 0120000;
        if (isLink) { [links addObject:@[e, dst, mapped]]; continue; }
        if (isDir) {
            struct stat dstSt;
            if (lstat(dst.fileSystemRepresentation, &dstSt) == 0 && !S_ISDIR(dstSt.st_mode))
                [fm removeItemAtPath:dst error:nil];
            [fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
            continue;
        }
        // 父路径任一分量是符号链接就拒绝（防借链接写出容器）
        BOOL parentLink = NO;
        NSString *walk = curByName[mapped];
        NSArray *relParts = [relInRoot componentsSeparatedByString:@"/"];
        for (NSUInteger i = 0; i + 1 < relParts.count; i++) {
            walk = [walk stringByAppendingPathComponent:relParts[i]];
            struct stat wst;
            if (lstat(walk.fileSystemRepresentation, &wst) == 0 && S_ISLNK(wst.st_mode)) { parentLink = YES; break; }
        }
        if (parentLink) {
            [errors addObject:LCUCBackupErr(e.name, @"symlink-parent", EINVAL)];
            [rootsWithErrors addObject:mapped];
            continue;
        }
        [fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent
            withIntermediateDirectories:YES attributes:nil error:nil];
        static unsigned long counter;
        NSString *tmp = [dst.stringByDeletingLastPathComponent stringByAppendingPathComponent:
            [NSString stringWithFormat:@".lcuc-tmp-%d-%lu", (int)getpid(), ++counter]];
        int out = open(tmp.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
        if (out < 0 && errno == EACCES) { LCUCBackupMakeParentWritable(tmp);
            out = open(tmp.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600); }
        if (out < 0) {
            [errors addObject:LCUCBackupErr(e.name, @"create", errno)];
            [rootsWithErrors addObject:mapped];
            continue;
        }
        unsigned long long baseFiles = *files, baseBytes = *bytes;
        uint32_t crc = 0;
        BOOL ok = [r streamEntry:e toFd:out crcOut:&crc
            progress:progress ? ^(unsigned long long inEntry) {
                progress(baseFiles, baseBytes + inEntry, e.name.lastPathComponent);
            } : nil];
        if (ok && crc != e.crc) ok = NO;
        if (ok) {
            fchmod(out, e.mode & 07777);
            struct timespec ts[2] = {{e.mtime, 0}, {e.mtime, 0}};
            futimens(out, ts);
        }
        close(out);
        if (!ok) {
            unlink(tmp.fileSystemRepresentation);
            [errors addObject:LCUCBackupErr(e.name, @"extract", EIO)];
            [rootsWithErrors addObject:mapped];
            continue;
        }
        struct stat dstSt;
        if (lstat(dst.fileSystemRepresentation, &dstSt) == 0 && S_ISDIR(dstSt.st_mode))
            [fm removeItemAtPath:dst error:nil];
        if (rename(tmp.fileSystemRepresentation, dst.fileSystemRepresentation) != 0) {
            unlink(tmp.fileSystemRepresentation);
            [errors addObject:LCUCBackupErr(e.name, @"rename", errno)];
            [rootsWithErrors addObject:mapped];
            continue;
        }
        (*files)++; *bytes += e.size;
        if (progress) progress(*files, *bytes, e.name.lastPathComponent);
    }
    for (NSArray *l in links) {
        LCUCZipEntry *e = l[0]; NSString *dst = l[1];
        NSData *d = [r dataForEntry:e maxSize:4096];
        NSString *target = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        if (!target) { [errors addObject:LCUCBackupErr(e.name, @"symlink-read", EIO)]; continue; }
        [fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent
            withIntermediateDirectories:YES attributes:nil error:nil];
        [fm removeItemAtPath:dst error:nil];
        if (symlink(target.fileSystemRepresentation, dst.fileSystemRepresentation) != 0)
            [errors addObject:LCUCBackupErr(e.name, @"symlink", errno)];
    }
    // 镜像删除：目标里包内没有的删掉；该根有失败/多根同目标时不删。
    // 备份时排除的（manifest exclusions）现有文件不删：没备进来≠该删。
    NSDictionary *excl = [manifest[@"exclusions"] isKindOfClass:NSDictionary.class]
        ? manifest[@"exclusions"] : nil;
    for (NSString *mapped in entrySetByRoot) {
        [restoredRoots addObject:@[mapped, curByName[mapped]]];
        if ([rootsWithErrors containsObject:mapped]) continue;
        if ([mapCount[mapped] unsignedIntegerValue] != 1) continue;
        NSSet *keep = entrySetByRoot[mapped];
        NSString *rootPath = curByName[mapped];
        // 先收集全部相对路径，深的先处理：删文件、再删空目录
        NSMutableArray *all = [NSMutableArray array];
        NSMutableArray *stack = [NSMutableArray arrayWithObject:@""];
        while (stack.count) {
            NSString *rel = stack.lastObject; [stack removeLastObject];
            NSString *dir = rel.length ? [rootPath stringByAppendingPathComponent:rel] : rootPath;
            for (NSString *c in [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
                if (LCUCBackupIsBackupDirName(c) || LCUCBackupIsOurTmp(c)) continue;
                NSString *childRel = rel.length ? [rel stringByAppendingPathComponent:c] : c;
                NSString *childPath = [rootPath stringByAppendingPathComponent:childRel];
                if (protectPath.length && LCUCBackupPathInside(protectPath, childPath)) continue;
                // 保护子树不列入删除候选也不递归；其祖先目录因非空自然不被当空目录删
                if (LCUCBackupRestoreProtected(mapped, childRel, excl, mapping)) continue;
                [all addObject:childRel];
                struct stat cst;
                if (lstat(childPath.fileSystemRepresentation, &cst) == 0 && S_ISDIR(cst.st_mode))
                    [stack addObject:childRel];
            }
        }
        [all sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSUInteger da = [a componentsSeparatedByString:@"/"].count;
            NSUInteger db = [b componentsSeparatedByString:@"/"].count;
            return da > db ? NSOrderedAscending : (da < db ? NSOrderedDescending : NSOrderedSame);
        }];
        for (NSString *rel in all) {
            if ([keep containsObject:rel]) continue;
            if (LCUCBackupRestoreProtected(mapped, rel, excl, mapping)) continue;
            NSString *path = [rootPath stringByAppendingPathComponent:rel];
            struct stat cst;
            if (lstat(path.fileSystemRepresentation, &cst) != 0) continue;
            if (S_ISDIR(cst.st_mode)) {
                if (![fm contentsOfDirectoryAtPath:path error:nil].count)
                    [fm removeItemAtPath:path error:nil];
            } else [fm removeItemAtPath:path error:nil];
        }
    }
}
// 校验只针对最新包：按文件名时间戳 > 修改时间 > 名称排序取第一，
// 旧包不验不报；最新包损坏也只报它，绝不退回去验旧包冒充通过。
static long long LCUCBackupNameTimestamp(NSString *name) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
        @"(\\d{8})-(\\d{6})" options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
    if (!m) return 0;
    NSString *d = [name substringWithRange:[m rangeAtIndex:1]];
    NSString *t = [name substringWithRange:[m rangeAtIndex:2]];
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyyMMdd-HHmmss";
    NSDate *date = [df dateFromString:[NSString stringWithFormat:@"%@-%@", d, t]];
    return date ? (long long)date.timeIntervalSince1970 : 0;
}
static NSString *LCUCBackupLatestInFolder(NSString *folder) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *cands = [NSMutableArray array];
    for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil] ?: @[]) {
        if (!LCUCBackupIsBackupDirName(name)) continue;
        if ([name containsString:@"-incomplete"]) continue;
        NSString *path = [folder stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0) continue;
        BOOL ok = S_ISDIR(st.st_mode) ||
            (S_ISREG(st.st_mode) && [name.lowercaseString hasSuffix:@".zip"]);
        if (!ok) continue;
        [cands addObject:@{@"path": path, @"name": name,
                           @"ts": @(LCUCBackupNameTimestamp(name)),
                           @"mtime": @((long long)st.st_mtime)}];
    }
    [cands sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        long long ta = [a[@"ts"] longLongValue], tb = [b[@"ts"] longLongValue];
        if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
        long long ma = [a[@"mtime"] longLongValue], mb = [b[@"mtime"] longLongValue];
        if (ma != mb) return ma > mb ? NSOrderedAscending : NSOrderedDescending;
        return [b[@"name"] compare:a[@"name"]];
    }];
    return cands.firstObject[@"path"];
}
