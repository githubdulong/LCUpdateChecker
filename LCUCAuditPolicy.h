#pragma once
#import <Foundation/Foundation.h>
#import "LCUCVersionMapPolicy.h"

// 0.9.17 审计修复纯逻辑：不依赖 UIKit，可离线测试。

// ---- BG 结果代次与清理所有权分离 ----
// abort 只作废结果代次（本轮结果丢弃），清理所有权仍属本轮 owner；
// finish 时 owner 匹配才清 checking/锁，新一轮 owner 不被旧轮 finish 清掉。
typedef struct {
    NSUInteger resultGeneration; // 当前有效结果代次
    NSUInteger ownerGeneration;  // 持有 checking/锁的轮次，0=无
    BOOL checking;
    BOOL aborted;
} LCUCBGState;
static inline NSUInteger LCUCBGBegin(LCUCBGState *s) {
    if (!s || s->checking) return 0;
    s->checking = YES; s->aborted = NO;
    s->ownerGeneration = ++s->resultGeneration;
    return s->ownerGeneration;
}
static inline BOOL LCUCBGAbortState(LCUCBGState *s) {
    if (!s || !s->checking) return NO;
    s->resultGeneration++; // 只作废结果，不动 owner/checking
    s->aborted = YES;
    return YES;
}
// 返回 bit0=结果仍有效 bit1=本轮负责清理（已清 checking/owner）
static inline NSInteger LCUCBGFinishState(LCUCBGState *s, NSUInteger gen) {
    if (!s || !gen) return 0;
    NSInteger r = 0;
    if (gen == s->resultGeneration && !s->aborted) r |= 1;
    if (gen == s->ownerGeneration) {
        s->checking = NO; s->ownerGeneration = 0; s->aborted = NO;
        r |= 2;
    }
    return r;
}

// ---- 源覆盖集合按源合并 ----
// oldBySource: url->[bid]（含 __legacy__ 旧无归属集合）；
// roundBySource: 本轮各源覆盖 bid；succeeded: 本轮成功源；
// enabled: 当前启用源（停用/已移除源剔除）；
// foreground=YES 成功源替换、失败源保留旧覆盖，全部启用源成功时丢 legacy；
// foreground=NO（后台）成功源合并写入（并集），其余保留。
static inline NSDictionary *LCUCMergeSourceCovered(NSDictionary *oldBySource,
                                                   NSDictionary *roundBySource,
                                                   NSSet *succeeded,
                                                   NSSet *enabled,
                                                   BOOL foreground) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    BOOL allEnabledSucceeded = enabled.count > 0;
    for (NSString *u in enabled ?: @[])
        if (![succeeded containsObject:u]) allEnabledSucceeded = NO;
    for (NSString *url in oldBySource.allKeys ?: @[]) {
        if ([url isEqualToString:@"__legacy__"]) {
            if (foreground && allEnabledSucceeded) continue; // 全成功可重算，旧无归属集合退场
            NSArray *bids = [oldBySource[url] isKindOfClass:NSArray.class] ? oldBySource[url] : @[];
            if (bids.count) out[url] = bids;
            continue;
        }
        if (enabled && ![enabled containsObject:url]) continue; // 停用/移除剔除
        if ([succeeded containsObject:url]) {
            if (foreground) continue; // 前台成功源整表替换（下方写入本轮）
            NSMutableSet *merged = [NSMutableSet setWithArray:
                [oldBySource[url] isKindOfClass:NSArray.class] ? oldBySource[url] : @[]];
            NSArray *round = [roundBySource[url] isKindOfClass:NSArray.class] ? roundBySource[url] : @[];
            [merged addObjectsFromArray:round]; // 后台合并写入只增本轮成功源的
            if (merged.count) out[url] = merged.allObjects;
        } else {
            NSArray *bids = [oldBySource[url] isKindOfClass:NSArray.class] ? oldBySource[url] : @[];
            if (bids.count) out[url] = bids; // 失败源保留旧覆盖
        }
    }
    for (NSString *url in succeeded ?: @[]) {
        if (enabled && ![enabled containsObject:url]) continue;
        if (out[url]) continue; // 后台已合并
        NSArray *round = [roundBySource[url] isKindOfClass:NSArray.class] ? roundBySource[url] : @[];
        if (round.count) out[url] = round;
        // 成功但本轮零覆盖：不写空表，旧覆盖已按替换语义清除
    }
    return out;
}
static inline NSSet *LCUCSourceCoveredUnion(NSDictionary *bySource) {
    NSMutableSet *s = [NSMutableSet set];
    for (NSString *url in bySource.allKeys ?: @[]) {
        id bids = bySource[url];
        if ([bids isKindOfClass:NSArray.class]) [s addObjectsFromArray:bids];
    }
    return s;
}

