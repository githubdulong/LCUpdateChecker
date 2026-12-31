#import <Foundation/Foundation.h>

// 源版本 <-> IPA Info.plist 版本映射纯逻辑：不依赖 UIKit，可离线测试。
// 两类不一致都要处理：iCTRL 类源 1.98.16 > 包内恒 1.0.0（不抑制会死循环
// 重复提示）；Filza 类源 tag 3.8 < 包内恒 5.0.1（只比大小永远查不到更新）。
// 插件下载/检查 IPA 实测到不一致就记录映射 {src, plist, build}；同一源版本
// （或更低）且已装 plist/build 与记录一致 -> 已是该版不提示；源再升版 ->
// 提示。无映射且源低于已装时用时间证据判定（见 LCUCVMUpdateDecision）。

static inline NSString *LCUCVMSafeString(id v) {
    return [v isKindOfClass:NSString.class] ? v
         : ([v isKindOfClass:NSNumber.class] ? [v stringValue] : nil);
}
static inline BOOL LCUCVMIsHashLikeVersion(NSString *v);
static inline BOOL LCUCVMIsPureTagVersion(NSString *v);
// 核心段数字比较（剥 v 前缀、+build、-预发布后缀只作同核心时预发布更低）。
static inline NSComparisonResult LCUCVMCompareVersions(NSString *a, NSString *b) {
    // hash 型与正式版本号不可比：hash 恒低于正式版，绝不靠字典序/首段数字
    // 压过正式版（ryP0 混排 v1.0.9 与旧 Actions hash ff3aa...，旧逻辑把
    // ff 选成最新、又判得比已装 1.0.9 高，每轮重复提示）。hash 之间维持
    // 字符串比较仅作同类兜底，选最新靠日期（LCUCVMSelectLatestEntry）。
    BOOL ha = LCUCVMIsPureTagVersion(a), hb = LCUCVMIsPureTagVersion(b);
    if (ha != hb) return ha ? NSOrderedAscending : NSOrderedDescending;
    NSString *sa = [LCUCVMSafeString(a) stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceCharacterSet] ?: @"";
    NSString *sb = [LCUCVMSafeString(b) stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceCharacterSet] ?: @"";
    if ([sa hasPrefix:@"v"] || [sa hasPrefix:@"V"]) sa = [sa substringFromIndex:1];
    if ([sb hasPrefix:@"v"] || [sb hasPrefix:@"V"]) sb = [sb substringFromIndex:1];
    BOOL preA = [sa containsString:@"-"], preB = [sb containsString:@"-"];
    for (NSString *sep in @[@"+", @"-"]) {
        NSRange ra = [sa rangeOfString:sep];
        if (ra.location != NSNotFound) sa = [sa substringToIndex:ra.location];
        NSRange rb = [sb rangeOfString:sep];
        if (rb.location != NSNotFound) sb = [sb substringToIndex:rb.location];
    }
    NSArray *pa = [sa componentsSeparatedByString:@"."];
    NSArray *pb = [sb componentsSeparatedByString:@"."];
    BOOL anyNum = NO;
    for (NSUInteger i = 0; i < MAX(pa.count, pb.count); i++) {
        NSString *xa = i < pa.count ? pa[i] : @"0";
        NSString *xb = i < pb.count ? pb[i] : @"0";
        NSScanner *sca = [NSScanner scannerWithString:xa];
        NSScanner *scb = [NSScanner scannerWithString:xb];
        NSInteger na = 0, nb = 0;
        BOOL oka = [sca scanInteger:&na], okb = [scb scanInteger:&nb];
        if (oka || okb) anyNum = YES;
        if (!oka && !okb) {
            NSComparisonResult c = [xa.lowercaseString compare:xb.lowercaseString];
            if (c != NSOrderedSame) return c;
            continue;
        }
        if (na != nb) return na > nb ? NSOrderedDescending : NSOrderedAscending;
    }
    if (!anyNum) return [sa compare:sb];
    if (preA && !preB) return NSOrderedAscending;
    if (!preA && preB) return NSOrderedDescending;
    if (preA && preB) {
        // test1<test2、beta9<beta10：预发布段内数字逐段比较
        NSString *oa = [LCUCVMSafeString(a) lowercaseString] ?: @"";
        NSString *ob = [LCUCVMSafeString(b) lowercaseString] ?: @"";
        NSRange da = [oa rangeOfString:@"-"], db = [ob rangeOfString:@"-"];
        NSString *ia = da.location == NSNotFound ? @"" : [oa substringFromIndex:da.location + 1];
        NSString *ib = db.location == NSNotFound ? @"" : [ob substringFromIndex:db.location + 1];
        NSRegularExpression *re = [NSRegularExpression
            regularExpressionWithPattern:@"[0-9]+|[^0-9]+" options:0 error:nil];
        NSArray *ta = [re matchesInString:ia options:0 range:NSMakeRange(0, ia.length)];
        NSArray *tb = [re matchesInString:ib options:0 range:NSMakeRange(0, ib.length)];
        for (NSUInteger i = 0; i < MAX(ta.count, tb.count); i++) {
            if (i >= ta.count) return NSOrderedAscending;
            if (i >= tb.count) return NSOrderedDescending;
            NSString *xa = [ia substringWithRange:[ta[i] range]];
            NSString *xb = [ib substringWithRange:[tb[i] range]];
            BOOL na = [xa characterAtIndex:0] >= '0' && [xa characterAtIndex:0] <= '9';
            BOOL nb = [xb characterAtIndex:0] >= '0' && [xb characterAtIndex:0] <= '9';
            if (na && nb) {
                if (xa.integerValue != xb.integerValue)
                    return xa.integerValue > xb.integerValue
                        ? NSOrderedDescending : NSOrderedAscending;
            } else {
                NSComparisonResult c = [xa compare:xb];
                if (c != NSOrderedSame) return c;
            }
        }
    }
    return NSOrderedSame;
}
// hash 型源版本（ryP0 把 commit/文件 hash 当 version，如 e559e7cc...）：
// 与数字 plist 无法比大小，旧比较把 hash 判得比 1.0.6 还小，映射永不记录，
// 下载校验拒绝后下一轮又提醒、忽略也压不住新一轮。识别为非数字版本。
static inline BOOL LCUCVMIsHashLikeVersion(NSString *v) {
    NSString *s = [LCUCVMSafeString(v) stringByTrimmingCharactersInSet:
                   NSCharacterSet.whitespaceCharacterSet] ?: @"";
    if (s.length < 7) return NO;
    if ([s hasPrefix:@"v"] || [s hasPrefix:@"V"]) s = [s substringFromIndex:1];
    BOOL allHex = YES, hasLetter = NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if ((c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) hasLetter = YES;
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')))
            { allHex = NO; break; }
    }
    if (allHex && hasLetter) return YES; // hex 长串必是 hash；纯数字长串是日期/构建号版本，不算 hash
    // 其他非数字开头版本（无法解析数字核心）同样按不可比处理
    unichar c0 = [s characterAtIndex:0];
    return !(c0 >= '0' && c0 <= '9');
}
// 纯标签版本（beta-9/nightly/hash）：无数字版本核心，与包内版本不可比。
// beta-9 长度不足 7 不算 hash 型，须单独识别非数字开头。
static inline BOOL LCUCVMIsPureTagVersion(NSString *v) {
    if (LCUCVMIsHashLikeVersion(v)) return YES;
    NSString *s = [LCUCVMSafeString(v) stringByTrimmingCharactersInSet:
                   NSCharacterSet.whitespaceCharacterSet] ?: @"";
    if ([s hasPrefix:@"v"] || [s hasPrefix:@"V"]) s = [s substringFromIndex:1];
    if (!s.length) return NO;
    unichar c0 = [s characterAtIndex:0];
    return !(c0 >= '0' && c0 <= '9');
}
// 源版本与 plist 版本只要不一致就记录（两个方向都记，相等不记）：
// 源更高防死循环重复提示，源更低（Filza 类）靠映射识别后续源升版。
// hash 型源版本维持现状：实测包内 plist 后必须记录。
static inline BOOL LCUCVMShouldRecord(NSString *srcVer, NSString *plistVer) {
    if (!LCUCVMSafeString(srcVer).length || !LCUCVMSafeString(plistVer).length)
        return NO;
    if (LCUCVMIsHashLikeVersion(srcVer)) return YES;
    return LCUCVMCompareVersions(srcVer, plistVer) != NSOrderedSame;
}
// 推定基线只认数字版本：纯 beta/nightly/hash 标签与包内版本无可比关系，
// 仅凭安装时间推定「已装该标签」会把同标签的真更新当场吞掉（源内先记、
// GitHub 后被映射抑制）。这类标签只认下载实测确认的映射（ShouldRecord
// 不变），基线一律不记；数字低版本（Filza/test）基线口径不变。
static inline BOOL LCUCVMShouldRecordBaseline(NSString *srcVer, NSString *plistVer) {
    if (LCUCVMIsPureTagVersion(srcVer)) return NO;
    return LCUCVMShouldRecord(srcVer, plistVer);
}
// 判定抑制：源版本未超过记录、已安装 plist 与记录一致、build 未变（任一未知
// 不作差异证据）。源再升版 / plist 变了 / build 变了 -> NO，照常提示。
static inline BOOL LCUCVMIsSuppressed(NSDictionary *entry, NSString *srcVer,
                                      NSString *installedVer, NSString *installedBuild) {
    if (![entry isKindOfClass:NSDictionary.class]) return NO;
    NSString *recSrc = LCUCVMSafeString(entry[@"src"]);
    NSString *recPlist = LCUCVMSafeString(entry[@"plist"]);
    NSString *recBuild = LCUCVMSafeString(entry[@"build"]);
    if (!recSrc.length || !recPlist.length) return NO;
    if (!LCUCVMSafeString(srcVer).length || !LCUCVMSafeString(installedVer).length)
        return NO;
    // 旧版推定记下的纯 beta/nightly/hash 基线不作抑制证据（实测映射无
    // base 标记，照常抑制），坏基线无需清缓存即可自愈。
    if ([entry[@"base"] boolValue] &&
        (LCUCVMIsPureTagVersion(recSrc) || LCUCVMIsPureTagVersion(srcVer)))
        return NO;
    if (LCUCVMIsHashLikeVersion(recSrc) || LCUCVMIsHashLikeVersion(srcVer)) {
        // hash 只认完全相同（大小写不敏感）：不同 hash 可能是新构建，重新提醒；
        // 绝不按字典序比大小（旧逻辑 hash 恒小于数字版，抑制永不成立）。
        NSString *a = [[LCUCVMSafeString(srcVer) stringByTrimmingCharactersInSet:
                        NSCharacterSet.whitespaceCharacterSet] lowercaseString];
        NSString *b = [[recSrc stringByTrimmingCharactersInSet:
                        NSCharacterSet.whitespaceCharacterSet] lowercaseString];
        if (![a isEqualToString:b]) return NO;
    } else if (LCUCVMCompareVersions(srcVer, recSrc) == NSOrderedDescending) return NO;
    // 纯标签实测映射（beta-9=包内2.0.11）：已装升过映射包内版（2.0.12）
    // 即已越过该标签，同一标签不得再提示；只认相等会回落时间证据误报
    // 降级包。数字源体系（iCTRL）维持相等口径，不受影响。
    if (LCUCVMIsPureTagVersion(srcVer) && !LCUCVMIsHashLikeVersion(srcVer) &&
        ![entry[@"base"] boolValue] &&
        [srcVer caseInsensitiveCompare:recSrc] == NSOrderedSame) {
        NSComparisonResult pc = LCUCVMCompareVersions(installedVer, recPlist);
        if (pc == NSOrderedDescending) return YES;
        if (pc == NSOrderedAscending) return NO;
        NSString *ib0 = LCUCVMSafeString(installedBuild);
        return !(recBuild.length && ib0.length && ![recBuild isEqualToString:ib0]);
    }
    if (LCUCVMCompareVersions(installedVer, recPlist) != NSOrderedSame) return NO;
    NSString *ib = LCUCVMSafeString(installedBuild);
    if (recBuild.length && ib.length && ![recBuild isEqualToString:ib]) return NO;
    return YES;
}
// 新记录是否值得写入：无旧记录、源版本更高、或同源但 plist/build 变了。
static inline BOOL LCUCVMShouldStore(NSDictionary *old, NSString *srcVer,
                                     NSString *plistVer, NSString *build) {
    if (!LCUCVMShouldRecord(srcVer, plistVer)) return NO;
    if (![old isKindOfClass:NSDictionary.class]) return YES;
    NSString *oldSrc = LCUCVMSafeString(old[@"src"]);
    if (!oldSrc.length) return YES;
    // 已装 plist 体系变了（换包/真升版）：旧映射作废，新实测覆盖
    if (LCUCVMCompareVersions(plistVer, LCUCVMSafeString(old[@"plist"]) ?: @"")
            != NSOrderedSame) return YES;
    if (LCUCVMIsHashLikeVersion(srcVer) || LCUCVMIsHashLikeVersion(oldSrc)) {
        // hash 映射：同 hash 同 plist/build 不重写；hash 变了覆盖为最新实测
        if ([srcVer caseInsensitiveCompare:oldSrc] != NSOrderedSame) return YES;
    } else {
        NSComparisonResult c = LCUCVMCompareVersions(srcVer, oldSrc);
        if (c == NSOrderedDescending) return YES;
        if (c == NSOrderedAscending) return NO; // 旧映射对应更高源版本，保留
    }
    if (LCUCVMCompareVersions(plistVer, LCUCVMSafeString(old[@"plist"]) ?: @"")
            != NSOrderedSame) return YES;
    NSString *ob = LCUCVMSafeString(old[@"build"]) ?: @"";
    return ![ob isEqualToString:(LCUCVMSafeString(build) ?: @"")];
}