// ---- App 忽略统一判定（候选表 ignored=明确忽略此 App）----
static inline BOOL LCUCIsAppIgnoredIn(NSDictionary *candidates, NSString *bid) {
    if (!bid.length || ![candidates isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *e = [candidates[bid] isKindOfClass:NSDictionary.class] ? candidates[bid] : nil;
    return [e[@"ignored"] isKindOfClass:NSNumber.class] && [e[@"ignored"] boolValue];
}

// ---- 版本忽略判定（忽略此版本）：只匹配被忽略的那个版本 ----
// 旧实现用 CompareVersions(ver,ignored)<=0：普通版本号没事，但源版本是
// commit hash（如 Facet b60a95af...44da4）时退化成字符串比大小，新 hash
// 或新版本号只要字典序排在被忽略 hash 前面就被永久吞掉、再不提醒。
// 口径：同一版本才忽略（v 前缀、1.0 与 1.0.0 视为同一版）；不同版本号/
// 不同 hash 一律重新提醒。App 忽略与此独立，一直不提醒直到取消。
static inline NSString *LCUCVersionIgnoreNorm(NSString *s) {
    if (![s isKindOfClass:NSString.class]) return @"";
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (s.length > 1 && ([s hasPrefix:@"v"] || [s hasPrefix:@"V"]) &&
        [NSCharacterSet.decimalDigitCharacterSet characterIsMember:[s characterAtIndex:1]])
        s = [s substringFromIndex:1];
    return s;
}
// 数字核心版本解析：1.98.16 / 1.0-beta / 1.0rc1 / 1.0+build。
// 成功时 parts=数字段、suffix=预发布后缀（小写，无后缀为空串）。
static inline BOOL LCUCVersionNumericCore(NSString *s, NSArray **parts, NSString **suffix) {
    if (!s.length || ![NSCharacterSet.decimalDigitCharacterSet characterIsMember:[s characterAtIndex:0]])
        return NO;
    NSUInteger i = 0;
    while (i < s.length) {
        unichar c = [s characterAtIndex:i];
        if ((c >= '0' && c <= '9') || c == '.') i++; else break;
    }
    NSString *core = [s substringToIndex:i];
    NSString *rest = [s substringFromIndex:i];
    NSMutableArray *ps = [NSMutableArray array];
    for (NSString *p in [core componentsSeparatedByString:@"."]) {
        if (!p.length) return NO;
        [ps addObject:@(p.integerValue)];
    }
    NSRange plus = [rest rangeOfString:@"+"];
    if (plus.location != NSNotFound) rest = [rest substringToIndex:plus.location];
    rest = [rest stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"-_."]];
    if (parts) *parts = ps;
    if (suffix) *suffix = rest.lowercaseString;
    return YES;
}
// 后缀是否为预发布标识：beta/rc 等是版本阶段，正式版出来要重新提醒；
// terminus 等渠道/变体后缀不是阶段，同一数字核心就是同一版——忽略时存的
// 是 GitHub 标签 v2.0.4-terminus，源渠道给的却是纯 2.0.4，两边必须对上，
// 否则忽略了还提示（lara-f2 实测）。
static inline BOOL LCUCVersionSuffixIsPrerelease(NSString *s) {
    if (!s.length) return NO;
    for (NSString *kw in @[@"alpha", @"beta", @"rc", @"preview", @"dev",
                           @"nightly", @"snapshot", @"canary", @"test",
                           @"insider", @"early", @"pre"])
        if ([s hasPrefix:kw]) return YES;
    return NO;
}
static inline BOOL LCUCVersionIgnoreMatches(NSString *ignoredVer, NSString *ver) {
    NSString *a = LCUCVersionIgnoreNorm(ignoredVer), *b = LCUCVersionIgnoreNorm(ver);
    if (!a.length || !b.length) return NO;
    if ([a caseInsensitiveCompare:b] == NSOrderedSame) return YES;
    NSArray *ap = nil, *bp = nil; NSString *as = nil, *bs = nil;
    if (!LCUCVersionNumericCore(a, &ap, &as) || !LCUCVersionNumericCore(b, &bp, &bs))
        return NO; // hash 等非数字版本：只认完全相同，不同 hash 重新提醒
    if (![as isEqualToString:bs]) {
        // 一边纯版本号、一边带非预发布渠道后缀：同一版，忽略生效。
        BOOL channelOnly = (!as.length && !LCUCVersionSuffixIsPrerelease(bs)) ||
                           (!bs.length && !LCUCVersionSuffixIsPrerelease(as));
        if (!channelOnly) return NO;
    }
    for (NSUInteger i = 0; i < MAX(ap.count, bp.count); i++) {
        NSInteger av = i < ap.count ? [ap[i] integerValue] : 0;
        NSInteger bv = i < bp.count ? [bp[i] integerValue] : 0;
        if (av != bv) return NO;
    }
    return YES;
}
static inline BOOL LCUCIsVersionIgnoredIn(NSDictionary *ignored, NSString *bid, NSString *ver) {
    if (!bid.length || !ver.length || ![ignored isKindOfClass:NSDictionary.class]) return NO;
    id ig = ignored[bid];
    return [ig isKindOfClass:NSString.class] && LCUCVersionIgnoreMatches(ig, ver);
}
// 忽略列表短显示：hash 长串截成 b60a95af…44da4，普通版本号原样。
static inline NSString *LCUCShortVersionForDisplay(NSString *ver) {
    if (![ver isKindOfClass:NSString.class]) return @"";
    NSString *s = [ver stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (s.length <= 16) return s;
    return [NSString stringWithFormat:@"%@…%@",
        [s substringToIndex:8], [s substringFromIndex:s.length - 5]];
}

// ---- 多 guest 宠物认领决策：永远跟随当前前台页面 ----
// 认领记录 {pid, at=心跳, activeAt=该进程最近一次 DidBecomeActive}。
// 最新激活者胜：切到第二个 App 时新前台 activeAt 更新，立即接管不等旧心跳过期；
// 旧 guest ResignActive 立即隐藏+释放。心跳过期（被杀/挂起）同样可接管。
typedef NS_ENUM(NSInteger, LCUCPetClaimDecision) {
    LCUCPetClaimWrite = 0,   // 写/续自己的认领并显示（接管或续期）
    LCUCPetClaimHideOther,   // 他人更新激活且心跳新鲜：隐藏、停写
    LCUCPetClaimRelease,     // 设置打开/无宠物/非宠物触发：释放自己认领、不写
    LCUCPetClaimHideSelf,    // 本进程非 Active：立即隐藏并释放自己认领
};
static inline LCUCPetClaimDecision LCUCPetFollowDecision(
    BOOL triggerPet, BOOL settingsOpen, BOOL hasFloat, BOOL appActive,
    NSInteger claimId, NSTimeInterval claimAt, NSTimeInterval claimActiveAt,
    NSInteger myPid, NSTimeInterval myActiveAt, NSTimeInterval now) {
    if (!triggerPet || settingsOpen || !hasFloat) return LCUCPetClaimRelease;
    if (!appActive) return LCUCPetClaimHideSelf;
    BOOL other = claimId > 0 && claimId != myPid;
    if (other) {
        BOOL fresh = claimAt > 0 && now >= claimAt && now - claimAt < 2.5;
        if (!fresh) return LCUCPetClaimWrite; // 被杀/挂起心跳过期：接管
        if (claimActiveAt > myActiveAt) return LCUCPetClaimHideOther; // 对方更新激活
        if (claimActiveAt == myActiveAt && claimId > myPid)
            return LCUCPetClaimHideOther; // 同毫秒激活 pid 大者胜，防来回抢
        return LCUCPetClaimWrite; // 我更新激活（含旧版无 activeAt）：立即接管
    }
    return LCUCPetClaimWrite; // 无认领/自己续期
}
// ---- 前台 owner 判定（0.9.19）----
// LC 多任务所有 guest scene 恒 foreground=YES，切换只改 host 视图层级，
// DidBecomeActive/ResignActive 不触发。host 判定最前 Decorated 窗口写 owner，
// guest/host 按 owner 显示。owner 不新鲜=未知，回退旧认领/自然遮挡，绝不全藏。
typedef NS_ENUM(NSInteger, LCUCPetFrontDecision) {
    LCUCPetFrontUnknown = 0, // 无新鲜 owner：回退
    LCUCPetFrontShow = 1,
    LCUCPetFrontHide = 2,
};
static inline LCUCPetFrontDecision LCUCPetFrontDecisionFor(
    NSInteger ownerPid, NSTimeInterval ownerAt, NSInteger myPid,
    BOOL ownerIsMeByUUID, NSTimeInterval now) {
    if (ownerAt <= 0 || now < ownerAt || now - ownerAt >= 2.0)
        return LCUCPetFrontUnknown;
    if (ownerIsMeByUUID) return LCUCPetFrontShow;
    if (ownerPid > 0 && ownerPid == myPid) return LCUCPetFrontShow;
    return LCUCPetFrontHide;
}
// host 主页：有新鲜 guest 认领就藏自己那只，认领释放/过期立即恢复。
static inline BOOL LCUCPetHostShouldHide(BOOL triggerPet, NSInteger claimId,
                                         NSTimeInterval claimAt, NSInteger myPid,
                                         NSTimeInterval now) {
    return triggerPet && claimId > 0 && claimId != myPid && claimAt > 0 &&
           now >= claimAt && now - claimAt < 2.5;
}

// ---- 同版本 downloadURL 优先的条目替换 ----
static inline BOOL LCUCShouldReplaceUpdate(NSString *oldVer, NSString *oldDL,
                                           NSString *newVer, NSString *newDL) {
    if (!newVer.length) return NO;
    if (!oldVer.length) return YES;
    NSComparisonResult c = LCUCVMCompareVersions(newVer, oldVer);
    if (c == NSOrderedDescending) return YES;
    if (c == NSOrderedSame && !oldDL.length && newDL.length) return YES;
    return NO;
}

// ---- 前台合并保留旧更新（与后台口径一致）----
// kind 0源 1GitHub 2本地；scope 0源 1GitHub 2双开；
// channelFailed 本渠道本轮失败；localChecked 本地本轮是否真检过；
// githubChecked 本轮是否跑 GitHub（含强制一次）。
static inline BOOL LCUCForegroundKeepOldUpdate(NSInteger kind, NSInteger scope,
                                               BOOL githubChecked, BOOL localChecked,
                                               BOOL channelFailed, BOOL stillInstalled,
                                               BOOL ignored) {
    if (ignored || !stillInstalled) return NO;
    if (channelFailed) return YES;
    if (kind == 0) return scope == 1;                 // 源范围外保留
    if (kind == 1) return !githubChecked;             // GitHub 范围外保留
    if (kind == 2) return !localChecked;              // 本地未检保留
    return YES;
}
// 后台部分合并：有任务且至少一个渠道成功才合并，全失败才整轮丢弃。
static inline BOOL LCUCBGShouldDiscardRound(NSInteger tasks, NSInteger succeededTasks) {
    return tasks <= 0 || succeededTasks <= 0;
}
// 手动锁重试：上限 6 次（每次 5 秒），代次过期不再重试。
static inline BOOL LCUCManualLockShouldRetry(NSInteger retry, NSUInteger gen, NSUInteger currentGen) {
    return gen == currentGen && retry < 6;
}


// 多 IPA 资产评分：正式包优先，变体/模拟器/调试包降权，名字含 App 名与
// 版本号加分。通用规则不写死 App（beta-9 三包选 A13-redirect 变体教训）。
static inline NSInteger LCUCAssetScore(NSString *name, NSString *appName) {
    NSString *low = [name lowercaseString] ?: @"";
    if (!([low hasSuffix:@".ipa"] || [low hasSuffix:@".tipa"])) return -1000;
    NSInteger sc = 0;
    NSString *norm = [[low componentsSeparatedByCharactersInSet:
        [NSCharacterSet alphanumericCharacterSet].invertedSet]
        componentsJoinedByString:@""];
    NSString *appNorm = [[[(appName ?: @"") lowercaseString]
        componentsSeparatedByCharactersInSet:
        [NSCharacterSet alphanumericCharacterSet].invertedSet]
        componentsJoinedByString:@""];
    if (appNorm.length && [norm containsString:appNorm]) sc += 4;
    for (NSString *bad in @[@"redirect", @"simulator", @"debug", @"unsigned",
                            @"legacy", @"old", @"backup", @"testflight"])
        if ([low containsString:bad]) sc -= 6;
    if ([low containsString:@"universal"]) sc += 2;
    if ([low containsString:@"arm64"]) sc += 1;
    // 文件名带数字版本号更像正式包
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"[0-9]+\\.[0-9]+" options:0 error:nil];
    if ([re firstMatchInString:low options:0 range:NSMakeRange(0, low.length)]) sc += 2;
    return sc;
}
static inline NSDictionary *LCUCSelectAsset(NSArray *assets, NSString *appName) {
    NSDictionary *best = nil; NSInteger bestScore = -1001;
    for (id a0 in assets ?: @[]) {
        if (![a0 isKindOfClass:NSDictionary.class]) continue;
        NSString *name = [a0[@"name"] isKindOfClass:NSString.class] ? a0[@"name"] : @"";
        NSInteger sc = LCUCAssetScore(name, appName);
        if (sc <= -1000) continue;
        if (!best || sc > bestScore) { best = a0; bestScore = sc; }
    }
    return best;
}

// ---- 候选/已绑定 Release 选择同口径 ----
// 非 draft 中优先非 prerelease 最高 tag，无则 prerelease 最高 tag；
// requireAsset 时只在带可安装资产（ipa/tipa 优先，其次 zip/deb/dmg）的
// Release 里选，kindOut/dlOut 回填所选资产（dl 只给 ipa/tipa 直装）。
static inline NSDictionary *LCUCSelectRelease(NSArray *releases, BOOL requireAsset,
                                              NSString *__autoreleasing *kindOut, NSString *__autoreleasing *dlOut) {
    NSDictionary *bestStable = nil, *bestPre = nil;
    NSString *stableKind = nil, *preKind = nil, *stableDL = nil, *preDL = nil;
    for (id r0 in releases ?: @[]) {
        if (![r0 isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *r = r0;
        if ([r[@"draft"] isKindOfClass:NSNumber.class] && [r[@"draft"] boolValue]) continue;
        NSString *tag = [r[@"tag_name"] isKindOfClass:NSString.class] ? r[@"tag_name"] : nil;
        if (!tag.length) continue;
        NSString *kind = nil, *dl = nil;
        NSDictionary *bestAsset = LCUCSelectAsset(
            [r[@"assets"] isKindOfClass:NSArray.class] ? r[@"assets"] : @[], nil);
        if (bestAsset) {
            kind = @"ipa";
            dl = [bestAsset[@"browser_download_url"] isKindOfClass:NSString.class]
                ? bestAsset[@"browser_download_url"] : nil;
        } else {
            for (id a0 in [r[@"assets"] isKindOfClass:NSArray.class] ? r[@"assets"] : @[]) {
                if (![a0 isKindOfClass:NSDictionary.class]) continue;
                NSString *name = [a0[@"name"] isKindOfClass:NSString.class] ? a0[@"name"] : @"";
                NSString *low = name.lowercaseString;
                if ([low hasSuffix:@".zip"] || [low hasSuffix:@".deb"] ||
                    [low hasSuffix:@".dmg"]) { kind = @"zip"; break; }
            }
        }
        if (requireAsset && !kind) continue;
        BOOL pre = [r[@"prerelease"] isKindOfClass:NSNumber.class] && [r[@"prerelease"] boolValue];
        NSDictionary *__strong *slot = pre ? &bestPre : &bestStable;
        NSString *__strong *kindSlot = pre ? &preKind : &stableKind;
        NSString *__strong *dlSlot = pre ? &preDL : &stableDL;
        if (!*slot || LCUCVMCompareVersions(tag, (*slot)[@"tag_name"]) == NSOrderedDescending) {
            *slot = r; *kindSlot = kind; *dlSlot = dl;
        }
    }
    // 预发布发布时间晚于正式版且 tag 更高/纯标签时选预发布（beta 真更新
    // 不被旧正式版压掉）；正式版更新或同日仍正式优先。
    BOOL pickPre = NO;
    if (bestPre && !bestStable) pickPre = YES;
    else if (bestPre && bestStable) {
        NSString *pd = [bestPre[@"published_at"] isKindOfClass:NSString.class]
            ? bestPre[@"published_at"] : @"";
        NSString *sd = [bestStable[@"published_at"] isKindOfClass:NSString.class]
            ? bestStable[@"published_at"] : @"";
        if ([pd compare:sd] == NSOrderedDescending &&
            (LCUCVMIsPureTagVersion(bestPre[@"tag_name"]) ||
             LCUCVMCompareVersions(bestPre[@"tag_name"], bestStable[@"tag_name"])
                != NSOrderedAscending))
            pickPre = YES;
    }
    NSDictionary *best = pickPre ? bestPre : (bestStable ?: bestPre);
    if (kindOut) *kindOut = pickPre ? preKind : (bestStable ? stableKind : preKind);
    if (dlOut) *dlOut = pickPre ? preDL : (bestStable ? stableDL : preDL);
    return best;
}
// zip 等非直装资产不自动绑定出更新（只进待确认手动处理）。
static inline BOOL LCUCCandidateAutoBindAllowed(NSString *assetKind, NSString *downloadURL) {
    return [assetKind isEqualToString:@"ipa"] && downloadURL.length > 0;
}

// ---- 下载包内版本与目标/已装关系 ----
// 0 放行 1 包内不高于已装拒绝 2 包内版本缺失拒绝
static inline NSInteger LCUCDownloadVersionDecision(NSString *ipaVer, NSString *targetVer,
                                                    NSString *installedVer) {
    (void)targetVer; // 高于目标也放行（bundleId 已核对，真更新不吞）；低于目标走版本映射待确认
    if (!ipaVer.length) return 2;
    if (installedVer.length &&
        LCUCVMCompareVersions(ipaVer, installedVer) != NSOrderedDescending) return 1;
    return 0;
}
// ---- 自更新自动替换门：只 https 且 digest 齐全才自动替换 ----
static inline BOOL LCUCSelfUpdateAutoReplaceAllowed(NSString *urlStr, NSString *digest) {
    NSURL *u = urlStr.length ? [NSURL URLWithString:urlStr] : nil;
    if (!u || ![u.scheme.lowercaseString isEqualToString:@"https"]) return NO;
    NSString *d = [digest.lowercaseString stringByTrimmingCharactersInSet:
                   NSCharacterSet.whitespaceCharacterSet];
    if ([d hasPrefix:@"sha256:"]) d = [d substringFromIndex:7];
    if (d.length != 64) return NO;
    for (NSUInteger i = 0; i < d.length; i++) {
        unichar c = [d characterAtIndex:i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return NO;
    }
    return YES;
}