// 下载后待确认映射确认判定：pending={src,plist,build,preVer,preBuild,
// handedAt}。只有已交给 LC 安装（handedAt>0）且装后复检发现已安装
// plist/build 与包内一致、且安装痕迹新于交接（bundle mtime>handedAt
// 或 plist/build 相对交接前已变）才转正式。用户取消安装时已安装
// plist 本就可能与包内相同（iCTRL 类），无新痕迹绝不确认。
static inline BOOL LCUCVMPendingConfirmed(NSDictionary *pending,
                                          NSString *installedVer,
                                          NSString *installedBuild,
                                          NSTimeInterval bundleMtime) {
    if (![pending isKindOfClass:NSDictionary.class]) return NO;
    NSString *plist = LCUCVMSafeString(pending[@"plist"]);
    NSString *build = LCUCVMSafeString(pending[@"build"]);
    double handedAt = [pending[@"handedAt"] isKindOfClass:NSNumber.class]
        ? [pending[@"handedAt"] doubleValue] : 0;
    if (!plist.length || handedAt <= 0) return NO;
    if (!LCUCVMSafeString(installedVer).length ||
        LCUCVMCompareVersions(installedVer, plist) != NSOrderedSame) return NO;
    NSString *ib = LCUCVMSafeString(installedBuild);
    if (build.length && ib.length && ![build isEqualToString:ib]) return NO;
    if (bundleMtime > handedAt) return YES;
    NSString *preVer = LCUCVMSafeString(pending[@"preVer"]);
    NSString *preBuild = LCUCVMSafeString(pending[@"preBuild"]);
    if (preVer.length && LCUCVMCompareVersions(installedVer, preVer) != NSOrderedSame)
        return YES;
    if (preBuild.length && ib.length && ![preBuild isEqualToString:ib]) return YES;
    return NO;
}

// 主版本号（剥 v 前缀取首段数字）；非数字开头/hash 型返回 -1（未知）。
static inline NSInteger LCUCVMMajorVersion(NSString *v) {
    NSString *s = [LCUCVMSafeString(v) stringByTrimmingCharactersInSet:
                   NSCharacterSet.whitespaceCharacterSet] ?: @"";
    if ([s hasPrefix:@"v"] || [s hasPrefix:@"V"]) s = [s substringFromIndex:1];
    if (!s.length) return -1;
    unichar c0 = [s characterAtIndex:0];
    if (!(c0 >= '0' && c0 <= '9')) return -1;
    NSScanner *sc = [NSScanner scannerWithString:s];
    NSInteger major = -1;
    return [sc scanInteger:&major] ? major : -1;
}
// 源与已装同主版本号：同一套版本体系的信号（玻璃助手 1.5.2 vs 1.5.6），
// 源更低多半是源滞后；主版本不同（Filza 3.8 vs 5.0.1）才是真两套版本号。
static inline BOOL LCUCVMSameMajorVersion(NSString *a, NSString *b) {
    NSInteger ma = LCUCVMMajorVersion(a), mb = LCUCVMMajorVersion(b);
    return ma >= 0 && ma == mb;
}
// 是否进低源判定：源严格低于已装才进；相等/更高走主路径（相等不提示、
// 不记基线，也不写「源低于包内」日志）。hash 型不可比，仍进低源判定
// 由映射认同/不同 hash。
static inline BOOL LCUCVMShouldEnterLowSource(NSString *srcVer, NSString *installedVer) {
    if (!LCUCVMSafeString(srcVer).length || !LCUCVMSafeString(installedVer).length)
        return NO;
    if (LCUCVMIsPureTagVersion(srcVer)) return YES;
    return LCUCVMCompareVersions(srcVer, installedVer) == NSOrderedAscending;
}
// 基线静默前进是否可写：只前进不后退（源须高于旧基线 src），绝不覆盖
// 实测映射（base 非 YES 的旧记录），相等版本不记。
static inline BOOL LCUCVMShouldAdvanceBaseline(NSDictionary *old, NSString *srcVer,
                                               NSString *plistVer) {
    if (!LCUCVMShouldRecord(srcVer, plistVer)) return NO;
    if (LCUCVMIsHashLikeVersion(srcVer)) return NO;
    if (![old isKindOfClass:NSDictionary.class] || !old.count) return YES;
    if (![old[@"base"] boolValue]) return NO; // 实测映射不被基线覆盖
    NSString *oldSrc = LCUCVMSafeString(old[@"src"]);
    if (!oldSrc.length || LCUCVMIsHashLikeVersion(oldSrc)) return YES;
    return LCUCVMCompareVersions(srcVer, oldSrc) == NSOrderedDescending;
}


// 数字核心带预发布后缀（v1.43.0-test1/2.1-beta/1.0rc1）：核心低于已装时
// 是旧测试包，发布时间再新也不提示（Filza 型正式版低版本无后缀不受影响）。
static inline BOOL LCUCVMIsPrereleaseVersion(NSString *v) {
    NSString *s = [LCUCVMSafeString(v) lowercaseString] ?: @"";
    if ([s hasPrefix:@"v"]) s = [s substringFromIndex:1];
    if (!s.length || !( [s characterAtIndex:0] >= '0' && [s characterAtIndex:0] <= '9'))
        return NO;
    for (NSString *k in @[@"-test", @"-beta", @"-alpha", @"-rc", @"-nightly",
                          @"-dev", @"-preview", @"-pre", @"test", @"beta",
                          @"alpha", @"nightly", @"preview"])
        if ([s containsString:k]) return YES;
    // 1.0rc1 / 1.0b2 式粘连后缀
    NSRange dash = [s rangeOfString:@"-"];
    NSString *core = dash.location == NSNotFound ? s : [s substringToIndex:dash.location];
    for (NSString *seg in [core componentsSeparatedByString:@"."]) {
        BOOL digit = NO, letter = NO;
        for (NSUInteger i = 0; i < seg.length; i++) {
            unichar c = [seg characterAtIndex:i];
            if (c >= '0' && c <= '9') digit = YES;
            else if (c >= 'a' && c <= 'z') letter = YES;
        }
        if (digit && letter) return YES;
    }
    (void)dash; return NO; // 渠道后缀(-terminus/-cn)非预发布，与忽略口径一致
}
// 资产文件名版本取证：Cyanide-2.0.11-beta9.ipa -> 2.0.11。纯 beta 标签
// 无数字核心时靠资产版本判定真更新，不受安装时间/毒基线影响。
static inline NSString *LCUCVMAssetVersionHint(NSArray *assetNames) {
    NSString *best = nil;
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"(?<![0-9.])([0-9]+\\.[0-9]+(?:\\.[0-9]+){0,2})(?![0-9.])"
        options:0 error:nil];
    for (id n0 in assetNames ?: @[]) {
        NSString *n = LCUCVMSafeString(n0);
        if (!n.length) continue;
        NSString *low = n.lowercaseString;
        if (!([low hasSuffix:@".ipa"] || [low hasSuffix:@".tipa"])) continue;
        for (NSTextCheckingResult *m in [re matchesInString:n options:0
                                                      range:NSMakeRange(0, n.length)]) {
            NSString *v = [n substringWithRange:[m rangeAtIndex:1]];
            if (!best || LCUCVMCompareVersions(v, best) == NSOrderedDescending) best = v;
        }
    }
    return best;
}
// 纯标签资产版本已不高于已装（beta-9资产2.0.11、已装2.0.12）：该标签
// 包就是降级/同版，禁止再回落时间证据提示。无资产取证不抑制（时间/
// 映射口径不变）；数字标签不走此路（Filza类资产名不可靠时防误杀）。
static inline BOOL LCUCVMAssetHintSuppresses(NSString *tag, NSString *hint,
                                             NSString *installedVer) {
    if (!LCUCVMIsPureTagVersion(tag) || LCUCVMIsHashLikeVersion(tag)) return NO;
    if (!LCUCVMSafeString(hint).length ||
        !LCUCVMSafeString(installedVer).length) return NO;
    if (LCUCVMIsPureTagVersion(hint)) return NO;
    return LCUCVMCompareVersions(hint, installedVer) != NSOrderedDescending;
}

// 源版本低于已装版本时的更新判定（Filza 类盲区，正常 App 源滞后防误报）：
// 0 无更新 1 有更新 2 记基线映射不提示 3 无可靠证据无法判定
// 4 源滞后追赶，静默前进基线不提示。
// 有实测映射且已装 plist/build 与记录一致：源高于记录 src -> 有更新（同主
// 版本也提示，实测证据优先），源不高于记录 -> 无更新。基线映射（entry
// base=1，仅由时间证据推定、未实测包内）分两种：与已装同主版本号视为源
// 滞后，基线升版/无映射时间证据都不提示、只静默前进基线（4）；主版本不
// 同（真两套版本号）源再升版仍须发布时间晚于已装 mtime，否则视为源滞后
// 追赶、只更新基线不提示。无映射且主版本不同：已装 mtime 早于发布时间
// -> 已装必是旧构建，有更新；mtime 晚于发布时间 -> 已装当前版，记基线；
// 无时间证据 -> 无法判定，不提示不记基线（防源滞后误报降级）。源不低于
// 已装不走这里（相等在调用层挡住），hash 型维持原有提示/抑制口径。
static inline NSInteger LCUCVMUpdateDecision(NSDictionary *entry, NSString *srcVer,
                                             NSString *installedVer,
                                             NSString *installedBuild,
                                             NSTimeInterval installedMtime,
                                             NSTimeInterval releaseTime) {
    if (!LCUCVMSafeString(srcVer).length || !LCUCVMSafeString(installedVer).length)
        return 3;
    if (LCUCVMIsPureTagVersion(srcVer)) {
        // hash 型只认完全相同：同 hash -> 无；hash 变了也必须有发布时间
        // 证据（Facet 型：已装正式版 0.4.0，源内旧 hash 与旧映射不同，
        // 旧逻辑仅凭「hash 变了」就提示更新到旧构建）。发布时间晚于已装
        // -> 新构建提示；早于/等于已装 -> 已装更新，记基线不提示；
        // 无时间证据 -> 无法判定不提示（与无映射 hash 同口径）。
        NSString *recSrc = [entry isKindOfClass:NSDictionary.class]
            ? LCUCVMSafeString(entry[@"src"]) : nil;
        NSString *recPlist = [entry isKindOfClass:NSDictionary.class]
            ? LCUCVMSafeString(entry[@"plist"]) : nil;
        if (recSrc.length && recPlist.length && ![entry[@"base"] boolValue] &&
            (LCUCVMIsHashLikeVersion(srcVer)
                ? LCUCVMCompareVersions(installedVer, recPlist) == NSOrderedSame
                : LCUCVMCompareVersions(installedVer, recPlist) != NSOrderedAscending) &&
            [srcVer caseInsensitiveCompare:recSrc] == NSOrderedSame)
            return 0; // 已装达到/越过该纯标签的实测包内版，不再提示
        if (installedMtime > 0 && releaseTime > 0) {
            if (installedMtime < releaseTime) return 1;
            if (installedMtime > releaseTime) return 2;
        }
        return 3;
    }
    if (LCUCVMCompareVersions(srcVer, installedVer) != NSOrderedAscending) return 0;
    NSString *recSrc = [entry isKindOfClass:NSDictionary.class]
        ? LCUCVMSafeString(entry[@"src"]) : nil;
    NSString *recPlist = [entry isKindOfClass:NSDictionary.class]
        ? LCUCVMSafeString(entry[@"plist"]) : nil;
    NSString *recBuild = [entry isKindOfClass:NSDictionary.class]
        ? LCUCVMSafeString(entry[@"build"]) : nil;
    BOOL entryMatches = recSrc.length && recPlist.length &&
        !LCUCVMIsHashLikeVersion(recSrc) &&
        LCUCVMCompareVersions(installedVer, recPlist) == NSOrderedSame &&
        (!recBuild.length || !LCUCVMSafeString(installedBuild).length ||
         [recBuild isEqualToString:LCUCVMSafeString(installedBuild)]);
    if (entryMatches &&
        LCUCVMCompareVersions(srcVer, recSrc) != NSOrderedDescending) return 0;
    // 低版本预发布永不提示，不受映射记录影响：已装 2.0.11、实测映射
    // beta-9 后源内 v1.43.0-test1 与记录比大小判「源高于记录」误报。
    // 必须排在实测映射放行之前；Filza 正式低版本无预发布后缀不受影响。
    if (LCUCVMIsPrereleaseVersion(srcVer)) return 0;
    if (entryMatches && ![entry[@"base"] boolValue]) return 1;
    if (LCUCVMSameMajorVersion(srcVer, installedVer)) {
        // 同主版本源更低 = 源滞后：基线升版直接静默前进基线；无映射/
        // 映射对不上时有时间证据（任一方向）也只前进基线，永不提示，
        // 防 1.5.2 基线后源发 1.5.3（仍低于已装 1.5.6）误报降级。
        if (entryMatches) return 4;
        if (installedMtime > 0 && releaseTime > 0 && installedMtime != releaseTime)
            return 4;
        return 3;
    }
    // 无映射 / 基线映射源升版 / 映射与已装对不上：时间证据说了算
    if (installedMtime > 0 && releaseTime > 0) {
        if (installedMtime < releaseTime) return 1;
        if (installedMtime > releaseTime) return 2;
    }
    return 3;
}
// 下载包内版本不高于已装时的映射放行：已有映射证明源/包内两套版本体系，
// 目标源版本高于记录 src（hash 型认不同 hash）、包内与记录 plist 一致 ->
// 是真更新，放行安装；无映射维持原拒绝口径（防错包/降级包）。
static inline BOOL LCUCVMDownloadAllowedByMap(NSDictionary *entry, NSString *targetVer,
                                               NSString *ipaVer, NSString *installedVer) {
    if (![entry isKindOfClass:NSDictionary.class]) return NO;
    NSString *recSrc = LCUCVMSafeString(entry[@"src"]);
    NSString *recPlist = LCUCVMSafeString(entry[@"plist"]);
    if (!recSrc.length || !recPlist.length || !LCUCVMSafeString(targetVer).length ||
        !LCUCVMSafeString(ipaVer).length || !LCUCVMSafeString(installedVer).length)
        return NO;
    if (!LCUCVMIsPureTagVersion(targetVer) && LCUCVMIsPrereleaseVersion(targetVer) &&
        LCUCVMCompareVersions(targetVer, installedVer) == NSOrderedAscending)
        return NO; // 低版本预发布不靠映射放行下载
    if (LCUCVMCompareVersions(ipaVer, recPlist) != NSOrderedSame) return NO;
    if (LCUCVMCompareVersions(installedVer, recPlist) != NSOrderedSame) return NO;
    if (LCUCVMIsHashLikeVersion(targetVer) || LCUCVMIsHashLikeVersion(recSrc))
        return [targetVer caseInsensitiveCompare:recSrc] != NSOrderedSame;
    return LCUCVMCompareVersions(targetVer, recSrc) == NSOrderedDescending;
}

// 下载后是否可记待确认映射：同主版本数字目标、包内低于目标（镜像给中间版
// 2.1冒充3.0）不得记映射，否则装后确认永久吞真3.0；两套体系（主版本不同/
// 纯标签/hash）维持记录。包内达到/超过目标正常记。
static inline BOOL LCUCVMShouldRecordPendingMap(NSString *targetVer, NSString *ipaVer) {
    if (!LCUCVMSafeString(targetVer).length || !LCUCVMSafeString(ipaVer).length) return NO;
    if (LCUCVMIsPureTagVersion(targetVer)) return YES;
    if (LCUCVMSameMajorVersion(targetVer, ipaVer) &&
        LCUCVMCompareVersions(ipaVer, targetVer) == NSOrderedAscending) return NO;
    return YES;
}

// GitHub 正式版交叉验证抑制源 hash：GitHub 最新正式版与已装相等，证明
// 已装就是最新正式版，源内 hash 条目（多为旧 Actions 构建）不得再提示。
// GitHub 最新高于已装时不抑制（正式更新走 GitHub 条目本身）；低于已装
// 也不抑制（GitHub 可能滞后，hash nightly 通道保留）。
static inline BOOL LCUCVMHashSuppressedByFormalLatest(NSString *hashVer,
                                                      NSString *installedVer,
                                                      NSString *formalLatestVer) {
    if (!LCUCVMIsPureTagVersion(hashVer)) return NO;
    if (!LCUCVMSafeString(installedVer).length ||
        !LCUCVMSafeString(formalLatestVer).length) return NO;
    if (LCUCVMIsHashLikeVersion(installedVer) ||
        LCUCVMIsHashLikeVersion(formalLatestVer)) return NO;
    return LCUCVMCompareVersions(formalLatestVer, installedVer) == NSOrderedSame;
}
// 缓存更新是否因已装版本达标而清除：hash 型 latest 与正式版已装不可比，
// 绝不能因「正式版 > hash」就清掉（旧逻辑列表扫描/复检把 hash 更新清掉、
// 图标徽标消失，但检测汇总仍报可更新，列表与徽标不一致）。hash 更新的
// 清除只认映射抑制/忽略/卸载；正式版维持原口径。
static inline BOOL LCUCVMShouldClearCachedUpdate(NSString *installedVer,
                                                 NSString *latestVer) {
    if (!LCUCVMSafeString(installedVer).length ||
        !LCUCVMSafeString(latestVer).length) return NO;
    if (LCUCVMIsPureTagVersion(latestVer) ||
        LCUCVMIsHashLikeVersion(installedVer)) return NO;
    return LCUCVMCompareVersions(installedVer, latestVer) != NSOrderedAscending;
}
// Filza 型：源/GitHub 版本号低于包内 plist（如已装 5.0.1、最新 3.9），
// 检测靠时间证据（已装早于发布时间）判定有更新并写入缓存，缓存的
// localVersion 就是判定时的已装版本。复检若只比版本号「5.0.1>=3.9」
// 就清缓存，角标立刻消失、与检测汇总不一致（同 hash 型旧 bug）。
// 已装仍等于缓存 localVersion 且 latest 严格更低 = 尚未更新，保留；
// 已装变了（覆盖安装）或 latest 已达已装，维持原清除口径。
static inline BOOL LCUCVMShouldClearCachedUpdateForLocal(NSString *installedVer,
                                                         NSString *latestVer,
                                                         NSString *cachedLocalVer) {
    if (!LCUCVMIsPureTagVersion(latestVer) && LCUCVMIsPrereleaseVersion(latestVer) &&
        LCUCVMCompareVersions(latestVer, installedVer) == NSOrderedAscending)
        return YES; // 低版本预发布误报缓存直接清，不留角标
    // 纯标签缓存判定时的已装版已被越过（beta-9缓存时2.0.11、现2.0.12）：
    // 旧缓存作废清角标；若该标签仍是真更新，下轮检测会重新写入。
    if (LCUCVMIsPureTagVersion(latestVer) && !LCUCVMIsHashLikeVersion(latestVer) &&
        LCUCVMSafeString(cachedLocalVer).length &&
        LCUCVMSafeString(installedVer).length &&
        !LCUCVMIsPureTagVersion(cachedLocalVer) &&
        !LCUCVMIsPureTagVersion(installedVer) &&
        LCUCVMCompareVersions(installedVer, cachedLocalVer) == NSOrderedDescending)
        return YES;
    if (LCUCVMSafeString(cachedLocalVer).length &&
        LCUCVMSafeString(installedVer).length &&
        LCUCVMSafeString(latestVer).length &&
        !LCUCVMIsHashLikeVersion(installedVer) &&
        !LCUCVMIsHashLikeVersion(latestVer) &&
        !LCUCVMIsHashLikeVersion(cachedLocalVer) &&
        LCUCVMCompareVersions(installedVer, cachedLocalVer) == NSOrderedSame &&
        LCUCVMCompareVersions(latestVer, installedVer) == NSOrderedAscending)
        return NO;
    return LCUCVMShouldClearCachedUpdate(installedVer, latestVer);
}

// 源 versions 列表选最新条目：AltStore 口径列表按时间新->旧，条目带 date。
// 旧逻辑对全部条目取 CompareVersions 最大值，正式版与 hash 混排时字典序
// 最大的旧 hash（ff3aa...）压过 v1.0.9 被选成最新。有日期按日期选最新
// （同日正式版优先、再比数字大小、再优先有下载地址）；无日期正式版取
// 数字最高（hash 不参与），只有 hash 时取列表首条（源序即新->旧）。
static inline NSString *LCUCVMEntryDateKey(NSDictionary *e) {
    NSString *d = LCUCVMSafeString(e[@"date"]);
    if (d.length < 10) return nil;
    for (NSUInteger i = 0; i < 10; i++) {
        unichar c = [d characterAtIndex:i];
        if (i == 4 || i == 7) { if (c != '-') return nil; }
        else if (c < '0' || c > '9') return nil;
    }
    return d.length > 19 ? [d substringToIndex:19] : d;
}
static inline NSDictionary *LCUCVMSelectLatestEntry(NSArray *vers) {
    NSDictionary *best = nil; NSString *bestDate = nil;
    BOOL anyDate = NO;
    for (id v0 in vers ?: @[]) {
        if (![v0 isKindOfClass:NSDictionary.class]) continue;
        if (!LCUCVMSafeString(((NSDictionary *)v0)[@"version"]).length) continue;
        if (LCUCVMEntryDateKey(v0)) { anyDate = YES; break; }
    }
    for (id v0 in vers ?: @[]) {
        if (![v0 isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *v = v0;
        NSString *ver = LCUCVMSafeString(v[@"version"]);
        if (!ver.length) continue;
        if (!best) { best = v; bestDate = LCUCVMEntryDateKey(v); continue; }
        NSString *bestVer = LCUCVMSafeString(best[@"version"]);
        if (anyDate) {
            NSString *date = LCUCVMEntryDateKey(v);
            NSComparisonResult dc = [date ?: @"" compare:bestDate ?: @""];
            if (dc == NSOrderedDescending) { best = v; bestDate = date; continue; }
            if (dc == NSOrderedAscending) continue;
            // 同日：正式版优先于 hash，数字大者优先，有下载地址优先
            BOOL h = LCUCVMIsHashLikeVersion(ver), bh = LCUCVMIsHashLikeVersion(bestVer);
            if (h != bh) { if (!h) { best = v; bestDate = date; } continue; }
            if (!h) {
                NSComparisonResult c = LCUCVMCompareVersions(ver, bestVer);
                if (c == NSOrderedDescending) { best = v; bestDate = date; continue; }
                if (c == NSOrderedAscending) continue;
            }
            if (!LCUCVMSafeString(best[@"downloadURL"]).length &&
                LCUCVMSafeString(v[@"downloadURL"]).length) { best = v; bestDate = date; }
        } else {
            BOOL h = LCUCVMIsHashLikeVersion(ver), bh = LCUCVMIsHashLikeVersion(bestVer);
            if (h && bh) continue; // 纯 hash 无日期：保留首条（源序最新）
            if (h != bh) { if (!h) best = v; continue; }
            NSComparisonResult c = LCUCVMCompareVersions(ver, bestVer);
            if (c == NSOrderedDescending ||
                (c == NSOrderedSame && !LCUCVMSafeString(best[@"downloadURL"]).length &&
                 LCUCVMSafeString(v[@"downloadURL"]).length)) best = v;
        }
    }
    return best;
}
