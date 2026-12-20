// LCUpdateChecker 0.9.5 — LiveContainer 已安装 App 更新检测插件（源+GitHub+诊断+本体自检）
// 三指按压打开设置；读 LCAltStoreSourceURLs 源，bundleId 匹配版本；图标红点，按压弹菜单。
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <UserNotifications/UserNotifications.h>
#import <compression.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>
#import <string.h>
#import "LCUCStrings.h"
#import "LCUCDesign.h"
#import "LCUCThemeUI.h"

#define LCUC_VERSION @"0.9.5"
static NSString *const kLCUCRepo=@"githubdulong/LCUpdateChecker";

static BOOL gSafeMode=NO;
static void LCUCFileLog(NSString *line){
    // 异步串行写日志：旧版每行同步 open/write/close，诊断几十行全堵调用线程（启动/检测卡顿）
    static dispatch_queue_t q; static dispatch_once_t once; static NSString *path;
    dispatch_once(&once,^{ q=dispatch_queue_create("LCUC.log",DISPATCH_QUEUE_SERIAL);
        NSString *docs=LCUCDocuments();
        path=docs?[LCUCPluginRoot(docs) stringByAppendingPathComponent:@"logs/LCUC.log"]:nil;
        if(path)[NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
            withIntermediateDirectories:YES attributes:nil error:nil]; });
    if(!path)return;
    NSString *entry=[NSString stringWithFormat:@"%@ %@\n",NSDate.date,line];
    dispatch_async(q,^{ @try{
        if([line isEqualToString:@"\x01RESET"]){[NSFileManager.defaultManager removeItemAtPath:path error:nil];return;}
        NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
        if([attrs[NSFileSize] unsignedLongLongValue]>256*1024)
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        NSFileHandle *fh=[NSFileHandle fileHandleForWritingAtPath:path];
        if(!fh){[entry writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];return;}
        [fh seekToEndOfFile];[fh writeData:[entry dataUsingEncoding:NSUTF8StringEncoding]];[fh closeFile];
    }@catch(NSException *e){} });
}
// 只写文件不走 NSLog：NSLog 同步刷系统日志，启动期几十行直接拖慢首帧
#define LCUC_LOG(fmt,...) do{NSString *_l=[NSString stringWithFormat:fmt,##__VA_ARGS__];LCUCFileLog(_l);}while(0)
// 日志按次覆盖：新一次启动/检测开始时清空旧文件，只保留本次操作记录
static void LCUCLogReset(void){
    static dispatch_once_t once; dispatch_once(&once,^{ (void)0; });
    // 复用 LCUCFileLog 的串行队列顺序：先入队清空，再写新行
    LCUCFileLog(@"\x01RESET");
}
static NSString *const kEnabled=@"LCUC.enabled", *const kInterval=@"LCUC.intervalHours",
 *const kScope=@"LCUC.scope", *const kLastCheck=@"LCUC.lastCheck", *const kIgnored=@"LCUC.ignoredVersions",
 *const kBindings=@"LCUC.githubBindings", *const kCandidates=@"LCUC.githubCandidates", *const kExtraSources=@"LCUC.extraSources", *const kDiag=@"LCUC.lastDiag",
 *const kTriggerType=@"LCUC.triggerType", *const kTriggerFingers=@"LCUC.triggerFingers", *const kBadgeStyle=@"LCUC.badgeStyle",
 *const kNotify=@"LCUC.notify", *const kLocalCheck=@"LCUC.localCheck", *const kDisabledSources=@"LCUC.disabledSources",
 *const kCachedUpdates=@"LCUC.cachedUpdates", *const kTokenInfo=@"LCUC.tokenInfo", *const kFloatPos=@"LCUC.floatPos",
 *const kLastAutoCheck=@"LCUC.lastAutoCheck", *const kLastAttempt=@"LCUC.lastAttempt", *const kLastSummary=@"LCUC.lastSummary", *const kLastSummaryParts=@"LCUC.lastSummaryParts", *const kLastTrigger=@"LCUC.lastTrigger", *const kLastAutoTrigger=@"LCUC.lastAutoTrigger",
 *const kFloatStyle=@"LCUC.floatStyle", *const kFloatCustomURL=@"LCUC.floatCustomURL", *const kFloatSize=@"LCUC.floatSize",
 *const kFloatAlpha=@"LCUC.floatAlpha", *const kFloatDockDelay=@"LCUC.floatDockDelay",
 *const kSelfLatest=@"LCUC.selfLatestVersion", *const kSelfDL=@"LCUC.selfDownloadURL", *const kSelfRelease=@"LCUC.selfReleaseURL",
 *const kSelfNotes=@"LCUC.selfNotes", *const kSelfChecked=@"LCUC.selfChecked", *const kBuiltinSources=@"LCUC.builtinSources",
 *const kAnimSelected=@"LCUC.animSelected", *const kAnimSelectedTitle=@"LCUC.animSelectedTitle";
static NSString *const kKeychainService=@"com.mutu.lcupdatechecker";
static NSString *const kHintRejected=@"LCUC.hintRejected"; // bid->repo，用户解除的自动绑定不自动绑回

// ---------- 工具 ----------
// JSON null 防护：GitHub/源 JSON 字段常为 null，NSNull 非 nil，?: 兜不住，必须类型校验
static NSString *SafeString(id v){return [v isKindOfClass:NSString.class]?v:([v isKindOfClass:NSNumber.class]?[v stringValue]:nil);}
static NSString *SafeStringOr(id v,NSString *def){return SafeString(v)?:def;}
static NSArray *SafeArray(id v){return [v isKindOfClass:NSArray.class]?v:@[];}
static NSDictionary *SafeDict(id v){return [v isKindOfClass:NSDictionary.class]?v:@{};}
static BOOL SafeBool(id v){return [v isKindOfClass:NSNumber.class]?[v boolValue]:NO;}
static BOOL BoolOr(id v,BOOL def){return [v isKindOfClass:NSNumber.class]?[v boolValue]:def;}
static NSInteger IntOr(id v,NSInteger def){return [v isKindOfClass:NSNumber.class]?[v integerValue]:def;}
static BOOL Enabled(void){return BoolOr([UD() objectForKey:kEnabled],YES);}
static NSInteger IntervalHours(void){return MAX(0,MIN(168,IntOr([UD() objectForKey:kInterval],24)));} // 默认 24 小时（未设置时；已设置不覆盖）
static NSInteger Scope(void){return MAX(0,MIN(2,IntOr([UD() objectForKey:kScope],0)));} //0源 1全网GitHub 2双开
static id SharedOrUD(NSString *key){id v=LCUCSharedValue(key);return v?:[UD() objectForKey:key];}
static NSInteger TriggerType(void){id v=SharedOrUD(kTriggerType);return MAX(0,MIN(3,IntOr(v,3)));} //0多指点按 1长按 2摇一摇 3桌面宠物（默认，未设置时；已设置不覆盖）
static NSInteger TriggerFingers(void){return MAX(2,MIN(5,IntOr([UD() objectForKey:kTriggerFingers],3)));}
static NSInteger BadgeStyle(void){return MAX(0,MIN(1,IntOr([UD() objectForKey:kBadgeStyle],0)));} //0红点 1版本号
static BOOL NotifyOn(void){return BoolOr([UD() objectForKey:kNotify],YES);}
static BOOL LocalCheckOn(void){return BoolOr([UD() objectForKey:kLocalCheck],YES);}
static BOOL BuiltinSourcesOn(void){return BoolOr([UD() objectForKey:kBuiltinSources],YES);} // 内置大源聚合，默认开可关
// 本体把宠物关键设置同步到共享文件，guest 每秒读文件判定开关/形象/认领
static void LCUCSyncPetShared(void){
    if([NSUserDefaults respondsToSelector:@selector(isLiveProcess)]&&NSUserDefaults.isLiveProcess)return;
    // 只同步本体 UD 里变过的 key：guest 改的开关/形象写共享文件，
    // 本体每 0.5s 全量回写会把 guest 改动冲回旧值（开关在 guest 改无效真因）。
    static NSMutableDictionary *lastSynced;
    if(!lastSynced)lastSynced=[NSMutableDictionary dictionary];
    NSMutableDictionary *v=[NSMutableDictionary dictionary];
    for(NSString *k in @[kTriggerType,kFloatStyle,kAnimSelected,kAnimSelectedTitle,kFloatSize,kFloatAlpha,kFloatDockDelay,kFloatPeekInterval,kFloatCustomURL,kFloatPos,
                          kLCUCStyle8Mode,kLCUCSelectedThemeId,kLCUCThemeCacheFolder,kLCUCThemeDirectory,kLCUCThemeFolder,kLanguage]){
        id val=[UD() objectForKey:k]?:NSNull.null;
        id prev=lastSynced[k];
        if(!prev){
            // 首轮：共享表已有值（guest 改过）不拿本体旧 UD 覆盖，只登记基线；
            // 共享表没有才把本体值播种过去
            lastSynced[k]=val;
            if(!LCUCSharedValue(k)&&val!=NSNull.null)v[k]=val;
        }else if(![prev isEqual:val]){v[k]=val;lastSynced[k]=val;}
    }
    if(v.count)LCUCSharedSetValues(v);
    static BOOL cleanedOnlyHome=NO; // 「仅在 LC 主页显示」开关已删除，清残留值
    if(!cleanedOnlyHome){cleanedOnlyHome=YES;
        if([UD() objectForKey:@"LCUC.petOnlyHome"]){[UD() removeObjectForKey:@"LCUC.petOnlyHome"];[UD() synchronize];}
        if(LCUCSharedValue(@"LCUC.petOnlyHome"))LCUCSharedSetValues(@{@"LCUC.petOnlyHome":NSNull.null});}
    static BOOL cleanedAppearance=NO; // 显示模式选择已去掉恒跟随系统，清旧存值防降级/回播种
    if(!cleanedAppearance){cleanedAppearance=YES;
        if([UD() objectForKey:kAppearance]){[UD() removeObjectForKey:kAppearance];[UD() synchronize];}
        if(LCUCSharedValue(kAppearance))LCUCSharedSetValues(@{kAppearance:NSNull.null});}
}
// guest 进程判定（认领去重用）：LC 原生信号，见下。
static BOOL LCUCPathInGuestApps(NSString *path){
    return path.length&&[path containsString:@"/Documents/Applications/"];
}
static BOOL LCUCIsGuestProcess(void){
    // LC 原生信号（LiveContainer 源码核对）：主页 guestAppInfo/lcGuestAppId 为 nil、
    // lcMainBundle 与 mainBundle 同路径、HOME==LC_HOME_PATH；guest 三者全反。
    @try{
        SEL gi=NSSelectorFromString(@"guestAppInfo");
        if([NSUserDefaults respondsToSelector:gi]&&
           ((id(*)(id,SEL))[NSUserDefaults methodForSelector:gi])(NSUserDefaults.class,gi))return YES;
        SEL gid=NSSelectorFromString(@"lcGuestAppId");
        if([NSUserDefaults respondsToSelector:gid]&&
           ((id(*)(id,SEL))[NSUserDefaults methodForSelector:gid])(NSUserDefaults.class,gid))return YES;
        SEL lmb=NSSelectorFromString(@"lcMainBundle");
        if([NSUserDefaults respondsToSelector:lmb]){
            NSBundle *orig=((id(*)(id,SEL))[NSUserDefaults methodForSelector:lmb])(NSUserDefaults.class,lmb);
            if(orig&&![orig.bundlePath isEqualToString:NSBundle.mainBundle.bundlePath])return YES;
        }
        const char *home=getenv("HOME"),*lcHome=getenv("LC_HOME_PATH");
        if(home&&lcHome&&strcmp(home,lcHome)!=0)return YES;
    }@catch(NSException *e){}
    if([NSUserDefaults respondsToSelector:@selector(isLiveProcess)]&&NSUserDefaults.isLiveProcess)return YES;
    if(LCUCPathInGuestApps(NSHomeDirectory()))return YES;
    if(LCUCPathInGuestApps(NSBundle.mainBundle.bundlePath))return YES;
    if(LCUCPathInGuestApps(NSBundle.mainBundle.executablePath))return YES;
    const char *env=getenv("LC_HOME_PATH");
    if(env&&LCUCPathInGuestApps([NSString stringWithUTF8String:env]))return YES;
    return NO;
}
static NSInteger FloatStyle(void){NSInteger st=MAX(0,MIN(9,IntOr(SharedOrUD(kFloatStyle),9)));return (st<5||st==7)?9:st;} // 5自定义 6单选动画 8贴边主题 9哆啦A梦；其余历史形象回退默认。
static CGFloat FloatSize(void){id v=SharedOrUD(kFloatSize);return [v isKindOfClass:NSNumber.class]?MAX(24,MIN(120,[v doubleValue])):85;}
static CGFloat FloatDockAlpha(void){id v=SharedOrUD(kFloatAlpha);return [v isKindOfClass:NSNumber.class]?MAX(0.1,MIN(0.9,[v doubleValue]/100.0)):0.20;}
static NSTimeInterval FloatDockDelay(void){id v=SharedOrUD(kFloatDockDelay);if(![v isKindOfClass:NSNumber.class])return 10;double d=[v doubleValue];return d<0.25?0:MIN(60,d);} // 最左=不隐藏，唯一的隐藏开关。
static void MigrateFloatDockPreference(void){
    NSString *legacyKey=@"LCUC.floatDockOn";
    id legacy=[UD() objectForKey:legacyKey];
    if(!legacy)return;
    if(!BoolOr(legacy,YES))[UD() setDouble:0 forKey:kFloatDockDelay];
    [UD() removeObjectForKey:legacyKey];
}
static NSString *FloatStyleName(NSInteger style){
    if(style==5)return LCUC_L(@"自定义图片");
    if(style==6){NSString *t=SafeString([UD() objectForKey:kAnimSelectedTitle]);return t.length?LCUC_L(t):LCUC_L(@"单选动画");}
    return LCUC_L(@"哆啦A梦");
}
static NSString *FloatAppearanceSummary(void){
    static NSString *cached; static NSTimeInterval cachedAt; static NSString *cachedKey;
    // 缓存键带形象 id：同 style 内换主题/动画/自定义图立即失效，不显旧摘要
    NSString *identityKey=[NSString stringWithFormat:@"%ld|%ld|%@|%@|%@|%@",
        (long)LCUCLanguage(),(long)FloatStyle(),[UD() stringForKey:kLCUCSelectedThemeId]?:@"",
        [UD() stringForKey:kAnimSelected]?:@"",[UD() stringForKey:kFloatCustomURL]?:@"",
        [UD() stringForKey:kLCUCThemeFolder]?:@""];
    if(cached&&NSDate.date.timeIntervalSince1970-cachedAt<5&&[cachedKey isEqual:identityKey])return cached;
    cachedKey=identityKey; cachedAt=NSDate.date.timeIntervalSince1970;
    NSString *themeId=LCUCSelectedPermittedThemeId();
    LCUCThemeSnapshot *snapshot=(FloatStyle()==8&&themeId.length)?[LCUCSharedThemeStore() loadInstalledSnapshotForThemeId:themeId error:nil]:nil;
    if(snapshot)return cached=[NSString stringWithFormat:LCUC_L(@"%@ · 贴边主题"),snapshot.displayName.length?snapshot.displayName:themeId];
    if(FloatStyle()==6)return cached=[NSString stringWithFormat:LCUC_L(@"%@ · 已下载动画"),FloatStyleName(6)];
    if(FloatStyle()==8)return cached=LCUC_L(@"未选择主题");
    return cached=FloatStyleName(FloatStyle());
}
static NSArray<UIImage*> *DoraemonFrames(void);
static NSString *FloatCustomCachePath(void);
static void RefreshAllBanners(void);
static UIImage *FloatCustomImage(void);
static void DownloadFloatCustomImage(NSString *urlStr,void(^done)(BOOL ok,NSString *msg));
#import "LCUCAnimGallery.h" // 单选动画画廊实现（依赖上方 UD/Safe*/kAnimSelected/FloatStyle）
// 检测完成/失败批次标记（完整主题按批次 ID 去重）
static NSUInteger gCheckBatchCounter=0;
static NSUInteger gActiveCheckBatchId=0;
static NSUInteger gLastFinishedBatchId=0;
static BOOL gLastBatchHasNewUpdates=NO;
static BOOL gLastBatchHadError=NO;
static void NoteCheckBatchFinished(NSUInteger batchId,BOOL hasNewUpdates,BOOL hadError){
    gLastFinishedBatchId=batchId;
    gLastBatchHasNewUpdates=hasNewUpdates;
    gLastBatchHadError=hadError;
    dispatch_async(dispatch_get_main_queue(),^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];});
}
static void NoteCheckFinished(BOOL hadError){
    NSUInteger bid=gActiveCheckBatchId?:(++gCheckBatchCounter);
    NoteCheckBatchFinished(bid,NO,hadError);
}
static NSArray<NSNumber*> *VersionParts(NSString *s){
    s=SafeString(s); if(!s)return @[]; s=[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if([s hasPrefix:@"v"]||[s hasPrefix:@"V"])s=[s substringFromIndex:1];
    NSRange plus=[s rangeOfString:@"+"]; if(plus.location!=NSNotFound)s=[s substringToIndex:plus.location]; // build 不参与
    NSRange dash=[s rangeOfString:@"-"]; if(dash.location!=NSNotFound)s=[s substringToIndex:dash.location]; // 只取核心段
    NSMutableArray *out=[NSMutableArray array];
    for(NSString *p in [s componentsSeparatedByString:@"."]){
        if(!p.length)continue;
        NSScanner *sc=[NSScanner scannerWithString:p]; NSInteger n;
        if([sc scanInteger:&n])[out addObject:@(n)]; else break;
    } return out;
}
static NSArray<NSString*> *VersionPrereleaseIds(NSString *s){
    s=SafeStringOr(s,@""); s=[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if([s hasPrefix:@"v"]||[s hasPrefix:@"V"])s=[s substringFromIndex:1];
    NSRange plus=[s rangeOfString:@"+"]; if(plus.location!=NSNotFound)s=[s substringToIndex:plus.location];
    NSRange dash=[s rangeOfString:@"-"];
    if(dash.location!=NSNotFound)
        return [[s substringFromIndex:dash.location+1] componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@".-_"]];
    // 无横线后缀：1.0rc1 / 1.0b2 / 2.0alpha 视为预发布
    for(NSString *p in [s componentsSeparatedByString:@"."]){
        NSScanner *sc=[NSScanner scannerWithString:p]; NSInteger n;
        if([sc scanInteger:&n]&&!sc.atEnd){
            NSString *suffix=[p substringFromIndex:sc.scanLocation];
            NSMutableArray *ids=[NSMutableArray array];
            NSString *letters=[suffix stringByTrimmingCharactersInSet:NSCharacterSet.decimalDigitCharacterSet];
            NSString *digits=[suffix stringByTrimmingCharactersInSet:NSCharacterSet.letterCharacterSet];
            if(letters.length)[ids addObject:letters.lowercaseString];
            if(digits.length)[ids addObject:digits];
            return ids;
        }
    }
    return nil;
}
static NSComparisonResult CompareVersions(NSString *a,NSString *b){ // a vs b，预发布低于正式版
    NSArray *x=VersionParts(a),*y=VersionParts(b);
    if(!x.count||!y.count)return [SafeStringOr(a,@"") compare:SafeStringOr(b,@"")];
    for(NSUInteger i=0;i<MAX(x.count,y.count);i++){
        NSInteger xv=i<x.count?[x[i] integerValue]:0, yv=i<y.count?[y[i] integerValue]:0;
        if(xv>yv)return NSOrderedDescending; if(xv<yv)return NSOrderedAscending;
    }
    NSArray *ai=VersionPrereleaseIds(a), *bi=VersionPrereleaseIds(b);
    if(ai&&!bi)return NSOrderedAscending;
    if(!ai&&bi)return NSOrderedDescending;
    if(!ai)return NSOrderedSame;
    for(NSUInteger i=0;i<MAX(ai.count,bi.count);i++){
        if(i>=ai.count)return NSOrderedAscending; // 标识更少者更低（semver）
        if(i>=bi.count)return NSOrderedDescending;
        NSString *av=ai[i], *bv=bi[i];
        NSScanner *sa=[NSScanner scannerWithString:av], *sb=[NSScanner scannerWithString:bv];
        NSInteger an,bn; BOOL aNum=[sa scanInteger:&an]&&sa.atEnd, bNum=[sb scanInteger:&bn]&&sb.atEnd;
        if(aNum&&bNum){ if(an!=bn)return an>bn?NSOrderedDescending:NSOrderedAscending; }
        else if(aNum!=bNum)return aNum?NSOrderedAscending:NSOrderedDescending; // 数字标识低于非数字
        else { NSComparisonResult c=[av.lowercaseString compare:bv.lowercaseString]; if(c!=NSOrderedSame)return c; }
    }
    return NSOrderedSame;
}
// 忽略判定：忽略的版本及更低版本全不再提醒，直到更高版本出现。
// 必须用版本比较，不能字符串精确比较：GitHub tag 是 v1.98.16、源内是 1.98.16，
// 旧版 isEqualToString 不相等，忽略后检测一次又出现（iCTRL 实测）。
static BOOL IsIgnoredVersion(NSDictionary *ignored,NSString *bid,NSString *ver){
    if(!bid.length||!ver.length)return NO;
    NSString *ig=SafeString(SafeDict(ignored)[bid]);
    if(!ig.length)return NO;
    return CompareVersions(ver,ig)!=NSOrderedDescending;
}
static NSDictionary *IgnoredVersions(void){return SafeDict([UD() objectForKey:kIgnored]);}
// bundleId 匹配：相等或点边界前缀（patch 后缀），防 com.foo 误配 com.foobar、nil 崩溃
static BOOL BidMatches(NSString *a,NSString *b){
    if(!a.length||!b.length)return NO;
    if([a isEqualToString:b])return YES;
    NSString *s=a.length<b.length?a:b, *l=a.length<b.length?b:a;
    return [l hasPrefix:[s stringByAppendingString:@"."]];
}
static UIWindow *KeyWindow(void){
    for(UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes)
        if(sc.activationState==UISceneActivationStateForegroundActive)
            for(UIWindow *w in sc.windows) if(w.isKeyWindow) return w;
    return UIApplication.sharedApplication.windows.firstObject;
}
static UIViewController *TopVC(void){
    UIViewController *vc=KeyWindow().rootViewController;
    while(vc.presentedViewController)vc=vc.presentedViewController;
    return vc;
}

static void LCUCNotifyThemeCacheFallback(void){
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
    UIWindow *window=KeyWindow();
    if(!window)return;
    UILabel *notice=[[UILabel alloc] initWithFrame:CGRectMake(16,window.safeAreaInsets.top+12,window.bounds.size.width-32,40)];
    notice.backgroundColor=LCUCCardBackground();
    notice.textColor=LCUCColorRowTitle();
    notice.textAlignment=NSTextAlignmentCenter;
    notice.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    notice.text=LCUC_L(@"缓存目录不可用，已恢复默认目录");
    [window addSubview:notice];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        [notice removeFromSuperview];
    });
}

// ---------- Keychain ----------
static BOOL KeychainSet(NSString *account,NSString *value){
    NSDictionary *q=@{(id)kSecClass:(id)kSecClassGenericPassword,(id)kSecAttrService:kKeychainService,(id)kSecAttrAccount:account};
    if(!value.length)return SecItemDelete((__bridge CFDictionaryRef)q)==errSecSuccess;
    // 先 Update 后 Add：旧版先删后加，Add 失败旧 token 直接丢
    NSDictionary *attrs=@{(id)kSecValueData:[value dataUsingEncoding:NSUTF8StringEncoding],
                          (id)kSecAttrAccessible:(id)kSecAttrAccessibleAfterFirstUnlock};
    OSStatus st=SecItemUpdate((__bridge CFDictionaryRef)q,(__bridge CFDictionaryRef)attrs);
    if(st==errSecSuccess)return YES;
    if(st!=errSecItemNotFound)return NO; // 更新失败保留旧值
    NSMutableDictionary *add=[q mutableCopy];
    [add addEntriesFromDictionary:attrs];
    return SecItemAdd((__bridge CFDictionaryRef)add,NULL)==errSecSuccess;
}
static NSString *KeychainGet(NSString *account){
    NSDictionary *q=@{(id)kSecClass:(id)kSecClassGenericPassword,(id)kSecAttrService:kKeychainService,
        (id)kSecAttrAccount:account,(id)kSecReturnData:@YES,(id)kSecMatchLimit:(id)kSecMatchLimitOne};
    CFTypeRef r=NULL;
    if(SecItemCopyMatching((__bridge CFDictionaryRef)q,&r)!=errSecSuccess||!r)return nil;
    return [[NSString alloc] initWithData:(__bridge_transfer NSData*)r encoding:NSUTF8StringEncoding];
}

// ---------- 数据 ----------
@interface LCUCUpdate : NSObject
@property NSString *bundleId,*appName,*localVersion,*latestVersion,*sourceName,*sourceURL,*downloadURL,*notes;
@property BOOL crossValidated; // 源内版本与 GitHub 一致，已交叉验证
@property NSInteger origin; //0源/GitHub（黄闪） 1本地IPA/本地源（红闪）
@property NSInteger kind; //0源 1GitHub 2本地（部分失败按来源合并保留用）
@end
@implementation LCUCUpdate @end

static NSMutableDictionary<NSString*,LCUCUpdate*> *gUpdates; // bundleId->update
static void SyncAppBadge(void){ // 通知角标与可更新数同步唯一出口
    // 旧版在此无限递归 dispatch_async：角标从未真正设置，主队列被空转任务
    // 持续占满，通知回调/界面都变慢不灵敏。直接按可更新数设置（通知关则清）。
    void (^apply)(void)=^{
        NSInteger n=NotifyOn()?(NSInteger)gUpdates.count:0;
        UNUserNotificationCenter *nc=UNUserNotificationCenter.currentNotificationCenter;
        if(@available(iOS 16.0,*)) [nc setBadgeCount:n withCompletionHandler:nil];
        else UIApplication.sharedApplication.applicationIconBadgeNumber=n;
    };
    if(NSThread.isMainThread)apply();
    else dispatch_async(dispatch_get_main_queue(),apply);
}
// 前台通知呈现代理：无 delegate 时 iOS 前台不弹横幅，用户以为通知无效。
// 只接管本插件 LCUC.* 通知（横幅+通知中心+声音+角标即时呈现），
// LC 自己的通知原样转发给原 delegate，不抢宿主行为。
@interface LCUCNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@property (nonatomic,weak) id<UNUserNotificationCenterDelegate> original;
@end
@implementation LCUCNotificationDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter*)center
    willPresentNotification:(UNNotification*)notification
    withCompletionHandler:(void(^)(UNNotificationPresentationOptions))completionHandler{
    if([notification.request.identifier hasPrefix:@"LCUC."]){
        completionHandler(UNNotificationPresentationOptionBanner|
                          UNNotificationPresentationOptionList|
                          UNNotificationPresentationOptionSound|
                          UNNotificationPresentationOptionBadge);
        return;
    }
    id<UNUserNotificationCenterDelegate> orig=self.original;
    if([orig respondsToSelector:@selector(userNotificationCenter:willPresentNotification:withCompletionHandler:)])
        [orig userNotificationCenter:center willPresentNotification:notification withCompletionHandler:completionHandler];
    else completionHandler(UNNotificationPresentationOptionNone);
}
- (void)userNotificationCenter:(UNUserNotificationCenter*)center
    didReceiveNotificationResponse:(UNNotificationResponse*)response
    withCompletionHandler:(void(^)(void))completionHandler{
    if([response.notification.request.identifier hasPrefix:@"LCUC."]){completionHandler();return;}
    id<UNUserNotificationCenterDelegate> orig=self.original;
    if([orig respondsToSelector:@selector(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:)])
        [orig userNotificationCenter:center didReceiveNotificationResponse:response withCompletionHandler:completionHandler];
    else completionHandler();
}
- (void)userNotificationCenter:(UNUserNotificationCenter*)center
    openSettingsForNotification:(UNNotification*)notification{
    id<UNUserNotificationCenterDelegate> orig=self.original;
    if([orig respondsToSelector:@selector(userNotificationCenter:openSettingsForNotification:)])
        [orig userNotificationCenter:center openSettingsForNotification:notification];
}
@end
static void EnsureNotificationDelegate(void){
    void (^install)(void)=^{
        static LCUCNotificationDelegate *proxy;
        if(!proxy)proxy=[LCUCNotificationDelegate new];
        UNUserNotificationCenter *nc=UNUserNotificationCenter.currentNotificationCenter;
        if(nc.delegate!=(id)proxy){
            if(nc.delegate)proxy.original=nc.delegate; // LC 后装的 delegate 也保留转发
            nc.delegate=proxy;
        }
    };
    if(NSThread.isMainThread)install();
    else dispatch_async(dispatch_get_main_queue(),install);
}
static NSString *gSelfLatestVersion,*gSelfDownloadURL,*gSelfReleaseURL,*gSelfNotes;
static BOOL gSelfChecked=NO,gSelfChecking=NO;
static BOOL SelfUpdateAvailable(void){
    return gSelfLatestVersion.length&&CompareVersions(gSelfLatestVersion,LCUC_VERSION)==NSOrderedDescending;
}
static NSMutableDictionary<NSString*,NSString*> *gSourceLatest; // 本轮源内最新版本 bid->version，交叉验证用
static NSMutableDictionary<NSString*,NSString*> *gGitHubLatest; // 本轮 GitHub 最新版本 bid->version
static NSMutableSet<NSString*> *gCheckFailedGitHubBids; // 本轮 GitHub 失败的 bid（401/404/限流/网络）
static NSMutableSet<NSString*> *gCheckFailedSourceURLs; // 本轮拉取/解析失败的源
static BOOL gCheckLocalFailed=NO;
static void NoteCheckFailure(NSMutableSet *set,NSString *key){
    if(!key.length)return;
    @synchronized(NSNumber.class){ [set addObject:key]; }
}
static NSDate *gLastResult;
static NSMutableArray<NSString*> *gDiagLines;
static void Diag(NSString *fmt,...){
    va_list ap; va_start(ap,fmt);
    NSString *line=[[NSString alloc] initWithFormat:fmt arguments:ap]; va_end(ap);
    LCUC_LOG(@"%@",line);
    @synchronized(NSNumber.class){
    if(!gDiagLines)gDiagLines=[NSMutableArray array];
    [gDiagLines addObject:line];
    if(gDiagLines.count>150)[gDiagLines removeObjectsInRange:NSMakeRange(0,gDiagLines.count-150)];
    }
}

// 诊断只保留本次操作：新操作开始清空内存+持久化+文件日志，旧记录不累积
static void DiagReset(void){
    @synchronized(NSNumber.class){ gDiagLines=[NSMutableArray array]; }
    [UD() removeObjectForKey:kDiag];
    LCUCLogReset();
}
static NSString *CurrentDiagText(void){
    @synchronized(NSNumber.class){
        if(gDiagLines.count)return [gDiagLines componentsJoinedByString:@"\n"];
    }
    return SafeString([UD() objectForKey:kDiag]);
}

// 检测进度（设置页「立即检测」行实时显示）
static NSString *gProgressText;
static NSInteger gProgDone=0, gProgTotal=0;
static NSDate *gCheckStart;
static void SetProgress(NSString *text){
    static NSTimeInterval lastPost=0; BOOL post=NO;
    @synchronized(NSNumber.class){ gProgressText=[text copy];
        NSTimeInterval now=NSDate.date.timeIntervalSince1970;
        if(now-lastPost>0.25||([text hasPrefix:@"完成"]||[text hasPrefix:@"Done"])){lastPost=now;post=YES;} }
    if(post)dispatch_async(dispatch_get_main_queue(),^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCProgressChanged" object:nil];});
}
static NSString *ProgressText(void){ @synchronized(NSNumber.class){ return gProgressText; } }
// 历史动态文案按当前语言重渲染：旧版把整句 summary/trigger/token 存成当时语言，
// 切语言后直接显示会残留中文（截图实锤）。结构化 parts 优先，旧整句解析兜底。
static NSString *LastSummaryText(void){
    NSDictionary *parts=SafeDict([UD() objectForKey:kLastSummaryParts]);
    long updates=0,pending=0,err=0; double dur=0; BOOL rate=NO,ok=parts.count>0;
    if(ok){updates=[parts[@"updates"] longValue];pending=[parts[@"pending"] longValue];
        dur=[parts[@"dur"] doubleValue];err=[parts[@"err"] longValue];rate=[parts[@"rate"] boolValue];}
    else{
        NSString *old=SafeString([UD() objectForKey:kLastSummary]); if(!old.length)return nil;
        NSArray *pats=@[@"^可更新 (\\d+) · 待确认 (\\d+) · ([0-9.]+)秒(?: · (\\d+) 项异常\\(看诊断\\))?( · GitHub搜索限额\\(已节流缓存\\))?$",
                        @"^(\\d+) updates · (\\d+) to confirm · ([0-9.]+)s(?: · (\\d+) issue\\(s\\) \\(see Diagnostics\\))?( · GitHub search rate limit \\(throttled, cached\\))?$"];
        for(NSString *pat in pats){
            NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:pat options:0 error:nil];
            NSTextCheckingResult *m=[re firstMatchInString:old options:0 range:NSMakeRange(0,old.length)];
            if(!m)continue;
            updates=[[old substringWithRange:[m rangeAtIndex:1]] longLongValue];
            pending=[[old substringWithRange:[m rangeAtIndex:2]] longLongValue];
            dur=[[old substringWithRange:[m rangeAtIndex:3]] doubleValue];
            err=[m rangeAtIndex:4].location==NSNotFound?0:[[old substringWithRange:[m rangeAtIndex:4]] longLongValue];
            rate=[m rangeAtIndex:5].location!=NSNotFound; ok=YES; break;
        }
        if(!ok)return old; // 无法解析的外部/旧格式原样显示，不丢信息
    }
    return [NSString stringWithFormat:LCUC_L(@"可更新 %lu · 待确认 %ld · %.1f秒%@%@"),
        (unsigned long)updates,pending,dur,
        err?[NSString stringWithFormat:LCUC_L(@" · %ld 项异常(看诊断)"),err]:@"",
        rate?LCUC_L(@" · GitHub搜索限额(已节流缓存)"):@""];
}
static NSString *LocalizedTriggerText(NSString *raw){
    if(!raw.length)return @"";
    NSDictionary *map=@{@"手动":@"手动",@"Manual":@"手动",@"间隔变更":@"间隔变更",@"Interval changed":@"间隔变更",
        @"回前台":@"回前台",@"Return to foreground":@"回前台",@"启动":@"启动",@"Launch":@"启动",
        @"定时":@"定时",@"Scheduled":@"定时"};
    NSString *zh=map[raw]; return zh?LCUC_L(zh):raw;
}
static NSString *LocalizedTokenInfoText(NSString *raw){
    if(!raw.length)return nil;
    NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:
        @"^(有效|无效|未填token|Valid|Invalid|No token entered)(?: 剩| )(\\S+)/(\\S+?)(?: left)?$" options:0 error:nil];
    NSTextCheckingResult *m=[re firstMatchInString:raw options:0 range:NSMakeRange(0,raw.length)];
    if(!m)return raw;
    NSDictionary *map=@{@"Valid":@"有效",@"Invalid":@"无效",@"No token entered":@"未填token"};
    NSString *zh=map[[raw substringWithRange:[m rangeAtIndex:1]]]?:[raw substringWithRange:[m rangeAtIndex:1]];
    return [NSString stringWithFormat:LCUC_L(@"%@ 剩%@/%@"),LCUC_L(zh),
        [raw substringWithRange:[m rangeAtIndex:2]],[raw substringWithRange:[m rangeAtIndex:3]]];
}
static NSString *LocalizedProgressText(void){
    NSString *t=ProgressText(); if(!t.length)return t;
    if([t hasPrefix:@"完成："]||[t hasPrefix:@"Done:"]){
        NSString *sum=LastSummaryText();
        if(sum.length)return [LCUC_L(@"完成：") stringByAppendingString:sum];
    }
    return t;
}
static void ProgressReset(void){ @synchronized(NSNumber.class){ gProgDone=0; gProgTotal=0; } }
static void ProgressAddTotal(NSInteger n,NSString *stage){
    NSInteger d,t; @synchronized(NSNumber.class){ gProgTotal+=n; d=gProgDone; t=gProgTotal; }
    SetProgress([NSString stringWithFormat:LCUC_L(@"%@ · 已完成 %ld/%ld 项"),stage,(long)d,(long)t]);
}
static void ProgressStep(NSString *stage){
    NSInteger d,t; @synchronized(NSNumber.class){ gProgDone++; d=gProgDone; t=gProgTotal; }
    SetProgress([NSString stringWithFormat:LCUC_L(@"%@ · 已完成 %ld/%ld 项"),stage,(long)d,(long)MAX(t,d)]);
}
static NSString *SanitizeRepo(NSString *repo);

// 包内链接提取 GitHub owner/repo：Info.plist/LCAppInfo 任意字符串值含 github.com 或 raw.githubusercontent.com
static NSString *ExtractGitHubRepo(NSString *str){
    NSString *low=SafeStringOr(str,@"").lowercaseString;
    NSRange r=[low rangeOfString:@"github.com/"];
    NSUInteger start=NSNotFound;
    if(r.location!=NSNotFound)start=r.location+r.length;
    else{ r=[low rangeOfString:@"raw.githubusercontent.com/"];
        if(r.location!=NSNotFound)start=r.location+r.length; }
    if(start==NSNotFound||start>=str.length)return nil;
    NSString *rest=[str substringFromIndex:start];
    // 去掉 query/fragment 与尾部路径，只留 owner/repo 两段
    for(NSString *sep in @[@"?",@"#",@" ",@"\"",@"'"]){
        NSRange sr=[rest rangeOfString:sep];
        if(sr.location!=NSNotFound)rest=[rest substringToIndex:sr.location];
    }
    NSArray *parts=[rest componentsSeparatedByString:@"/"];
    if(parts.count<2)return nil;
    return SanitizeRepo([NSString stringWithFormat:@"%@/%@",parts[0],parts[1]]);
}
static NSString *RepoHintFromDictDepth(NSDictionary *d,NSString **keyOut,NSInteger depth){
    if(![d isKindOfClass:NSDictionary.class]||depth>3)return nil;
    // 优先看链接类 key，再扫全部字符串值
    NSMutableArray *keys=[NSMutableArray array];
    for(NSString *k in d.allKeys){
        NSString *lk=k.lowercaseString;
        if([lk containsString:@"url"]||[lk containsString:@"github"]||[lk containsString:@"home"]
           ||[lk containsString:@"support"]||[lk containsString:@"update"]||[lk containsString:@"repo"]
           ||[lk containsString:@"source"]||[lk containsString:@"website"])[keys addObject:k];
    }
    [keys addObjectsFromArray:d.allKeys];
    NSMutableSet *seenK=[NSMutableSet set];
    for(NSString *k in keys){
        if([seenK containsObject:k])continue; [seenK addObject:k];
        id v=d[k];
        if([v isKindOfClass:NSString.class]){
            NSString *repo=ExtractGitHubRepo(v);
            if(repo){ if(keyOut)*keyOut=k; return repo; }
        }else if([v isKindOfClass:NSDictionary.class]){
            NSString *repo=RepoHintFromDictDepth(v,keyOut,depth+1);
            if(repo)return repo;
        }else if([v isKindOfClass:NSArray.class]){
            for(id e in (NSArray*)v) if([e isKindOfClass:NSString.class]){
                NSString *repo=ExtractGitHubRepo(e);
                if(repo){ if(keyOut)*keyOut=k; return repo; }
            }
        }
    }
    return nil;
}
static NSString *RepoHintFromDict(NSDictionary *d,NSString **keyOut){return RepoHintFromDictDepth(d,keyOut,0);}
static NSArray<NSDictionary*> *gInstalledCache; static NSDate *gInstalledCacheAt;
static NSArray<NSDictionary*> *InstalledAppsImpl(BOOL verbose,BOOL forceFresh){
    // 8 秒缓存：启动校验/回前台/列表扫描/检测频繁扫 Applications+AppGroup，
    // 每次逐个读 Info.plist 是首载卡顿大头；覆盖安装后 8 秒内自动刷新，
    // 列表标签版本校验仍即时清红点，不受缓存影响。
    static NSLock *scanLock; static dispatch_once_t scanOnce;
    dispatch_once(&scanOnce,^{scanLock=[NSLock new];});
    [scanLock lock]; // 单飞：多线程同时扫只扫一遍，其余等缓存
    @synchronized(NSNumber.class){
        if(!forceFresh&&gInstalledCache&&gInstalledCacheAt&&[NSDate.date timeIntervalSinceDate:gInstalledCacheAt]<30){
            NSArray *c=gInstalledCache; [scanLock unlock]; return c;
        }
    }
    NSMutableArray *apps=[NSMutableArray array];
    NSMutableArray *dirs=[NSMutableArray array];
    NSString *docs=LCUCDocuments();
    if(docs)[dirs addObject:[docs stringByAppendingPathComponent:@"Applications"]];
    NSString *group=[NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)] ? NSUserDefaults.lcAppGroupPath : nil;
    if(group.length)[dirs addObject:[group stringByAppendingPathComponent:@"LiveContainer/Applications"]];
    NSString *groupBase=[(LCUCHostHome() ?: NSHomeDirectory()) stringByAppendingPathComponent:@"../Shared/AppGroup"];
    for(NSString *g in group.length ? @[] : ([NSFileManager.defaultManager contentsOfDirectoryAtPath:groupBase error:nil]?:@[]))
        [dirs addObject:[[groupBase stringByAppendingPathComponent:g] stringByAppendingPathComponent:@"LiveContainer/Applications"]];
    NSMutableSet *seen=[NSMutableSet set];
    for(NSString *dir in dirs){
        NSArray *names=[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil];
        if(names&&verbose)Diag(LCUC_L(@"扫描目录 %@ : %lu 项"),dir,(unsigned long)names.count);
        for(NSString *name in names?:@[]){
            if(![name hasSuffix:@".app"])continue;
            NSString *appPath=[dir stringByAppendingPathComponent:name];
            NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"Info.plist"]];
            NSDictionary *lcInfo=[NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
            if(!info)continue;
            // 原始 bundleId 在 LCAppInfo.plist（LC 迁移后），Info.plist 里可能是 patch 过的
            NSString *bid=SafeString(lcInfo[@"LCOrignalBundleIdentifier"])?:SafeString(info[@"LCOrignalBundleIdentifier"])?:SafeString(info[@"CFBundleIdentifier"]);
            NSString *cfBid=SafeString(info[@"CFBundleIdentifier"]);
            NSString *ver=SafeString(info[@"CFBundleShortVersionString"])?:SafeString(info[@"CFBundleVersion"]);
            NSString *disp=SafeString(info[@"CFBundleDisplayName"])?:SafeString(info[@"CFBundleName"])?:[name stringByDeletingPathExtension];
            if(bid&&ver&&![seen containsObject:bid]){
                [seen addObject:bid];
                NSString *hintKey=nil;
                NSString *hint=RepoHintFromDict(lcInfo,&hintKey)?:RepoHintFromDict(info,&hintKey);
                NSMutableDictionary *entry=[@{@"bundleId":bid,@"cfBundleId":cfBid?:bid,@"version":ver,@"name":disp} mutableCopy];
                if(hint){entry[@"repoHint"]=hint;entry[@"hintKey"]=hintKey?:@"";}
                [apps addObject:entry];
            }
        }
    }
    @synchronized(NSNumber.class){ gInstalledCache=[apps copy]; gInstalledCacheAt=NSDate.date; }
    [scanLock unlock];
    if(verbose){
        Diag(LCUC_L(@"已安装 app: %lu 个"),(unsigned long)apps.count);
        for(NSDictionary *a in apps)Diag(@"  %@ %@ v%@%@",a[@"name"],a[@"bundleId"],a[@"version"],a[@"repoHint"]?[NSString stringWithFormat:LCUC_L(@" 包内仓库:%@(%@)"),a[@"repoHint"],a[@"hintKey"]]:@"");
    }
    return apps;
}
static NSArray<NSDictionary*> *InstalledApps(void){return InstalledAppsImpl(YES,NO);}

static NSArray<NSString*> *AllSourceURLs(void){
    NSMutableArray *out=[NSMutableArray array];
    id stored=LCUCHostSources();
    Diag(LCUC_L(@"LCAltStoreSourceURLs 原始类型: %@"),stored?NSStringFromClass([stored class]):LCUC_L(@"(空，未在LC添加源)"));
    if([stored isKindOfClass:NSArray.class])
        for(id u in stored) if([u isKindOfClass:NSString.class]&&[u length]&&![out containsObject:u])[out addObject:u];
    for(id u in SafeArray([UD() objectForKey:kExtraSources]))
        if([u isKindOfClass:NSString.class]&&![out containsObject:u])[out addObject:u];
    if(BuiltinSourcesOn()){
        // 内置大源聚合：TG 分享安装的 app 常不在用户已添加源里，大源覆盖面广，bundleId 精确匹配零误绑
        NSArray *builtin=@[@"https://community-apps.sidestore.io/sidecommunity.json",
                           @"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json",
                           @"https://ipa.cypwn.xyz/cypwn.json",
                           @"https://quarksources.github.io/quantumsource++.json",
                           @"https://wuxu1.github.io/wuxu-complete-plus.json"];
        NSInteger added=0;
        for(NSString *u in builtin)if(![out containsObject:u]){[out addObject:u];added++;}
        if(added)Diag(LCUC_L(@"内置大源聚合补入 %ld 个源（设置可关）"),(long)added);
    }
    NSArray *disabled=SafeArray([UD() objectForKey:kDisabledSources]);
    [out removeObjectsInArray:disabled];
    if(disabled.count)Diag(LCUC_L(@"已停用源 %lu 个（源管理里可恢复）"),(unsigned long)disabled.count);
    Diag(LCUC_L(@"源地址共 %lu 个:"),(unsigned long)out.count);
    for(NSString *u in out)Diag(@"  %@",u);
    return out;
}

static NSDictionary *LatestVersionEntry(NSArray *vers,NSDictionary *app){
    NSDictionary *best=nil; NSString *bestVer=nil;
    for(id v0 in vers){ if(![v0 isKindOfClass:NSDictionary.class])continue;
        NSString *ver=SafeString(((NSDictionary*)v0)[@"version"]);
        if(!ver)continue;
        NSComparisonResult cmp=bestVer?CompareVersions(ver,bestVer):NSOrderedDescending;
        // 同版本优先有下载地址的条目，防选中无 downloadURL 的同版记录
        if(cmp==NSOrderedDescending||
           (cmp==NSOrderedSame&&!SafeString(best[@"downloadURL"]).length&&
            SafeString(((NSDictionary*)v0)[@"downloadURL"]).length)){best=v0;bestVer=ver;} }
    if(best)return best;
    return SafeString(app[@"version"])?app:nil;
}
static void CheckSourceMode(NSArray *apps,NSDictionary *ignored,NSMutableDictionary *found,dispatch_group_t group){
    NSMutableDictionary *byBid=[NSMutableDictionary dictionary];
    for(NSDictionary *a in apps){byBid[a[@"bundleId"]]=a; byBid[a[@"cfBundleId"]]=a;}
    NSArray *sourceURLs=AllSourceURLs();
    ProgressAddTotal(sourceURLs.count,LCUC_L(@"源检测"));
    if(!sourceURLs.count)Diag(LCUC_L(@"⚠️ 没有任何源地址：请在 LC 源页面添加源，或在插件设置里添加源地址"));
    for(NSString *urlStr in sourceURLs){
        NSURL *url=[NSURL URLWithString:urlStr]; if(!url){Diag(LCUC_L(@"源URL无效: %@"),urlStr);ProgressStep(LCUC_L(@"源检测"));continue;}
        dispatch_group_enter(group);
        NSMutableURLRequest *sreq=[NSMutableURLRequest requestWithURL:url]; sreq.timeoutInterval=20;
        [[NSURLSession.sharedSession dataTaskWithRequest:sreq completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
            NSInteger code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
            if(data&&data.length<=12*1024*1024&&!err&&code<400){
                NSError *jerr=nil;
                NSDictionary *json=[NSJSONSerialization JSONObjectWithData:data options:0 error:&jerr];
                if(![json isKindOfClass:NSDictionary.class]){Diag(LCUC_L(@"源 %@ 解析失败 HTTP%ld %@"),urlStr,(long)code,jerr.localizedDescription?:LCUC_L(@"非JSON"));NoteCheckFailure(gCheckFailedSourceURLs,urlStr);ProgressStep(LCUC_L(@"源检测"));dispatch_group_leave(group);return;}
                NSString *srcName=SafeString(json[@"name"])?:url.host;
                NSArray *srcApps=SafeArray(json[@"apps"]);
                Diag(LCUC_L(@"源「%@」HTTP%ld，含 %lu 个 app"),srcName,(long)code,(unsigned long)srcApps.count);
                NSInteger matched=0;
                for(NSDictionary *app in srcApps){
                    if(![app isKindOfClass:NSDictionary.class])continue;
                    NSString *bid=SafeString(app[@"bundleIdentifier"]); NSDictionary *local=bid?byBid[bid]:nil;
                    if(!local)continue;
                    matched++;
                    NSDictionary *latest=LatestVersionEntry(SafeArray(app[@"versions"]),app);
                    NSString *newVer=SafeString(latest[@"version"])?:SafeString(app[@"version"]);
                    Diag(LCUC_L(@"  匹配 %@ 本地%@ 源内%@"),local[@"name"],local[@"version"],newVer?:LCUC_L(@"(无版本)"));
                    if(!newVer)continue;
                    @synchronized(found){ if(!gSourceLatest)gSourceLatest=[NSMutableDictionary dictionary];
                        NSString *old=gSourceLatest[local[@"bundleId"]];
                        if(!old||CompareVersions(newVer,old)==NSOrderedDescending)gSourceLatest[local[@"bundleId"]]=newVer; }
                    if(CompareVersions(newVer,local[@"version"])!=NSOrderedDescending)continue;
                    if(IsIgnoredVersion(ignored,local[@"bundleId"],newVer)){
                        Diag(LCUC_L(@"  忽略 %@ %@（已忽略此版本，不再提醒）"),local[@"name"],newVer);continue;}
                    LCUCUpdate *up=[LCUCUpdate new];
                    up.bundleId=local[@"bundleId"]; up.appName=local[@"name"]; up.localVersion=local[@"version"];
                    up.latestVersion=newVer; up.sourceName=srcName; up.sourceURL=urlStr; up.kind=0;
                    up.downloadURL=SafeString(latest[@"downloadURL"]).length?SafeString(latest[@"downloadURL"]):SafeString(app[@"downloadURL"]); if(!up.downloadURL.length)up.downloadURL=nil;
                    up.notes=SafeString(latest[@"localizedDescription"])?:SafeString(app[@"localizedDescription"])?:SafeString(app[@"versionDescription"]);
                    @synchronized(found){ LCUCUpdate *old=found[up.bundleId];
                        NSComparisonResult cmp=old?CompareVersions(newVer,old.latestVersion):NSOrderedDescending;
                        if(!old||cmp==NSOrderedDescending||
                           (cmp==NSOrderedSame&&!old.downloadURL.length&&up.downloadURL.length))found[up.bundleId]=up; }
                }
                Diag(LCUC_L(@"源「%@」匹配已安装 %ld 个"),srcName,(long)matched);
            } else { Diag(LCUC_L(@"源拉取失败 %@ HTTP%ld %@"),urlStr,(long)code,err.localizedDescription?:@"");
                NoteCheckFailure(gCheckFailedSourceURLs,urlStr); }
            ProgressStep(LCUC_L(@"源检测"));
            dispatch_group_leave(group);
        }] resume];
    }
}

static NSString *SanitizeRepo(NSString *repo){
    repo=[SafeStringOr(repo,@"") stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    for(NSString *pre in @[@"https://github.com/",@"http://github.com/",@"github.com/"])
        if([repo.lowercaseString hasPrefix:pre])repo=[repo substringFromIndex:pre.length];
    if([repo hasSuffix:@".git"])repo=[repo substringToIndex:repo.length-4];
    while([repo hasSuffix:@"/"])repo=[repo substringToIndex:repo.length-1];
    NSArray *parts=[repo componentsSeparatedByString:@"/"];
    if(parts.count!=2||![parts[0] length]||![parts[1] length])return nil;
    NSCharacterSet *bad=[NSCharacterSet characterSetWithCharactersInString:@" \t\n?#"];
    if([repo rangeOfCharacterFromSet:bad].location!=NSNotFound)return nil;
    return repo;
}
static NSMutableURLRequest *GitHubRequest(NSString *urlStr){
    NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.timeoutInterval=25;
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:@"LCUpdateChecker" forHTTPHeaderField:@"User-Agent"];
    NSString *token=KeychainGet(@"github-token");
    if(token.length)[req setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    return req;
}
static NSString *URLEscape(NSString *s){
    NSMutableCharacterSet *cs=[NSCharacterSet.URLQueryAllowedCharacterSet mutableCopy];
    [cs removeCharactersInString:@"&=+"]; // app 名含 &/+ 时 query 被截断改义
    return [SafeStringOr(s,@"") stringByAddingPercentEncodingWithAllowedCharacters:cs];
}


static NSString *NormName(NSString *s){
    s=SafeStringOr(s,@"");
    NSMutableString *o=[NSMutableString string];
    for(NSUInteger i=0;i<s.length;i++){unichar c=[s characterAtIndex:i];
        if(c<128&&isalnum((int)c))[o appendFormat:@"%c",tolower((int)c)];} // isalnum 只吃 ASCII，中文 unichar 传入是 UB
    return o;
}
static BOOL VersionJumpSuspicious(NSString *local,NSString *latest){
    NSArray *a=VersionParts(local),*b=VersionParts(latest);
    if(a.count&&b.count){
        if([b[0] integerValue]-[a[0] integerValue]>=2)return YES;
        if(a.count>1&&b.count>1&&[b[1] integerValue]-[a[1] integerValue]>20)return YES;
    } return NO;
}
static id FetchJSONSync(NSString *urlStr,NSInteger *codeOut){
    if(![NSURL URLWithString:SafeStringOr(urlStr,@"")]){if(codeOut)*codeOut=0;return nil;}
    dispatch_semaphore_t sem=dispatch_semaphore_create(0);
    __block id json=nil; __block NSInteger code=0; __block BOOL abandoned=NO;
    NSURLSessionDataTask *task=[NSURLSession.sharedSession dataTaskWithRequest:GitHubRequest(urlStr) completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
        @synchronized(NSNumber.class){ if(abandoned)return;
            code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
            if(data&&data.length<=12*1024*1024&&!err)json=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    if(dispatch_semaphore_wait(sem,dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC))!=0){
        @synchronized(NSNumber.class){abandoned=YES;}
        [task cancel]; // 超时取消，回调不再写 __block 与读取竞态
        if(codeOut)*codeOut=0; return nil;
    }
    if(codeOut)*codeOut=code;
    return json;
}

// ---------- 本体自检（GitHub Release） ----------

// Release body 清理：去掉 Markdown 标记，弹窗里直接显示更新内容（截断防过长）
static NSString *CleanReleaseNotes(NSString *raw,NSUInteger limit){
    if(!raw.length)return nil;
    NSMutableArray *lines=[NSMutableArray array];
    for(NSString *line0 in [raw componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){
        NSString *line=[line0 stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        while([line hasPrefix:@"#"])line=[[line substringFromIndex:1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        line=[line stringByReplacingOccurrencesOfString:@"**" withString:@""];
        line=[line stringByReplacingOccurrencesOfString:@"`" withString:@""];
        if(line.length)[lines addObject:line];
    }
    NSString *txt=[lines componentsJoinedByString:@"\n"];
    if(limit&&txt.length>limit)txt=[[txt substringToIndex:limit] stringByAppendingString:@"…"];
    return txt.length?txt:nil;
}
static void LoadSelfCache(void){
    gSelfLatestVersion=SafeString([UD() objectForKey:kSelfLatest]);
    gSelfDownloadURL=SafeString([UD() objectForKey:kSelfDL]);
    gSelfReleaseURL=SafeString([UD() objectForKey:kSelfRelease]);
    gSelfNotes=SafeString([UD() objectForKey:kSelfNotes]);
    gSelfChecked=BoolOr([UD() objectForKey:kSelfChecked],NO);
}
static void CheckSelfUpdate(void(^done)(void)){
    // 安全模式只禁自动路径：手动检查本体（done!=nil）永远可用
    if(gSafeMode&&!done)return;
    if(gSelfChecking){if(done)done();return;}
    // 自动自检节流 6 小时（手动 done!=nil 不节流），且按「尝试」时间记：
    // 旧版只在成功时记时间，联网失败就每次进入 LC 都重试一遍。
    if(!done&&NSDate.date.timeIntervalSince1970-[UD() doubleForKey:@"LCUC.selfCheckedAt"]<6*3600)return;
    [UD() setDouble:NSDate.date.timeIntervalSince1970 forKey:@"LCUC.selfCheckedAt"];
    gSelfChecking=YES;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT,0),^{
        NSInteger code=0;
        NSDictionary *rel=SafeDict(FetchJSONSync([NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest",kLCUCRepo],&code));
        NSString *newVer=nil,*dl=nil,*html=nil,*notes=nil;
        if(code==200&&!SafeBool(rel[@"draft"])&&!SafeBool(rel[@"prerelease"])){
            NSString *tag=SafeString(rel[@"tag_name"]);
            if(tag.length){
                newVer=[tag hasPrefix:@"v"]||[tag hasPrefix:@"V"]?[tag substringFromIndex:1]:tag;
                html=SafeString(rel[@"html_url"]); notes=SafeString(rel[@"body"]);
                for(id a0 in SafeArray(rel[@"assets"])){
                    NSDictionary *a=SafeDict(a0); NSString *name=SafeString(a[@"name"]);
                    if([name isEqual:@"LCUpdateChecker.dylib"]){dl=SafeString(a[@"browser_download_url"]);break;}
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(),^{
            gSelfChecking=NO;
            if(newVer.length){
                gSelfLatestVersion=newVer; gSelfDownloadURL=dl; gSelfReleaseURL=html; gSelfNotes=notes; gSelfChecked=YES;
                [UD() setObject:newVer forKey:kSelfLatest];
                if(dl.length)[UD() setObject:dl forKey:kSelfDL];else[UD() removeObjectForKey:kSelfDL];
                if(html.length)[UD() setObject:html forKey:kSelfRelease];
                if(notes.length)[UD() setObject:notes forKey:kSelfNotes];else[UD() removeObjectForKey:kSelfNotes];
                [UD() setBool:YES forKey:kSelfChecked]; [UD() setDouble:NSDate.date.timeIntervalSince1970 forKey:@"LCUC.selfCheckedAt"];
                LCUC_LOG(@"self update check: current %@ latest %@ %@%@",LCUC_VERSION,newVer,
                    SelfUpdateAvailable()?@"有更新":@"已是最新",
                    (SelfUpdateAvailable()&&!dl.length)?@"（Release 无 .dylib 资产）":@"");
            }else{
                LCUC_LOG(@"self update check failed or no release (http %ld)",(long)code);
            }
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
            if(done)done();
        });
    });
}
// 本体更新目标路径：固定文件名 LCUpdateChecker.dylib（不带版本号），
// 优先 dladdr 定位自身当前加载路径所在目录（即 Tweaks 文件夹），自动覆盖替换，用户只需重新签名+重启。
static NSString *SelfDylibTargetPath(void){
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *docs=LCUCDocuments();
    Dl_info info; memset(&info,0,sizeof(info));
    NSString *loaded=nil;
    if(dladdr((void *)LCUCFileLog,&info)&&info.dli_fname)
        loaded=[NSString stringWithUTF8String:info.dli_fname];
    // 1) 自身加载路径在 Tweaks 目录内：直接覆盖同目录固定文件名
    if(loaded.length&&loaded.isAbsolutePath&&[loaded.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"Tweaks"])
        return [loaded.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"LCUpdateChecker.dylib"];
    // 2) Documents/Tweaks 里已有旧版：覆盖它
    if(docs.length){
        NSString *tweaks=[docs stringByAppendingPathComponent:@"Tweaks/LCUpdateChecker.dylib"];
        if([fm fileExistsAtPath:tweaks])return tweaks;
        // 3) Documents 一级子目录里找旧版（兼容不同存放位置）
        for(NSString *sub in [fm contentsOfDirectoryAtPath:docs error:nil]?:@[]){
            NSString *cand=[[docs stringByAppendingPathComponent:sub] stringByAppendingPathComponent:@"LCUpdateChecker.dylib"];
            BOOL isDir=NO;
            if([fm fileExistsAtPath:[docs stringByAppendingPathComponent:sub] isDirectory:&isDir]&&isDir&&[fm fileExistsAtPath:cand])
                return cand;
        }
    }
    // 4) 自身加载路径同目录
    if(loaded.length&&loaded.isAbsolutePath&&[fm fileExistsAtPath:loaded])
        return [loaded.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"LCUpdateChecker.dylib"];
    // 5) 兜底 Documents/Tweaks（不存在则建目录），再不行 Documents
    if(docs.length){
        NSString *dir=[docs stringByAppendingPathComponent:@"Tweaks"];
        if([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]||[fm fileExistsAtPath:dir])
            return [dir stringByAppendingPathComponent:@"LCUpdateChecker.dylib"];
        return [docs stringByAppendingPathComponent:@"LCUpdateChecker.dylib"];
    }
    return nil;
}
// 原子替换：同目录写临时文件→fsync→备份旧版→rename 覆盖→校验大小，失败回滚。
// rename 只换目录项，正在运行的旧 dylib 映射不受影响，重启 LC 后加载新版。
static BOOL AtomicReplaceSelfDylib(NSData *data,NSString *target,NSString **errMsg){
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *dir=target.stringByDeletingLastPathComponent;
    NSString *tmp=[dir stringByAppendingPathComponent:[NSString stringWithFormat:@".LCUpdateChecker.dylib.tmp-%d",(int)getpid()]];
    NSString *bak=[dir stringByAppendingPathComponent:@".LCUpdateChecker.dylib.bak"];
    NSError *e=nil;
    [fm removeItemAtPath:tmp error:nil];
    if(![data writeToFile:tmp options:0 error:&e]){
        if(errMsg)*errMsg=[NSString stringWithFormat:LCUC_L(@"写入临时文件失败：%@"),e.localizedDescription?:LCUC_L(@"未知错误")];
        return NO;
    }
    NSFileHandle *fh=[NSFileHandle fileHandleForUpdatingAtPath:tmp];
    if(fh){@try{[fh synchronizeFile];}@catch(NSException *ex){} [fh closeFile];}
    // 权限：沿用旧文件权限，无旧文件用 0644
    struct stat st;
    mode_t mode=(stat(target.fileSystemRepresentation,&st)==0)?(st.st_mode&0777):0644;
    chmod(tmp.fileSystemRepresentation,mode);
    BOOL hadOld=[fm fileExistsAtPath:target];
    [fm removeItemAtPath:bak error:nil];
    if(hadOld&&![fm copyItemAtPath:target toPath:bak error:&e]){
        [fm removeItemAtPath:tmp error:nil];
        if(errMsg)*errMsg=[NSString stringWithFormat:LCUC_L(@"备份旧版失败：%@"),e.localizedDescription?:LCUC_L(@"未知错误")];
        return NO;
    }
    if(rename(tmp.fileSystemRepresentation,target.fileSystemRepresentation)!=0){
        int en=errno;
        [fm removeItemAtPath:tmp error:nil];
        [fm removeItemAtPath:bak error:nil]; // rename 失败时旧文件原样未动，无需回滚
        if(errMsg)*errMsg=[NSString stringWithFormat:LCUC_L(@"自动替换失败（%s）"),strerror(en)];
        return NO;
    }
    unsigned long long sz=[[fm attributesOfItemAtPath:target error:nil][NSFileSize] unsignedLongLongValue];
    if(sz!=data.length){ // 校验不过：用备份回滚
        if(hadOld)rename(bak.fileSystemRepresentation,target.fileSystemRepresentation);
        else[fm removeItemAtPath:target error:nil];
        if(errMsg)*errMsg=LCUC_L(@"替换后校验失败，已回滚旧版");
        return NO;
    }
    [fm removeItemAtPath:bak error:nil];
    return YES;
}
// 清理旧版本带版本号的下载残留（LCUpdateChecker-x.y.z.dylib），只留固定文件名
static void CleanupVersionedSelfDownloads(void){
    NSString *docs=LCUCDocuments();
    if(!docs.length)return;
    NSFileManager *fm=NSFileManager.defaultManager;
    for(NSString *name in [fm contentsOfDirectoryAtPath:docs error:nil]?:@[]){
        if([name hasPrefix:@"LCUpdateChecker-"]&&[name.lowercaseString hasSuffix:@".dylib"])
            [fm removeItemAtPath:[docs stringByAppendingPathComponent:name] error:nil];
    }
}
static BOOL gSelfDownloading=NO;
static void DownloadSelfUpdate(void){
    if(gSelfDownloading)return; gSelfDownloading=YES;
    NSString *urlStr=SafeString(gSelfDownloadURL);
    if(!urlStr.length){
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"没有 dylib 下载地址")
            message:LCUC_L(@"最新 Release 里没有 .dylib 资产，请到 GitHub Releases 页面手动下载。")
            preferredStyle:UIAlertControllerStyleAlert];
        if(gSelfReleaseURL.length)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"打开 Release") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:gSelfReleaseURL] options:@{} completionHandler:nil];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
        LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil]; gSelfDownloading=NO;
        return;
    }
    NSURL *url=[NSURL URLWithString:urlStr];
    if(!url||![@[@"http",@"https"] containsObject:url.scheme.lowercaseString?:@""]){
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"下载地址无效") message:urlStr preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
        LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil]; gSelfDownloading=NO; return;
    }
    NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval=60;
    [req setValue:@"LCUpdateChecker" forHTTPHeaderField:@"User-Agent"];
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
        BOOL ok=NO,replaced=NO; NSString *saved=nil,*msg=nil;
        NSInteger code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
        if(err)msg=err.localizedDescription;
        else if(code>=400)msg=[NSString stringWithFormat:LCUC_L(@"下载失败 HTTP %ld"),(long)code];
        else if(data.length>50*1024*1024)msg=LCUC_L(@"下载内容异常过大");
        else if(data.length<8192)msg=LCUC_L(@"下载内容过小，不是有效 dylib");
        else{
            const unsigned char *b=data.bytes;
            BOOL macho=(b[0]==0xcf&&b[1]==0xfa&&b[2]==0xed&&b[3]==0xfe)
                ||(b[0]==0xce&&b[1]==0xfa&&b[2]==0xed&&b[3]==0xfe)
                ||(b[0]==0xca&&b[1]==0xfe&&b[2]==0xba&&b[3]==0xbe);
            if(!macho)msg=LCUC_L(@"下载内容不是 Mach-O 动态库");
            else{
                // 固定文件名 LCUpdateChecker.dylib，下载后直接自动覆盖 Tweaks 里的旧版
                NSString *target=SelfDylibTargetPath();
                NSString *replaceErr=nil;
                if(target.length&&AtomicReplaceSelfDylib(data,target,&replaceErr)){
                    ok=YES; replaced=YES; saved=target; msg=nil;
                    CleanupVersionedSelfDownloads();
                }else{
                    // 自动替换失败才兜底：固定文件名存 Documents，提示手动替换并说明原因
                    NSString *docs=LCUCDocuments();
                    saved=docs?[docs stringByAppendingPathComponent:@"LCUpdateChecker.dylib"]:nil;
                    NSError *we=nil;
                    ok=saved&&[data writeToFile:saved options:NSDataWritingAtomic error:&we];
                    if(ok)msg=replaceErr?:LCUC_L(@"未能定位 Tweaks 文件夹");
                    else msg=we.localizedDescription?:replaceErr?:LCUC_L(@"写入失败");
                }
            }
        }
        gSelfDownloading=NO;
        LCUC_LOG(@"self update download ok=%d replaced=%d %@ %@",ok,replaced,saved?:@"-",msg?:@"");
        dispatch_async(dispatch_get_main_queue(),^{
            if(ok&&replaced){
                UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"本体更新完成")
                    message:[NSString stringWithFormat:LCUC_L(@"已自动替换为 v%@（LCUpdateChecker.dylib）。\n\n请在 LiveContainer 里点几下签名，然后重启 LiveContainer 生效。"),gSelfLatestVersion?:@""]
                    preferredStyle:UIAlertControllerStyleAlert];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil];
            }else if(ok){
                UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"新版本已下载")
                    message:[NSString stringWithFormat:LCUC_L(@"自动替换没成功（%@），已保存为 LCUpdateChecker.dylib（LiveContainer 的 Documents 目录）。\n\n请用「文件」App 把它替换 Tweaks 文件夹里的 LCUpdateChecker.dylib，签名后重启 LiveContainer。"),msg?:LCUC_L(@"未知原因")]
                    preferredStyle:UIAlertControllerStyleAlert];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"复制路径") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                    UIPasteboard.generalPasteboard.string=saved;}]];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil];
            }else{
                UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"本体下载失败") message:msg?:LCUC_L(@"未知错误") preferredStyle:UIAlertControllerStyleAlert];
                if(gSelfReleaseURL.length)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"打开 Release") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                    [UIApplication.sharedApplication openURL:[NSURL URLWithString:gSelfReleaseURL] options:@{} completionHandler:nil];}]];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil];
            }
        });
    }] resume];
}
// 候选评分：名字精确+语言+topics+描述，低分直接淘汰（防同名无关仓库）
static NSInteger CandidateScore(NSDictionary *repo,NSString *appName,NSString *bid){
    NSString *rn=NormName(SafeStringOr(repo[@"name"],@"")), *an=NormName(appName);
    if(rn.length<2)return -1;
    NSInteger score=0;
    if(an.length<2){ // 中文名 app：名字比不了，只认 bundleId 精确命中描述
        if(SafeString(bid).length&&[[SafeStringOr(repo[@"description"],@"") lowercaseString] containsString:bid.lowercaseString])score+=60;
        else return -1;
    }
    else if([rn isEqualToString:an])score+=50;
    else if([rn hasPrefix:an]||[an hasPrefix:rn])score+=25;
    else if([rn containsString:an]||[an containsString:rn])score+=15;
    else if(SafeString(bid).length&&[[SafeStringOr(repo[@"description"],@"") lowercaseString] containsString:bid.lowercaseString])score+=40; // bundleId 精确命中描述，名字不同也保留
    else return -1;
    NSString *lang=SafeStringOr(repo[@"language"],@"");
    if([lang isEqualToString:@"Swift"]||[lang isEqualToString:@"Objective-C"]||[lang isEqualToString:@"Objective-C++"])score+=25;
    NSArray *topics=SafeArray(repo[@"topics"]);
    for(id t0 in topics){NSString *t=SafeString(t0); if(!t)continue;
        if([@[@"ios",@"ipa",@"tweak",@"sideload",@"livecontainer",@"altstore",@"sidestore"] containsObject:t.lowercaseString])score+=15;}
    NSString *desc=[SafeStringOr(repo[@"description"],@"") lowercaseString];
    if([desc containsString:@"ios"]||[desc containsString:@"ipa"]||[desc containsString:@"iphone"]||[desc containsString:@"sideload"])score+=15;
    if(SafeString(bid).length&&[desc containsString:bid.lowercaseString])score+=30;
    if(SafeBool(repo[@"archived"]))score-=20;
    return score;
}

static void CheckGitHubMode(NSArray *apps,NSDictionary *ignored,NSMutableDictionary *found,dispatch_group_t group,BOOL force){
    NSString *token=KeychainGet(@"github-token");
    Diag(LCUC_L(@"GitHub 模式，token: %@"),token.length?LCUC_L(@"已填写"):LCUC_L(@"⚠️未填写（60次/小时，搜索易限流，请在设置填写）"));
    ProgressAddTotal(apps.count,LCUC_L(@"GitHub 检测"));
    NSDictionary *bindings=SafeDict([UD() objectForKey:kBindings]);
    NSMutableDictionary *candidates=[SafeDict([UD() objectForKey:kCandidates]) mutableCopy];
    // 搜索接口单独限额（已填 token 30次/分钟，未填 10次/分钟），与核心 API 额度无关。
    // 串行队列 + 请求间隔节流 + 本轮限额后剩余 app 直接跳过，避免并行打爆。
    static dispatch_queue_t searchQueue; static dispatch_once_t sqOnce;
    dispatch_once(&sqOnce,^{searchQueue=dispatch_queue_create("LCUC.githubSearch",DISPATCH_QUEUE_SERIAL);});
    __block BOOL searchRateLimited=NO;
    __block NSTimeInterval lastSearchAt=0;
    NSTimeInterval searchInterval=token.length?2.1:6.1;
    for(NSDictionary *local in apps){
        NSString *bid=local[@"bundleId"];
        NSString *repo=SanitizeRepo(SafeString(bindings[bid]));
        if(!repo.length&&SafeString(local[@"repoHint"]).length){
            // 高置信：包内 Info.plist/LCAppInfo 链接直接指向仓库，自动绑定并本轮就检测
            // 用户解除过同一仓库则不再自动绑回（误绑可解除）
            repo=SanitizeRepo(local[@"repoHint"]);
            if(repo.length&&[SafeString(SafeDict([UD() objectForKey:kHintRejected])[bid]) isEqual:repo]){
                Diag(LCUC_L(@"GitHub %@ 包内仓库 %@ 已被用户解除，不自动绑回"),local[@"name"],repo);
                repo=nil;
            }
            if(repo.length){
                NSMutableDictionary *b=[SafeDict([UD() objectForKey:kBindings]) mutableCopy];
                b[bid]=repo; [UD() setObject:b forKey:kBindings];
                Diag(LCUC_L(@"GitHub %@ 高置信自动绑定 %@（包内链接 %@）"),local[@"name"],repo,local[@"hintKey"]?:@"");
            }
        }
        if(repo.length){
            dispatch_group_enter(group);
            NSString *u=[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases?per_page=10",repo];
            [[NSURLSession.sharedSession dataTaskWithRequest:GitHubRequest(u) completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
                NSInteger code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
                NSString *remain=[resp isKindOfClass:NSHTTPURLResponse.class]?[(NSHTTPURLResponse*)resp valueForHTTPHeaderField:@"x-ratelimit-remaining"]:nil;
                if(data&&!err){
                    id json=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    if(code==403||code==429){Diag(LCUC_L(@"GitHub 限流 %@ HTTP%ld 剩余%@"),repo,(long)code,remain?:@"?");NoteCheckFailure(gCheckFailedGitHubBids,bid);}
                    else if(code!=200||![json isKindOfClass:NSArray.class]){Diag(LCUC_L(@"GitHub %@ 响应异常 HTTP%ld"),repo,(long)code);NoteCheckFailure(gCheckFailedGitHubBids,bid);}
                    else{
                        NSDictionary *rel=nil;
                        for(id r0 in (NSArray*)json){NSDictionary *r=SafeDict(r0);
                            if(SafeBool(r[@"draft"])||SafeBool(r[@"prerelease"]))continue;
                            NSString *t=SafeString(r[@"tag_name"]);
                            if(t&&(!rel||CompareVersions(t,SafeString(rel[@"tag_name"]))==NSOrderedDescending))rel=r;}
                        if(!rel)for(id r0 in (NSArray*)json){NSDictionary *r=SafeDict(r0);
                            if(SafeBool(r[@"draft"]))continue;
                            NSString *t=SafeString(r[@"tag_name"]);
                            if(t&&(!rel||CompareVersions(t,SafeString(rel[@"tag_name"]))==NSOrderedDescending))rel=r;}
                        NSString *tag=SafeString(rel[@"tag_name"]);
                        if(tag)@synchronized(found){ if(!gGitHubLatest)gGitHubLatest=[NSMutableDictionary dictionary];
                            NSString *oldG=gGitHubLatest[bid];
                            if(!oldG||CompareVersions(tag,oldG)==NSOrderedDescending)gGitHubLatest[bid]=tag; }
                        NSString *srcVer; @synchronized(found){ srcVer=gSourceLatest[bid]; }
                        BOOL crossOK=tag&&CompareVersions(srcVer?:@"",tag)==NSOrderedSame;
                        Diag(LCUC_L(@"GitHub %@(%@) 本地%@ 最新%@%@ 剩余额度%@"),local[@"name"],repo,local[@"version"],tag?:LCUC_L(@"(无Release)"),
                            crossOK?LCUC_L(@"（源+GitHub一致，已交叉验证）"):(VersionJumpSuspicious(local[@"version"],tag)?LCUC_L(@" ⚠️版本跨度异常疑似误匹配"):@""),remain?:@"?");
                        if(tag&&CompareVersions(tag,local[@"version"])==NSOrderedDescending
                           &&!IsIgnoredVersion(ignored,bid,tag)){
                            LCUCUpdate *up=[LCUCUpdate new];
                            up.bundleId=bid; up.appName=local[@"name"]; up.localVersion=local[@"version"];
                            up.latestVersion=tag; up.kind=1; up.sourceName=[@"GitHub " stringByAppendingString:repo];
                            up.sourceURL=SafeString(rel[@"html_url"])?:[@"https://github.com/" stringByAppendingString:repo];
                            NSMutableArray *assetNames=[NSMutableArray array]; NSInteger bestAssetScore=-1;
                            for(id asset0 in SafeArray(rel[@"assets"])){NSDictionary *asset=SafeDict(asset0);
                                NSString *an2=SafeString(asset[@"name"]); if(an2)[assetNames addObject:an2];
                                NSString *low=an2.lowercaseString;
                                if([low hasSuffix:@".ipa"]||[low hasSuffix:@".tipa"]){
                                    NSInteger as=0;
                                    if([NormName(an2) containsString:NormName(local[@"name"])])as+=2;
                                    if([low containsString:@"simulator"])as-=3;
                                    if(as>bestAssetScore){bestAssetScore=as;up.downloadURL=SafeString(asset[@"browser_download_url"]);}}}
                            if(!up.downloadURL.length){up.downloadURL=nil;Diag(LCUC_L(@"GitHub %@ Release 无 IPA/TIPA 直装资产（资产:%@），只能看版本，更新需手动处理"),local[@"name"],assetNames.count?[assetNames componentsJoinedByString:@","]:LCUC_L(@"无"));}
                            up.notes=SafeString(rel[@"body"]);
                            @synchronized(found){ LCUCUpdate *old=found[bid];
                                if(!old||CompareVersions(tag,old.latestVersion)==NSOrderedDescending)found[bid]=up; }
                        }
                    }
                } else { Diag(LCUC_L(@"GitHub 请求失败 %@ %@"),repo,err.localizedDescription?:@"");
                    NoteCheckFailure(gCheckFailedGitHubBids,bid); }
                ProgressStep(LCUC_L(@"GitHub 检测"));
                dispatch_group_leave(group);
            }] resume];
        }else if([SafeDict(candidates[bid])[@"ignored"] boolValue]){
            // 用户明确忽略：永不重搜
        }else if(![candidates[bid] isKindOfClass:NSDictionary.class]
                 || (!SafeArray(SafeDict(candidates[bid])[@"items"]).count
                     && NSDate.date.timeIntervalSince1970-([SafeDict(candidates[bid])[@"ts"] isKindOfClass:NSNumber.class]?[SafeDict(candidates[bid])[@"ts"] doubleValue]:0)>(force?3600:24*3600))){
            // 未绑定才搜索；有候选永不重搜；空候选降频重搜（手动1小时/自动24小时），防打爆搜索限额
            dispatch_group_enter(group);
            dispatch_async(searchQueue,^{
                if(searchRateLimited){
                    NoteCheckFailure(gCheckFailedGitHubBids,bid);
                    Diag(LCUC_L(@"GitHub %@ 跳过搜索（本轮已达搜索限额，1小时后手动检测再试）"),local[@"name"]);
                    @synchronized(candidates){
                        if(!SafeArray(SafeDict(candidates[bid])[@"items"]).count){
                            candidates[bid]=@{@"appName":local[@"name"],@"localVersion":local[@"version"],@"items":@[],
                                              @"ts":@(NSDate.date.timeIntervalSince1970)};
                            [UD() setObject:candidates forKey:kCandidates];
                        }
                    }
                    ProgressStep(LCUC_L(@"GitHub 检测")); dispatch_group_leave(group); return;
                }
                NSMutableDictionary *pool=[NSMutableDictionary dictionary];
                // bundleId 精确反查优先（TG 分享安装的 app 名字常搜不到，bundleId 在仓库描述/README 里）；
                // 中文名 app 只用 bundleId 查，不浪费名字查询。查询逐级放宽，有结果就停。
                NSMutableArray *queries=[NSMutableArray arrayWithObject:bid];
                if(NormName(local[@"name"]).length>=2){
                    [queries addObject:[NSString stringWithFormat:@"%@ ios in:name,description",local[@"name"]]];
                    [queries addObject:[NSString stringWithFormat:@"%@ in:name",local[@"name"]]];
                }else Diag(LCUC_L(@"GitHub %@ 中文名/无英文名，仅 bundleId 反查 %@"),local[@"name"],bid);
                BOOL rateLimited=NO; BOOL searchFailed=NO;
                for(NSUInteger qi=0;qi<queries.count;qi++){
                    if(qi>0&&pool.count)break;
                    NSString *qq=queries[qi];
                    // 节流：与上次搜索请求间隔足够久（搜索限额按分钟计）
                    NSTimeInterval wait=searchInterval-(NSDate.date.timeIntervalSince1970-lastSearchAt);
                    if(lastSearchAt>0&&wait>0)[NSThread sleepForTimeInterval:wait];
                    lastSearchAt=NSDate.date.timeIntervalSince1970;
                    NSInteger code=0;
                    NSString *u=[NSString stringWithFormat:@"https://api.github.com/search/repositories?q=%@&sort=stars&order=desc&per_page=10",URLEscape(qq)];
                    NSDictionary *json=FetchJSONSync(u,&code);
                    if(!json||code>=400)searchFailed=YES; // 网络/5xx 失败不缓存空候选锁死重搜
                    if(code==403||code==429){
                        rateLimited=YES; searchRateLimited=YES;
                        Diag(LCUC_L(@"GitHub %@ 搜索限额 HTTP%ld（搜索接口单独限额：%@；已串行节流，本轮剩余 app 跳过搜索，候选缓存1小时后可重试）"),
                            local[@"name"],(long)code,token.length?LCUC_L(@"已填 token 为 30次/分钟"):LCUC_L(@"未填 token 为 10次/分钟，填 token 可提高到 30次/分钟"));
                        break;
                    }
                    for(id item0 in SafeArray(SafeDict(json)[@"items"])){NSDictionary *item=SafeDict(item0);
                        NSString *fn=SafeString(item[@"full_name"]); if(fn)pool[fn]=item;}
                }
                NSMutableArray *scored=[NSMutableArray array];
                for(NSDictionary *item in pool.allValues){
                    NSInteger sc=CandidateScore(item,local[@"name"],bid);
                    NSString *lang=SafeStringOr(item[@"language"],@"");
                    NSString *desc=[SafeStringOr(item[@"description"],@"") lowercaseString];
                    BOOL iosSignal=[lang isEqualToString:@"Swift"]||[lang isEqualToString:@"Objective-C"]||[lang isEqualToString:@"Objective-C++"]
                        ||[desc containsString:@"ios"]||[desc containsString:@"ipa"]||[desc containsString:@"iphone"]||[desc containsString:@"sideload"]
                        ||(SafeString(bid).length&&[desc containsString:bid.lowercaseString]);
                    if(!iosSignal)for(id t0 in SafeArray(item[@"topics"])){NSString *t=SafeString(t0); if(!t)continue;
                        if([@[@"ios",@"ipa",@"tweak",@"sideload",@"livecontainer",@"altstore",@"sidestore"] containsObject:t.lowercaseString])iosSignal=YES;}
                    if(sc>=50&&iosSignal)[scored addObject:@{@"item":item,@"score":@(sc)}];
                    else Diag(LCUC_L(@"GitHub 淘汰候选 %@ -> %@（评分%ld %@，同名无关/非iOS）"),local[@"name"],SafeString(item[@"full_name"]),(long)sc,iosSignal?LCUC_L(@"有iOS信号"):LCUC_L(@"无iOS信号"));
                }
                [scored sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
                    return [b[@"score"] compare:a[@"score"]];}];
                NSMutableArray *verified=[NSMutableArray array];
                for(NSDictionary *entry in [scored subarrayWithRange:NSMakeRange(0,MIN(scored.count,5U))]){
                    NSDictionary *item=SafeDict(entry[@"item"]);
                    NSInteger code=0;
                    NSArray *rels=FetchJSONSync([NSString stringWithFormat:@"https://api.github.com/repos/%@/releases?per_page=5",SafeStringOr(item[@"full_name"],@"")],&code);
                    NSDictionary *rel=nil; NSString *assetKind=nil; NSMutableArray *assetNames=[NSMutableArray array];
                    if([rels isKindOfClass:NSArray.class])
                        for(id r0 in rels){NSDictionary *r=SafeDict(r0);
                            if(SafeBool(r[@"draft"]))continue;
                            NSString *kind=nil;
                            for(id asset0 in SafeArray(r[@"assets"])){NSDictionary *asset=SafeDict(asset0);
                                NSString *an2=SafeString(asset[@"name"]); if(an2&&assetNames.count<8)[assetNames addObject:an2];
                                NSString *low=an2.lowercaseString;
                                if([low hasSuffix:@".ipa"]||[low hasSuffix:@".tipa"])kind=LCUC_L(@"IPA直装");
                                else if(!kind&&([low hasSuffix:@".zip"]||[low hasSuffix:@".deb"]||[low hasSuffix:@".dmg"]))kind=LCUC_L(@"压缩包/插件包");}
                            if(kind){rel=r;assetKind=kind;break;}
                        }
                    if(!assetKind){Diag(LCUC_L(@"GitHub 淘汰候选 %@ -> %@（Release 无可安装资产，资产:%@；确认是它可手动绑定）"),
                        local[@"name"],SafeString(item[@"full_name"]),assetNames.count?[assetNames componentsJoinedByString:@","]:LCUC_L(@"无"));continue;}
                    NSString *dlURL=nil;
                    for(id asset0 in SafeArray(rel[@"assets"])){NSDictionary *asset=SafeDict(asset0);
                        NSString *low=SafeString(asset[@"name"]).lowercaseString;
                        if([low hasSuffix:@".ipa"]||[low hasSuffix:@".tipa"]){dlURL=SafeString(asset[@"browser_download_url"]);break;}}
                    NSInteger sc=[entry[@"score"] integerValue];
                    [verified addObject:@{@"repo":SafeStringOr(item[@"full_name"],@""),@"stars":[item[@"stargazers_count"] isKindOfClass:NSNumber.class]?item[@"stargazers_count"]:@0,
                        @"desc":SafeStringOr(item[@"description"],@""),@"language":SafeStringOr(item[@"language"],@""),
                        @"latestTag":SafeStringOr(rel[@"tag_name"],@""),@"score":entry[@"score"]?:@0,@"assetKind":assetKind?:@"",
                        @"downloadURL":dlURL?:@"",@"confidence":sc>=100?LCUC_L(@"高"):(sc>=75?LCUC_L(@"中"):LCUC_L(@"低"))}];
                    Diag(LCUC_L(@"GitHub 候选 %@ -> %@ ★%@ %@ %@（待逐个确认）"),local[@"name"],SafeString(item[@"full_name"]),item[@"stargazers_count"],SafeString(rel[@"tag_name"]),assetKind);
                }
                // 置信度分级：高置信（评分≥100 且领先第二名≥25）自动绑定并本轮出更新；其余待确认，防同名误绑
                if(verified.count){
                    NSDictionary *top=verified[0];
                    NSInteger topScore=[top[@"score"] integerValue];
                    NSInteger secondScore=verified.count>1?[verified[1][@"score"] integerValue]:0;
                    if(topScore>=100&&topScore-secondScore>=25&&SafeString(top[@"repo"]).length&&
                       ![SafeString(SafeDict([UD() objectForKey:kHintRejected])[bid]) isEqual:SafeString(top[@"repo"])]){
                        NSMutableDictionary *b=[SafeDict([UD() objectForKey:kBindings]) mutableCopy];
                        b[bid]=top[@"repo"]; [UD() setObject:b forKey:kBindings];
                        Diag(LCUC_L(@"GitHub %@ 高置信自动绑定 %@（评分%ld，领先%ld）"),local[@"name"],top[@"repo"],(long)topScore,(long)(topScore-secondScore));
                        NSString *tag=SafeString(top[@"latestTag"]);
                        if(tag.length&&CompareVersions(tag,local[@"version"])==NSOrderedDescending
                           &&!IsIgnoredVersion(ignored,bid,tag)){
                            LCUCUpdate *up=[LCUCUpdate new];
                            up.bundleId=bid; up.appName=local[@"name"]; up.localVersion=local[@"version"];
                            up.latestVersion=tag; up.kind=1; up.sourceName=[@"GitHub " stringByAppendingString:top[@"repo"]];
                            up.sourceURL=[@"https://github.com/" stringByAppendingString:top[@"repo"]];
                            up.downloadURL=SafeString(top[@"downloadURL"]);
                            @synchronized(found){ LCUCUpdate *old=found[bid];
                                if(!old||CompareVersions(tag,old.latestVersion)==NSOrderedDescending)found[bid]=up; }
                        }
                        [verified removeAllObjects]; // 已绑定，不再待确认
                    }else Diag(LCUC_L(@"GitHub %@ 候选置信度不足自动绑定（最高评分%ld），待逐个确认"),local[@"name"],(long)topScore);
                }
                if(rateLimited&&!verified.count)Diag(LCUC_L(@"GitHub %@ 本次搜索限额，空候选缓存1小时（手动检测1小时后重搜）"),local[@"name"]);
                if(searchFailed||rateLimited)NoteCheckFailure(gCheckFailedGitHubBids,bid);
                if(!(searchFailed&&!verified.count))@synchronized(candidates){
                    candidates[bid]=@{@"appName":local[@"name"],@"localVersion":local[@"version"],@"items":verified,
                                      @"ts":@(NSDate.date.timeIntervalSince1970)};
                    [UD() setObject:candidates forKey:kCandidates];
                }else Diag(LCUC_L(@"GitHub %@ 搜索请求失败，不缓存空候选，下次检测重试"),local[@"name"]);
                if(!verified.count)Diag(LCUC_L(@"GitHub %@ 无合格候选（可手动绑定 owner/repo）"),local[@"name"]);
                ProgressStep(LCUC_L(@"GitHub 检测"));
                dispatch_group_leave(group);
            });
        }else{
            if(SafeArray(SafeDict(candidates[bid])[@"items"]).count)
                Diag(LCUC_L(@"GitHub %@ 有待确认候选，去设置「GitHub 绑定」逐个确认"),local[@"name"]);
            else{
                NSTimeInterval age=NSDate.date.timeIntervalSince1970-([SafeDict(candidates[bid])[@"ts"] isKindOfClass:NSNumber.class]?[SafeDict(candidates[bid])[@"ts"] doubleValue]:0);
                Diag(LCUC_L(@"GitHub %@ 无合格候选已缓存，%.1f 小时后可重搜（可手动绑定）"),local[@"name"],MAX(0,(force?3600:24*3600)-age)/3600.0);
            }
            ProgressStep(LCUC_L(@"GitHub 检测"));
        }
    }
}

// ---------- 本地检测：本地 IPA / 本地源 JSON ----------
// 最小 ZIP 读取：找 Payload/*.app/Info.plist 并解出（stored/deflate）
static NSDictionary *IPAInfo(NSString *path){
    NSFileHandle *fh=[NSFileHandle fileHandleForReadingAtPath:path]; if(!fh)return nil;
    unsigned long long size=[fh seekToEndOfFile];
    NSUInteger tailLen=(NSUInteger)MIN(size,65557ULL);
    [fh seekToFileOffset:size-tailLen];
    NSData *tail=[fh readDataOfLength:tailLen];
    const uint8_t *b=tail.bytes; NSInteger eocd=-1;
    for(NSInteger i=(NSInteger)tailLen-22;i>=0;i--)
        if(b[i]==0x50&&b[i+1]==0x4B&&b[i+2]==0x05&&b[i+3]==0x06){eocd=i;break;}
    if(eocd<0){[fh closeFile];return nil;}
    uint16_t count=b[eocd+10]|(b[eocd+11]<<8);
    uint32_t cdSize=b[eocd+12]|(b[eocd+13]<<8)|(b[eocd+14]<<16)|((uint32_t)b[eocd+15]<<24);
    uint32_t cdOff=b[eocd+16]|(b[eocd+17]<<8)|(b[eocd+18]<<16)|((uint32_t)b[eocd+19]<<24);
    if(cdOff>=size||cdOff+cdSize>size){[fh closeFile];return nil;} // EOCD 校验，防注释里假签名
    [fh seekToFileOffset:cdOff];
    NSData *cd=[fh readDataOfLength:cdSize]; const uint8_t *c=cd.bytes;
    NSDictionary *result=nil;
    for(NSUInteger i=0,off=0;i<count&&off+46<=cd.length;i++){ // off 必须宽类型：中央目录常超64KB，uint16 会溢出解析错条目
        if(!(c[off]==0x50&&c[off+1]==0x4B&&c[off+2]==0x01&&c[off+3]==0x02))break;
        uint16_t method=c[off+10]|(c[off+11]<<8);
        uint32_t compSize=c[off+20]|(c[off+21]<<8)|(c[off+22]<<16)|((uint32_t)c[off+23]<<24);
        uint32_t rawSize=c[off+24]|(c[off+25]<<8)|(c[off+26]<<16)|((uint32_t)c[off+27]<<24);
        uint16_t nameLen=c[off+28]|(c[off+29]<<8), extraLen=c[off+30]|(c[off+31]<<8), commentLen=c[off+32]|(c[off+33]<<8);
        uint32_t localOff=c[off+42]|(c[off+43]<<8)|(c[off+44]<<16)|((uint32_t)c[off+45]<<24);
        if(off+46+nameLen+extraLen+commentLen>cd.length)break;
        NSString *name=[[NSString alloc] initWithBytes:c+off+46 length:nameLen encoding:NSUTF8StringEncoding];
        if(!name){off+=46+nameLen+extraLen+commentLen;continue;}
        NSArray *parts=[name componentsSeparatedByString:@"/"];
        if(parts.count==3&&[parts[0] isEqualToString:@"Payload"]&&[parts[1] hasSuffix:@".app"]&&[parts[2] isEqualToString:@"Info.plist"]){
            if(localOff+30>size)break;
            [fh seekToFileOffset:localOff];
            NSData *lh=[fh readDataOfLength:30]; const uint8_t *l=lh.bytes;
            if(lh.length==30&&l[0]==0x50&&l[1]==0x4B&&l[2]==0x03&&l[3]==0x04&&(method==0||method==8)){
                uint16_t ln=l[26]|(l[27]<<8), le=l[28]|(l[29]<<8);
                unsigned long long dataOff=(unsigned long long)localOff+30+ln+le;
                if(dataOff+compSize>size||compSize>32*1024*1024)break;
                [fh seekToFileOffset:dataOff];
                NSData *comp=[fh readDataOfLength:compSize];
                NSData *raw=method==0?comp:InflateRaw(comp,rawSize);
                if(raw)result=[NSPropertyListSerialization propertyListWithData:raw options:0 format:nil error:nil];
            }
            break;
        }
        off+=46+nameLen+extraLen+commentLen;
    }
    [fh closeFile];
    return [result isKindOfClass:NSDictionary.class]?result:nil;
}
static void ConsiderUpdate(NSMutableDictionary *found,NSDictionary *ignored,NSDictionary *local,NSString *newVer,
                           NSString *srcName,NSString *srcURL,NSString *dl,NSString *notes){
    newVer=SafeString(newVer); dl=SafeString(dl); notes=SafeString(notes); srcName=SafeString(srcName); srcURL=SafeString(srcURL);
    if(!newVer||CompareVersions(newVer,local[@"version"])!=NSOrderedDescending)return;
    if(IsIgnoredVersion(ignored,local[@"bundleId"],newVer))return;
    LCUCUpdate *up=[LCUCUpdate new];
    up.bundleId=local[@"bundleId"]; up.appName=local[@"name"]; up.localVersion=local[@"version"];
    up.latestVersion=newVer; up.sourceName=srcName; up.sourceURL=srcURL; up.downloadURL=dl; up.notes=notes;
    up.origin=1; up.kind=2; // 本地 IPA/本地源
    @synchronized(found){ LCUCUpdate *old=found[up.bundleId];
        NSComparisonResult cmp=old?CompareVersions(newVer,old.latestVersion):NSOrderedDescending;
        if(!old||cmp==NSOrderedDescending||(cmp==NSOrderedSame&&old.origin!=1))found[up.bundleId]=up; }
}
static void CheckLocalMode(NSArray *apps,NSDictionary *ignored,NSMutableDictionary *found){
    NSMutableDictionary *byBid=[NSMutableDictionary dictionary];
    for(NSDictionary *a in apps){byBid[a[@"bundleId"]]=a; byBid[a[@"cfBundleId"]]=a;}
    NSString *docs=LCUCDocuments();
    if(!docs){Diag(LCUC_L(@"本地检测：Documents 不可用"));gCheckLocalFailed=YES;return;}
    NSDirectoryEnumerator *en=[NSFileManager.defaultManager enumeratorAtPath:docs];
    NSInteger ipaCount=0,jsonCount=0;
    for(NSString *rel in en){
        if([rel isEqual:@"Data"]||[rel hasPrefix:@"Applications/"]||[rel isEqual:@"Applications"]||
           [rel hasPrefix:@"LCUCDownloads/"]||[rel isEqual:@"LCUCDownloads"]||
           [rel hasPrefix:@"LCUpdateChecker/"]||[rel isEqual:@"LCUpdateChecker"]||
           [rel hasPrefix:@"Tweaks/"]||[rel isEqual:@"Tweaks"]){[en skipDescendants];continue;}
        if([rel.pathExtension.lowercaseString isEqualToString:@"app"]){[en skipDescendants];continue;}
        NSString *ext=rel.pathExtension.lowercaseString;
        NSString *full=[docs stringByAppendingPathComponent:rel];
        if([ext isEqualToString:@"ipa"]||[ext isEqualToString:@"tipa"]){
            ipaCount++;
            NSDictionary *info=IPAInfo(full);
            NSString *bid=SafeString(info[@"CFBundleIdentifier"]);
            NSString *shortVer=SafeString(info[@"CFBundleShortVersionString"]);
            NSString *buildVer=SafeString(info[@"CFBundleVersion"]);
            NSString *ver=shortVer?:buildVer;
            NSDictionary *local=bid?byBid[bid]:nil;
            Diag(LCUC_L(@"本地IPA %@ %@ Info.plist版本 %@（build %@）%@"),rel.lastPathComponent,bid?:LCUC_L(@"(解析失败)"),ver?:@"?",buildVer?:@"?",local?LCUC_L(@" 已安装"):LCUC_L(@" 未安装"));
            // 文件名带版本号时与 Info.plist 对照：不一致多为 Release tag 与 App 版本号不同，以 Info.plist 为准
            NSString *fn=rel.lastPathComponent.stringByDeletingPathExtension;
            NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:@"(\\d+\\.\\d+(?:\\.\\d+)*)$" options:0 error:nil];
            NSTextCheckingResult *m=[re firstMatchInString:fn options:0 range:NSMakeRange(0,fn.length)];
            if(m&&ver){
                NSString *fnVer=[fn substringWithRange:[m rangeAtIndex:1]];
                if(CompareVersions(fnVer,ver)!=NSOrderedSame)
                    Diag(LCUC_L(@"本地IPA %@ 文件名版本 %@ 与 Info.plist %@ 不一致，以 Info.plist 为准（多为 Release tag 与 App 版本号不同，非解析错误）"),
                        rel.lastPathComponent,fnVer,ver);
            }
            if(local&&ver)ConsiderUpdate(found,ignored,local,ver,LCUC_L(@"本地 IPA"),full,full,
                [NSString stringWithFormat:LCUC_L(@"本地文件 %@ 里有更新版本，点「更新」直接调用 LC 安装（覆盖/新建由 LC 提示）。"),rel.lastPathComponent]);
        }else if([ext isEqualToString:@"json"]){
            unsigned long long fsz=[[NSFileManager.defaultManager attributesOfItemAtPath:full error:nil][NSFileSize] unsignedLongLongValue];
            if(!fsz||fsz>5*1024*1024)continue; // 先查大小再读，旧版先全量读入才判大小，大文件撑内存
            NSData *data=[NSData dataWithContentsOfFile:full];
            if(!data)continue;
            NSDictionary *json=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if(![json isKindOfClass:NSDictionary.class]||![json[@"apps"] isKindOfClass:NSArray.class])continue;
            jsonCount++;
            NSString *srcName=SafeString(json[@"name"])?:rel.lastPathComponent;
            Diag(LCUC_L(@"本地源文件「%@」%@ 含 %lu 个 app"),srcName,rel,(unsigned long)[json[@"apps"] count]);
            for(id app0 in SafeArray(json[@"apps"])){
                if(![app0 isKindOfClass:NSDictionary.class])continue;
                NSDictionary *app=app0;
                NSString *abid=SafeString(app[@"bundleIdentifier"]);
                NSDictionary *local=abid?byBid[abid]:nil;
                if(!local)continue;
                NSDictionary *latest=LatestVersionEntry(SafeArray(app[@"versions"]),app);
                ConsiderUpdate(found,ignored,local,SafeString(latest[@"version"])?:SafeString(app[@"version"]),
                    [LCUC_L(@"本地源 ") stringByAppendingString:srcName],full,SafeString(latest[@"downloadURL"])?:SafeString(app[@"downloadURL"]),
                    SafeString(latest[@"localizedDescription"])?:SafeString(app[@"localizedDescription"]));
            }
        }
    }
    Diag(LCUC_L(@"本地检测：IPA %ld 个，本地源 JSON %ld 个"),(long)ipaCount,(long)jsonCount);
}
// ---------- 结果缓存 + 通知 ----------
static void SaveCache(NSDictionary<NSString*,LCUCUpdate*> *updates){
    NSMutableArray *arr=[NSMutableArray array];
    for(LCUCUpdate *u in updates.allValues)
        [arr addObject:@{@"bundleId":u.bundleId?:@"",@"appName":u.appName?:@"",@"localVersion":u.localVersion?:@"",
            @"latestVersion":u.latestVersion?:@"",@"sourceName":u.sourceName?:@"",@"sourceURL":u.sourceURL?:@"",
            @"downloadURL":u.downloadURL?:@"",@"notes":(u.notes.length>4000?[u.notes substringToIndex:4000]:(u.notes?:@"")),
            @"crossValidated":@(u.crossValidated),@"origin":@(u.origin),@"kind":@(u.kind)}];
    [UD() setObject:arr forKey:kCachedUpdates];
}
static void LoadCache(void){
    NSDictionary *ignoredAll=IgnoredVersions(); // 循环外读一次，旧版每条缓存都读一遍 defaults
    NSMutableDictionary *m=[NSMutableDictionary dictionary];
    id _cache=[UD() objectForKey:kCachedUpdates];
    for(NSDictionary *d in [_cache isKindOfClass:NSArray.class]?_cache:@[]){
        if(![d isKindOfClass:NSDictionary.class])continue;
        LCUCUpdate *u=[LCUCUpdate new];
        u.bundleId=SafeString(d[@"bundleId"]);u.appName=SafeString(d[@"appName"]);u.localVersion=SafeString(d[@"localVersion"]);
        u.latestVersion=SafeString(d[@"latestVersion"]);u.sourceName=SafeString(d[@"sourceName"]);
        u.sourceURL=[d[@"sourceURL"] isKindOfClass:NSString.class]&&[d[@"sourceURL"] length]?d[@"sourceURL"]:nil;
        u.downloadURL=[d[@"downloadURL"] isKindOfClass:NSString.class]&&[d[@"downloadURL"] length]?d[@"downloadURL"]:nil;
        u.notes=[d[@"notes"] isKindOfClass:NSString.class]?d[@"notes"]:@""; u.crossValidated=SafeBool(d[@"crossValidated"]);
        u.origin=[d[@"origin"] isKindOfClass:NSNumber.class]?[d[@"origin"] integerValue]
            :(([SafeString(u.sourceName) hasPrefix:@"本地"]||[SafeString(u.sourceName) hasPrefix:@"Local"])?1:0);
        u.kind=[d[@"kind"] isKindOfClass:NSNumber.class]?[d[@"kind"] integerValue]
            :(u.origin==1?2:([SafeString(u.sourceName) hasPrefix:@"GitHub"]?1:0));
        if(u.bundleId.length&&!IsIgnoredVersion(ignoredAll,u.bundleId,u.latestVersion))m[u.bundleId]=u;
        else if(u.bundleId.length)LCUC_LOG(@"loadCache: %@ %@ 已忽略此版本，缓存不恢复提醒",u.appName,u.latestVersion);
    }
    BOOL filtered=m.count!=([_cache isKindOfClass:NSArray.class]?((NSArray*)_cache).count:0);
    void (^assign)(void)=^{
        id latest=[UD() objectForKey:kCachedUpdates];
        if(latest!=_cache && ![latest isEqual:_cache])return;
        gUpdates=m;
        SyncAppBadge();
        if(filtered)SaveCache(m);
    };
    if(NSThread.isMainThread)assign();
    else dispatch_async(dispatch_get_main_queue(),assign); // 后台只解析，改 gUpdates 只在主线程防竞态
    LCUC_LOG(@"loaded %lu cached updates",(unsigned long)m.count);
}
// 缓存失效校验：覆盖安装后已安装版本已达/超过缓存的 latestVersion 时，
// 立即清掉该条更新（红点/角标/闪烁），不等下次检测。Getipa 1.3.3->1.3.4 覆盖后
// 仍提示更新就是缓存没失效。reason 记日志；post=YES 时发 LCUCUpdatesChanged 刷新 UI。
static NSDate *gLastRevalidate;
static BOOL RevalidateUpdatesAgainstInstalled(NSString *reason,BOOL post){
    if(!gUpdates.count)return NO;
    // 扫描后台、改 gUpdates 只在主线程：旧版后台直接改字典，主线程读角标/列表竞态可崩
    if(NSThread.isMainThread){
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            @try{RevalidateUpdatesAgainstInstalled(reason,post);}
            @catch(NSException *e){LCUC_LOG(@"revalidate exception: %@",e);} });
        return NO;
    }
    gLastRevalidate=NSDate.date;
    NSMutableDictionary<NSString*,NSString*> *verByBid=[NSMutableDictionary dictionary];
    // 安装后校验绕过已安装缓存，覆盖安装新版立即清红点
    for(NSDictionary *a in InstalledAppsImpl(NO,[reason containsString:@"安装后"])){
        if(a[@"bundleId"]&&a[@"version"])verByBid[a[@"bundleId"]]=a[@"version"];
        if(a[@"cfBundleId"]&&a[@"version"]&&!verByBid[a[@"cfBundleId"]])verByBid[a[@"cfBundleId"]]=a[@"version"];
    }
    NSDictionary *ignored=IgnoredVersions();
    dispatch_async(dispatch_get_main_queue(),^{
        BOOL changed=NO;
        for(NSString *bid in [gUpdates.allKeys copy]){
            LCUCUpdate *up=gUpdates[bid]; if(!up)continue;
            if(IsIgnoredVersion(ignored,bid,up.latestVersion)){
                LCUC_LOG(@"revalidate(%@): %@ %@ 已忽略，清除",reason,up.appName,up.latestVersion);
                [gUpdates removeObjectForKey:bid]; changed=YES; continue;
            }
            NSString *installed=verByBid[bid];
            if(!installed)for(NSString *k in verByBid)if(BidMatches(bid,k)){installed=verByBid[k];break;}
            if(!installed.length){
                // 已卸载：扫描结果非空且查无此 App，清缓存红点（扫描为空视为不可靠，不清）
                if(verByBid.count){
                    LCUC_LOG(@"revalidate(%@): %@ 已卸载，清除更新提示",reason,up.appName);
                    [gUpdates removeObjectForKey:bid]; changed=YES;
                }
                continue;
            }
            if(CompareVersions(installed,up.latestVersion)!=NSOrderedAscending){
                LCUC_LOG(@"revalidate(%@): %@ 已安装 %@ >= 最新 %@，清除",reason,up.appName,installed,up.latestVersion);
                [gUpdates removeObjectForKey:bid]; changed=YES;
            }else if(![SafeString(up.localVersion) isEqualToString:installed]){
                up.localVersion=installed; changed=YES;
            }
        }
        if(changed){
            SaveCache(gUpdates);
            SyncAppBadge();
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            if(post)[NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
        }
    });
    return NO;
}
// 节流版：列表扫描每 3 秒一轮，文件系统校验最多 15 秒一次（标签版本校验在扫描内即时做）
static void RevalidateThrottled(NSString *reason){
    if(gLastRevalidate&&[NSDate.date timeIntervalSinceDate:gLastRevalidate]<60)return;
    @try{RevalidateUpdatesAgainstInstalled(reason,NO);} @catch(NSException *e){LCUC_LOG(@"revalidate exception: %@",e);}
}
// 实时已安装版本（详情/菜单显示用，不读缓存旧值）；查不到回退缓存值
static NSString *LiveLocalVersion(LCUCUpdate *up){
    if(!up)return @"";
    for(NSDictionary *a in InstalledAppsImpl(NO,NO)){
        NSString *bid=a[@"bundleId"],*cf=a[@"cfBundleId"];
        if(BidMatches(bid,up.bundleId)||BidMatches(cf,up.bundleId)){
            if(a[@"version"])up.localVersion=a[@"version"];
            break;
        }
    }
    return up.localVersion?:@"";
}
static void NotifyNewUpdates(NSDictionary *old,NSDictionary *found,BOOL manual){
    // 角标同步（LC 图标右上角数字）；无角标权限时系统自动忽略
    SyncAppBadge();
    if(!NotifyOn()){LCUC_LOG(@"notify off, skip notification");return;}
    NSMutableArray *fresh=[NSMutableArray array];
    NSDictionary *notified=SafeDict([UD() objectForKey:@"LCUC.notifiedVersions"]);
    for(NSString *bid in found){
        LCUCUpdate *u=found[bid],*o=old[bid];
        BOOL isNew=!o||![SafeString(o.latestVersion) isEqualToString:SafeString(u.latestVersion)];
        BOOL neverNotified=![SafeString(notified[bid]) isEqualToString:SafeString(u.latestVersion)];
        if(isNew||neverNotified)[fresh addObject:u];
    }
    // 新发现必发；手动检测只要有可更新也发（旧版只发新发现，前台手动检测又不弹横幅，
    // 用户开了通知却什么都看不到）。自动检测已知更新不重复打扰。
    if(!fresh.count&&!(manual&&found.count)){
        LCUC_LOG(@"notify: no fresh updates (found=%lu manual=%d), skip",(unsigned long)found.count,manual);
        return;
    }
    NSArray *list=fresh.count?fresh:found.allValues;
    EnsureNotificationDelegate();
    UNUserNotificationCenter *nc=UNUserNotificationCenter.currentNotificationCenter;
    void (^schedule)(void)=^{
        UNMutableNotificationContent *c=[UNMutableNotificationContent new];
        c.title=LCUC_L(@"LCUpdateChecker 有更新");
        NSMutableArray *names=[NSMutableArray array];
        for(LCUCUpdate *u in list)[names addObject:[NSString stringWithFormat:@"%@ %@→%@",u.appName,u.localVersion,u.latestVersion]];
        c.body=[names componentsJoinedByString:@"\n"];
        c.badge=@(found.count);
        c.sound=UNNotificationSound.defaultSound;
        // 唯一 identifier，避免同 ID 请求互相替换；前台时 iOS 不弹横幅，
        // 通知会进通知中心，切后台/锁屏可见（设置页有测试通知可验证）
        NSString *ident=[@"LCUC.update." stringByAppendingString:NSUUID.UUID.UUIDString];
        [nc addNotificationRequest:[UNNotificationRequest requestWithIdentifier:ident content:c trigger:nil]
            withCompletionHandler:^(NSError *err){
                LCUC_LOG(@"notify scheduled id=%@ err=%@",ident,err.localizedDescription?:@"-");
                if(!err){ // 成功才记已通知，失败下轮自动补发
                    NSMutableDictionary *n=[SafeDict([UD() objectForKey:@"LCUC.notifiedVersions"]) mutableCopy];
                    for(LCUCUpdate *u in list)if(u.bundleId.length)n[u.bundleId]=u.latestVersion?:@"";
                    [UD() setObject:n forKey:@"LCUC.notifiedVersions"]; [UD() synchronize];
                }}];
    };
    [nc getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *st){
      // 已授权直接发，不再每轮走 requestAuthorization 往返（慢、不灵敏）
      if(st.authorizationStatus==UNAuthorizationStatusAuthorized||
         st.authorizationStatus==UNAuthorizationStatusProvisional||
         st.authorizationStatus==UNAuthorizationStatusEphemeral){schedule();return;}
      if(st.authorizationStatus==UNAuthorizationStatusDenied){LCUC_LOG(@"notify denied, skip");return;}
      [nc requestAuthorizationWithOptions:UNAuthorizationOptionAlert|UNAuthorizationOptionBadge|UNAuthorizationOptionSound
        completionHandler:^(BOOL ok,NSError *e){
        LCUC_LOG(@"notify auth ok=%d err=%@",ok,e.localizedDescription?:@"-");
        if(ok)schedule();
        else LCUC_LOG(@"notify permission denied/not granted; guide user in settings page");
      }];
    }];
}

static BOOL gForceGitHubOnce=NO;
static BOOL gChecking=NO, gPendingForce=NO;
static void CheckUpdatesImpl(BOOL force,NSString *source,void(^done)(void)){
    if(!Enabled()){Diag(LCUC_L(@"检测未启用"));SetProgress(LCUC_L(@"未启用更新检测"));if(done)done();return;}
    // 节流基准取三者最新：上次完成、上次自动开始、上次任意开始。
    // 旧版只看完成时间，检测没跑完就退出 LC，下次进入又从头全量检。
    NSTimeInterval last=MAX(MAX([UD() doubleForKey:kLastCheck],[UD() doubleForKey:kLastAutoCheck]),
                            [UD() doubleForKey:kLastAttempt]);
    if(!force){
        // 自动检测：间隔=0 表示手动，绝不自动跑（旧版条件写反，手动时反而每次回前台都检）
        if(IntervalHours()<=0){LCUC_LOG(@"auto check skipped (%@): interval=manual",source);if(done)done();return;}
        NSTimeInterval remain=IntervalHours()*3600-(NSDate.date.timeIntervalSince1970-last);
        if(last>0&&remain>0){
            LCUC_LOG(@"auto check skipped (%@): next in %.0f min",source,remain/60);
            if(done)done();return;
        }
        [UD() setDouble:NSDate.date.timeIntervalSince1970 forKey:kLastAutoCheck];
        [UD() setObject:source?:@"" forKey:kLastAutoTrigger];
    }
    [UD() setDouble:NSDate.date.timeIntervalSince1970 forKey:kLastAttempt];
    [UD() setObject:source?:@"" forKey:kLastTrigger];
    dispatch_async(dispatch_get_main_queue(),^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];});
    gCheckStart=NSDate.date; ProgressReset(); SetProgress(LCUC_L(@"扫描已安装 App…"));
    DiagReset(); gSourceLatest=[NSMutableDictionary dictionary]; gGitHubLatest=[NSMutableDictionary dictionary];
    @synchronized(NSNumber.class){ gCheckFailedGitHubBids=[NSMutableSet set];
        gCheckFailedSourceURLs=[NSMutableSet set]; gCheckLocalFailed=NO; }
    CheckSelfUpdate(nil); // 同时检查本体 GitHub Release（不阻塞主检测）
    Diag(LCUC_L(@"开始检测 %@ 触发:%@ 范围:%@"),[NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle],
         LocalizedTriggerText(source),@[LCUC_L(@"已安装的源地址"),LCUC_L(@"全网 GitHub"),LCUC_L(@"源+GitHub 双开")][MIN(Scope(),2)]);
    NSArray *apps=InstalledAppsImpl(YES,force); // 手动检测绕过已安装缓存
    NSDictionary *ignored=SafeDict([UD() objectForKey:kIgnored]);
    dispatch_group_t group=dispatch_group_create();
    NSMutableDictionary *found=[NSMutableDictionary dictionary];
    if(Scope()==0||Scope()==2)CheckSourceMode(apps,ignored,found,group);
    if(Scope()==1||Scope()==2||gForceGitHubOnce)CheckGitHubMode(apps,ignored,found,group,force);
    gForceGitHubOnce=NO;
    if(LocalCheckOn()){ProgressAddTotal(1,LCUC_L(@"本地检测"));CheckLocalMode(apps,ignored,found);ProgressStep(LCUC_L(@"本地检测"));}
    NSDictionary *prev=gUpdates?:@{};
    dispatch_group_notify(group,dispatch_get_main_queue(),^{
        // 写入前终过滤：重读忽略表（检测期间刚忽略的也算），源/GitHub/本地所有来源统一过滤，
        // 保证红点/可更新列表/通知/闪烁都不出已忽略版本，直到更高版本出现。
        NSDictionary *ignoredNow=IgnoredVersions();
        for(NSString *bid in [found.allKeys copy]){
            LCUCUpdate *up=found[bid];
            if(IsIgnoredVersion(ignoredNow,bid,up.latestVersion)){
                Diag(LCUC_L(@"忽略过滤 %@ %@（已忽略此版本，不再提醒）"),up.appName,up.latestVersion);
                [found removeObjectForKey:bid];
            }
        }
        for(LCUCUpdate *up in found.allValues){
            // 双观测判定，与胜出条目来源/到达顺序无关（旧版源先到永不标交叉验证）
            NSString *sv=gSourceLatest[up.bundleId], *gv=gGitHubLatest[up.bundleId];
            if(sv&&gv&&CompareVersions(sv,up.latestVersion)==NSOrderedSame&&
               CompareVersions(gv,up.latestVersion)==NSOrderedSame){
                up.crossValidated=YES;
                Diag(LCUC_L(@"交叉验证 %@ 源内%@ 与 GitHub%@ 一致，不标疑似误匹配"),up.appName,sv,gv);
            }
        }
        // 部分失败按来源合并：某来源/某 App 本轮失败时保留其旧更新，
        // 成功来源的结果正常替换。401/404/限流/源拉取失败都不清旧红点。
        NSSet *failedGitHub, *failedSources; BOOL localFailed;
        @synchronized(NSNumber.class){ failedGitHub=[gCheckFailedGitHubBids copy];
            failedSources=[gCheckFailedSourceURLs copy]; localFailed=gCheckLocalFailed; }
        NSMutableSet *installedBids=[NSMutableSet set];
        for(NSDictionary *a in apps){ if(a[@"bundleId"])[installedBids addObject:a[@"bundleId"]];
            if(a[@"cfBundleId"])[installedBids addObject:a[@"cfBundleId"]]; }
        NSInteger keptCount=0;
        for(NSString *bid in [prev.allKeys copy]){
            LCUCUpdate *old=prev[bid];
            if(!old||IsIgnoredVersion(ignoredNow,bid,old.latestVersion))continue;
            BOOL stillInstalled=NO;
            for(NSString *ib in installedBids)if(BidMatches(bid,ib)){stillInstalled=YES;break;}
            if(apps.count&&!stillInstalled)continue; // 已卸载不清保留
            BOOL channelFailed=(old.kind==1&&[failedGitHub containsObject:bid])||
                (old.kind==0&&old.sourceURL.length&&[failedSources containsObject:old.sourceURL])||
                (old.kind==2&&localFailed);
            if(!channelFailed)continue;
            LCUCUpdate *cur=found[bid];
            if(!cur||CompareVersions(old.latestVersion,cur.latestVersion)==NSOrderedDescending){
                found[bid]=old; keptCount++;
            }
        }
        if(keptCount)Diag(LCUC_L(@"部分来源失败，保留旧更新 %ld 个"), (long)keptCount);
        BOOL _keptOld=NO;
        gUpdates=found; SaveCache(found);
        NotifyNewUpdates(prev,found,[source isEqualToString:@"手动"]);
        gLastResult=NSDate.date;
        [UD() setDouble:NSDate.date.timeIntervalSince1970 forKey:kLastCheck];
        // 结果汇总：可更新 / 待确认候选 / 耗时 / 错误数
        NSDictionary *cdAll=SafeDict([UD() objectForKey:kCandidates]);
        NSDictionary *bdAll=SafeDict([UD() objectForKey:kBindings]);
        NSInteger pending=0;
        for(NSString *bid in cdAll)
            if(SafeArray(SafeDict(cdAll[bid])[@"items"]).count&&!SafeString(bdAll[bid]).length)pending++;
        NSInteger errCount=0; BOOL rateLimited=NO;
        @synchronized(NSNumber.class){
            for(NSString *l in gDiagLines){
                if([l containsString:@"搜索限额"]||[l containsString:@"跳过搜索"]||[l containsString:@"rate limit"]||[l containsString:@"skipping search"])rateLimited=YES;
                else if([l containsString:@"失败"]||[l containsString:@"解析失败"]||[l containsString:@"failed"]||[l containsString:@"Failed"]||[l containsString:@"⚠️"])errCount++;
            }
        }
        NSTimeInterval dur=gCheckStart?[NSDate.date timeIntervalSinceDate:gCheckStart]:0;
        NSString *summary=[NSString stringWithFormat:LCUC_L(@"可更新 %lu · 待确认 %ld · %.1f秒%@%@"),
            (unsigned long)(_keptOld?gUpdates.count:found.count),(long)pending,dur,
            errCount?[NSString stringWithFormat:LCUC_L(@" · %ld 项异常(看诊断)"),(long)errCount]:@"",
            rateLimited?LCUC_L(@" · GitHub搜索限额(已节流缓存)"):@""];
        [UD() setObject:summary forKey:kLastSummary];
        [UD() setObject:@{@"updates":@(_keptOld?gUpdates.count:found.count),@"pending":@(pending),
                          @"dur":@(dur),@"err":@(errCount),@"rate":@(rateLimited)} forKey:kLastSummaryParts];
        SetProgress([LCUC_L(@"完成：") stringByAppendingString:summary]);
        Diag(LCUC_L(@"检测完成（%@）：%@"),source,summary);
        { // 未匹配原因汇总：每个未出更新的 app 说明卡在哪一步
            NSDictionary *bd2=SafeDict([UD() objectForKey:kBindings]);
            for(NSDictionary *a in apps){
                NSString *bid2=a[@"bundleId"];
                if(found[bid2])continue;
                NSString *why;
                if(SafeString(bd2[bid2]).length)why=[NSString stringWithFormat:LCUC_L(@"已绑定 %@，无新版或 Release 无 IPA"),bd2[bid2]];
                else if(SafeArray(SafeDict(cdAll[bid2])[@"items"]).count)why=LCUC_L(@"有候选待确认（GitHub 绑定页确认/全部绑定）");
                else if(gSourceLatest[bid2])why=[NSString stringWithFormat:LCUC_L(@"源内版本 %@ 不高于本地"),gSourceLatest[bid2]];
                else why=LCUC_L(@"源/GitHub/本地均未匹配（可手动绑定 owner/repo）");
                Diag(LCUC_L(@"  未更新 %@：%@"),a[@"name"],why);
            }
        }
        for(LCUCUpdate *up in found.allValues)Diag(@"  🔴 %@ %@→%@",up.appName,up.localVersion,up.latestVersion);
        [UD() setObject:[gDiagLines componentsJoinedByString:@"\n"] forKey:kDiag];
        BOOL hasFresh=NO;
        for(NSString *bid3 in found){
            LCUCUpdate *u3=found[bid3],*o3=prev[bid3];
            if(!o3||![SafeString(o3.latestVersion) isEqualToString:SafeString(u3.latestVersion)]){hasFresh=YES;break;}
        }
        NoteCheckBatchFinished(gActiveCheckBatchId,hasFresh,errCount>0); // 鲸鱼娘 done/error 或完整主题批次反馈
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
        if(done)done();
    });
}

static void CheckUpdates(BOOL force,NSString *source,void(^done)(void)){
    if(LCUCIsGuestProcess()){ if(done)done(); return; } // guest 只显示宠物，检测只在 LC 本体跑，防重复
    // 安全模式只禁自动检测/hook 危险路径，手动立即检测永远可用、随时可触发
    if(gSafeMode&&!force){LCUC_LOG(@"safe mode: skip auto check");if(done)done();return;}
    if(gSafeMode&&force)LCUC_LOG(@"safe mode: manual check allowed");
    if(gChecking){ if(force)gPendingForce=YES; LCUC_LOG(@"check already running, queued force=%d",force);
        SetProgress(ProgressText()?:LCUC_L(@"检测进行中…")); if(done)done(); return; }
    gChecking=YES;
    gActiveCheckBatchId=++gCheckBatchCounter;
    dispatch_async(dispatch_get_main_queue(),^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];});
    // 检测全程后台队列：已安装扫描/本地 IPA 解析/源拉取都是同步重活，
    // 旧版在主线程跑，启动后约 4 秒起冻住界面约 5 秒，设置页首开跟着卡。
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
      @try{CheckUpdatesImpl(force,source,^{
        dispatch_async(dispatch_get_main_queue(),^{
            gChecking=NO;
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            if(done)done();
            if(gPendingForce){gPendingForce=NO; gForceGitHubOnce=YES; CheckUpdates(YES,@"手动",nil);}
        });});}
      @catch(NSException *e){
        dispatch_async(dispatch_get_main_queue(),^{
            gChecking=NO;LCUC_LOG(@"CheckUpdates exception: %@",e);
            NoteCheckFinished(YES);
            SetProgress(LCUC_L(@"检测异常，看诊断"));if(done)done();});}
    });
}
// 严格按设置间隔自动检测：启动/回前台/定时/间隔变更都先过这道门。
// 间隔未到（或手动模式）直接返回：只读缓存显示红点，不联网、不扫已安装 App、
// 不拉源、不搜 GitHub。手动「立即检测」走 CheckUpdates(YES) 强制，不受此门限制。
static void MaybeAutoCheck(NSString *source,void(^done)(void)){
    if(gSafeMode||!Enabled()){if(done)done();return;}
    if(IntervalHours()<=0){
        LCUC_LOG(@"auto check skipped (%@): manual mode, cache only",source);
        if(done)done();return;
    }
    NSTimeInterval last=MAX(MAX([UD() doubleForKey:kLastCheck],[UD() doubleForKey:kLastAutoCheck]),
                            [UD() doubleForKey:kLastAttempt]);
    NSTimeInterval remain=last>0?IntervalHours()*3600-(NSDate.date.timeIntervalSince1970-last):0;
    if(remain>0){
        LCUC_LOG(@"auto check skipped (%@): next in %.0f min, cache only",source,remain/60);
        dispatch_async(dispatch_get_main_queue(),^{RefreshAllBanners();});
        if(done)done();return;
    }
    CheckUpdates(NO,source,done);
}
// ---------- 内嵌详情 + 直接下载安装（不跳 Web） ----------
// 交给 LC 安装：下载到 Documents/LCUCDownloads 后 openURL livecontainer://install?url=file://…
// 注意不能用 Documents/Inbox：那是系统投递目录，App 只能读/删、不能新建文件，
// moveItem 进去必然失败（报错文案误导成「tmp 不存在或 Inbox 文件夹不存在」）。
// LC 的 installFromUrl -> installIpaFile 会弹「覆盖已有 / 安装新的」。
// openURL 失败时兜底发 LC 内部通知 InstallAppNotification（object=@{url:fileURL}）。
static void HandToLCInstall(NSURL *fileURL){
    if(!fileURL)return;
    UIViewController *root=KeyWindow().rootViewController;
    void (^go)(void)=^{
        NSURLComponents *c=[NSURLComponents componentsWithString:@"livecontainer://install"];
        c.queryItems=@[[NSURLQueryItem queryItemWithName:@"url" value:fileURL.absoluteString]];
        LCUC_LOG(@"hand to LC install: %@",fileURL.path);
        [UIApplication.sharedApplication openURL:c.URL options:@{} completionHandler:^(BOOL ok){
            if(!ok){
                LCUC_LOG(@"livecontainer://install openURL failed, fallback notification");
                [NSNotificationCenter.defaultCenter postNotificationName:@"InstallAppNotification" object:@{@"url":fileURL}];
            }
        }];
        // 安装完成后主动刷新：LC 弹覆盖/新建，用户确认后覆盖安装需数秒，
        // 延时多次用已安装实际版本校验缓存，已达新版立即清红点，不等下次检测。
        for(NSNumber *sec in @[@5,@15,@30,@60])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(sec.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                @try{RevalidateUpdatesAgainstInstalled(@"安装后",YES);} @catch(NSException *e){LCUC_LOG(@"post-install revalidate exception: %@",e);}
            });
        // 24 小时后清理插件下载件：LC 安装确认可能久置，15 分钟删会让确认后安装失败
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,24*3600*NSEC_PER_SEC),dispatch_get_main_queue(),^{
            if([NSFileManager.defaultManager fileExistsAtPath:fileURL.path])
                [NSFileManager.defaultManager removeItemAtURL:fileURL error:nil];
        });
    };
    if(root.presentedViewController)[root dismissViewControllerAnimated:YES completion:^{ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,400*NSEC_PER_MSEC),dispatch_get_main_queue(),go); }];
    else go();
}
static NSString *DownloadPathForUpdate(LCUCUpdate *up){
    NSString *docs=LCUCDocuments();
    NSString *inbox=[LCUCPluginRoot(docs) stringByAppendingPathComponent:@"downloads"];
    NSError *derr=nil;
    if(![NSFileManager.defaultManager createDirectoryAtPath:inbox withIntermediateDirectories:YES attributes:nil error:&derr])
        LCUC_LOG(@"create LCUCDownloads failed: %@",derr);
    // 目录建不出来就退回临时目录，保证下载落盘不丢
    BOOL isDir=NO;
    if(![NSFileManager.defaultManager fileExistsAtPath:inbox isDirectory:&isDir]||!isDir)
        inbox=NSTemporaryDirectory();
    // 清理 7 天前的插件下载残留
    for(NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:inbox error:nil]?:@[]){
        if(![f hasPrefix:@"LCUC-"])continue;
        NSString *fp=[inbox stringByAppendingPathComponent:f];
        NSDate *mod=[NSFileManager.defaultManager attributesOfItemAtPath:fp error:nil][NSFileModificationDate];
        if(mod&&[NSDate.date timeIntervalSinceDate:mod]>7*86400)[NSFileManager.defaultManager removeItemAtPath:fp error:nil];
    }
    NSString *ext=[NSURL URLWithString:up.downloadURL].path.pathExtension.lowercaseString;
    if(![ext isEqualToString:@"ipa"]&&![ext isEqualToString:@"tipa"])ext=@"ipa";
    NSCharacterSet *bad=[NSCharacterSet characterSetWithCharactersInString:@"/\\:"];
    NSString *safe=[[up.appName?:@"app" componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"-"];
    NSString *ver=[[up.latestVersion?:@"new" componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"-"];
    return [inbox stringByAppendingPathComponent:[NSString stringWithFormat:@"LCUC-%@-%@.%@",safe,ver,ext]];
}
@interface LCUCDownloadVC : UIViewController <NSURLSessionDownloadDelegate>
@property LCUCUpdate *update; @property NSInteger attempt;
@property UILabel *statusLabel; @property UIProgressView *progress;
@property NSURLSession *session; @property NSURLSessionDownloadTask *task; @property BOOL handled; @property BOOL cancelled;
@property BOOL noRetry;
@end
@implementation LCUCDownloadVC
- (void)viewDidLoad{
    [super viewDidLoad];
    self.view.backgroundColor=LCUCPageBackground();
    self.title=[NSString stringWithFormat:LCUC_L(@"更新 %@"),self.update.appName];
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LCUC_L(@"取消") style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.statusLabel=[UILabel new];
    self.statusLabel.numberOfLines=0; self.statusLabel.textAlignment=NSTextAlignmentCenter;
    self.statusLabel.font=LCUCFontBody();
    self.statusLabel.textColor=LCUCColorRowTitle();
    self.statusLabel.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:self.statusLabel];
    self.progress=[UIProgressView new];
    self.progress.progressViewStyle=UIProgressViewStyleDefault;
    self.progress.layer.cornerRadius=2; self.progress.clipsToBounds=YES;
    self.progress.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:self.progress];
    UILayoutGuide *g=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:32],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-32],
        [self.statusLabel.centerYAnchor constraintEqualToAnchor:g.centerYAnchor constant:-32],
        [self.progress.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:32],
        [self.progress.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-32],
        [self.progress.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:24],
        [self.progress.heightAnchor constraintEqualToConstant:4]]];
    [self start];
}
- (void)cancel{ self.cancelled=YES; self.handled=YES; [self.task cancel]; [self.session invalidateAndCancel]; [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)start{
    if(self.cancelled)return;
    self.handled=NO;
    self.attempt++;
    NSString *dl=self.update.downloadURL;
    if(!dl.length){[self fail:LCUC_L(@"下载地址为空")];return;}
    self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"正在下载 %@ %@%@…"),self.update.appName,self.update.latestVersion,
        self.attempt>1?[NSString stringWithFormat:LCUC_L(@"（第 %ld 次尝试）"),(long)self.attempt]:@""];
    self.progress.progress=0;
    // 本地 IPA：直接复制到下载目录交 LC
    if([dl hasPrefix:@"/"]||[dl hasPrefix:@"file://"]){
        NSString *src=[dl hasPrefix:@"file://"]?[NSURL URLWithString:dl].path:dl;
        NSString *dst=DownloadPathForUpdate(self.update);
        NSError *e=nil;
        if(src&&[src isEqualToString:dst]){ // 同路径不能先删（旧版先删 dst 再 copy，源文件被自己删掉）
            [self finishWithFile:[NSURL fileURLWithPath:dst]]; return;
        }
        self.statusLabel.text=LCUC_L(@"正在复制本地 IPA…");
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSError *ce=nil;
            NSString *tmpDst=[dst stringByAppendingFormat:@".part-%@",NSUUID.UUID.UUIDString];
            BOOL ok=src&&[NSFileManager.defaultManager copyItemAtPath:src toPath:tmpDst error:&ce];
            if(ok){
                if([NSFileManager.defaultManager fileExistsAtPath:dst])
                    ok=[NSFileManager.defaultManager replaceItemAtURL:[NSURL fileURLWithPath:dst]
                        withItemAtURL:[NSURL fileURLWithPath:tmpDst] backupItemName:nil
                        options:0 resultingItemURL:nil error:&ce];
                else ok=[NSFileManager.defaultManager moveItemAtPath:tmpDst toPath:dst error:&ce];
            }
            if(!ok)[NSFileManager.defaultManager removeItemAtPath:tmpDst error:nil];
            dispatch_async(dispatch_get_main_queue(),^{
                if(self.cancelled)return;
                if(ok)[self finishWithFile:[NSURL fileURLWithPath:dst]];
                else [self fail:ce.localizedDescription?:LCUC_L(@"本地文件复制失败")];
            });
        });
        return;
    }
    NSURL *url=[NSURL URLWithString:dl];
    if(!url||![@[@"http",@"https"] containsObject:url.scheme.lowercaseString?:@""]){[self fail:LCUC_L(@"下载地址无效")];return;}
    NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:url];
    [req setValue:@"LCUpdateChecker" forHTTPHeaderField:@"User-Agent"];
    self.session=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.defaultSessionConfiguration delegate:self delegateQueue:NSOperationQueue.mainQueue];
    self.task=[self.session downloadTaskWithRequest:req];
    [self.task resume];
}
- (void)URLSession:(NSURLSession*)s downloadTask:(NSURLSessionDownloadTask*)t didWriteData:(int64_t)w totalBytesWritten:(int64_t)total totalBytesExpectedToWrite:(int64_t)exp{
    if(exp>0){
        self.progress.progress=(float)total/exp;
        self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"正在下载 %@ %@\n%.1f / %.1f MB（%d%%）"),self.update.appName,self.update.latestVersion,
            total/1048576.0,exp/1048576.0,(int)(100.0*total/exp)];
    }else self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"正在下载 %@ %@\n已下载 %.1f MB"),self.update.appName,self.update.latestVersion,total/1048576.0];
}
- (void)URLSession:(NSURLSession*)s downloadTask:(NSURLSessionDownloadTask*)t didFinishDownloadingToURL:(NSURL*)loc{
    // tmp 文件在回调返回后即被系统删除：必须在回调内同步落盘，第一件事就 move，
    // 校验/报错都放到落盘之后，绝不能先做耗时或可能 return 的事。
    self.handled=YES;
    if(self.cancelled)return; // 已取消：tmp 随回调失效，不落盘不交 LC
    NSInteger code=[t.response isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)t.response).statusCode:0;
    NSString *dst=DownloadPathForUpdate(self.update); // 内部确保目录存在（建不出退临时目录）
    NSFileManager *fm=NSFileManager.defaultManager;
    [fm removeItemAtPath:dst error:nil]; // 目标已存在先删
    NSError *e=nil;
    BOOL ok=[fm moveItemAtPath:loc.path toPath:dst error:&e];
    if(!ok){ // move 失败 fallback copy（仍在回调内，tmp 还在）
        LCUC_LOG(@"move download failed (%@), fallback copy",e);
        [fm removeItemAtPath:dst error:nil];
        NSError *ce=nil;
        ok=[fm copyItemAtPath:loc.path toPath:dst error:&ce];
        if(!ok)e=ce;
    }
    if(!ok){
        LCUC_LOG(@"save download failed src=%@ dst=%@ err=%@",loc.path,dst,e);
        [self fail:[NSString stringWithFormat:LCUC_L(@"保存下载文件失败：%@"),e.localizedDescription?:LCUC_L(@"未知错误")]];
        return;
    }
    if(code>=400){
        [fm removeItemAtPath:dst error:nil];
        [self fail:[NSString stringWithFormat:LCUC_L(@"下载失败 HTTP %ld"),(long)code]];
        return;
    }
    // 校验 ZIP 头，防止下到网页/错误页（落盘后校验，失败删文件）
    NSFileHandle *fh=[NSFileHandle fileHandleForReadingAtPath:dst];
    NSData *head=[fh readDataOfLength:2]; [fh closeFile];
    unsigned long long size=[[fm attributesOfItemAtPath:dst error:nil][NSFileSize] unsignedLongLongValue];
    if(head.length<2||memcmp(head.bytes,"PK",2)!=0||size<10240){
        [fm removeItemAtPath:dst error:nil];
        [self fail:LCUC_L(@"下载内容不是有效的 IPA（可能源已失效）")];
        return;
    }
    LCUC_LOG(@"download saved %@ (%llu bytes)",dst,size);
    [self finishWithFile:[NSURL fileURLWithPath:dst]];
}
- (void)URLSession:(NSURLSession*)s task:(NSURLSessionTask*)t didCompleteWithError:(NSError*)err{
    if(self.handled)return; // didFinish 已处理（成功/失败/重试），防重复 fail 叠加重试
    if(err&&err.code!=NSURLErrorCancelled){self.handled=YES;[self fail:err.localizedDescription];}
}
- (void)finishWithFile:(NSURL*)fileURL{
    if(self.cancelled)return; // 取消后绝不交 LC
    // 交 LC 前解包 Info.plist 校验 bundleId：源/GitHub 资产错包不安装
    NSDictionary *info=IPAInfo(fileURL.path);
    NSString *ipaBid=SafeString(info[@"CFBundleIdentifier"]);
    if(!ipaBid.length||!BidMatches(ipaBid,self.update.bundleId)){
        LCUC_LOG(@"ipa bundleId mismatch: got %@ want %@",ipaBid?:@"(解析失败)",self.update.bundleId);
        [NSFileManager.defaultManager removeItemAtURL:fileURL error:nil];
        self.noRetry=YES;
        [self fail:[NSString stringWithFormat:LCUC_L(@"下载的 IPA 与 %@ 不匹配（包内 %@），已取消安装"),
            self.update.appName,ipaBid?:LCUC_L(@"无法解析")]];
        return;
    }
    self.statusLabel.text=LCUC_L(@"下载完成，正在交给 LiveContainer 安装…");
    self.progress.progress=1;
    [self.session finishTasksAndInvalidate];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(!self.cancelled)HandToLCInstall(fileURL); });
}
- (void)fail:(NSString*)msg{
    [self.session invalidateAndCancel];
    if(self.cancelled)return;
    if(!self.noRetry&&self.attempt<3){ // 自动重试 2 次（错包等确定性失败不重试）
        self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"%@\n正在自动重试…"),msg];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ if(!self.cancelled)[self start]; });
        return;
    }
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"下载失败") message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"重试") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ self.attempt=0; [self start]; }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:^(UIAlertAction *a){
        [self dismissViewControllerAnimated:YES completion:nil]; }]];
    [self presentViewController:ac animated:YES completion:nil];
}
@end
static void StartUpdateDownload(LCUCUpdate *up){
    NSString *ext=[NSURL URLWithString:up.downloadURL].path.pathExtension.lowercaseString;
    if(up.downloadURL.length&&ext.length&&![@[@"ipa",@"tipa"] containsObject:ext]
       &&![up.downloadURL hasPrefix:@"/"]&&![up.downloadURL hasPrefix:@"file://"]){
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:up.appName
            message:[NSString stringWithFormat:LCUC_L(@"这个更新的资产是 .%@ 压缩包/插件包，不是 IPA，LC 不能直接安装，请手动处理。"),ext]
            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
        LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil];
        return;
    }
    if(!up.downloadURL.length){
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:up.appName
            message:LCUC_L(@"这个更新没有直接下载地址（源未提供 downloadURL / Release 无 IPA 资产），无法直接下载安装。")
            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
        LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil];
        return;
    }
    LCUCDownloadVC *vc=[LCUCDownloadVC new]; vc.update=up;
    UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:vc];
    LCUCApplyAppearance(nav);
    nav.modalPresentationStyle=UIModalPresentationPageSheet;
    [TopVC() presentViewController:nav animated:YES completion:nil];
}
@interface LCUCDetailVC : UIViewController
@property LCUCUpdate *update;
@end
@implementation LCUCDetailVC
- (void)viewDidLoad{
    [super viewDidLoad];
    self.title=self.update.appName;
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LCUC_L(@"关闭") style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LCUC_L(@"更新") style:UIBarButtonItemStyleDone target:self action:@selector(doUpdate)];
    self.view.backgroundColor=LCUCGroupedBackground();
    UIView *card=[UIView new];
    card.backgroundColor=LCUCCardBackground();
    card.layer.cornerRadius=12; card.layer.cornerCurve=kCACornerCurveContinuous;
    card.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:card];
    UILabel *ver=[UILabel new]; ver.translatesAutoresizingMaskIntoConstraints=NO;
    ver.font=LCUCFontPreviewName();
    ver.text=[NSString stringWithFormat:@"%@  →  %@",LiveLocalVersion(self.update),self.update.latestVersion];
    UILabel *src=[UILabel new]; src.translatesAutoresizingMaskIntoConstraints=NO;
    src.font=LCUCFontRowDetail(); src.textColor=LCUCColorRowDetail();
    src.text=[NSString stringWithFormat:LCUC_L(@"来源：%@"),self.update.sourceName?:@""];
    [card addSubview:ver]; [card addSubview:src];
    UITextView *tv=[UITextView new];
    tv.translatesAutoresizingMaskIntoConstraints=NO;
    tv.editable=NO; tv.font=LCUCFontBody();
    tv.textColor=LCUCColorRowTitle(); tv.backgroundColor=UIColor.clearColor;
    tv.textContainerInset=UIEdgeInsetsMake(4,0,24,0);
    tv.text=self.update.notes.length?self.update.notes:LCUC_L(@"（源 / Release 未提供更新说明）");
    [self.view addSubview:tv];
    UILayoutGuide *g=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [card.topAnchor constraintEqualToAnchor:g.topAnchor constant:16],
        [ver.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [ver.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [ver.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [src.leadingAnchor constraintEqualToAnchor:ver.leadingAnchor],
        [src.trailingAnchor constraintEqualToAnchor:ver.trailingAnchor],
        [src.topAnchor constraintEqualToAnchor:ver.bottomAnchor constant:4],
        [src.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
        [tv.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:20],
        [tv.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-20],
        [tv.topAnchor constraintEqualToAnchor:card.bottomAnchor constant:16],
        [tv.bottomAnchor constraintEqualToAnchor:g.bottomAnchor]]];
}
- (void)close{ [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)doUpdate{ [self dismissViewControllerAnimated:YES completion:^{ StartUpdateDownload(self.update); }]; }
@end
static void ShowUpdateDetail(LCUCUpdate *up){
    LCUCDetailVC *vc=[LCUCDetailVC new]; vc.update=up;
    UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:vc];
    LCUCApplyAppearance(nav);
    nav.modalPresentationStyle=UIModalPresentationPageSheet;
    [TopVC() presentViewController:nav animated:YES completion:nil];
}

// ---------- 红点 ----------
static const void *kBadgeKey=&kBadgeKey, *kBadgeBidKey=&kBadgeBidKey, *kSliderRowKey=&kSliderRowKey;
@interface LCUCBadgeHandler : NSObject
+ (instancetype)shared;
- (void)showMenuForBid:(NSString*)bid;
@end
@implementation LCUCBadgeHandler
+ (instancetype)shared{static id s;static dispatch_once_t t;dispatch_once(&t,^{s=[self new];});return s;}
- (void)showMenuForBid:(NSString*)bid{
    if(!bid)return;
    LCUCUpdate *up=gUpdates[bid]; if(!up)return;
    NSString *warn=(VersionJumpSuspicious(up.localVersion,up.latestVersion)&&!up.crossValidated)?LCUC_L(@"\n⚠️ 版本跨度异常，可能误匹配，请核对来源"):(up.crossValidated?LCUC_L(@"\n源与 GitHub 版本一致，已交叉验证"):@"");
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:up.appName
        message:[NSString stringWithFormat:LCUC_L(@"%@ → %@\n来源：%@%@"),LiveLocalVersion(up),up.latestVersion,up.sourceName?:@"",warn]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"更新") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        StartUpdateDownload(up); // 插件内下载 -> 交 LC 安装（覆盖/新建由 LC 弹），不跳 Web
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"查看更新详情") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        ShowUpdateDetail(up); // 插件内展示 Release notes / 源说明，不跳浏览器
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"忽略此版本") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        NSMutableDictionary *ig=[SafeDict([UD() objectForKey:kIgnored]) mutableCopy];
        ig[bid]=up.latestVersion; [UD() setObject:ig forKey:kIgnored]; [UD() synchronize];
        [gUpdates removeObjectForKey:bid]; SaveCache(gUpdates);
        SyncAppBadge();
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil];
}
- (void)badgeTapped:(UITapGestureRecognizer*)gr{
    [self showMenuForBid:objc_getAssociatedObject(gr.view,kBadgeBidKey)];
}
@end

static NSHashTable *gBanners;
static NSMutableSet *gBadgeDiagSeen;
static void BadgeDiag(NSString *key,NSString *fmt,...){
    if(!gBadgeDiagSeen)gBadgeDiagSeen=[NSMutableSet set];
    if([gBadgeDiagSeen containsObject:key])return;
    [gBadgeDiagSeen addObject:key];
    va_list ap;va_start(ap,fmt);NSString *line=[[NSString alloc] initWithFormat:fmt arguments:ap];va_end(ap);
    LCUC_LOG(@"badge %@",line);
}
static void AttachBadge(UIView *host,CGRect iconFrame,NSString *bid){
    UIView *badge=objc_getAssociatedObject(host,kBadgeKey);
    LCUCUpdate *up=bid?gUpdates[bid]:nil;
    if(!up){badge.hidden=YES;return;}
    BOOL pill=BadgeStyle()==1;
    // iOS 更新角标：红色圆，约图标 1/3 大（图标~72pt -> 角标~24pt），白边，白色感叹号
    CGFloat d=pill?26:MIN(28,MAX(22,iconFrame.size.width*0.34));
    CGFloat bw=pill?60:d+12, bh=pill?26:d+12; // 容器比角标大一圈，点按热区够大
    if(!badge||badge.tag!=(pill?2:1)||fabs(badge.bounds.size.width-bw)>1||fabs(badge.bounds.size.height-bh)>1){
        [badge removeFromSuperview];
        badge=[[UIView alloc] initWithFrame:CGRectMake(0,0,bw,bh)];
        badge.tag=pill?2:1;
        if(pill){
            UILabel *lab=[[UILabel alloc] initWithFrame:CGRectMake(0,0,bw,bh)];
            lab.tag=99; lab.font=LCUCFontBadge(); lab.textColor=UIColor.whiteColor;
            lab.textAlignment=NSTextAlignmentCenter; lab.backgroundColor=UIColor.systemRedColor;
            lab.layer.cornerRadius=bh/2; lab.clipsToBounds=YES;
            lab.layer.borderWidth=2; lab.layer.borderColor=UIColor.whiteColor.CGColor;
            badge.layer.shadowColor=UIColor.blackColor.CGColor; badge.layer.shadowOpacity=0.25;
            badge.layer.shadowRadius=2; badge.layer.shadowOffset=CGSizeMake(0,1);
            badge.layer.shadowPath=[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0,0,bw,bh) cornerRadius:bh/2].CGPath;
            [badge addSubview:lab];
        }else{
            UILabel *dot=[[UILabel alloc] initWithFrame:CGRectMake(6,6,d,d)];
            dot.tag=99; dot.text=@"!"; dot.font=[UIFont boldSystemFontOfSize:d*0.62];
            dot.textColor=UIColor.whiteColor; dot.textAlignment=NSTextAlignmentCenter;
            dot.backgroundColor=UIColor.systemRedColor; dot.layer.cornerRadius=d/2; dot.clipsToBounds=YES;
            dot.layer.borderWidth=2.5; dot.layer.borderColor=UIColor.whiteColor.CGColor;
            badge.layer.shadowColor=UIColor.blackColor.CGColor; badge.layer.shadowOpacity=0.3;
            badge.layer.shadowRadius=2.5; badge.layer.shadowOffset=CGSizeMake(0,1);
            badge.layer.shadowPath=[UIBezierPath bezierPathWithOvalInRect:CGRectMake(6,6,d,d)].CGPath;
            [badge addSubview:dot];
        }
        [badge addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:LCUCBadgeHandler.shared action:@selector(badgeTapped:)]];
        objc_setAssociatedObject(host,kBadgeKey,badge,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [host addSubview:badge];
    }
    if(badge.superview!=host)[host addSubview:badge]; // SwiftUI 重渲染可能摘掉标记，扫描时重新挂回
    if(pill){ // latestVersion 可能已带 v 前缀（v1.3.4），别再拼成 vv1.3.4
        NSString *lv=[up.latestVersion?:@"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        while([lv hasPrefix:@"v"]||[lv hasPrefix:@"V"])lv=[lv substringFromIndex:1];
        ((UILabel*)[badge viewWithTag:99]).text=[@"v" stringByAppendingString:lv];
    }
    objc_setAssociatedObject(badge,kBadgeBidKey,bid,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // 角标位置（iOS 式）：容器 bw=d+12、红圆在容器内 (6,6,d,d)，
    // 容器 frame 原点 = 图标右上角 - (bw,bh)/2，故红圆中心恰压图标右上角点。
    // pill 右上角对齐略探出。
    if(pill)badge.frame=CGRectMake(CGRectGetMaxX(iconFrame)-bw+8,CGRectGetMinY(iconFrame)-8,bw,bh);
    else badge.frame=CGRectMake(CGRectGetMaxX(iconFrame)-bw/2,CGRectGetMinY(iconFrame)-bh/2,bw,bh);
    // 角标钳在卡片 bounds 内（探出图标、但不探出卡片），这样无需关宿主裁切也不会被裁。
    // 旧版 host.clipsToBounds=NO 会关掉 LC 卡片的圆角裁切（masksToBounds），
    // 卡片背景随即变直角灰底——严禁再改宿主 clipsToBounds/cornerRadius/mask。
    if(host.bounds.size.width>bw+4&&host.bounds.size.height>bh+4){
        CGRect bf=badge.frame;
        bf.origin.x=MIN(MAX(bf.origin.x,2),host.bounds.size.width-bw-2);
        bf.origin.y=MIN(MAX(bf.origin.y,2),host.bounds.size.height-bh-2);
        badge.frame=bf;
    }
    badge.hidden=NO; badge.layer.zPosition=9999; badge.userInteractionEnabled=YES;
    badge.isAccessibilityElement=YES;
    badge.accessibilityTraits=UIAccessibilityTraitButton;
    badge.accessibilityLabel=[NSString stringWithFormat:LCUC_L(@"%@ 有更新 %@，点按查看"),up.appName?:@"",up.latestVersion?:@""];
    // 主动修复已被旧版关掉裁切的圆角卡片：宿主带 cornerRadius 时恢复圆角裁切；
    // cornerRadius=0 的宿主（背景由子层绘制）不碰，避免误改 LC 原有布局。
    if(host.layer.cornerRadius>0||host.layer.mask)host.clipsToBounds=YES;
    [host bringSubviewToFront:badge];
    BadgeDiag([bid stringByAppendingString:@"-shown"],
        LCUC_L(@"%@ 已挂载 frame=%@ icon=%@ host=%@ clips=%d"),bid,NSStringFromCGRect(badge.frame),NSStringFromCGRect(iconFrame),NSStringFromClass(host.class),host.clipsToBounds);
}

// 从 banner view 里找图标 + bundleId（KVC 兜底，不依赖 Swift 方法签名）
static void RefreshBannerImpl(UIView *banner){
    if(!gBanners)gBanners=[NSHashTable weakObjectsHashTable];
    [gBanners addObject:banner];
    NSString *bid=nil;
    NSMutableArray<NSString*> *texts=[NSMutableArray array];
    __block UIImageView *icon=nil; __block CGFloat bestArea=0;
    // 迭代遍历（旧版自递归 block 未声明 __block，block 内捕获未初始化副本，
    // 调用 walk(sub) 即跳空指针 -> 首进必闪退。禁止再用递归 block。）
    NSMutableArray<UIView*> *stack=[NSMutableArray arrayWithObject:banner];
    while(stack.count){
        UIView *v=stack.lastObject; [stack removeLastObject];
        for(UIView *sub in v.subviews){
            if([sub isKindOfClass:UILabel.class]&&[(UILabel*)sub text].length)[texts addObject:[(UILabel*)sub text]];
            if([sub isKindOfClass:UIImageView.class]){
                CGRect f=[banner convertRect:sub.bounds fromView:sub];
                CGFloat w=f.size.width,h=f.size.height;
                if(w>=40&&w<=96&&h>=40&&h<=96&&fabs(w-h)<8&&f.origin.x<banner.bounds.size.width*0.4&&w*h>bestArea){
                    bestArea=w*h; icon=(UIImageView*)sub;
                }
            }
            if(sub.subviews.count)[stack addObject:sub];
        }
    }
    for(NSString *t in texts){
        NSRange r=[t rangeOfString:@" - " options:NSBackwardsSearch];
        if(r.location!=NSNotFound){
            NSString *cand=[[t substringFromIndex:r.location+3] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if([cand containsString:@"."]&&![cand containsString:@" "]){bid=cand;break;}
        }
    }
    NSString *key=bid;
    if(bid&&!gUpdates[bid]){
        // label 可能是 patch 后 cfBundleId；用已安装映射/前缀互含找回原始 bid
        for(NSString *k in gUpdates)
            if(BidMatches(bid,k)){key=k;break;}
    }
    BadgeDiag([NSString stringWithFormat:@"banner-%@-%@",bid?:@"nil",key?:@"nil"],
        LCUC_L(@"banner=%@ frame=%@ texts=%@ 解析bid=%@ 匹配key=%@ 有更新=%d icon=%@"),
        NSStringFromClass(banner.class),NSStringFromCGRect(banner.frame),texts,bid?:LCUC_L(@"(无)"),key?:LCUC_L(@"(无)"),
        key&&gUpdates[key]!=nil,icon?NSStringFromCGRect([banner convertRect:icon.bounds fromView:icon]):LCUC_L(@"(未找到)"));
    // banner 标签版本已达最新版（覆盖安装后）：清缓存并藏角标，不再挂标记
    if(key&&gUpdates[key]){
        for(NSString *t in texts){
            NSRange dr=[t rangeOfString:@" - " options:NSBackwardsSearch];
            if(dr.location==NSNotFound)continue;
            NSString *labelVer=[[t substringToIndex:dr.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            LCUCUpdate *up=gUpdates[key];
            if(labelVer.length&&up&&CompareVersions(labelVer,up.latestVersion)!=NSOrderedAscending){
                LCUC_LOG(@"banner revalidate: %@ 列表版本 %@ >= 最新 %@，清除更新提示",up.appName,labelVer,up.latestVersion);
                [gUpdates removeObjectForKey:key]; SaveCache(gUpdates);
                SyncAppBadge();
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
                key=nil;
            }else if(labelVer.length&&up)up.localVersion=labelVer;
            break;
        }
    }
    if(icon)AttachBadge(banner,[banner convertRect:icon.bounds fromView:icon],key);
    else if(key&&gUpdates[key])AttachBadge(banner,CGRectMake(16,16,72,72),key);
    else { UIView *bd=objc_getAssociatedObject(banner,kBadgeKey); if(bd)bd.hidden=YES; }
}
static BOOL gRefreshingBanner=NO;
static const void *kBannerRefreshAtKey=&kBannerRefreshAtKey;
static void RefreshBanner(UIView *banner){
    if(gSafeMode||!banner||gRefreshingBanner)return;
    // 同一 banner 1 秒内只刷一次：LC 列表首帧 layout 风暴时每个 banner 都遍历子树是首载大头
    NSDate *lastAt=objc_getAssociatedObject(banner,kBannerRefreshAtKey);
    if(lastAt&&[NSDate.date timeIntervalSinceDate:lastAt]<1.0){
        // 节流窗内不丢弃：延迟补刷一次，防缓存加载完成那次刷新被吞红点迟到
        if(!objc_getAssociatedObject(banner,@selector(RefreshBanner))){
            objc_setAssociatedObject(banner,@selector(RefreshBanner),@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            __weak UIView *weakBanner=banner;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.05*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                if(weakBanner)objc_setAssociatedObject(weakBanner,@selector(RefreshBanner),nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                RefreshBanner(weakBanner);});
        }
        return;
    }
    objc_setAssociatedObject(banner,kBannerRefreshAtKey,NSDate.date,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    gRefreshingBanner=YES;
    @try{RefreshBannerImpl(banner);} @catch(NSException *e){LCUC_LOG(@"RefreshBanner exception: %@",e);}
    gRefreshingBanner=NO;
}
static void RefreshAllBanners(void){
    for(UIView *b in [gBanners allObjects])RefreshBanner(b);
    BadgeDiag(@"refresh-all",LCUC_L(@"已刷新 %lu 个 banner，更新表 %lu 个"),(unsigned long)gBanners.count,(unsigned long)gUpdates.count);
}

// 扫描窗口 view 树挂标记：不依赖 banner 类名/hook 是否生效。
// 找「版本 - bundleId」标签 -> 向上找卡片祖先（宽>=窗口70%、高60-160）-> 卡内找图标 -> AttachBadge。
static BOOL gScanning=NO;
static NSString *BidFromLabelText(NSString *t){
    NSRange r=[t rangeOfString:@" - " options:NSBackwardsSearch];
    if(r.location==NSNotFound)return nil;
    NSString *cand=[[t substringFromIndex:r.location+3] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return ([cand containsString:@"."]&&![cand containsString:@" "]&&cand.length>3)?cand:nil;
}
static void ScanForBadges(void){
    if(gSafeMode||gScanning)return;
    // 不做文件系统全量校验：覆盖安装靠下方标签自带版本即时清红点，
    // 全量扫描只在安装后触发，避免每次进列表都扫一遍已安装 App。
    if(!gUpdates.count)return;
    UIWindow *w=KeyWindow(); if(!w)return;
    if(KeyWindow().rootViewController.presentedViewController)return; // 弹窗/设置/详情在前台时不扫后台列表，省电防误挂
    gScanning=YES;
    @try{
        NSMutableArray<UIView*> *stack=[NSMutableArray arrayWithObject:w];
        NSMutableSet<NSString*> *seenBid=[NSMutableSet set];
        NSInteger labels=0,attached=0;
        while(stack.count){
            UIView *v=stack.lastObject; [stack removeLastObject];
            for(UIView *sub in v.subviews)if(sub.subviews.count||[sub isKindOfClass:UILabel.class])[stack addObject:sub];
            if(![v isKindOfClass:UILabel.class])continue;
            NSString *bid=BidFromLabelText([(UILabel*)v text]?:@"");
            if(!bid||[seenBid containsObject:bid])continue;
            labels++;
            NSString *key=gUpdates[bid]?bid:nil;
            if(!key)for(NSString *k in gUpdates)
                if(BidMatches(bid,k)){key=k;break;}
            if(!key)continue;
            [seenBid addObject:bid];
            // 标签自带实际版本「1.3.4 - com.sngx.getipa」：已达最新版即时清缓存+藏角标
            {
                NSString *lt=[(UILabel*)v text]?:@"";
                NSRange dr=[lt rangeOfString:@" - " options:NSBackwardsSearch];
                NSString *labelVer=dr.location!=NSNotFound?[[lt substringToIndex:dr.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]:nil;
                LCUCUpdate *up=gUpdates[key];
                if(labelVer.length&&up&&CompareVersions(labelVer,up.latestVersion)!=NSOrderedAscending){
                    LCUC_LOG(@"scan revalidate: %@ 列表版本 %@ >= 最新 %@，清除更新提示",up.appName,labelVer,up.latestVersion);
                    [gUpdates removeObjectForKey:key]; SaveCache(gUpdates);
                    SyncAppBadge();
                    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
                    UIView *anc=v.superview; NSInteger d2=0;
                    while(anc&&d2<10){ UIView *bd=objc_getAssociatedObject(anc,kBadgeKey); if(bd)bd.hidden=YES; anc=anc.superview; d2++; }
                    continue;
                }
                if(labelVer.length&&up)up.localVersion=labelVer;
            }
            // 向上找卡片祖先
            UIView *card=v.superview; NSInteger depth=0;
            while(card&&depth<10){
                if(card.bounds.size.width>=w.bounds.size.width*0.7 &&
                   card.bounds.size.height>=60&&card.bounds.size.height<=170)break;
                card=card.superview; depth++;
            }
            if(!card)card=v.superview;
            if(!card)continue;
            // 卡内找图标（迭代）
            UIImageView *icon=nil; CGFloat best=0;
            NSMutableArray<UIView*> *st=[NSMutableArray arrayWithObject:card];
            while(st.count){
                UIView *x=st.lastObject;[st removeLastObject];
                for(UIView *sub in x.subviews){
                    if([sub isKindOfClass:UIImageView.class]){
                        CGRect f=[card convertRect:sub.bounds fromView:sub];
                        if(f.size.width>=40&&f.size.width<=96&&fabs(f.size.width-f.size.height)<8&&
                           f.origin.x<card.bounds.size.width*0.4&&f.size.width*f.size.height>best){
                            best=f.size.width*f.size.height;icon=(UIImageView*)sub;}
                    }
                    if(sub.subviews.count)[st addObject:sub];
                }
            }
            AttachBadge(card,icon?[card convertRect:icon.bounds fromView:icon]:CGRectMake(16,16,72,72),key);
            attached++;
            if(attached>=(NSInteger)gUpdates.count)break; // 全部挂完提前结束，不再遍历剩余窗口树
            BadgeDiag([key stringByAppendingString:@"-scan"],
                @"scan %@ label=%@ card=%@ %@ icon=%@",key,[(UILabel*)v text],
                NSStringFromClass(card.class),NSStringFromCGRect(card.frame),
                icon?NSStringFromCGRect([card convertRect:icon.bounds fromView:icon]):LCUC_L(@"(默认位)"));
        }
        BadgeDiag(@"scan-summary",@"scan labels=%ld attached=%ld updates=%lu",
            (long)labels,(long)attached,(unsigned long)gUpdates.count);
    }@catch(NSException *e){LCUC_LOG(@"ScanForBadges exception: %@",e);}
    gScanning=NO;
}
static void Swizzle(Class cls,SEL sel,IMP newImp,IMP *orig){
    @try{
        Method m=class_getInstanceMethod(cls,sel);
        if(!cls||!m){LCUC_LOG(@"hook miss %@ %@",NSStringFromClass(cls),NSStringFromSelector(sel));return;}
        // 关键修复：方法若是父类继承的，method_setImplementation 会改掉父类（UIView/UIResponder）
        // 全局实现，导致所有 view 的 layoutSubviews 都进插件 -> 递归/闪退。
        // 继承方法改用 class_addMethod 只给目标类加覆盖，orig 指向父类实现。
        unsigned int cnt=0; Method *list=class_copyMethodList(cls,&cnt); BOOL direct=NO;
        for(unsigned int i=0;i<cnt;i++) if(method_getName(list[i])==sel){direct=YES;break;}
        if(list)free(list);
        if(direct){
            *orig=method_setImplementation(m,newImp);
        }else{
            *orig=method_getImplementation(m);
            if(!class_addMethod(cls,sel,newImp,method_getTypeEncoding(m))){
                LCUC_LOG(@"hook addMethod failed %@ %@",NSStringFromClass(cls),NSStringFromSelector(sel));
                *orig=NULL; return;
            }
        }
        LCUC_LOG(@"hooked %@ %@ direct=%d",NSStringFromClass(cls),NSStringFromSelector(sel),direct);
    }@catch(NSException *e){LCUC_LOG(@"Swizzle exception %@ %@: %@",NSStringFromClass(cls),NSStringFromSelector(sel),e);}
}
static IMP origBannerLayout, origBannerMove;
static const void *kBannerPendingKey=&kBannerPendingKey;
static void BannerLayout(id self,SEL _cmd){
    if(origBannerLayout)((void(*)(id,SEL))origBannerLayout)(self,_cmd);
    // 合并派发：layout 每帧都来，旧版每帧 dispatch+遍历子树，滚动/启动主队列被淹
    if(!gUpdates.count&&!objc_getAssociatedObject(self,kBadgeKey))return;
    if(objc_getAssociatedObject(self,kBannerPendingKey))return;
    objc_setAssociatedObject(self,kBannerPendingKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *v=(UIView*)self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(v)objc_setAssociatedObject(v,kBannerPendingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        RefreshBanner(v);});
}
static void BannerMove(id self,SEL _cmd){
    if(origBannerMove)((void(*)(id,SEL))origBannerMove)(self,_cmd);
    dispatch_async(dispatch_get_main_queue(),^{RefreshBanner((UIView*)self);});
}


static NSArray<LCUCUpdate*> *SortedUpdates(void){
    return [gUpdates.allValues sortedArrayUsingComparator:^NSComparisonResult(LCUCUpdate *a,LCUCUpdate *b){
        return [SafeStringOr(a.appName,@"") compare:SafeStringOr(b.appName,@"")];}];
}
// ---------- GitHub 绑定页（逐个确认，禁止自动/全部绑定） ----------
@interface LCUCBindingVC : UITableViewController
@property NSArray *snapBindingKeys,*snapCandidateKeys;
@end
@implementation LCUCBindingVC
- (instancetype)init{ return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad{ [super viewDidLoad]; self.title=LCUC_L(@"GitHub 绑定");
    LCUCStyleTable(self.tableView); self.tableView.rowHeight=LCUCRowHeightSubtitle; }
- (void)refreshSnapshots{ // count/cell/select 共用同一快照，数据变化不越界
    self.snapBindingKeys=self.bindingKeys; self.snapCandidateKeys=self.candidateKeys;
}
- (void)viewWillAppear:(BOOL)animated{ [super viewWillAppear:animated];
    [self refreshSnapshots]; [self.tableView reloadData]; }
- (void)reloadBinding{ [self refreshSnapshots]; [self.tableView reloadData]; }
- (CGFloat)tableView:(UITableView*)t heightForFooterInSection:(NSInteger)s{ return 2; }
- (UIView*)tableView:(UITableView*)t viewForFooterInSection:(NSInteger)s{ return [UIView new]; }
- (NSDictionary*)bindings{ return SafeDict([UD() objectForKey:kBindings]); }
- (NSDictionary*)candidates{ return SafeDict([UD() objectForKey:kCandidates]); }
- (NSArray*)bindingKeys{ return [self.bindings.allKeys sortedArrayUsingSelector:@selector(compare:)]; }
- (NSArray*)candidateKeys{ return [self.candidates.allKeys sortedArrayUsingSelector:@selector(compare:)]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView*)t{ return 3; }
- (NSInteger)tableView:(UITableView*)t numberOfRowsInSection:(NSInteger)s{
    if(s==0)return MAX((NSInteger)self.snapBindingKeys.count,1);
    if(s==1)return MAX((NSInteger)self.snapCandidateKeys.count,1);
    return 4;
}
- (UIView*)tableView:(UITableView*)t viewForHeaderInSection:(NSInteger)s{
    NSArray *titles=@[LCUC_L(@"已绑定"),LCUC_L(@"待确认候选"),LCUC_L(@"操作")];
    NSArray *descs=@[LCUC_L(@"已确认的 GitHub 仓库"),LCUC_L(@"名称与资产严格筛选后待你确认"),LCUC_L(@"绑定管理")];
    s=MAX(0,MIN(2,s));
    return LCUCSectionHeader(titles[s],descs[s],s==0);
}
- (CGFloat)tableView:(UITableView*)t heightForHeaderInSection:(NSInteger)s{
    return LCUCSectionHeaderHeight(s==0);
}
- (UITableViewCell*)tableView:(UITableView*)t cellForRowAtIndexPath:(NSIndexPath*)ip{
    UITableViewCell *c=[t dequeueReusableCellWithIdentifier:@"b"]?:[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"b"];
    c.accessoryType=UITableViewCellAccessoryNone; c.detailTextLabel.text=nil;
    c.backgroundColor=LCUCCardBackground();
    c.selectionStyle=UITableViewCellSelectionStyleDefault;
    c.textLabel.textAlignment=NSTextAlignmentLeft;
    c.detailTextLabel.textAlignment=NSTextAlignmentLeft; // 复用重置对齐，空状态居中不串行
    c.textLabel.textColor=LCUCColorRowTitle(); c.textLabel.font=LCUCFontRowTitle();
    c.detailTextLabel.font=LCUCFontRowDetail(); c.detailTextLabel.textColor=LCUCColorRowDetail();
    if(ip.section==0){
        if(!self.snapBindingKeys.count||ip.row>=(NSInteger)self.snapBindingKeys.count){c.textLabel.text=LCUC_L(@"暂无绑定");c.textLabel.textColor=LCUCColorRowDetail();
            c.textLabel.textAlignment=NSTextAlignmentCenter;c.selectionStyle=UITableViewCellSelectionStyleNone;}
        else{NSString *bid=self.snapBindingKeys[ip.row];
            c.textLabel.text=SafeString(self.bindings[bid]); c.detailTextLabel.text=bid;
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;}
    }else if(ip.section==1){
        if(!self.snapCandidateKeys.count||ip.row>=(NSInteger)self.snapCandidateKeys.count){c.textLabel.text=LCUC_L(@"暂无候选");c.textLabel.textColor=LCUCColorRowDetail();
            c.textLabel.textAlignment=NSTextAlignmentCenter;c.selectionStyle=UITableViewCellSelectionStyleNone;
            c.detailTextLabel.text=LCUC_L(@"切全网 GitHub 点立即检测后出现");c.detailTextLabel.textAlignment=NSTextAlignmentCenter;}
        else{NSString *bid=self.snapCandidateKeys[ip.row]; NSDictionary *cand=SafeDict(self.candidates[bid]);
            NSArray *items=[cand[@"items"] isKindOfClass:NSArray.class]?cand[@"items"]:@[];
            c.textLabel.text=SafeString(cand[@"appName"])?:bid;
            c.detailTextLabel.text=items.count?[NSString stringWithFormat:LCUC_L(@"%lu 个合格候选（带可安装资产）"),(unsigned long)items.count]:LCUC_L(@"无合格候选，可手动绑定");
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;}
    }else{
        c.textLabel.text=@[LCUC_L(@"全部绑定最佳候选"),LCUC_L(@"手动绑定"),LCUC_L(@"清除全部绑定并重新匹配"),LCUC_L(@"清除候选缓存")][MAX(0,MIN(3,ip.row))];
        c.textLabel.textColor=ip.row==2?UIColor.systemRedColor:self.view.tintColor;
    }
    return c;
}
- (void)confirmRepo:(NSString*)repo bid:(NSString*)bid appName:(NSString*)appName{
    NSMutableDictionary *b=[self.bindings mutableCopy]; b[bid]=repo;
    [UD() setObject:b forKey:kBindings];
    NSMutableDictionary *cd=[self.candidates mutableCopy]; [cd removeObjectForKey:bid];
    [UD() setObject:cd forKey:kCandidates];
    NSMutableDictionary *rej=[SafeDict([UD() objectForKey:kHintRejected]) mutableCopy];
    [rej removeObjectForKey:bid]; [UD() setObject:rej forKey:kHintRejected];
    [UD() synchronize];
    [self reloadBinding];
    gForceGitHubOnce=YES; gForceGitHubOnce=YES; CheckUpdates(YES,@"手动",nil);
}
- (void)tableView:(UITableView*)t didSelectRowAtIndexPath:(NSIndexPath*)ip{
    [t deselectRowAtIndexPath:ip animated:YES];
    if(ip.section==0&&ip.row<(NSInteger)self.snapBindingKeys.count){
        NSString *bid=self.snapBindingKeys[ip.row];
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:SafeString(self.bindings[bid])
            message:bid preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"解除绑定") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
            NSMutableDictionary *b=[self.bindings mutableCopy];
            NSString *oldRepo=SafeString(b[bid]); [b removeObjectForKey:bid];
            [UD() setObject:b forKey:kBindings];
            if(oldRepo.length){ // 记住解除的仓库，包内 hint/高置信不再自动绑回
                NSMutableDictionary *rej=[SafeDict([UD() objectForKey:kHintRejected]) mutableCopy];
                rej[bid]=oldRepo; [UD() setObject:rej forKey:kHintRejected];
            }
            [UD() synchronize]; [self reloadBinding];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"打开 GitHub") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:[@"https://github.com/" stringByAppendingString:SafeStringOr(self.bindings[bid],@"")]] options:@{} completionHandler:nil];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }else if(ip.section==1&&ip.row<(NSInteger)self.snapCandidateKeys.count){
        NSString *bid=self.snapCandidateKeys[ip.row]; NSDictionary *cand=SafeDict(self.candidates[bid]);
        NSArray *items=[cand[@"items"] isKindOfClass:NSArray.class]?cand[@"items"]:@[];
        NSMutableString *msg=[NSMutableString stringWithFormat:LCUC_L(@"本地版本 %@\n只列出 Release 带可安装资产（IPA/TIPA/ZIP/DEB）的 iOS 仓库，请核对描述再绑定。\n"),SafeString(cand[@"localVersion"])?:@"?"];
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:SafeString(cand[@"appName"])?:bid message:msg preferredStyle:UIAlertControllerStyleAlert];
        for(NSDictionary *it in items){
            NSString *warn=(VersionJumpSuspicious(SafeString(cand[@"localVersion"]),SafeString(it[@"latestTag"]))&&CompareVersions(gSourceLatest[bid]?:@"",SafeString(it[@"latestTag"]))!=NSOrderedSame)?LCUC_L(@" ⚠️版本跨度异常"):@"";
            NSString *title=[NSString stringWithFormat:@"%@ ★%@ %@%@\n%@",
                SafeString(it[@"repo"]),it[@"stars"],SafeString(it[@"latestTag"]),warn,
                SafeString(it[@"desc"]).length?SafeString(it[@"desc"]):LCUC_L(@"（无描述）")];
            [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                [self confirmRepo:SafeString(it[@"repo"]) bid:bid appName:SafeString(cand[@"appName"])];}]];
        }
        if(!items.count)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"无合格候选，去手动绑定") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            [self.navigationController.viewControllers.firstObject performSelector:@selector(manualBind)];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"都不对，忽略此 App") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
            NSMutableDictionary *cd=[self.candidates mutableCopy];
            cd[bid]=@{@"appName":SafeString(cand[@"appName"])?:bid,@"localVersion":SafeString(cand[@"localVersion"])?:@"",@"items":@[],@"ts":@(NSDate.date.timeIntervalSince1970),@"ignored":@YES};
            [UD() setObject:cd forKey:kCandidates]; [self reloadBinding];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }else if(ip.section==2){
        if(ip.row==0){
            NSMutableArray *lines=[NSMutableArray array]; NSInteger n=0;
            for(NSString *bid in self.candidates){
                NSArray *items=[self.candidates[bid][@"items"] isKindOfClass:NSArray.class]?self.candidates[bid][@"items"]:@[];
                if(items.count){n++;[lines addObject:[NSString stringWithFormat:@"%@ → %@ ★%@ %@",SafeString(self.candidates[bid][@"appName"])?:bid,SafeString(items.firstObject[@"repo"]),items.firstObject[@"stars"],SafeString(items.firstObject[@"latestTag"])]];}
            }
            UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"全部绑定最佳候选？")
                message:n?[NSString stringWithFormat:LCUC_L(@"只绑定通过严格过滤（iOS+Release带可安装资产）的最佳候选 %ld 个：\n%@"),(long)n,[lines componentsJoinedByString:@"\n"]]:LCUC_L(@"没有合格候选，先点立即检测")
                preferredStyle:UIAlertControllerStyleAlert];
            if(n)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"全部绑定") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                NSMutableDictionary *b=[self.bindings mutableCopy];
                NSMutableDictionary *cd=[self.candidates mutableCopy];
                for(NSString *bid in [self.candidates allKeys]){
                    NSArray *items=[self.candidates[bid][@"items"] isKindOfClass:NSArray.class]?self.candidates[bid][@"items"]:@[];
                    NSString *bestRepo=SafeString(items.firstObject[@"repo"]); if(items.count&&bestRepo.length){b[bid]=bestRepo;[cd removeObjectForKey:bid];}
                }
                [UD() setObject:b forKey:kBindings];[UD() setObject:cd forKey:kCandidates];
                [self reloadBinding];gForceGitHubOnce=YES; CheckUpdates(YES,@"手动",nil);}]];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        }
        if(ip.row==1)[self.navigationController.viewControllers.firstObject performSelector:@selector(manualBind)];
        if(ip.row==2){
            UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"清除全部绑定？")
                message:LCUC_L(@"旧版可能误绑的仓库会全部清除，候选缓存一并清空，然后重新检测匹配。手动绑定的也会被清。") preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"清除并重新匹配") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
                [UD() removeObjectForKey:kBindings]; [UD() removeObjectForKey:kCandidates];
                [UD() removeObjectForKey:kHintRejected];
                [UD() removeObjectForKey:kCachedUpdates]; gUpdates=[NSMutableDictionary dictionary]; SyncAppBadge();
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
                [self reloadBinding]; CheckUpdates(YES,@"手动",^{ [self reloadBinding]; });}]];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        }
        if(ip.row==3){[UD() removeObjectForKey:kCandidates];[self reloadBinding];}
    }
}
@end

// ---------- 设置页 ----------
@interface LCUCSettingsVC : UITableViewController <UITextFieldDelegate>
@property NSString *notifStatus;
@property NSArray *cachedItems;
@property NSMutableDictionary *headerCache;
@property BOOL pendingReload;
@property BOOL sliderTracking;
@property NSMutableDictionary *sliderTimers;
@property NSInteger headerLang;
@property UILabel *compactTitleLabel;
@property UIView *titleBarView;
@property UILabel *largeTitleLabel;
@property UISegmentedControl *langCapsule;
@property NSLayoutConstraint *titleBarHeight;
@end
@implementation LCUCSettingsVC
- (void)syncSettingsTitle{
    self.title=LCUC_L(@"设置");
    self.compactTitleLabel.text=self.title;
    [self.compactTitleLabel sizeToFit];
    self.largeTitleLabel.text=self.title;
    if(self.langCapsule&&self.langCapsule.selectedSegmentIndex!=LCUCLanguage())
        self.langCapsule.selectedSegmentIndex=LCUCLanguage();
}
- (void)installTitleBar{
    // 自带标题区挂在导航栏下方、横线上面：左大标题、右中/EN 胶囊（对勾正下方）。
    // 不用系统 large title：titleView 会压掉大标题、轻滑时大小标题两头不见（0.7.25/0.7.26 实测）。
    if(self.titleBarView.superview)return;
    UIView *host=self.navigationController.view; if(!host)return;
    UIView *bar=[UIView new]; bar.backgroundColor=LCUCGroupedBackground();
    bar.translatesAutoresizingMaskIntoConstraints=NO;
    UILabel *large=[UILabel new]; large.translatesAutoresizingMaskIntoConstraints=NO;
    large.font=[UIFont systemFontOfSize:34 weight:UIFontWeightBold];
    large.textColor=LCUCColorRowTitle(); large.text=LCUC_L(@"设置");
    UISegmentedControl *sg=[[UISegmentedControl alloc] initWithItems:@[@"中",@"EN"]];
    sg.translatesAutoresizingMaskIntoConstraints=NO;
    sg.selectedSegmentIndex=LCUCLanguage();
    [sg setTitleTextAttributes:@{NSFontAttributeName:LCUCFontSegmented()} forState:UIControlStateNormal];
    [sg setTitleTextAttributes:@{NSFontAttributeName:LCUCFontSegmented()} forState:UIControlStateSelected];
    [sg addTarget:self action:@selector(languageChanged:) forControlEvents:UIControlEventValueChanged];
    UIView *line=[UIView new]; line.backgroundColor=UIColor.separatorColor;
    line.translatesAutoresizingMaskIntoConstraints=NO;
    [bar addSubview:large]; [bar addSubview:sg]; [bar addSubview:line];
    [host addSubview:bar];
    self.titleBarView=bar; self.largeTitleLabel=large; self.langCapsule=sg;
    self.titleBarHeight=[bar.heightAnchor constraintEqualToConstant:64];
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:self.navigationController.navigationBar.bottomAnchor],
        [bar.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [bar.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        self.titleBarHeight,
        [large.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:20],
        [large.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor constant:-10],
        [sg.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-16],
        [sg.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor constant:-3],
        [sg.widthAnchor constraintEqualToConstant:88],
        [sg.heightAnchor constraintEqualToConstant:28],
        [line.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [line.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
        [line.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
        [line.heightAnchor constraintEqualToConstant:0.5]]];
    [self updateCompactTitleVisibility];
}
- (void)updateCompactTitleVisibility{
    // 系统大标题刚开始上滑就淡出、小标题要滑满才出现，中间会有一段两头不见。
    // 自带小标题提前交叉淡入：大标题一动小标题就接上，顶部静止时保持隐藏不与大字重叠。
    CGFloat travelled=self.tableView.contentOffset.y+self.tableView.adjustedContentInset.top;
    CGFloat progress=MAX(0,MIN(1,travelled/48.0));
    self.compactTitleLabel.alpha=progress;
    // 标题区随滑动收起：大标题/胶囊淡出，横线随高度上移，小标题在导航栏接上
    if(self.titleBarView){
        self.titleBarHeight.constant=64*(1-progress);
        self.largeTitleLabel.alpha=1-progress;
        self.langCapsule.alpha=1-progress;
        self.langCapsule.userInteractionEnabled=progress<0.5;
        self.titleBarView.hidden=progress>=1;
    }
}
- (instancetype)init{ return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad{
    [super viewDidLoad]; self.title=LCUC_L(@"设置"); self.headerLang=LCUCLanguage();
    // 大标题自带标题区（installTitleBar），系统只留居中小标题，滑动时交叉接上
    self.navigationController.navigationBar.prefersLargeTitles=NO;
    self.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.contentInset=UIEdgeInsetsMake(64,0,0,0);
    self.tableView.scrollIndicatorInsets=UIEdgeInsetsMake(64,0,0,0);
    LCUCStyleTable(self.tableView);
    { UINavigationBarAppearance *ap=[UINavigationBarAppearance new];
      [ap configureWithOpaqueBackground];
      ap.backgroundColor=LCUCGroupedBackground();
      ap.shadowColor=UIColor.separatorColor;
      ap.titleTextAttributes=@{NSFontAttributeName:[UIFont systemFontOfSize:16 weight:UIFontWeightMedium],
                               NSForegroundColorAttributeName:LCUCColorRowTitle()};
      ap.largeTitleTextAttributes=@{NSFontAttributeName:[UIFont systemFontOfSize:34 weight:UIFontWeightBold],
                               NSForegroundColorAttributeName:LCUCColorRowTitle()};
      self.navigationController.navigationBar.standardAppearance=ap;
      self.navigationController.navigationBar.scrollEdgeAppearance=ap;
      self.navigationController.navigationBar.compactAppearance=ap;
      if(@available(iOS 15.0,*))self.navigationController.navigationBar.compactScrollEdgeAppearance=ap; }
    self.compactTitleLabel=[UILabel new];
    self.compactTitleLabel.font=[UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    self.compactTitleLabel.textColor=LCUCColorRowTitle();
    self.compactTitleLabel.textAlignment=NSTextAlignmentCenter;
    self.compactTitleLabel.alpha=0;
    [self syncSettingsTitle];
    self.navigationItem.titleView=self.compactTitleLabel;
    self.tableView.rowHeight=LCUCRowHeightPlain;
    self.tableView.estimatedSectionHeaderHeight=LCUCSectionHeaderHeight(NO);
    self.tableView.estimatedSectionFooterHeight=2;
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:@"LCUCUpdatesChanged" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(progressChanged) name:@"LCUCProgressChanged" object:nil];
}
- (void)viewWillAppear:(BOOL)animated{ [super viewWillAppear:animated];
    [self installTitleBar]; self.titleBarView.hidden=NO; [self updateCompactTitleVisibility];
    [self syncSettingsTitle]; // guest/别处改过语言，返回时标题与页眉跟上
    if(self.headerLang!=LCUCLanguage()){self.headerLang=LCUCLanguage();self.headerCache=nil;}
    [self refreshNotifStatus]; // 首开/改完权限返回都刷新，不停在「查询中…」
    [self reload]; }
- (void)viewWillDisappear:(BOOL)animated{ [super viewWillDisappear:animated];
    self.titleBarView.hidden=YES; } // 推子页/关闭都不压在别人上面
- (void)viewDidDisappear:(BOOL)animated{ [super viewDidDisappear:animated];
    if(self.isBeingDismissed||self.navigationController.isBeingDismissed)
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCSettingsClosed" object:nil]; }
- (void)progressChanged{
    // 只刷进度行+状态区，不整表刷新打断操作
    if(self.tableView.isDragging||self.tableView.isDecelerating||self.sliderTracking)return;
    NSUInteger r=[self.sectionItems[0] indexOfObject:@15]; // 按 id 查行，增删行不移位失效
    if(r!=NSNotFound&&[self.tableView numberOfRowsInSection:0]>(NSInteger)r)
        @try{[self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:(NSInteger)r inSection:0]]
            withRowAnimation:UITableViewRowAnimationNone];}@catch(NSException *e){}
}
- (void)refreshNotifStatus{
    [UNUserNotificationCenter.currentNotificationCenter getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *st){
        NSString *txt;
        switch(st.authorizationStatus){
            case UNAuthorizationStatusAuthorized: txt=LCUC_L(@"权限已开启"); break;
            case UNAuthorizationStatusDenied: txt=LCUC_L(@"权限被拒，点此去开启"); break;
            case UNAuthorizationStatusNotDetermined: txt=LCUC_L(@"未申请，点此申请"); break;
            case UNAuthorizationStatusProvisional: txt=LCUC_L(@"临时授权"); break;
            default: txt=LCUC_L(@"未知"); break;
        }
        dispatch_async(dispatch_get_main_queue(),^{ self.notifStatus=txt;
            if([self.tableView numberOfRowsInSection:5]>1)
                @try{[self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:1 inSection:5]]
                    withRowAnimation:UITableViewRowAnimationNone];}@catch(NSException *e){} });
    }];
}
- (void)guideNotifSettings{
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"通知权限未开启")
        message:LCUC_L(@"iOS 设置 → LiveContainer → 通知，打开「允许通知」。插件通知挂在 LiveContainer 名下，前台时不弹横幅，会进通知中心；切后台或锁屏可见。")
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"去设置") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];}]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)testNotification{
    EnsureNotificationDelegate();
    UNUserNotificationCenter *nc=UNUserNotificationCenter.currentNotificationCenter;
    void (^schedule)(void)=^{
        UNMutableNotificationContent *c=[UNMutableNotificationContent new];
        c.title=LCUC_L(@"LCUpdateChecker 测试通知");
        c.body=[NSString stringWithFormat:LCUC_L(@"通知通道正常。当前可更新 %lu 个。"),(unsigned long)gUpdates.count];
        c.badge=@(MAX((NSInteger)1,(NSInteger)gUpdates.count)); // 测试也要给 App 打标记
        c.sound=UNNotificationSound.defaultSound;
        // 立即发出（旧版延迟 3 秒+弹窗挡着，用户以为无效）；前台由代理弹横幅
        [nc addNotificationRequest:[UNNotificationRequest requestWithIdentifier:@"LCUC.test" content:c trigger:nil]
            withCompletionHandler:^(NSError *err){
                LCUC_LOG(@"test notify scheduled err=%@",err.localizedDescription?:@"-");
                if(err)dispatch_async(dispatch_get_main_queue(),^{ [self guideNotifSettings]; });
            }];
    };
    [nc getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *st){
        if(st.authorizationStatus==UNAuthorizationStatusDenied){
            dispatch_async(dispatch_get_main_queue(),^{ [self guideNotifSettings]; }); return;
        }
        if(st.authorizationStatus==UNAuthorizationStatusAuthorized||
           st.authorizationStatus==UNAuthorizationStatusProvisional||
           st.authorizationStatus==UNAuthorizationStatusEphemeral){schedule();return;}
        [nc requestAuthorizationWithOptions:UNAuthorizationOptionAlert|UNAuthorizationOptionBadge|UNAuthorizationOptionSound
            completionHandler:^(BOOL ok,NSError *e){
            LCUC_LOG(@"test notify auth ok=%d err=%@",ok,e.localizedDescription?:@"-");
            dispatch_async(dispatch_get_main_queue(),^{ [self refreshNotifStatus]; });
            if(ok)schedule();
            else dispatch_async(dispatch_get_main_queue(),^{ [self guideNotifSettings]; });
        }];
    }];
}
- (void)close{[self dismissViewControllerAnimated:YES completion:nil];}
- (void)languageChanged:(UISegmentedControl*)sg{
    NSInteger v=MAX(0,MIN(1,sg.selectedSegmentIndex));
    if(v==LCUCLanguage())return;
    [UD() setInteger:v forKey:kLanguage]; [UD() synchronize];
    LCUCSharedSetValues(@{kLanguage:@(v)}); // guest 同步
    LCUCSetLanguageCache(v); // 即点即切，不等 0.5s 缓存过期
    [self syncSettingsTitle]; self.headerLang=v; self.headerCache=nil;
    if(gChecking)SetProgress(LCUC_L(@"检测中…")); // 进度旧语言句作废，下一步进度按新语言出
    [self refreshNotifStatus]; [self reload];
}
- (void)reload{
    // 滚动/拖滑杆中整表 reload 杀惯性、滑杆跳值：延到停手再刷
    if(self.tableView.isDragging||self.tableView.isDecelerating||self.sliderTracking){
        self.pendingReload=YES; return;
    }
    self.cachedItems=nil;[self.tableView reloadData];
}
- (void)flushPendingReload{
    if(!self.pendingReload)return;
    self.pendingReload=NO; self.cachedItems=nil; [self.tableView reloadData];
}
- (void)scrollViewDidScroll:(UIScrollView*)sv{ [self updateCompactTitleVisibility]; }
- (void)viewDidLayoutSubviews{ [super viewDidLayoutSubviews]; [self updateCompactTitleVisibility]; }
- (void)scrollViewDidEndDragging:(UIScrollView*)sv willDecelerate:(BOOL)decel{
    if(!decel)[self flushPendingReload];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView*)sv{ [self flushPendingReload]; }
- (NSArray*)sectionItems{
    // 设置项逻辑分组：常用 / 可更新 / 检测 / GitHub / 设置 UI / 通知 / 诊断与关于
    // 数字为旧行号 id（cell/点击逻辑按 id 分发），100+ 为状态行
    // 设置 UI 只显示当前触发方式的设置，切换方式动态刷新本组，避免全部堆出来迷糊
    if(self.cachedItems)return self.cachedItems;
    NSArray *ui;
    switch(TriggerType()){
        case 0: case 1: ui=@[@1,@2]; break;                 // 多指点按/长按：只有指数
        case 2: ui=@[@1]; break;                            // 摇一摇：无多余项
        default: ui=@[@1,@16,@18,@19,@20,@21]; break; // 探头间隔滑杆：最左不探头，1~30 秒
    }
    NSArray *diag=gSafeMode?@[@22,@24,@100,@101,@102,@103]:@[@22,@100,@101,@102,@103];
    // 恢复默认单独一张卡：诊断卡下、本体更新卡上
    return self.cachedItems=@[@[@0,@15],@[],@[@3,@4,@5,@23,@8,@11,@10],@[@6,@7,@9],
             ui,@[@12,@13],@[@14],@[@30],diag];
}
- (NSInteger)itemForIndexPath:(NSIndexPath*)ip{
    if(ip.section==1)return -1;
    if(ip.section<0||ip.section>=(NSInteger)self.sectionItems.count)return -1;
    NSArray *rows=self.sectionItems[ip.section];
    if(ip.row<0||ip.row>=(NSInteger)rows.count)return -1;
    return [rows[ip.row] integerValue];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView*)t{return 9;}
- (NSInteger)tableView:(UITableView*)t numberOfRowsInSection:(NSInteger)s{
    if(s<0||s>=(NSInteger)self.sectionItems.count)return 0;
    return s==1?MAX((NSInteger)gUpdates.count,1):(NSInteger)[self.sectionItems[s] count];
}
- (UIView*)tableView:(UITableView*)t viewForHeaderInSection:(NSInteger)s{
    if(s>=7)return [UIView new]; // 恢复默认/本体更新单独卡，无分组头
    NSArray *titles=@[LCUC_L(@"常用"),LCUC_L(@"可更新"),LCUC_L(@"检测"),@"GitHub",LCUC_L(@"打开方式"),LCUC_L(@"通知"),LCUC_L(@"诊断与关于")];
    NSArray *descs=@[LCUC_L(@"启用检测与手动立即检测。"),LCUC_L(@"有新版的 App，点按查看与更新。"),
        LCUC_L(@"多久检一次、检哪些、从哪检。"),LCUC_L(@"填 Token 提高额度，绑定仓库更准。"),
        LCUC_L(@"怎么打开设置，只显示当前方式的设置。"),LCUC_L(@"有更新时怎么提醒你。"),LCUC_L(@"出问题看这里，也能查插件新版。")];
    s=MAX(0,MIN(6,s));
    if(!self.headerCache)self.headerCache=[NSMutableDictionary dictionary];
    UIView *h=self.headerCache[@(s)];
    if(!h){h=s==0?LCUCSectionHeaderWithTopPadding(titles[s],descs[s],14) // 标题区横线与首组内容留间距
                  :LCUCSectionHeader(titles[s],descs[s],NO);self.headerCache[@(s)]=h;}
    return h;
}
// 分组间距实测：footer 2 + 标题上方 15 = 卡片到下一标题空白 17pt，标题区 52pt 紧凑贴卡
- (CGFloat)tableView:(UITableView*)t heightForHeaderInSection:(NSInteger)s{ return s>=7?10:(s==0?LCUCSectionHeaderHeight(YES)+8:LCUCSectionHeaderHeight(NO)); }
- (CGFloat)tableView:(UITableView*)t heightForFooterInSection:(NSInteger)s{
    return 2;
}
- (UIView*)tableView:(UITableView*)t viewForFooterInSection:(NSInteger)s{
    UIView *view=[UIView new];
    return view;
}
- (UITableViewCell*)tableView:(UITableView*)t cellForRowAtIndexPath:(NSIndexPath*)ip{
    NSInteger item=[self itemForIndexPath:ip];
    if(item>=18&&item<=21)return [self sliderCellForRow:item table:t];
    UITableViewCell *c=[t dequeueReusableCellWithIdentifier:@"c"]?:[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"c"];
    UIView *oldAcc=c.accessoryView; // 开关/分段复用，快速滑动不再每行新建控件
    c.accessoryView=nil; c.accessoryType=UITableViewCellAccessoryNone; c.detailTextLabel.text=nil; c.imageView.image=nil;
    c.backgroundColor=LCUCCardBackground();
    c.textLabel.textAlignment=NSTextAlignmentLeft;
    c.textLabel.textColor=LCUCColorRowTitle(); c.textLabel.font=LCUCFontRowTitle();
    c.detailTextLabel.font=LCUCFontRowDetail(); c.detailTextLabel.textColor=LCUCColorRowDetail();
    c.textLabel.numberOfLines=1; c.textLabel.lineBreakMode=NSLineBreakByTruncatingTail;
    c.detailTextLabel.numberOfLines=1; c.detailTextLabel.lineBreakMode=NSLineBreakByTruncatingTail;
    c.selectionStyle=UITableViewCellSelectionStyleDefault;
    if(item>=0&&item<100){
        static NSArray *titles; static NSInteger titlesLang=-1; if(!titles||titlesLang!=LCUCLanguage()){titlesLang=LCUCLanguage();titles=@[LCUC_L(@"启用更新检测"),LCUC_L(@"触发方式"),LCUC_L(@"触发指数"),LCUC_L(@"检测间隔"),LCUC_L(@"检测范围"),LCUC_L(@"本地检测（IPA/本地源）"),@"GitHub Token",LCUC_L(@"验证 Token / 额度"),LCUC_L(@"源管理"),LCUC_L(@"GitHub 绑定"),LCUC_L(@"忽略列表"),LCUC_L(@"红点样式"),LCUC_L(@"更新通知"),LCUC_L(@"测试通知"),LCUC_L(@"诊断信息"),LCUC_L(@"立即检测"),LCUC_L(@"宠物形象"),LCUC_L(@"自定义形象地址"),LCUC_L(@"桌面宠物大小"),LCUC_L(@"靠边后透明度"),LCUC_L(@"靠边隐藏延迟"),LCUC_L(@"探头间隔"),LCUC_L(@"检查本体更新"),LCUC_L(@"内置大源聚合"),LCUC_L(@"退出安全模式"),@"",@"",@"",LCUC_L(@"语言"),LCUC_L(@"显示模式"),LCUC_L(@"恢复默认设置")];}
        c.textLabel.text=item<(NSInteger)titles.count?titles[item]:@"";
        if(item==0){UISwitch *sw=[oldAcc isKindOfClass:UISwitch.class]?(UISwitch*)oldAcc:[UISwitch new];[sw removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];sw.on=Enabled();[sw addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];c.accessoryView=sw;}
        if(item==1)c.detailTextLabel.text=@[LCUC_L(@"多指点按"),LCUC_L(@"多指长按"),LCUC_L(@"摇一摇"),LCUC_L(@"桌面宠物")][MIN(TriggerType(),3)];
        if(item==2)c.detailTextLabel.text=[NSString stringWithFormat:LCUC_L(@"%ld 指"),(long)TriggerFingers()];
        if(item==3)c.detailTextLabel.text=IntervalHours()==0?LCUC_L(@"手动"):(IntervalHours()==1?LCUC_L(@"1 小时"):[NSString stringWithFormat:LCUC_L(@"%ld 小时"),(long)IntervalHours()]);
        if(item==4){UISegmentedControl *sg=([oldAcc isKindOfClass:UISegmentedControl.class]&&[(UISegmentedControl*)oldAcc numberOfSegments]==3)?(UISegmentedControl*)oldAcc:[[UISegmentedControl alloc] initWithItems:@[LCUC_L(@"源"),@"GitHub",LCUC_L(@"双开")]];[sg removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
            sg.selectedSegmentIndex=MIN(Scope(),2); sg.tag=4; [sg setTitle:LCUC_L(@"源") forSegmentAtIndex:0]; [sg setTitle:@"GitHub" forSegmentAtIndex:1]; [sg setTitle:LCUC_L(@"双开") forSegmentAtIndex:2];
            [sg setTitleTextAttributes:@{NSFontAttributeName:LCUCFontSegmented()} forState:UIControlStateNormal];
            [sg setTitleTextAttributes:@{NSFontAttributeName:LCUCFontSegmented()} forState:UIControlStateSelected];
            [sg addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
            c.accessoryView=sg; c.selectionStyle=UITableViewCellSelectionStyleNone;}
        if(item==5){UISwitch *sw=[oldAcc isKindOfClass:UISwitch.class]?(UISwitch*)oldAcc:[UISwitch new];[sw removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];sw.on=LocalCheckOn();[sw addTarget:self action:@selector(toggleLocal:) forControlEvents:UIControlEventValueChanged];c.accessoryView=sw;}
        if(item==6)c.detailTextLabel.text=[UD() boolForKey:@"LCUC.tokenSet"]?LCUC_L(@"已填写"):LCUC_L(@"未填写"); // 不在 cell 同步读钥匙串（首开慢），填写/清除时维护标记
        if(item==7)c.detailTextLabel.text=LocalizedTokenInfoText(SafeString([UD() objectForKey:kTokenInfo]))?:LCUC_L(@"未验证");
        if(item==8)c.detailTextLabel.text=[NSString stringWithFormat:LCUC_L(@"额外%lu 停用%lu"),(unsigned long)[SafeArray([UD() objectForKey:kExtraSources]) count],(unsigned long)[SafeArray([UD() objectForKey:kDisabledSources]) count]];
        if(item==9){NSDictionary *b=SafeDict([UD() objectForKey:kBindings]);NSDictionary *cd=SafeDict([UD() objectForKey:kCandidates]);
            c.detailTextLabel.text=[NSString stringWithFormat:LCUC_L(@"已绑定%lu 待确认%lu"),(unsigned long)b.count,(unsigned long)cd.count];}
        if(item==10){NSUInteger n=[SafeDict([UD() objectForKey:kIgnored]) count];c.detailTextLabel.text=n==1?LCUC_L(@"1 个"):[NSString stringWithFormat:LCUC_L(@"%lu 个"),(unsigned long)n];}
        if(item==11){UISegmentedControl *sg=([oldAcc isKindOfClass:UISegmentedControl.class]&&[(UISegmentedControl*)oldAcc numberOfSegments]==2)?(UISegmentedControl*)oldAcc:[[UISegmentedControl alloc] initWithItems:@[LCUC_L(@"红点"),LCUC_L(@"版本号")]];[sg removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
            sg.selectedSegmentIndex=BadgeStyle()==1?1:0; sg.tag=11; [sg setTitle:LCUC_L(@"红点") forSegmentAtIndex:0]; [sg setTitle:LCUC_L(@"版本号") forSegmentAtIndex:1];
            [sg setTitleTextAttributes:@{NSFontAttributeName:LCUCFontSegmented()} forState:UIControlStateNormal];
            [sg setTitleTextAttributes:@{NSFontAttributeName:LCUCFontSegmented()} forState:UIControlStateSelected];
            [sg addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
            c.accessoryView=sg; c.selectionStyle=UITableViewCellSelectionStyleNone;}
        if(item==12){UISwitch *sw=[oldAcc isKindOfClass:UISwitch.class]?(UISwitch*)oldAcc:[UISwitch new];[sw removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];sw.on=NotifyOn();[sw addTarget:self action:@selector(toggleNotify:) forControlEvents:UIControlEventValueChanged];c.accessoryView=sw;}
        if(item==13)c.detailTextLabel.text=self.notifStatus?:LCUC_L(@"查询中…");
        if(item==16)c.detailTextLabel.text=FloatAppearanceSummary();
        if(item==25){
            UISwitch *sw=[UISwitch new]; sw.on=LCUCThemePeriodicPeekOn();
            [sw addTarget:self action:@selector(toggleThemeAutoPeek:) forControlEvents:UIControlEventValueChanged];
            c.accessoryView=sw; c.selectionStyle=UITableViewCellSelectionStyleNone;
        }
        if(item==26){
            UISegmentedControl *sg=[[UISegmentedControl alloc] initWithItems:@[LCUC_L(@"低"),LCUC_L(@"中"),LCUC_L(@"高")]];
            NSUInteger index=[@[@"low",@"medium",@"high"] indexOfObject:[UD() stringForKey:kLCUCActivityFrequencyKey]?:@"high"];
            sg.selectedSegmentIndex=index==NSNotFound?2:index;
            [sg setTitleTextAttributes:@{NSFontAttributeName:LCUCFontSegmented()} forState:UIControlStateNormal];
            [sg setTitleTextAttributes:@{NSFontAttributeName:LCUCFontSegmented()} forState:UIControlStateSelected];
            [sg addTarget:self action:@selector(themeFrequencyChanged:) forControlEvents:UIControlEventValueChanged];
            c.accessoryView=sg; c.selectionStyle=UITableViewCellSelectionStyleNone;
        }
        if(item==18)c.detailTextLabel.text=[NSString stringWithFormat:@"%ld",(long)FloatSize()];
        if(item==19)c.detailTextLabel.text=[NSString stringWithFormat:@"%ld%%",(long)lround(FloatDockAlpha()*100)];
        if(item==20)c.detailTextLabel.text=FloatDockDelay()<=0?LCUC_L(@"不隐藏"):[NSString stringWithFormat:LCUC_L(@"%ld 秒"),(long)FloatDockDelay()];
        if(item==21)c.detailTextLabel.text=FloatPeekInterval()<=0?LCUC_L(@"不探头"):[NSString stringWithFormat:LCUC_L(@"每 %ld 秒"),(long)FloatPeekInterval()];
        if(item==24){c.textLabel.textColor=UIColor.systemOrangeColor;
            c.detailTextLabel.text=LCUC_L(@"自动检测已暂停");c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;}
        if(item==15){c.textLabel.textColor=self.view.tintColor;
            c.detailTextLabel.text=gChecking?(LocalizedProgressText()?:LCUC_L(@"检测中…")):(gSafeMode?LCUC_L(@"安全模式：手动可检"):(LocalizedProgressText()?:@""));
            c.detailTextLabel.font=LCUCFontRowDetail();}
        if(item==23){UISwitch *sw=[oldAcc isKindOfClass:UISwitch.class]?(UISwitch*)oldAcc:[UISwitch new];[sw removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];sw.on=BuiltinSourcesOn();[sw addTarget:self action:@selector(toggleBuiltin:) forControlEvents:UIControlEventValueChanged];c.accessoryView=sw;
            c.detailTextLabel.text=LCUC_L(@"大源自动匹配");}
        if(item==22){
            if(SelfUpdateAvailable())c.detailTextLabel.text=[NSString stringWithFormat:@"%@ → %@",LCUC_VERSION,gSelfLatestVersion];
            else if(gSelfChecked)c.detailTextLabel.text=LCUC_L(@"已是最新");
            else c.detailTextLabel.text=LCUC_VERSION;
        }
        static NSSet *disc; if(!disc)disc=[NSSet setWithArray:@[@1,@2,@3,@6,@7,@8,@9,@10,@13,@14,@16,@22,@30]]; if([disc containsObject:@(item)])
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
        if(item==15)c.textLabel.font=LCUCFontRowTitleMedium();
        if(item==30)c.textLabel.textColor=UIColor.systemRedColor; // 单独红卡红字，不带图标
    }else if(ip.section==1){
        if(!gUpdates.count){c.textLabel.text=LCUC_L(@"暂无更新");c.textLabel.textColor=LCUCColorRowDetail();
            c.textLabel.textAlignment=NSTextAlignmentCenter;c.selectionStyle=UITableViewCellSelectionStyleNone;}
        else if(ip.row<(NSInteger)SortedUpdates().count){LCUCUpdate *up=SortedUpdates()[ip.row];
            c.textLabel.text=up.appName;
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
            c.detailTextLabel.text=[NSString stringWithFormat:@"%@ → %@",up.localVersion,up.latestVersion];}
    }else if(item>=100){
        c.textLabel.font=LCUCFontRowDetail();c.textLabel.textColor=LCUCColorRowDetail();
        c.selectionStyle=UITableViewCellSelectionStyleNone;
        static NSDateFormatter *df; static dispatch_once_t dfOnce; dispatch_once(&dfOnce,^{df=[NSDateFormatter new];df.dateFormat=@"MM-dd HH:mm";});
        NSTimeInterval lastAuto=[UD() doubleForKey:kLastAutoCheck];
        NSTimeInterval lastAny=[UD() doubleForKey:kLastCheck];
        if(item==100){
            NSString *sum=LastSummaryText();
            c.textLabel.text=sum?[NSString stringWithFormat:LCUC_L(@"上次结果：%@"),sum]:LCUC_L(@"上次结果：尚未检测");
        }else if(item==101){
            c.textLabel.text=lastAuto>0?[NSString stringWithFormat:LCUC_L(@"上次自动检测：%@（%@）"),
                [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:lastAuto]],
                LocalizedTriggerText(SafeString([UD() objectForKey:kLastAutoTrigger]?:[UD() objectForKey:kLastTrigger]))]:
                LCUC_L(@"上次自动检测：尚无（间隔未到/未触发）");
        }else if(item==102){
            if(IntervalHours()<=0)c.textLabel.text=LCUC_L(@"下次自动检测：手动模式，不自动检");
            else if(MAX(MAX(lastAny,lastAuto),[UD() doubleForKey:kLastAttempt])<=0)c.textLabel.text=LCUC_L(@"下次自动检测：启动/回前台时");
            else{
                NSTimeInterval next=MAX(MAX(lastAny,lastAuto),[UD() doubleForKey:kLastAttempt])+IntervalHours()*3600;
                c.textLabel.text=next<=NSDate.date.timeIntervalSince1970
                    ?LCUC_L(@"下次自动检测：已到期，回前台即检")
                    :[NSString stringWithFormat:LCUC_L(@"下次自动检测：%@（间隔 %ld 小时）"),
                        [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:next]],(long)IntervalHours()];
            }
        }else c.textLabel.text=[NSString stringWithFormat:@"LCUpdateChecker %@",LCUC_VERSION];
    }
    return c;
}
- (NSString*)floatParamText:(NSInteger)row{
    if(row==18)return [NSString stringWithFormat:@"%ld",(long)lround(FloatSize())];
    if(row==19)return [NSString stringWithFormat:@"%ld%%",(long)lround(FloatDockAlpha()*100)];
    if(row==21)return FloatPeekInterval()<=0?LCUC_L(@"不探头"):[NSString stringWithFormat:LCUC_L(@"每 %ld 秒"),(long)lround(FloatPeekInterval())];
    return FloatDockDelay()<=0?LCUC_L(@"不隐藏"):[NSString stringWithFormat:LCUC_L(@"%ld 秒"),(long)lround(FloatDockDelay())];
}
// 拖动中直接按滑杆当前值显示：FloatSize() 等优先读共享文件旧值，
// 拖动只写 UD 时标签会停在旧数字（0.7.21 反向更新真因），不能走 floatParamText:
- (NSString*)floatParamTextForRow:(NSInteger)row value:(double)value{
    long v=lround(value);
    if(row==18)return [NSString stringWithFormat:@"%ld",v];
    if(row==19)return [NSString stringWithFormat:@"%ld%%",v];
    if(row==21)return v<1?LCUC_L(@"不探头"):[NSString stringWithFormat:LCUC_L(@"每 %ld 秒"),MIN(30,v)];
    return v<1?LCUC_L(@"不隐藏"):[NSString stringWithFormat:LCUC_L(@"%ld 秒"),v];
}
- (UITableViewCell*)sliderCellForRow:(NSInteger)row table:(UITableView*)t{
    UITableViewCell *c=[t dequeueReusableCellWithIdentifier:@"lcuc-slider"];
    UISlider *sl; UILabel *val; UILabel *ttl;
    if(!c){
        c=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"lcuc-slider"];
        c.selectionStyle=UITableViewCellSelectionStyleNone;
        c.backgroundColor=LCUCCardBackground();
        c.textLabel.text=nil;
        ttl=[UILabel new]; ttl.tag=76; ttl.font=LCUCFontRowTitle(); ttl.textColor=LCUCColorRowTitle();
        ttl.numberOfLines=1; ttl.lineBreakMode=NSLineBreakByTruncatingTail; // 英文长标题省略，不被滑杆压住
        ttl.translatesAutoresizingMaskIntoConstraints=NO;
        sl=[UISlider new]; sl.tag=78; sl.continuous=YES; sl.translatesAutoresizingMaskIntoConstraints=NO;
        [sl addTarget:self action:@selector(floatSliderChanged:) forControlEvents:UIControlEventValueChanged];
        [sl addTarget:self action:@selector(floatSliderEnded:) forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside|UIControlEventTouchCancel];
        val=[UILabel new]; val.tag=77; val.font=[UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
        val.textColor=LCUCColorRowDetail(); val.textAlignment=NSTextAlignmentRight;
        val.numberOfLines=1; val.lineBreakMode=NSLineBreakByTruncatingTail;
        val.translatesAutoresizingMaskIntoConstraints=NO;
        [c.contentView addSubview:ttl]; [c.contentView addSubview:sl]; [c.contentView addSubview:val];
        [NSLayoutConstraint activateConstraints:@[
            [ttl.leadingAnchor constraintEqualToAnchor:c.contentView.leadingAnchor constant:16],
            [ttl.widthAnchor constraintEqualToConstant:112],
            [ttl.centerYAnchor constraintEqualToAnchor:c.contentView.centerYAnchor],
            [sl.leadingAnchor constraintEqualToAnchor:ttl.trailingAnchor constant:8],
            [sl.trailingAnchor constraintEqualToAnchor:val.leadingAnchor constant:-8],
            [sl.centerYAnchor constraintEqualToAnchor:c.contentView.centerYAnchor],
            [val.trailingAnchor constraintEqualToAnchor:c.contentView.trailingAnchor constant:-16],
            [val.centerYAnchor constraintEqualToAnchor:c.contentView.centerYAnchor],
            [val.widthAnchor constraintEqualToConstant:76]]];
    }else{ ttl=[c.contentView viewWithTag:76]; sl=[c.contentView viewWithTag:78]; val=[c.contentView viewWithTag:77]; }
    ttl.text=@[LCUC_L(@"桌面宠物大小"),LCUC_L(@"靠边后透明度"),LCUC_L(@"靠边隐藏延迟"),LCUC_L(@"探头间隔")][MAX(0,MIN(3,row-18))];
    ttl.textColor=LCUCColorRowTitle(); val.textColor=LCUCColorRowDetail(); // 复用 cell 明暗切换刷新动态色
    sl.accessibilityLabel=ttl.text;
    BOOL sameRow=[objc_getAssociatedObject(sl,kSliderRowKey) integerValue]==row;
    if(!(sl.isTracking&&sameRow)){ // 拖动中不拿共享旧值重置滑杆/标签（动态数字回归）
        if(row==18){sl.minimumValue=24;sl.maximumValue=120;sl.value=FloatSize();}
        if(row==19){sl.minimumValue=10;sl.maximumValue=90;sl.value=FloatDockAlpha()*100;}
        if(row==20){sl.minimumValue=0;sl.maximumValue=60;sl.value=FloatDockDelay();}
        if(row==21){sl.minimumValue=0;sl.maximumValue=30;sl.value=FloatPeekInterval();}
        val.text=[self floatParamText:row];
    }
    objc_setAssociatedObject(sl,kSliderRowKey,@(row),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    sl.accessibilityValue=val.text;
    return c;
}
- (void)floatSliderChanged:(UISlider*)sl{
    NSInteger row=[objc_getAssociatedObject(sl,kSliderRowKey) integerValue];
    double d=lround(sl.value);
    NSString *key=nil;
    if(row==18){key=kFloatSize;}
    else if(row==19){key=kFloatAlpha;}
    else if(row==20){key=kFloatDockDelay; d=d<1?0:d;}
    else if(row==21){key=kFloatPeekInterval; d=d<1?0:MIN(30,d);
        [UD() setBool:d>0 forKey:kLCUCThemeAutoPeek];} // 旧开关同步，整主题/旧逻辑一致
    if(key)[UD() setDouble:d forKey:key];
    UIView *v=sl.superview; UILabel *val=[v viewWithTag:77];
    val.text=[self floatParamTextForRow:row value:sl.value]; // 一边滑一边动态显示，不读共享旧值
    sl.accessibilityValue=val.text;
    self.sliderTracking=YES;
    // 拖动中每 tick 写共享文件+发通知抢主线程；按行 debounce 合并到停手 120ms，
    // 旧版单 timer 跨行互杀，前一行共享值永不落盘。共享先落盘再发通知。
    if(!self.sliderTimers)self.sliderTimers=[NSMutableDictionary dictionary];
    [self.sliderTimers[@(row)] invalidate];
    NSString *keyCopy=key; double dCopy=d; NSInteger rowCopy=row;
    self.sliderTimers[@(row)]=[NSTimer scheduledTimerWithTimeInterval:0.12 repeats:NO block:^(NSTimer *t){
        if(keyCopy){
            if(rowCopy==21)LCUCSharedSetValues(@{keyCopy:@(dCopy),kLCUCThemeAutoPeek:@(dCopy>0)});
            else LCUCSharedSetValues(@{keyCopy:@(dCopy)});
        }
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatParamsChanged" object:nil
            userInfo:@{@"redraw":@NO}];
    }];
}
- (void)floatSliderEnded:(UISlider*)sl{
    self.sliderTracking=NO;
    NSInteger row=[objc_getAssociatedObject(sl,kSliderRowKey) integerValue];
    [self.sliderTimers[@(row)] invalidate]; // 松手作废 debounce，下方同步落盘
    [self.sliderTimers removeObjectForKey:@(row)];
    double d=lround(sl.value);
    NSString *key=row==18?kFloatSize:row==19?kFloatAlpha:row==20?kFloatDockDelay:row==21?kFloatPeekInterval:nil;
    if(row==20)d=d<1?0:d;
    if(row==21)d=d<1?0:MIN(30,d);
    if(key){
        [UD() setDouble:d forKey:key];
        if(row==21){[UD() setBool:d>0 forKey:kLCUCThemeAutoPeek];
            LCUCSharedSetValues(@{key:@(d),kLCUCThemeAutoPeek:@(d>0)});}
        else LCUCSharedSetValues(@{key:@(d)});
    }
    UIView *v=sl.superview; UILabel *val=[v viewWithTag:77];
    val.text=[self floatParamTextForRow:row value:sl.value];
    sl.accessibilityValue=val.text;
    [UD() synchronize];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatParamsChanged" object:nil
        userInfo:@{@"redraw":@YES}];
    [self flushPendingReload];
}
- (void)toggleThemeAutoPeek:(UISwitch*)sw{
    [UD() setBool:sw.on forKey:kLCUCThemeAutoPeek];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatParamsChanged" object:nil];
}
- (void)themeFrequencyChanged:(UISegmentedControl*)control{
    NSArray *choices=@[@"low",@"medium",@"high"];
    NSInteger index=control.selectedSegmentIndex;
    if(index<0||index>=(NSInteger)choices.count)return;
    [UD() setObject:choices[index] forKey:kLCUCActivityFrequencyKey];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatParamsChanged" object:nil];
}
- (void)confirmResetDefaults{
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"恢复默认设置")
        message:LCUC_L(@"所有设置恢复默认，桌面宠物恢复哆啦A梦。已下载动画、指定下载文件夹、GitHub Token、绑定、源与忽略列表不删除。")
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"恢复默认") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        // 只清设置键回默认值：不碰已下载动画文件/指定文件夹/Token/绑定/源/忽略（数据不删）
        NSArray *keys=@[kEnabled,kInterval,kScope,kTriggerType,kTriggerFingers,kBadgeStyle,kNotify,
            kLocalCheck,kBuiltinSources,kLanguage,kAppearance,kFloatStyle,kFloatCustomURL,kFloatSize,
            kFloatAlpha,kFloatDockDelay,kFloatPeekInterval,kLCUCThemeAutoPeek,kLCUCActivityFrequencyKey,
            kAnimSelected,kAnimSelectedTitle,kLCUCSelectedThemeId,kLCUCStyle8Mode,kFloatPos];
        for(NSString *k in keys)[UD() removeObjectForKey:k];
        [UD() synchronize];
        NSMutableDictionary *tomb=[NSMutableDictionary dictionary];
        for(NSString *k in keys)tomb[k]=NSNull.null; // 共享表墓碑，guest 同步回默认
        LCUCSharedSetValues(tomb);
        LCUCSetLanguageCache(0);
        if(gChecking)SetProgress(LCUC_L(@"检测中…")); // 英文阶段句作废
        [self syncSettingsTitle]; self.headerLang=0; self.headerCache=nil; self.cachedItems=nil;
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatParamsChanged" object:nil
            userInfo:@{@"redraw":@YES}];
        [self refreshNotifStatus]; [self reload];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)showDiag{
    UIViewController *vc=[UIViewController new]; vc.title=LCUC_L(@"诊断信息"); vc.view.backgroundColor=LCUCPageBackground();
    UITextView *tv=[[UITextView alloc] initWithFrame:vc.view.bounds];
    tv.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    tv.editable=NO; tv.font=[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    tv.textColor=LCUCColorRowTitle(); tv.backgroundColor=LCUCPageBackground();
    tv.textContainerInset=UIEdgeInsetsMake(16,16,32,16);
    NSString *diag=CurrentDiagText();
    tv.text=diag.length?diag:LCUC_L(@"尚无本次诊断记录。触发检测后，这里只显示本次操作日志。");
    [vc.view addSubview:tv];
    vc.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LCUC_L(@"复制") style:UIBarButtonItemStylePlain target:self action:@selector(copyDiag)];
    vc.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever;
    [self.navigationController pushViewController:vc animated:YES];
}
- (void)copyDiag{ UIPasteboard.generalPasteboard.string=CurrentDiagText()?:@""; }
- (void)showBindings{ LCUCBindingVC *vc=[LCUCBindingVC new]; vc.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever; [self.navigationController pushViewController:vc animated:YES]; }
- (void)manualBind{
    NSArray *apps=InstalledApps();
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"选择 App") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSDictionary *boundNow=SafeDict([UD() objectForKey:kBindings]);
    for(NSDictionary *app in apps){
        BOOL isBound=SafeString(boundNow[app[@"bundleId"]]).length>0;
        [ac addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@%@ (%@)%@",
            isBound?@"✓ ":@"",app[@"name"],app[@"version"],
            isBound?[NSString stringWithFormat:LCUC_L(@"（已绑定 %@）"),boundNow[app[@"bundleId"]]]:@""]
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            UIAlertController *in=[UIAlertController alertControllerWithTitle:app[@"name"] message:LCUC_L(@"填 owner/repo 或 GitHub 仓库链接") preferredStyle:UIAlertControllerStyleAlert];
            [in addTextFieldWithConfigurationHandler:^(UITextField *tf){tf.placeholder=@"owner/repo";}];
            [in addAction:[UIAlertAction actionWithTitle:LCUC_L(@"绑定并检测") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
                NSString *repo=SanitizeRepo(in.textFields.firstObject.text);
                if(repo.length){NSMutableDictionary *b=[SafeDict([UD() objectForKey:kBindings]) mutableCopy];
                    b[app[@"bundleId"]]=repo; [UD() setObject:b forKey:kBindings];
                    NSMutableDictionary *rej=[SafeDict([UD() objectForKey:kHintRejected]) mutableCopy];
                    [rej removeObjectForKey:app[@"bundleId"]]; [UD() setObject:rej forKey:kHintRejected];
                    NSMutableDictionary *cd=[SafeDict([UD() objectForKey:kCandidates]) mutableCopy];
                    [cd removeObjectForKey:app[@"bundleId"]]; [UD() setObject:cd forKey:kCandidates];
                    gForceGitHubOnce=YES; CheckUpdates(YES,@"手动",^{ [self reload]; });
                }else{
                    UIAlertController *bad=[UIAlertController alertControllerWithTitle:LCUC_L(@"仓库格式不对")
                        message:LCUC_L(@"请填 owner/repo 或 GitHub 仓库链接") preferredStyle:UIAlertControllerStyleAlert];
                    [bad addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                    [self presentViewController:bad animated:YES completion:nil];
                }}]];
            [in addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:in animated:YES completion:nil];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView=self.view; ac.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1); ac.popoverPresentationController.permittedArrowDirections=0;
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)segmentChanged:(UISegmentedControl*)sg{
    if(sg.tag==4)[UD() setInteger:sg.selectedSegmentIndex forKey:kScope];
    else if(sg.tag==11)[UD() setInteger:sg.selectedSegmentIndex forKey:kBadgeStyle];
    [UD() synchronize];
}
- (void)toggle:(UISwitch*)sw{[UD() setBool:sw.on forKey:kEnabled];}
- (void)toggleLocal:(UISwitch*)sw{[UD() setBool:sw.on forKey:kLocalCheck];}
- (void)toggleBuiltin:(UISwitch*)sw{[UD() setBool:sw.on forKey:kBuiltinSources];[UD() synchronize];}
- (void)toggleNotify:(UISwitch*)sw{[UD() setBool:sw.on forKey:kNotify];[UD() synchronize];
    if(sw.on){EnsureNotificationDelegate();SyncAppBadge();}
    if(sw.on)[UNUserNotificationCenter.currentNotificationCenter
        requestAuthorizationWithOptions:UNAuthorizationOptionAlert|UNAuthorizationOptionBadge|UNAuthorizationOptionSound
        completionHandler:^(BOOL ok,NSError *e){
            LCUC_LOG(@"toggle notify auth ok=%d err=%@",ok,e.localizedDescription?:@"-");
            dispatch_async(dispatch_get_main_queue(),^{ [self refreshNotifStatus];
                if(!ok)[self guideNotifSettings]; });
        }];
    else dispatch_async(dispatch_get_main_queue(),^{
        UIApplication.sharedApplication.applicationIconBadgeNumber=0;});}
- (void)pick:(NSString*)title opts:(NSArray*)opts vals:(NSArray*)vals key:(NSString*)key cell:(UITableViewCell*)cell{
    // 当前生效项标记 ✓（已生效）：触发方式/指数/间隔等所有选择弹窗统一
    NSInteger current=[key isEqualToString:kTriggerType]?TriggerType():
        [key isEqualToString:kTriggerFingers]?TriggerFingers():
        [key isEqualToString:kLanguage]?LCUCLanguage():
        [key isEqualToString:kAppearance]?LCUCAppearance():
        [key isEqualToString:kInterval]?IntervalHours():[UD() integerForKey:key];
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for(NSUInteger i=0;i<opts.count;i++){
        BOOL isCurrent=i<vals.count&&[vals[i] integerValue]==current;
        NSString *optTitle=isCurrent?[NSString stringWithFormat:LCUC_L(@"✓ %@（已生效）"),opts[i]]:opts[i];
        [ac addAction:[UIAlertAction actionWithTitle:optTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            if(i>=vals.count)return;
            [UD() setInteger:[vals[i] integerValue] forKey:key];
            [UD() synchronize]; // 先落盘再通知，启动/切换读到的必是新方式
            if([key isEqualToString:kTriggerType]||[key isEqualToString:kTriggerFingers]
               ||[key isEqualToString:kLanguage]||[key isEqualToString:kAppearance])
                LCUCSharedSetValues(@{key:vals[i]}); // 共享表同步，guest 立即读到新值
            if([key isEqualToString:kLanguage]){
                self.headerCache=nil; // 分组头文案缓存失效，整表按新语言重建
                [self refreshNotifStatus];
            }
            if([key isEqualToString:kAppearance])LCUCApplyAppearance(self.navigationController);
            if([key isEqualToString:kTriggerType]||[key isEqualToString:kTriggerFingers]
               ||[key isEqualToString:kFloatStyle]||[key isEqualToString:kFloatSize]
               ||[key isEqualToString:kFloatAlpha]||[key isEqualToString:kFloatDockDelay])
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
            if([key isEqualToString:kTriggerType]){
                self.cachedItems=nil; // 触发方式变了行集变，先清缓存再刷组
                @try{[self.tableView reloadSections:[NSIndexSet indexSetWithIndex:4]
                    withRowAnimation:UITableViewRowAnimationAutomatic];}
                @catch(NSException *e){[self reload];}
            }else [self reload];
            // 改间隔立即按新间隔判定一次：已到期就自动检，未到期日志记下次时间
            if([key isEqualToString:kInterval])MaybeAutoCheck(LCUC_L(@"间隔变更"),^{ [self reload]; });
            }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView=cell; ac.popoverPresentationController.sourceRect=cell.bounds; ac.popoverPresentationController.permittedArrowDirections=0;
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)validateToken{
    NSString *token=KeychainGet(@"github-token");
    [[NSURLSession.sharedSession dataTaskWithRequest:GitHubRequest(@"https://api.github.com/rate_limit") completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
        NSString *info;
        if(data&&!err){
            NSDictionary *json=SafeDict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
            NSDictionary *core=SafeDict(SafeDict(json[@"resources"])[@"core"]);
            if(!core.count)core=nil;
            NSInteger code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
            if(core)info=[NSString stringWithFormat:LCUC_L(@"%@ 剩%@/%@"),
                token.length?(code==200?LCUC_L(@"有效"):LCUC_L(@"无效")):LCUC_L(@"未填token"),core[@"remaining"],core[@"limit"]];
            else info=[NSString stringWithFormat:@"HTTP%ld",(long)code];
        }else info=err.localizedDescription?:LCUC_L(@"请求失败");
        dispatch_async(dispatch_get_main_queue(),^{
            [UD() setObject:info forKey:kTokenInfo]; [self reload];
            UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"Token / 额度") message:info preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        });
    }] resume];
}
- (void)showSources{
    NSArray *extra=SafeArray([UD() objectForKey:kExtraSources]);
    NSArray *disabled=SafeArray([UD() objectForKey:kDisabledSources]);
    id stored=LCUCHostSources();
    NSMutableArray *lc=[NSMutableArray array];
    if([stored isKindOfClass:NSArray.class])for(id u in stored)if([u isKindOfClass:NSString.class])[lc addObject:u];
    NSMutableString *msg=[NSMutableString stringWithString:LCUC_L(@"LC 已添加源:\n")];
    if(!lc.count)[msg appendString:LCUC_L(@"（无）\n")];
    for(NSString *u in lc)[msg appendFormat:@"%@%@\n",[disabled containsObject:u]?LCUC_L(@"[已停用] "):@"",u];
    [msg appendString:LCUC_L(@"\n插件额外源:\n")];
    if(!extra.count)[msg appendString:LCUC_L(@"（无）\n")];
    for(NSString *u in extra)[msg appendFormat:@"%@%@\n",[disabled containsObject:u]?LCUC_L(@"[已停用] "):@"",u];
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"源管理") message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"添加源地址") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){[self addSource];}]];
    NSMutableArray *all=[[lc arrayByAddingObjectsFromArray:extra] mutableCopy];
    if(all.count)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"停用/恢复某个源") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        UIAlertController *pick=[UIAlertController alertControllerWithTitle:LCUC_L(@"选择源") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        for(NSString *u in all)
            [pick addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ %@",[disabled containsObject:u]?LCUC_L(@"恢复"):LCUC_L(@"停用"),u] style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
                NSMutableArray *d=[disabled mutableCopy];
                if([d containsObject:u])[d removeObject:u];else[d addObject:u];
                [UD() setObject:d forKey:kDisabledSources];[self reload];}]];
        [pick addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        pick.popoverPresentationController.sourceView=self.view;pick.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);pick.popoverPresentationController.permittedArrowDirections=0;
        [self presentViewController:pick animated:YES completion:nil];}]];
    if(extra.count)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"删除全部额外源") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [UD() removeObjectForKey:kExtraSources];[self reload];}]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"关闭") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)addSource{
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"添加源地址")
        message:LCUC_L(@"AltStore/SideStore 源 JSON 地址") preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){tf.placeholder=@"https://…/source.json";tf.keyboardType=UIKeyboardTypeURL;}];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"添加并检测") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *u=[ac.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSURL *su=[NSURL URLWithString:u];
        if(su&&[@[@"http",@"https"] containsObject:su.scheme.lowercaseString?:@""]){
            NSMutableArray *arr=[SafeArray([UD() objectForKey:kExtraSources]) mutableCopy];
            if(![arr containsObject:u])[arr addObject:u];
            [UD() setObject:arr forKey:kExtraSources];
            NSMutableArray *dis=[SafeArray([UD() objectForKey:kDisabledSources]) mutableCopy];
            if([dis containsObject:u]){[dis removeObject:u];[UD() setObject:dis forKey:kDisabledSources];}
            CheckUpdates(YES,@"手动",^{ [self reload]; });
        }else{
            UIAlertController *bad=[UIAlertController alertControllerWithTitle:LCUC_L(@"源地址无效")
                message:LCUC_L(@"请填 http/https 源 JSON 地址") preferredStyle:UIAlertControllerStyleAlert];
            [bad addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:bad animated:YES completion:nil];
        }}]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)showIgnored{
    NSDictionary *ig=SafeDict([UD() objectForKey:kIgnored]);
    NSMutableString *msg=[NSMutableString string];
    if(!ig.count)[msg appendString:LCUC_L(@"（无忽略项）")];
    for(NSString *bid in ig)[msg appendFormat:LCUC_L(@"%@ 忽略 %@\n"),bid,ig[bid]];
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"忽略列表") message:msg preferredStyle:UIAlertControllerStyleAlert];
    for(NSString *bid in ig.allKeys)[ac addAction:[UIAlertAction
        actionWithTitle:[NSString stringWithFormat:LCUC_L(@"恢复提醒：%@"),bid] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSMutableDictionary *m=[IgnoredVersions() mutableCopy]; [m removeObjectForKey:bid];
        [UD() setObject:m forKey:kIgnored]; [UD() synchronize];
        CheckUpdates(YES,@"手动",^{ [self reload]; });}]];
    if(ig.count)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"全部恢复提醒") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [UD() removeObjectForKey:kIgnored];CheckUpdates(YES,@"手动",^{ [self reload]; });}]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"关闭") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)presentSelfUpdateAlert{
    NSString *notes=CleanReleaseNotes(gSelfNotes,700);
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"LCUpdateChecker 有新版本")
        message:[NSString stringWithFormat:LCUC_L(@"当前 %@ → 最新 %@\n\n更新内容：\n%@\n\n点「下载并自动替换」后会自动覆盖 Tweaks 文件夹里的 LCUpdateChecker.dylib，你只需再点几下签名、重启 LiveContainer 生效。"),
            LCUC_VERSION,gSelfLatestVersion,notes?:LCUC_L(@"（Release 未提供更新说明）")]
        preferredStyle:UIAlertControllerStyleAlert];
    if(gSelfDownloadURL.length)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"下载并自动替换") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        DownloadSelfUpdate();}]];
    else if(gSelfReleaseURL.length)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"打开 Release") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:gSelfReleaseURL] options:@{} completionHandler:nil];}]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"查看更新说明") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        UIAlertController *d=[UIAlertController alertControllerWithTitle:[NSString stringWithFormat:LCUC_L(@"v%@ 更新说明"),gSelfLatestVersion]
            message:CleanReleaseNotes(gSelfNotes,0)?:LCUC_L(@"（Release 未提供更新说明）") preferredStyle:UIAlertControllerStyleAlert];
        [d addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:d animated:YES completion:nil];}]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"重新检查") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        CheckSelfUpdate(^{ [self reload]; });}]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)showSelfUpdate{
    if(gSelfChecking){
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"正在检查本体更新…")
            message:LCUC_L(@"正在请求 GitHub Release，请稍候。") preferredStyle:UIAlertControllerStyleAlert];
        [self presentViewController:ac animated:YES completion:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1200*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            [ac dismissViewControllerAnimated:YES completion:nil];});
        return;
    }
    if(SelfUpdateAvailable()){ [self presentSelfUpdateAlert]; return; }
    CheckSelfUpdate(^{
        [self reload];
        if(SelfUpdateAvailable())[self presentSelfUpdateAlert];
        else{
            UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"本体已是最新")
                message:[NSString stringWithFormat:LCUC_L(@"当前版本 %@，没有检测到更新的 GitHub Release。"),LCUC_VERSION]
                preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        }
    });
}
- (void)editFloatCustomURLFrom:(UIViewController*)presenter{
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"自定义形象地址")
        message:LCUC_L(@"填 https 图片直链（透明 PNG 最佳，≤5MB）。保存后自动下载缓存，并切换为自定义形象；透明底直接显示，无背景圆。")
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
        tf.placeholder=@"https://…/avatar.png"; tf.keyboardType=UIKeyboardTypeURL;
        tf.autocapitalizationType=UITextAutocapitalizationTypeNone;
        tf.text=SafeString([UD() objectForKey:kFloatCustomURL]);}];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"保存并下载") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *u=[ac.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if(!u.length){ // 空地址=清除自定义，恢复默认形象，不再切到自定义后下载失败
            [UD() removeObjectForKey:kFloatCustomURL];
            NSString *path=FloatCustomCachePath();
            if(path)[NSFileManager.defaultManager removeItemAtPath:path error:nil];
            if(FloatStyle()==5)[UD() setInteger:0 forKey:kFloatStyle];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
            [self reload]; return;
        }
        [UD() setObject:u forKey:kFloatCustomURL];
        [UD() setInteger:5 forKey:kFloatStyle];
        [self reload];
        DownloadFloatCustomImage(u,^(BOOL ok,NSString *msg){
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
            [self reload];
            UIAlertController *r=[UIAlertController alertControllerWithTitle:ok?LCUC_L(@"已生效"):LCUC_L(@"下载失败")
                message:msg preferredStyle:UIAlertControllerStyleAlert];
            [r addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
            [presenter presentViewController:r animated:YES completion:nil];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"清除") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [UD() removeObjectForKey:kFloatCustomURL];
        NSString *path=FloatCustomCachePath();
        if(path)[NSFileManager.defaultManager removeItemAtPath:path error:nil];
        if(FloatStyle()==5)[UD() setInteger:0 forKey:kFloatStyle];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
        [self reload];}]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:ac animated:YES completion:nil];
}
- (void)tableView:(UITableView*)t didSelectRowAtIndexPath:(NSIndexPath*)ip{
    [t deselectRowAtIndexPath:ip animated:YES];
    [self flushPendingReload]; // 点击先落 pending reload 防行错位
    if(ip.section==1&&ip.row<(NSInteger)SortedUpdates().count){
        LCUCUpdate *up=SortedUpdates()[ip.row];
        [LCUCBadgeHandler.shared showMenuForBid:up.bundleId];
        return;
    }
    NSInteger item=[self itemForIndexPath:ip];
    if(item<0||item>=100)return;
    UITableViewCell *cell=[t cellForRowAtIndexPath:ip];
    if(item==1)[self pick:LCUC_L(@"触发方式") opts:@[LCUC_L(@"多指点按"),LCUC_L(@"长按（指数见下一项）"),LCUC_L(@"摇一摇"),LCUC_L(@"桌面宠物")] vals:@[@0,@1,@2,@3] key:kTriggerType cell:cell];
    if(item==2)[self pick:LCUC_L(@"触发指数") opts:@[LCUC_L(@"2 指"),LCUC_L(@"3 指（默认）"),LCUC_L(@"4 指"),LCUC_L(@"5 指")] vals:@[@2,@3,@4,@5] key:kTriggerFingers cell:cell];
    if(item==3)[self pick:LCUC_L(@"检测间隔") opts:@[LCUC_L(@"1 小时"),LCUC_L(@"3 小时"),LCUC_L(@"6 小时"),LCUC_L(@"12 小时"),LCUC_L(@"24 小时"),LCUC_L(@"手动")] vals:@[@1,@3,@6,@12,@24,@0] key:kInterval cell:cell];
    if(item==6){
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:@"GitHub Token"
            message:LCUC_L(@"填你自己的 token 提高 API 额度（5000次/小时），只存本机钥匙串。获取：github.com/settings/tokens")
            preferredStyle:UIAlertControllerStyleAlert];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
            tf.placeholder=@"ghp_… / github_pat_…"; tf.secureTextEntry=YES;
            tf.text=KeychainGet(@"github-token");}];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"保存并验证") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            NSString *_tk=[ac.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            BOOL saved=KeychainSet(@"github-token",_tk);
            if(saved)[UD() setBool:_tk.length>0 forKey:@"LCUC.tokenSet"]; // 写失败不丢旧 token 标记
            [self reload];[self validateToken];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"清除") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
            KeychainSet(@"github-token",nil);[UD() setBool:NO forKey:@"LCUC.tokenSet"];[UD() removeObjectForKey:kTokenInfo];[self reload];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }
    if(item==7)[self validateToken];
    if(item==8)[self showSources];
    if(item==9)[self showBindings];
    if(item==10)[self showIgnored];
    if(item==13)[self testNotification];
    if(item==14)[self showDiag];
    if(item==30)[self confirmResetDefaults];
    if(item==15)CheckUpdates(YES,@"手动",^{ [self reload]; });
    if(item==16){
        LCUCThemeSettingsVC *appearance=[LCUCThemeSettingsVC new];
        __weak typeof(self) weakSelf=self;
        appearance.editCustomImage=^(UIViewController *presenter){
            [weakSelf editFloatCustomURLFrom:presenter];
        };
        appearance.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever;
        [self.navigationController pushViewController:appearance animated:YES];
    }
    // 18/19/20 为滑块行，拖动即生效，不弹选择器
    if(item==22)[self showSelfUpdate];
    if(item==24){
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"退出安全模式")
            message:LCUC_L(@"上次启动初始化未完成，本次已暂停自动检测与红点 hook（手动立即检测不受影响）。退出后重启 LiveContainer 恢复全部功能。")
            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"退出并清除标记") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            gSafeMode=NO; [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"LCUC.starting"];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{[UD() synchronize];});
            LCUC_LOG(@"safe mode exited manually");
            [self reload];
            UIAlertController *ok=[UIAlertController alertControllerWithTitle:LCUC_L(@"已退出安全模式")
                message:LCUC_L(@"请重启 LiveContainer，自动检测与红点标记恢复。手动立即检测现在即可用。")
                preferredStyle:UIAlertControllerStyleAlert];
            [ok addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:ok animated:YES completion:nil];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }
}
@end

// ---------- 桌面宠物形象（全身卡通，程序绘制多帧动画，不打包官方素材） ----------
static NSString *FloatCustomCachePath(void){
    NSString *docs=LCUCDocuments();
    NSString *p=LCUCCustomAvatarPath(docs);
    if(p)[NSFileManager.defaultManager createDirectoryAtPath:p.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    return p;
}
static UIImage *gFloatCustomCache; static NSString *gFloatCustomCacheKey;
static UIImage *DownscaledImage(NSData *d,CGFloat maxPx){
    if(!d.length)return nil;
    CGImageSourceRef src=CGImageSourceCreateWithData((__bridge CFDataRef)d,NULL);
    if(!src)return nil;
    NSDictionary *opts=@{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (id)kCGImageSourceThumbnailMaxPixelSize:@(maxPx),
        (id)kCGImageSourceCreateThumbnailWithTransform:@YES};
    CGImageRef cg=CGImageSourceCreateThumbnailAtIndex(src,0,(__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if(!cg)return nil;
    UIImage *img=[UIImage imageWithCGImage:cg]; CGImageRelease(cg);
    return img;
}
static UIImage *FloatCustomImage(void){
    NSString *path=FloatCustomCachePath(); if(!path)return nil;
    NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if(!attrs){gFloatCustomCache=nil;gFloatCustomCacheKey=nil;return nil;}
    NSString *key=[NSString stringWithFormat:@"%@-%@",attrs[NSFileModificationDate],attrs[NSFileSize]];
    if(gFloatCustomCache&&[key isEqualToString:gFloatCustomCacheKey])return gFloatCustomCache;
    NSData *d=[NSData dataWithContentsOfFile:path]; if(!d.length)return nil;
    gFloatCustomCache=DownscaledImage(d,336); // 降采样到显示所需尺寸，省内存
    gFloatCustomCacheKey=gFloatCustomCache?key:nil;
    return gFloatCustomCache;
}
static void DownloadFloatCustomImage(NSString *urlStr,void(^done)(BOOL ok,NSString *msg)){
    NSURL *url=[NSURL URLWithString:SafeStringOr(urlStr,@"")];
    if(!url||![@[@"http",@"https"] containsObject:url.scheme.lowercaseString?:@""]){
        if(done)done(NO,LCUC_L(@"地址无效，请填 http/https 图片直链")); return;
    }
    NSURLSessionConfiguration *cfg=[NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest=15;
    NSURLSession *ses=[NSURLSession sessionWithConfiguration:cfg];
    [[ses dataTaskWithURL:url completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
        BOOL ok=NO; NSString *msg=nil;
        @try{
            NSInteger code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
            if(err)msg=err.localizedDescription;
            else if(code>=400)msg=[NSString stringWithFormat:@"HTTP %ld",(long)code];
            else if(data.length>5*1024*1024)msg=LCUC_L(@"图片超过 5MB，请换小一点的");
            else if(!data.length||!DownscaledImage(data,64))msg=LCUC_L(@"下载内容不是图片，请填图片直链（透明 PNG 最佳）");
            else{
                NSString *path=FloatCustomCachePath();
                ok=path&&[data writeToFile:path atomically:YES];
                msg=ok?LCUC_L(@"自定义形象已下载并缓存"):LCUC_L(@"缓存写入失败");
            }
        }@catch(NSException *e){msg=e.reason?:LCUC_L(@"下载异常");}
        LCUC_LOG(@"float custom image ok=%d %@",ok,msg?:@"-");
        if(done)dispatch_async(dispatch_get_main_queue(),^{done(ok,msg);});
        [ses finishTasksAndInvalidate];
    }] resume];
}
// ---------- 启动 / 触发 ----------
@interface LCUCFloatButton : UIButton @end
@implementation LCUCFloatButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent*)event{
    // 完整贴边主题模式：热区严格跟随当前帧 hitBox 与窗口内 >=44x44pt 补足框，不沿整条屏边拦截宿主触摸
    if([LCUCThemeRuntimeController shared].isControllingButton){
        CGRect hr=[LCUCThemeRuntimeController shared].activeHitRectInButton;
        if(!CGRectIsEmpty(hr))return CGRectContainsPoint(hr,point);
    }
    // 旧形象：靠边只留40%可见，扩大点按热区方便点出
    return CGRectContainsPoint(CGRectInset(self.bounds,-14,-10),point);
}
@end
// ---------- 哆啦A梦（默认形象）：程序绘制精细全身动态，不打包官方素材 ----------
// 角色 © 藤子·F·不二雄 / 藤子制作 / 小学馆，本插件为非商业同人致敬绘制，致谢见 README。
static void DoraEllipse(CGContextRef c,CGRect r,UIColor *fill,UIColor *stroke,CGFloat lw){
    CGContextSaveGState(c);
    if(fill){[fill setFill]; CGContextFillEllipseInRect(c,r);}
    if(stroke){[stroke setStroke]; CGContextSetLineWidth(c,lw); CGContextStrokeEllipseInRect(c,r);}
    CGContextRestoreGState(c);
}
static void DoraLine(CGContextRef c,CGPoint a,CGPoint b,UIColor *col,CGFloat lw){
    CGContextSaveGState(c); [col setStroke]; CGContextSetLineWidth(c,lw);
    CGContextSetLineCap(c,kCGLineCapRound);
    CGContextMoveToPoint(c,a.x,a.y); CGContextAddLineToPoint(c,b.x,b.y); CGContextStrokePath(c);
    CGContextRestoreGState(c);
}
static void DoraArc(CGContextRef c,CGPoint a,CGPoint ctrl,CGPoint b,UIColor *col,CGFloat lw){
    CGContextSaveGState(c); [col setStroke]; CGContextSetLineWidth(c,lw);
    CGContextSetLineCap(c,kCGLineCapRound);
    CGContextMoveToPoint(c,a.x,a.y); CGContextAddQuadCurveToPoint(c,ctrl.x,ctrl.y,b.x,b.y);
    CGContextStrokePath(c); CGContextRestoreGState(c);
}
static UIImage *DoraemonFrame(NSInteger idx,NSInteger total){
    CGFloat S=288; double ph=(double)idx/total; double t=ph*2*M_PI;
    NSInteger seg=(NSInteger)(ph*4)%4;              // 0起飞 1挥手 2跳舞 3蹦跳开心
    double sp=ph*4-seg;                              // 段内进度
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(S,S),NO,1);
    CGContextRef c=UIGraphicsGetCurrentContext();
    UIColor *blue=[UIColor colorWithRed:0.00 green:0.62 blue:0.92 alpha:1];
    UIColor *blueD=[UIColor colorWithRed:0.00 green:0.45 blue:0.78 alpha:1];
    UIColor *ink=[UIColor colorWithRed:0.09 green:0.11 blue:0.17 alpha:1];
    UIColor *white=UIColor.whiteColor;
    UIColor *red=[UIColor colorWithRed:0.93 green:0.18 blue:0.22 alpha:1];
    CGFloat bob=0, tilt=0, squash=1;
    if(seg==0){bob=sin(t*4)*6; tilt=-0.07+sin(t*4)*0.03;}
    else if(seg==1){bob=sin(t*4)*3; tilt=sin(t*4)*0.02;}
    else if(seg==2){bob=-fabs(sin(t*6))*7; tilt=sin(t*6)*0.09;}
    else {double j=fabs(sin(sp*M_PI*2)); bob=-j*16; squash=1-j*0.04; tilt=sin(t*4)*0.04;}
    CGContextTranslateCTM(c,S/2,S/2+bob); CGContextRotateCTM(c,tilt);
    CGContextScaleCTM(c,2-squash>1.04?1.04:2-squash,squash); CGContextTranslateCTM(c,-S/2,-S/2);
    // 尾巴红球
    CGFloat tailX=96+sin(t*6)*6;
    DoraLine(c,CGPointMake(108,224),CGPointMake(tailX,234),blueD,7);
    DoraEllipse(c,CGRectMake(tailX-10,224,20,20),red,ink,2.5);
    // 脚：起飞交替蹬 / 跳舞踏步 / 蹦跳收腿
    CGFloat kL=0,kR=0;
    if(seg==0){kL=sin(t*8)*9;kR=sin(t*8+M_PI)*9;}
    else if(seg==2){kL=-MAX(0,sin(t*6))*8;kR=-MAX(0,sin(t*6+M_PI))*8;}
    else if(seg==3){kL=kR=-fabs(sin(sp*M_PI*2))*10;}
    DoraEllipse(c,CGRectMake(90,240+kL,56,28),white,ink,3);
    DoraEllipse(c,CGRectMake(142,240+kR,56,28),white,ink,3);
    // 身体+肚皮+口袋
    DoraEllipse(c,CGRectMake(94,170,100,84),blue,ink,3.5);
    DoraEllipse(c,CGRectMake(108,184,72,64),white,ink,3);
    CGContextSaveGState(c); [white setFill]; [ink setStroke]; CGContextSetLineWidth(c,3);
    CGContextMoveToPoint(c,120,218); CGContextAddLineToPoint(c,168,218);
    CGContextAddArc(c,144,218,24,0,M_PI,0); CGContextClosePath(c);
    CGContextDrawPath(c,kCGPathFillStroke); CGContextRestoreGState(c);
    // 手臂多元动作
    CGPoint lh,rh;
    if(seg==0){lh=CGPointMake(56,222+sin(t*8)*10); rh=CGPointMake(232,222+sin(t*8+M_PI)*10);}       // 划水飞
    else if(seg==1){lh=CGPointMake(62,224+sin(t*4)*4); rh=CGPointMake(234,132+sin(t*10)*13);}      // 右手挥手
    else if(seg==2){lh=CGPointMake(54,150+sin(t*6)*22); rh=CGPointMake(234,150+sin(t*6+M_PI)*22);} // 跳舞摆臂
    else {lh=CGPointMake(58,138); rh=CGPointMake(230,138);}                                          // 双手举高
    DoraLine(c,CGPointMake(102,198),lh,blue,19);
    DoraLine(c,CGPointMake(186,198),rh,blue,19);
    DoraEllipse(c,CGRectMake(lh.x-17,lh.y-17,34,34),white,ink,3);
    DoraEllipse(c,CGRectMake(rh.x-17,rh.y-17,34,34),white,ink,3);
    // 头（大而圆）+ 脸（白椭圆占下半）
    DoraEllipse(c,CGRectMake(60,26,168,156),blue,ink,4);
    CGContextSaveGState(c);
    CGContextAddEllipseInRect(c,CGRectMake(60,26,168,156)); CGContextClip(c);
    CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();
    CGFloat comps[]={0.45,0.85,1.0,0.45, 0.0,0.62,0.92,0.0};
    CGGradientRef gr=CGGradientCreateWithColorComponents(cs,comps,NULL,2);
    CGContextDrawLinearGradient(c,gr,CGPointMake(80,26),CGPointMake(210,182),0);
    CGGradientRelease(gr); CGColorSpaceRelease(cs);
    CGContextRestoreGState(c);
    DoraEllipse(c,CGRectMake(78,64,132,114),white,ink,3);
    // 眼睛：竖椭圆中线相贴（真实比例）；眨眼/开心闭眼/眨一只
    BOOL blink=(idx%24>=22);
    BOOL happy=(seg==3);
    BOOL wink=(seg==2&&sp>0.5);
    if(happy||blink){
        DoraArc(c,CGPointMake(116,92),CGPointMake(129,78),CGPointMake(142,92),ink,4.5);
        DoraArc(c,CGPointMake(146,92),CGPointMake(159,78),CGPointMake(172,92),ink,4.5);
    }else{
        DoraEllipse(c,CGRectMake(116,58,28,44),white,ink,3);
        if(wink) DoraArc(c,CGPointMake(148,84),CGPointMake(160,94),CGPointMake(172,84),ink,4.5);
        else DoraEllipse(c,CGRectMake(144,58,28,44),white,ink,3);
        CGFloat look=(seg==1?3:sin(t*2)*2.5);
        DoraEllipse(c,CGRectMake(126+look,80,11,17),ink,nil,0);
        if(!wink)DoraEllipse(c,CGRectMake(154+look,80,11,17),ink,nil,0);
        DoraEllipse(c,CGRectMake(129+look,82,4,6),white,nil,0);
        if(!wink)DoraEllipse(c,CGRectMake(157+look,82,4,6),white,nil,0);
    }
    // 鼻子+人中
    DoraEllipse(c,CGRectMake(134,102,20,18),red,ink,3);
    DoraEllipse(c,CGRectMake(138,105,6,5),[UIColor colorWithWhite:1 alpha:0.8],nil,0);
    DoraLine(c,CGPointMake(144,120),CGPointMake(144,132),ink,3);
    // 笑容真实：宽弧线为主，张嘴只小开不夸张
    if(seg==1||seg==3){ // 开心小张嘴：上沿弧+下唇弧，舌头只露一点
        CGContextSaveGState(c);
        [[UIColor colorWithRed:0.55 green:0.12 blue:0.16 alpha:1] setFill];
        [ink setStroke]; CGContextSetLineWidth(c,3.5); CGContextSetLineCap(c,kCGLineCapRound);
        CGContextMoveToPoint(c,110,134);
        CGContextAddQuadCurveToPoint(c,144,168,178,134);
        CGContextAddQuadCurveToPoint(c,144,148,110,134);
        CGContextClosePath(c); CGContextDrawPath(c,kCGPathFillStroke);
        CGContextClip(c);
        DoraEllipse(c,CGRectMake(128,150,32,16),[UIColor colorWithRed:0.98 green:0.50 blue:0.58 alpha:1],nil,0);
        CGContextRestoreGState(c);
    }else if(seg==2&&sp>0.5){ // 跳舞惊喜小圆嘴
        DoraEllipse(c,CGRectMake(136,138,16,18),[UIColor colorWithRed:0.55 green:0.12 blue:0.16 alpha:1],ink,3);
    }else{ // 经典宽笑弧线，嘴角上扬
        DoraArc(c,CGPointMake(100,130),CGPointMake(144,166),CGPointMake(188,130),ink,4);
        DoraLine(c,CGPointMake(100,130),CGPointMake(95,124),ink,3.5);
        DoraLine(c,CGPointMake(188,130),CGPointMake(193,124),ink,3.5);
    }
    // 胡须 3+3（从鼻侧向外，不压嘴）
    for(int i=0;i<3;i++){
        CGFloat y=112+i*14, dy=(i-1)*7;
        DoraLine(c,CGPointMake(116,y),CGPointMake(80,y+dy),ink,2.6);
        DoraLine(c,CGPointMake(172,y),CGPointMake(208,y+dy),ink,2.6);
    }
    // 项圈+铃铛
    CGContextSaveGState(c); [red setFill]; [ink setStroke]; CGContextSetLineWidth(c,2.5);
    CGContextAddRect(c,CGRectMake(106,178,76,12)); CGContextDrawPath(c,kCGPathFillStroke);
    CGContextRestoreGState(c);
    CGFloat bellX=144+sin(t*6)*3;
    DoraEllipse(c,CGRectMake(bellX-12,188,24,24),[UIColor colorWithRed:1 green:0.80 blue:0.16 alpha:1],ink,3);
    DoraLine(c,CGPointMake(bellX-11,199),CGPointMake(bellX+11,199),ink,2.5);
    DoraEllipse(c,CGRectMake(bellX-3,201,6,6),ink,nil,0);
    DoraEllipse(c,CGRectMake(bellX-7,192,6,4),[UIColor colorWithWhite:1 alpha:0.85],nil,0);
    // 竹蜻蜓（起飞段转得最快，其余慢转）
    DoraLine(c,CGPointMake(144,30),CGPointMake(144,14),ink,5);
    double spin=t*(seg==0?10:4);
    for(int k=2;k>=0;k--){
        double a=spin-k*0.5;
        CGFloat w=fabs(cos(a))*62+8;
        CGFloat alpha=k==0?1:(k==1?0.32:0.15);
        UIColor *blade=[[UIColor colorWithRed:0.98 green:0.84 blue:0.28 alpha:1] colorWithAlphaComponent:alpha];
        DoraEllipse(c,CGRectMake(144-w,4-k*1,w*2,12),blade,k==0?ink:nil,2.5);
    }
    DoraEllipse(c,CGRectMake(137,3,14,14),red,ink,2.5);
    // 音符（跳舞段）
    if(seg==2){
        UIColor *note=[UIColor colorWithRed:0.95 green:0.35 blue:0.55 alpha:0.9];
        CGFloat ny=92-sin(sp*M_PI)*18;
        DoraEllipse(c,CGRectMake(36,ny,14,11),note,nil,0);
        DoraLine(c,CGPointMake(49,ny+2),CGPointMake(49,ny-20),note,3.5);
        DoraLine(c,CGPointMake(49,ny-20),CGPointMake(60,ny-15),note,3.5);
    }
    UIImage *img=UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}
static NSArray<UIImage*> *DoraemonFrames(void){ // 72 帧预绘制缓存复用（4 段动作），播放零绘制
    static NSArray *frames; static dispatch_once_t once;
    dispatch_once(&once,^{
        NSMutableArray *out=[NSMutableArray arrayWithCapacity:72];
        for(NSInteger i=0;i<72;i++){UIImage *f=DoraemonFrame(i,72); if(f)[out addObject:f];}
        frames=[out copy];
    });
    return frames;
}
@interface LCUCManager : NSObject <UIGestureRecognizerDelegate,UIAdaptivePresentationControllerDelegate>
@property UIButton *floatBtn;
@property BOOL floatDocked;      // 已靠边隐藏（只留 20% 可见+虚化）
@property BOOL floatOnLeft;      // 靠左边还是右边
@property NSTimer *floatDockTimer;
@property CGPoint floatDragStart; // 拖拽起始中心，translation 叠加保证丝滑跟手
@property NSString *lastFloatState; // 状态未变不重建动画，省主线程
@property UIImageView *petFront; // 单层硬切原生帧：双层交叉淡化会叠影重影，已删
@property NSArray<UIImage*> *petFrames;
@property NSInteger petIdx;
@property NSTimer *petTimer,*floatPeekTimer;
@property NSTimeInterval petInterval,petFade;
@property BOOL floatPeeking;
@property BOOL floatDragging;
@property NSTimeInterval floatTouchBeganAt;
@property BOOL floatHoldFired;
@property NSUInteger floatTouchGeneration;
@property NSTimer *petClaimTimer;
@property BOOL floatHiddenByClaim;
@property BOOL settingsOpen;
@property CGPoint floatTouchStartPoint;
- (void)installGesture:(BOOL)force;
- (void)refreshFloatState;
- (void)updatePetVisibility;
- (void)removePetCompletely;
- (void)petClaimTick;
- (void)applyFloatParams:(BOOL)redraw;
- (void)stopFloatAnimations;
- (void)setPetFrames:(NSArray<UIImage*>*)frames interval:(NSTimeInterval)iv fade:(NSTimeInterval)fd;
- (void)cancelFloatPeek;
@end
static NSDictionary *LCUCFloatPreferences(void){
    NSArray *keys=@[kTriggerType,kTriggerFingers,kFloatStyle,kFloatSize,kFloatAlpha,kFloatDockDelay,
                    kFloatPos,kFloatCustomURL,kLCUCStyle8Mode,kLCUCSelectedThemeId,
                    kFloatPeekInterval,kLCUCThemeAutoPeek,kLCUCActivityFrequencyKey,kLCUCThemeCacheFolder,kLCUCThemeDirectory,kLCUCThemeFolder];
    NSMutableDictionary *values=[NSMutableDictionary dictionary];
    for(NSString *key in keys)values[key]=[UD() objectForKey:key];
    return values;
}

@implementation LCUCManager
+ (instancetype)shared{static id s;static dispatch_once_t t;dispatch_once(&t,^{s=[self new];});return s;}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)o{return YES;}
- (void)openSettings{
    if(self.settingsOpen)return; // 防 picker 上叠开第二层设置
    UIViewController *top=TopVC();
    if([top isKindOfClass:UIAlertController.class])return; // 弹窗在前台时不叠加 present
    if([top isKindOfClass:UINavigationController.class])
        for(UIViewController *vc in ((UINavigationController*)top).viewControllers)
            if([vc isKindOfClass:LCUCSettingsVC.class])return; // 已在设置栈内不叠开
    if(!top)return; // 无可呈现 VC 时不先隐藏宠物/停时钟再 present 失败
    UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:[LCUCSettingsVC new]]; LCUCApplyAppearance(nav);
    nav.presentationController.delegate=self; // 下滑关闭也走恢复（子页下滑时根页收不到 viewDidDisappear，宠物曾永久隐藏）
    // 设置打开时隐藏桌面宠物，不再压在列表右侧重叠；关闭后按认领/触发状态重算可见性
    static dispatch_once_t once; dispatch_once(&once,^{
        [NSNotificationCenter.defaultCenter addObserverForName:@"LCUCSettingsClosed" object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                LCUCManager *m=LCUCManager.shared;
                if([m settingsInHierarchy])return; // 双发/内层关闭时外层还在，不提前恢复宠物
                m.settingsOpen=NO; // 旧版只置 YES 不复位：关设置后重建宠物被永久隐藏
                [[LCUCThemeRuntimeController shared] resumeAfterSettings];
                [m petClaimTick];   // 先按 guest 认领重算，防关设置瞬间双显
                [m updatePetVisibility];
                [m refreshFloatState]; // 恢复帧时钟（旧版关设置后卡通静止）
                if(m.floatBtn&&!m.floatDocked&&![LCUCThemeRuntimeController shared].isControllingButton)m.floatBtn.alpha=1;
                if(m.floatDocked&&m.floatBtn&&![LCUCThemeRuntimeController shared].isControllingButton){
                    CGFloat sz=FloatSize(); UIWindow *w=KeyWindow();
                    if(w)m.floatBtn.center=CGPointMake(m.floatOnLeft?sz*0.1:w.bounds.size.width-sz*0.1,m.floatBtn.center.y);
                    m.floatBtn.alpha=FloatDockAlpha(); // 设置里改的大小/透明度关设置即生效
                }
                if(m.floatDocked)[m scheduleFloatPeek]; else [m scheduleFloatDock]; // 开设置停掉的靠边/探头计时恢复，防淡在边上不见
            }];});
    self.settingsOpen=YES;
    [self updatePetVisibility];
    [self.petTimer invalidate]; self.petTimer=nil; // 设置打开暂停帧时钟，不空转
    [self.floatDockTimer invalidate]; self.floatDockTimer=nil;
    [self cancelFloatPeek];
    [[LCUCThemeRuntimeController shared] suspendForSettings]; // 贴边主题动画一并停
    [top presentViewController:nav animated:YES completion:^{
        if(!nav.presentingViewController){self.settingsOpen=NO;[[LCUCThemeRuntimeController shared] resumeAfterSettings];[self updatePetVisibility];[self refreshFloatState];}
    }];
}
- (void)presentationControllerDidDismiss:(UIPresentationController*)pc{
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCSettingsClosed" object:nil];
}
- (BOOL)settingsInHierarchy{
    UIViewController *vc=KeyWindow().rootViewController;
    if(!vc)return YES; // 窗口未就绪不误判关闭
    while(vc){
        if([vc isKindOfClass:UINavigationController.class])
            for(UIViewController *c in ((UINavigationController*)vc).viewControllers)
                if([c isKindOfClass:LCUCSettingsVC.class])return YES;
        if([vc isKindOfClass:LCUCSettingsVC.class])return YES;
        vc=vc.presentedViewController;
    }
    return NO;
}
- (void)triggered:(UIGestureRecognizer*)gr{
    if(gr.state!=UIGestureRecognizerStateEnded&&gr.state!=UIGestureRecognizerStateBegan)return;
    if([gr isKindOfClass:UILongPressGestureRecognizer.class]&&gr.state!=UIGestureRecognizerStateBegan)return;
    if([gr isKindOfClass:UITapGestureRecognizer.class]&&gr.state!=UIGestureRecognizerStateEnded)return;
    [self openSettings];
}
// 宠物可见性唯一出口：设置打开 / guest 认领中 / 非桌面宠物触发，任一成立即隐藏。
// 禁止各处直接 hidden=NO（旧版关设置无条件显示，与 guest 双显；认领过期恢复压设置列表）。
- (void)updatePetVisibility{
    if(!self.floatBtn)return;
    self.floatBtn.hidden=self.settingsOpen||self.floatHiddenByClaim||TriggerType()!=3;
}
// 完整移除宠物：detach 主题运行时+停全部计时器。触发切换共用，
// 旧版 guest 只 removeFromSuperview，主题仍 controlling 旧按钮，切回空白/静止。
- (void)removePetCompletely{
    [[LCUCThemeRuntimeController shared] detachFromButton];
    [self.floatDockTimer invalidate]; self.floatDockTimer=nil;
    [self cancelFloatPeek];
    [self.petTimer invalidate]; self.petTimer=nil; self.petFrames=nil; self.petFront=nil;
    [self.floatBtn removeFromSuperview]; self.floatBtn=nil; self.floatDocked=NO; self.lastFloatState=nil;
}
// 双宠物去重认领：多任务 guest 与 LC 本体是两个进程，各装一只就会同屏两只。
// guest 显示自定义宠物并每秒写认领心跳，host 见新鲜认领自动隐藏自己的；
// guest 关闭/退后台认领过期，host 自动恢复。同屏永远只一只。
- (void)petClaimTick{
    // 崩溃隔离+防重入：tick 在启动期/每 0.5s 跑，任何异常绝不能带崩 LC 本体
    static BOOL ticking=NO;
    if(ticking)return;
    ticking=YES;
    @try{ [self petClaimTickInner]; }
    @catch(NSException *e){ LCUC_LOG(@"petClaimTick exception: %@",e); }
    ticking=NO;
}
- (void)petClaimTickInner{
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    // 自愈：设置已不在层级但 settingsOpen 残留（下滑关闭漏通知）-> 立即恢复宠物动画
    if(self.settingsOpen&&![self settingsInHierarchy]){
        self.settingsOpen=NO;
        [[LCUCThemeRuntimeController shared] resumeAfterSettings];
        [self updatePetVisibility]; [self refreshFloatState];
        if(self.floatDocked)[self scheduleFloatPeek]; else [self scheduleFloatDock];
    }
    if(self.floatBtn&&!self.floatBtn.superview&&TriggerType()==3&&!self.settingsOpen)
        [self installGesture:YES]; // LC 换层级把宠物摘掉时补装
    // 自愈：宠物可见但画面为空/透明度残留（解码回调丢失、探头动画中断）-> 重刷
    if(self.floatBtn&&!self.floatBtn.hidden&&!self.settingsOpen&&TriggerType()==3){
        if(!self.floatDocked&&!self.floatDragging&&self.floatBtn.alpha<0.99&&![LCUCThemeRuntimeController shared].isControllingButton)self.floatBtn.alpha=1; // 主题贴边 alpha 由 runtime 管，不打穿
        if(self.petFront&&!self.petFront.image){self.lastFloatState=nil;[self refreshFloatState];}
    }
    if(LCUCIsGuestProcess()){
        [UD() synchronize]; // guest 每秒重读共享设置（形象/触发方式）
        if(TriggerType()!=3){
            if([SharedOrUD(@"LCUC.petGuestClaimId") integerValue]==(NSInteger)getpid()){
                LCUCSharedSetValues(@{@"LCUC.petGuestClaimAt":NSNull.null,@"LCUC.petGuestClaimId":NSNull.null});
                [UD() removeObjectForKey:@"LCUC.petGuestClaimAt"];
                [UD() removeObjectForKey:@"LCUC.petGuestClaimId"]; [UD() synchronize];
            }
            if(self.floatBtn)[self removePetCompletely];
            return;
        }
        if(UIApplication.sharedApplication.applicationState==UIApplicationStateActive){
            if(!self.floatBtn)[self installGesture:NO];
            LCUCSharedSetValues(@{@"LCUC.petGuestClaimAt":@(now),@"LCUC.petGuestClaimId":@((NSInteger)getpid())});
            [UD() setDouble:now forKey:@"LCUC.petGuestClaimAt"];
            [UD() setInteger:(NSInteger)getpid() forKey:@"LCUC.petGuestClaimId"];
            [UD() synchronize]; // 认领走共享文件：guest 的 defaults 本体读不到
        }
        return;
    }
    // host：guest 认领新鲜 -> 隐藏自己那只，保证同屏只一只
    if(!self.settingsOpen)LCUCSyncPetShared(); // 设置内跳过全量同步比对，关设置后恢复
    NSTimeInterval claim=[SharedOrUD(@"LCUC.petGuestClaimAt") doubleValue];
    NSInteger claimId=[SharedOrUD(@"LCUC.petGuestClaimId") integerValue];
    BOOL guestShowing=TriggerType()==3&&claim>0&&now>=claim&&now-claim<2.5&&claimId!=(NSInteger)getpid();
    if(guestShowing&&!self.floatHiddenByClaim){
        self.floatHiddenByClaim=YES; [self updatePetVisibility];
    }else if(!guestShowing&&self.floatHiddenByClaim){
        self.floatHiddenByClaim=NO;
    }
    [self updatePetVisibility];
    // 补装自愈：窗口未就绪时没装上，tick 补装，
    // 旧版 host tick 只改 hidden，宠物/触发手势缺失后永久缺失。
    if(!self.floatBtn&&TriggerType()==3&&KeyWindow())
        [self installGesture:NO];
    if(self.floatBtn&&!self.floatBtn.hidden&&self.floatBtn.superview&&
       self.floatBtn.superview.subviews.lastObject!=self.floatBtn)
        [self.floatBtn.superview bringSubviewToFront:self.floatBtn]; // guest 全屏盖住时拉回最前
}
- (void)startPetClaimTimer{
    if(self.petClaimTimer)return;
    self.petClaimTimer=[NSTimer timerWithTimeInterval:LCUCIsGuestProcess()?1.0:0.5
        repeats:YES block:^(NSTimer *t){ [LCUCManager.shared petClaimTick]; }];
    [NSRunLoop.mainRunLoop addTimer:self.petClaimTimer forMode:NSRunLoopCommonModes]; // 滚动列表时认领不停，防双宠物
    self.petClaimTimer.tolerance=0.2;
    // 首 tick 延迟 1 秒：启动期窗口/SwiftUI 层级未就绪就判定是 0.7.11 闪退嫌疑之一
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.0*NSEC_PER_SEC)),
                   dispatch_get_main_queue(),^{ [self petClaimTick]; });
}
- (void)installGesture:(BOOL)force{
    static NSDictionary *previous;
    NSDictionary *current=LCUCFloatPreferences();
    if(previous && ![previous isEqual:current]){
        force=YES;
        for(NSString *key in @[kLCUCThemeCacheFolder,kLCUCThemeDirectory,kLCUCThemeFolder]){
            if([previous[key] ?: @"" isEqual:current[key] ?: @""])continue;
            @synchronized(LCUCThemeCacheStore.class){LCUCThemeStore=nil;}
            break;
        }
    }
    previous=current;
    NSInteger type=TriggerType();
    if(type!=3){ // 非桌面宠物触发绝不显示卡通：先移除再谈窗口，切换立即隐藏
        [self removePetCompletely];
    }
    UIWindow *w=KeyWindow(); if(!w)return;
    // 回前台时按钮还在同一窗口就别重建（旧版每次回前台重建，靠边状态/位置被重置）
    if(!force&&type==3&&self.floatBtn&&self.floatBtn.superview==w){
        [w bringSubviewToFront:self.floatBtn];
        if([[LCUCThemeRuntimeController shared] shouldOwnFloatButtonForStyle:FloatStyle()]){
            [self.floatDockTimer invalidate]; self.floatDockTimer=nil;
            [self cancelFloatPeek];
            [self.petTimer invalidate]; self.petTimer=nil;
            if(![LCUCThemeRuntimeController shared].isControllingButton){
                [self refreshFloatState];
            }else{
                [[LCUCThemeRuntimeController shared] handleDidBecomeActiveWithChecking:gChecking];
            }
            return;
        }
        // 已装好只钳位置：DidBecomeActive 启动时就会触发一次，6 秒后又触发，
        // 旧版每次都重刷全部动画+重设定时器，纯浪费主线程
        self.floatBtn.center=CGPointMake(MIN(MAX(self.floatBtn.center.x,-FloatSize()*0.3),w.bounds.size.width+FloatSize()*0.3),
                                         [self floatClampY:self.floatBtn.center.y]);
        // 回前台时动画已被 stopFloatAnimations 停掉，必须恢复，否则卡通静止/靠边定时器丢失
        [self refreshFloatState];
        if(self.floatDocked)[self scheduleFloatPeek]; else [self scheduleFloatDock];
        return;
    }
    for(UIGestureRecognizer *g in [w.gestureRecognizers copy])
        if([g.name isEqualToString:@"LCUCTrigger"])[w removeGestureRecognizer:g];
    [[LCUCThemeRuntimeController shared] detachFromButton];
    [self.floatDockTimer invalidate]; self.floatDockTimer=nil;
    [self cancelFloatPeek];
    [self.petTimer invalidate]; self.petTimer=nil; self.petFrames=nil; self.petFront=nil;
    [self.floatBtn removeFromSuperview]; self.floatBtn=nil; self.floatDocked=NO;
    if(type==0){
        UITapGestureRecognizer *tap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(triggered:)];
        tap.numberOfTouchesRequired=TriggerFingers(); tap.cancelsTouchesInView=NO; tap.name=@"LCUCTrigger";
        tap.delegate=self;
        [w addGestureRecognizer:tap];
    }else if(type==1){
        UILongPressGestureRecognizer *lp=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(triggered:)];
        lp.numberOfTouchesRequired=TriggerFingers(); lp.minimumPressDuration=0.5;
        lp.allowableMovement=40; lp.cancelsTouchesInView=NO; lp.name=@"LCUCTrigger";
        lp.delegate=self;
        [w addGestureRecognizer:lp];
    }else if(type==3){
        CGFloat sz=FloatSize();
        LCUCFloatButton *btn=[LCUCFloatButton buttonWithType:UIButtonTypeCustom];
        btn.frame=CGRectMake(w.bounds.size.width-sz-8,w.bounds.size.height*0.6,sz,sz);
        btn.bounds=CGRectMake(0,0,sz,sz); // 首帧即设置大小
        NSString *pos=SafeString(SharedOrUD(kFloatPos));
        if(pos.length){CGPoint pt=CGPointFromString(pos);
            btn.center=CGPointMake(MIN(MAX(pt.x,sz/2+4),w.bounds.size.width-sz/2-4),
                                   MIN(MAX(pt.y,70),w.bounds.size.height-70));}
        self.floatOnLeft=btn.center.x<w.bounds.size.width/2;
        // 全身卡通透明底：无背景圆/边框/裁剪，只显示卡通本身
        btn.backgroundColor=UIColor.clearColor;
        btn.clipsToBounds=NO;
        // 不用 UIButton 自带 imageView：点按高亮时它会闪没（视频里一闪一闪的主因之一）。
        // 宠物画面走自建双层 UIImageView，首帧同步上屏、帧已预解码缓存。
        [btn setImage:nil forState:UIControlStateNormal];
        btn.adjustsImageWhenHighlighted=NO;
        btn.accessibilityLabel=LCUC_L(@"LCUpdateChecker 桌面宠物");
        UIPanGestureRecognizer *pan=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFloat:)];
        pan.delegate=self;
        [btn addGestureRecognizer:pan];
        // 单触摸跟踪区分点按/长按/拖拽：旧版 tap 等长按失败(0.22s)+双击失败+反应动画(0.5s)，
        // 点卡通慢一拍才出设置。现短点松手立即开设置，长按 0.22s 探头，拖拽交给 pan。
        UILongPressGestureRecognizer *touch=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(floatTouchPressed:)];
        touch.minimumPressDuration=0;
        touch.allowableMovement=40.0;
        touch.cancelsTouchesInView=NO;
        touch.delegate=self;
        [btn addGestureRecognizer:touch];
        if(@available(iOS 13.4,*)){
            UIHoverGestureRecognizer *hov=[[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(floatHovered:)];
            [btn addGestureRecognizer:hov];
        }
        [w addSubview:btn]; [w bringSubviewToFront:btn]; self.floatBtn=btn;
        if(self.settingsOpen||self.floatHiddenByClaim)btn.hidden=YES; // 设置内不显示
        [self refreshFloatState];
        if(![LCUCThemeRuntimeController shared].isControllingButton)[self scheduleFloatDock];
    }
    LCUC_LOG(@"trigger installed type=%ld fingers=%ld",(long)type,(long)TriggerFingers());
}
- (void)installGesture{ [self installGesture:YES]; }
- (void)ensurePetViews{
    if(self.petFront&&self.petFront.superview==self.floatBtn){
        self.petFront.frame=self.floatBtn.bounds; return; // 尺寸以设置为准，首帧即最终大小不闪变
    }
    [self.petFront removeFromSuperview];
    self.petFront=[[UIImageView alloc] initWithFrame:self.floatBtn.bounds];
    self.petFront.contentMode=UIViewContentModeScaleAspectFit;
    self.petFront.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    self.petFront.userInteractionEnabled=NO; self.petFront.layer.masksToBounds=NO;
    self.petFront.alpha=1;
    [self.floatBtn addSubview:self.petFront];
}
- (void)startPetTimer{
    if(self.settingsOpen)return;
    [self.petTimer invalidate]; self.petTimer=nil;
    if(self.petFrames.count<2||self.petInterval<=0)return;
    self.petTimer=[NSTimer timerWithTimeInterval:self.petInterval target:self
        selector:@selector(petTick) userInfo:nil repeats:YES];
    self.petTimer.tolerance=0.002; // 容差大了帧间隔抖动，看着一卡一卡
    // CommonModes：滑动列表时动画不冻结（旧版默认模式滚动即停，看着卡纸）
    [NSRunLoop.mainRunLoop addTimer:self.petTimer forMode:NSRunLoopCommonModes];
}
- (void)setPetFrames:(NSArray<UIImage*>*)frames interval:(NSTimeInterval)iv fade:(NSTimeInterval)fd{
    if(!frames.count||!self.floatBtn)return;
    [self ensurePetViews];
    if(frames==self.petFrames&&fabs(iv-self.petInterval)<0.001){
        if(frames.count>1&&!self.petTimer.isValid)[self startPetTimer]; // 同帧序列不重启，防闪
        return;
    }
    BOOL sameFrames=(frames==self.petFrames);
    self.petFrames=frames; self.petInterval=iv; self.petFade=0; // 永不淡化，单层硬切无重影
    if(!sameFrames){
        self.petIdx=0;
        [self.petFront.layer removeAllAnimations];
        self.petFront.image=frames.firstObject; self.petFront.alpha=1;
    }
    [self startPetTimer];
}
- (void)petTick{ // 单层硬切原生帧 24fps，无淡化无叠影
    NSArray<UIImage*> *fr=self.petFrames;
    if(fr.count<2||!self.floatBtn||!self.petFront)return;
    self.petIdx=(self.petIdx+1)%(NSInteger)fr.count;
    self.petFront.alpha=1;
    self.petFront.image=fr[self.petIdx];
}
- (void)cancelFloatPeek{
    [self.floatPeekTimer invalidate]; self.floatPeekTimer=nil;
    if(self.floatPeeking&&self.floatDocked&&self.floatBtn){ // 正探出时取消：缩回靠边，别卡在探出态
        CGFloat sz=FloatSize(); UIWindow *w=KeyWindow();
        CGFloat dockX=self.floatOnLeft?-sz*0.1:(w?w.bounds.size.width:sz)+sz*0.1;
        [UIView animateWithDuration:0.35 animations:^{
            self.floatBtn.center=CGPointMake(dockX,[self floatClampY:self.floatBtn.center.y]);
            self.floatBtn.alpha=FloatDockAlpha();}];
    }
    self.floatPeeking=NO;
}
- (void)scheduleFloatPeek{
    [self.floatPeekTimer invalidate]; self.floatPeekTimer=nil;
    if(self.settingsOpen)return;
    if([LCUCThemeRuntimeController shared].isControllingButton)return; // 旧 5s 计时器绝不接管完整主题
    if(!self.floatDocked||!self.floatBtn)return;
    NSTimeInterval peekIv=FloatPeekInterval();
    if(peekIv<=0)return; // 滑杆最左：不探头，看视频不跳出来
    self.floatPeekTimer=[NSTimer timerWithTimeInterval:peekIv target:self
        selector:@selector(peekFloat) userInfo:nil repeats:NO];
    [NSRunLoop.mainRunLoop addTimer:self.floatPeekTimer forMode:NSRunLoopCommonModes];
}
- (void)peekFloat{ // 靠边后按探头间隔滑出看一眼（滑杆 0=不探头）
    UIButton *btn=self.floatBtn; UIWindow *w=KeyWindow();
    if(!btn||!w||!self.floatDocked||FloatPeekInterval()<=0)return;
    self.floatPeeking=YES;
    btn.transform=CGAffineTransformIdentity; // 探头竖直不旋转
    CGFloat sz=FloatSize();
    CGFloat outX=self.floatOnLeft?sz*0.35:w.bounds.size.width-sz*0.35;
    CGFloat dockX=self.floatOnLeft?-sz*0.1:w.bounds.size.width+sz*0.1;
    [w bringSubviewToFront:btn];
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.6
        options:UIViewAnimationOptionCurveEaseOut animations:^{
        btn.center=CGPointMake(outX,[self floatClampY:btn.center.y]); btn.alpha=1;
    } completion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.8*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(!self.floatDocked||!self.floatPeeking||!self.floatBtn)return; // 已点出/拖出就不缩回
        [UIView animateWithDuration:0.45 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.floatBtn.center=CGPointMake(dockX,[self floatClampY:self.floatBtn.center.y]);
            self.floatBtn.alpha=FloatDockAlpha();
        } completion:^(BOOL fin){ self.floatPeeking=NO; [self scheduleFloatPeek]; }];
    });
}
- (void)refreshFloatState{
    if(self.settingsOpen){self.lastFloatState=nil;return;} // 设置内不重启隐藏宠物动画，关设置统一恢复
    if(TriggerType()!=3){[self installGesture:NO];return;}
    UIButton *btn=self.floatBtn; if(!btn)return;
    BOOL hasLocal=NO,hasRemote=NO;
    for(LCUCUpdate *u in gUpdates.allValues){ if(u.origin==1)hasLocal=YES; else hasRemote=YES; }
    BOOL hasSelf=SelfUpdateAvailable();
    BOOL hasUpdate=hasLocal||hasRemote||hasSelf;
    NSInteger fstyle=FloatStyle();

    // 完整贴边主题分界：选中且可用的在线完整主题唯一拥有按钮位置、热区与逐帧动画，旧计时器全部让位
    if([[LCUCThemeRuntimeController shared] shouldOwnFloatButtonForStyle:fstyle]){
        [self.floatDockTimer invalidate]; self.floatDockTimer=nil;
        [self cancelFloatPeek];
        [self.petTimer invalidate]; self.petTimer=nil; self.petFrames=nil;
        [self ensurePetViews];
        LCUCThemeRuntimeController *tc=[LCUCThemeRuntimeController shared];
        if(!tc.isControllingButton){
            [tc attachToButton:btn imageView:self.petFront onLeft:self.floatOnLeft isChecking:gChecking];
        }
        [tc syncParametersWithFloatSize:FloatSize() dockAlpha:FloatDockAlpha() dockDelaySec:FloatDockDelay() redraw:NO];
        [tc noteCheckingState:gChecking];
        if(gLastFinishedBatchId>0&&gLastFinishedBatchId!=tc.stateMachine.lastConsumedBatchId){
            [tc noteCheckBatchCompleted:gLastFinishedBatchId
                          hasNewUpdates:gLastBatchHasNewUpdates
                               hadError:gLastBatchHadError
                          stillChecking:gChecking
                        hasAnyUpdateDot:hasUpdate
                       hasUrgentRedGlow:(hasLocal||hasSelf)];
        }else{
            [tc updatePersistentBadgeHasAnyUpdate:hasUpdate urgentRed:(hasLocal||hasSelf)];
        }
        btn.accessibilityLabel=hasUpdate?LCUC_L(@"LCUpdateChecker 桌面宠物，有更新"):LCUC_L(@"LCUpdateChecker 桌面宠物");
        return;
    }else if([LCUCThemeRuntimeController shared].isControllingButton){
        [[LCUCThemeRuntimeController shared] detachFromButton];
        self.lastFloatState=nil;
    }

    { CGFloat sz=FloatSize(); CGPoint c=btn.center; // 启动首帧直接按设置大小，不先小后大
      if(fabs(btn.bounds.size.width-sz)>0.5||fabs(btn.bounds.size.height-sz)>0.5){btn.bounds=CGRectMake(0,0,sz,sz); btn.center=c;}
      if(self.petFront)self.petFront.frame=btn.bounds; }
    NSString *stateKey=[NSString stringWithFormat:@"%d-%d-%d-%d-%d-%ld-%d-%@",
        self.floatDocked,gChecking,hasLocal,hasRemote,hasSelf,(long)fstyle,
        self.floatDragging,fstyle==6?SafeString([UD() objectForKey:kAnimSelected])?:@"":@""];
    if([stateKey isEqualToString:self.lastFloatState]&&self.petFrames.count){
        if(self.petFrames.count>1&&!self.petTimer.isValid)[self startPetTimer];
        return; // 状态未变绝不重设帧序列（旧版反复重设=闪烁/从头播）
    }
    self.lastFloatState=stateKey;
    if(fstyle==5){
        UIImage *custom=FloatCustomImage();
        if(custom)[self setPetFrames:@[custom] interval:0 fade:0];
        else [self setPetFrames:DoraemonFrames() interval:1.0/24.0 fade:0];
    }else if(fstyle==6){ // 单选动画：已缓存帧直接播，未解码完先隐藏绝不拿默认形象顶替闪现
        NSTimeInterval iv=0; NSArray *fr=AnimFramesCached(&iv);
        if(fr.count)[self setPetFrames:fr interval:iv>0?iv:0.08 fade:0];
        else{
            [self ensurePetViews]; self.petFront.image=nil;
            __weak typeof(self) weakSelf=self;
            AnimFramesAsync(^(NSArray<UIImage*>*frames,NSTimeInterval interval){
                __strong typeof(weakSelf) self=weakSelf; if(!self)return;
                if(frames.count){self.lastFloatState=nil; [self refreshFloatState];}
                else [self setPetFrames:DoraemonFrames() interval:1.0/24.0 fade:0]; // 文件缺失/解码失败回退默认，不无限递归重解码
            });
        }
    }else{ // 9（默认哆啦A梦）以及历史形象回退均走哆啦A梦 24fps 单层硬切
        [self setPetFrames:DoraemonFrames() interval:1.0/24.0 fade:0];
    }
    [self ensurePetViews];
    for(UIImageView *v in @[self.petFront]){
        CALayer *il=v.layer;
        [il removeAnimationForKey:@"lcucGlow"];
        if(hasUpdate){
            il.shadowColor=((hasLocal||hasSelf)?UIColor.systemRedColor:UIColor.systemYellowColor).CGColor;
            il.shadowOffset=CGSizeZero;
            CAAnimationGroup *glow=[CAAnimationGroup animation];
            CABasicAnimation *op=[CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
            op.fromValue=@0.25; op.toValue=@1.0;
            CABasicAnimation *rad=[CABasicAnimation animationWithKeyPath:@"shadowRadius"];
            rad.fromValue=@4; rad.toValue=@16;
            glow.animations=@[op,rad]; glow.duration=0.55;
            glow.autoreverses=YES; glow.repeatCount=HUGE_VALF;
            [il addAnimation:glow forKey:@"lcucGlow"];
        }else{
            il.shadowOpacity=0; il.shadowRadius=0; il.shadowOffset=CGSizeZero;
        }
    }
    btn.accessibilityLabel=hasUpdate?LCUC_L(@"LCUpdateChecker 桌面宠物，有更新"):LCUC_L(@"LCUpdateChecker 桌面宠物");
}
- (void)applyFloatParams:(BOOL)redraw{
    if(self.settingsOpen)return; // 设置内滑杆只存值，关设置 refresh 统一生效，不抢滚动
    UIButton *btn=self.floatBtn; UIWindow *w=KeyWindow();
    if(!btn||!w||TriggerType()!=3)return;
    if([[LCUCThemeRuntimeController shared] shouldOwnFloatButtonForStyle:FloatStyle()]){
        if(![LCUCThemeRuntimeController shared].isControllingButton)[self refreshFloatState];
        [[LCUCThemeRuntimeController shared] syncParametersWithFloatSize:FloatSize()
                                                               dockAlpha:FloatDockAlpha()
                                                            dockDelaySec:FloatDockDelay()
                                                                  redraw:redraw];
        return;
    }
    CGFloat sz=FloatSize(); CGPoint c=btn.center;
    btn.bounds=CGRectMake(0,0,sz,sz);
    if(self.floatDocked){
        if(!self.floatPeeking){btn.center=CGPointMake(self.floatOnLeft?-sz*0.1:w.bounds.size.width+sz*0.1,[self floatClampY:c.y]);
        btn.alpha=FloatDockAlpha();}
        if(FloatDockDelay()<=0){[self undockFloat];return;}
        if(FloatPeekInterval()<=0)[self cancelFloatPeek]; // 滑杆拉到最左立即停探头
        else if(!self.floatPeeking)[self scheduleFloatPeek]; // 改秒数按新间隔重新计时
    }else{
        btn.center=CGPointMake(MIN(MAX(c.x,sz/2+4),w.bounds.size.width-sz/2-4),[self floatClampY:c.y]);
        btn.alpha=1;
        [self scheduleFloatDock]; // 延迟改动立即按新值计时
    }
    if(redraw)self.lastFloatState=nil; // 形象/参数变了强制刷新帧序列
    [self refreshFloatState];
}
- (void)stopFloatAnimations{ // 进后台停动画省电
    [[LCUCThemeRuntimeController shared] handleDidEnterBackground];
    self.floatDragging=NO;
    self.lastFloatState=nil; // 回前台强制重建动画
    [self.petTimer invalidate]; self.petTimer=nil;
    [self cancelFloatPeek];
    [self.petFront.layer removeAllAnimations];
    [self.floatDockTimer invalidate]; self.floatDockTimer=nil; // 后台不留定时器
}
- (CGFloat)floatClampY:(CGFloat)y{
    UIWindow *w=KeyWindow(); if(!w)return y;
    CGFloat top=w.safeAreaInsets.top+FloatSize()/2+6;
    CGFloat bot=w.bounds.size.height-w.safeAreaInsets.bottom-FloatSize()/2-6;
    return MIN(MAX(y,top),MAX(top,bot));
}
- (void)scheduleFloatDock{
    [self.floatDockTimer invalidate]; self.floatDockTimer=nil;
    if(self.settingsOpen)return;
    if([LCUCThemeRuntimeController shared].isControllingButton)return; // 旧靠边计时器不得接管完整主题
    NSTimeInterval delay=FloatDockDelay();
    if(delay<=0){ // 延迟0=不隐藏
        [self cancelFloatPeek];
        if(self.floatDocked)[self undockFloat];
        return;
    }
    if(!self.floatBtn||self.floatDocked)return;
    self.floatDockTimer=[NSTimer timerWithTimeInterval:delay target:self
        selector:@selector(dockFloat) userInfo:nil repeats:NO];
    [NSRunLoop.mainRunLoop addTimer:self.floatDockTimer forMode:NSRunLoopCommonModes];
}
- (void)dockFloat{ // 靠边隐藏：留约 40% 可见，探头间隔由滑杆决定
    UIButton *btn=self.floatBtn; UIWindow *w=KeyWindow();
    if(!btn||!w||self.floatDocked||FloatDockDelay()<=0)return;
    self.floatDocked=YES;
    btn.transform=CGAffineTransformIdentity; // 靠边竖直半侧，不旋转横躺
    CGFloat sz=FloatSize();
    CGFloat x=self.floatOnLeft?-sz*0.1:w.bounds.size.width+sz*0.1; // 可见宽度 = sz*0.4
    [UIView animateWithDuration:0.45 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        btn.center=CGPointMake(x,[self floatClampY:btn.center.y]);
        btn.alpha=FloatDockAlpha();
    } completion:^(BOOL fin){ [self refreshFloatState]; [self scheduleFloatPeek]; }];
    LCUC_LOG(@"float docked side=%@ visible=40%% alpha=%.2f",self.floatOnLeft?@"left":@"right",FloatDockAlpha());
}
- (void)undockFloat{ // 点按/拖出恢复完整显示
    UIButton *btn=self.floatBtn; UIWindow *w=KeyWindow();
    if(!btn||!w)return;
    [self cancelFloatPeek];
    self.floatDocked=NO;
    btn.transform=CGAffineTransformIdentity;
    CGFloat sz=FloatSize();
    CGFloat x=self.floatOnLeft?sz/2+6:w.bounds.size.width-sz/2-6;
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.6
        options:UIViewAnimationOptionCurveEaseOut animations:^{
        btn.center=CGPointMake(x,[self floatClampY:btn.center.y]);
        btn.alpha=1;
    } completion:^(BOOL fin){ [self refreshFloatState]; }];
    [self refreshFloatState];
}
- (void)floatHoldPressed:(UILongPressGestureRecognizer*)gr{
    if(![LCUCThemeRuntimeController shared].isControllingButton)return;
    if(gr.state==UIGestureRecognizerStateBegan){
        [[LCUCThemeRuntimeController shared] handleHoldPressBegan];
    }else if(gr.state==UIGestureRecognizerStateEnded||gr.state==UIGestureRecognizerStateCancelled||gr.state==UIGestureRecognizerStateFailed){
        [[LCUCThemeRuntimeController shared] handleHoldPressEnded];
    }
}
- (void)floatHovered:(UIHoverGestureRecognizer*)gr API_AVAILABLE(ios(13.4)){
    if(![LCUCThemeRuntimeController shared].isControllingButton)return;
    if(gr.state==UIGestureRecognizerStateBegan){
        [[LCUCThemeRuntimeController shared] handleHoldPressBegan];
    }else if(gr.state==UIGestureRecognizerStateEnded||gr.state==UIGestureRecognizerStateCancelled){
        [[LCUCThemeRuntimeController shared] handleHoldPressEnded];
    }
}
- (void)floatTouchPressed:(UILongPressGestureRecognizer*)gr{
    if(gr.state==UIGestureRecognizerStateBegan){
        self.floatTouchBeganAt=NSDate.date.timeIntervalSince1970;
        self.floatHoldFired=NO;
        self.floatTouchStartPoint=[gr locationInView:gr.view];
        NSUInteger generation=++self.floatTouchGeneration;
        __weak typeof(self) weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.22*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            __strong typeof(weakSelf) self=weakSelf;
            if(!self||generation!=self.floatTouchGeneration||self.floatDragging)return;
            self.floatHoldFired=YES;
            if([LCUCThemeRuntimeController shared].isControllingButton)
                [[LCUCThemeRuntimeController shared] handleHoldPressBegan];
        });
        return;
    }
    if(gr.state==UIGestureRecognizerStateChanged){
        CGPoint p=[gr locationInView:gr.view];
        if(hypot(p.x-self.floatTouchStartPoint.x,p.y-self.floatTouchStartPoint.y)>12)
            self.floatTouchGeneration++; // 已移动交给拖拽，取消长按探头
        return;
    }
    if(gr.state!=UIGestureRecognizerStateEnded&&gr.state!=UIGestureRecognizerStateCancelled&&
       gr.state!=UIGestureRecognizerStateFailed)return;
    self.floatTouchGeneration++;
    if(self.floatHoldFired){
        self.floatHoldFired=NO;
        if([LCUCThemeRuntimeController shared].isControllingButton){
            [[LCUCThemeRuntimeController shared] handleHoldPressEnded];
            return;
        }
        // 普通形象长按探头无动作：松手照样开设置，不做死操作
    }
    if(gr.state!=UIGestureRecognizerStateEnded||self.floatDragging)return;
    CGPoint p=[gr locationInView:gr.view];
    if(hypot(p.x-self.floatTouchStartPoint.x,p.y-self.floatTouchStartPoint.y)>12)return;
    if(NSDate.date.timeIntervalSince1970-self.floatTouchBeganAt>0.8)return;
    // 短点：立即开设置，零等待（主题靠边时先探头展开，由状态机决定）
    LCUCThemeRuntimeController *controller=LCUCThemeRuntimeController.shared;
    if(controller.isControllingButton){
        BOOL left=p.x<CGRectGetMidX(gr.view.bounds);
        [controller handleTapReaction:left?@"clickLeft":@"clickRight"
                         openSettings:^{ [self openSettings]; }];
        return;
    }
    if(self.floatDocked){ [self undockFloat]; [self scheduleFloatDock]; return; }
    [self openSettings];
    [self scheduleFloatDock];
}
- (void)dragFloat:(UIPanGestureRecognizer*)gr{
    UIButton *v=self.floatBtn; UIWindow *w=KeyWindow();
    if(!v||!w)return;
    if([LCUCThemeRuntimeController shared].isControllingButton){
        [[LCUCThemeRuntimeController shared] handlePan:gr inWindow:w clampYBlock:^CGFloat(CGFloat y,CGFloat h){
            CGFloat top=w.safeAreaInsets.top+h*0.5+4;
            CGFloat bot=w.bounds.size.height-w.safeAreaInsets.bottom-h*0.5-4;
            return MIN(MAX(y,top),MAX(top,bot));
        }];
        if(gr.state==UIGestureRecognizerStateEnded||gr.state==UIGestureRecognizerStateCancelled){
            self.floatOnLeft=[LCUCThemeRuntimeController shared].stateMachine.onLeft;
        }
        return;
    }
    if(gr.state==UIGestureRecognizerStateBegan){
        [self.floatDockTimer invalidate]; self.floatDockTimer=nil;
        self.floatDocked=NO; self.floatDragging=YES;
        self.lastFloatState=nil; [self refreshFloatState];
        self.floatDragStart=v.center;
        [self cancelFloatPeek];
        if(self.petFrames.count>1&&!self.petTimer.isValid)[self startPetTimer];
        [UIView animateWithDuration:0.18 animations:^{
            v.alpha=1; v.transform=CGAffineTransformMakeScale(1.14,1.14);}]; // 拖拽反应：放大
    }else if(gr.state==UIGestureRecognizerStateChanged){
        // 起始中心+总位移直接跟手，无增量累积误差，丝滑不抖
        CGPoint t=[gr translationInView:w];
        v.center=CGPointMake(MIN(MAX(self.floatDragStart.x+t.x,10),w.bounds.size.width-10),
                             MIN(MAX(self.floatDragStart.y+t.y,50),w.bounds.size.height-50));
        CGFloat tilt=MIN(MAX([gr velocityInView:w].x/2600.0,-0.22),0.22); // 拖拽倾斜跟随速度
        v.transform=CGAffineTransformRotate(CGAffineTransformMakeScale(1.14,1.14),tilt);
    }else if(gr.state==UIGestureRecognizerStateEnded||gr.state==UIGestureRecognizerStateCancelled){
        self.floatDragging=NO; self.lastFloatState=nil;
        CGPoint vel=[gr velocityInView:w];
        CGFloat projected=v.center.x+vel.x*0.18; // 按甩动方向预测落边
        self.floatOnLeft=projected<w.bounds.size.width/2;
        CGFloat sz=FloatSize();
        CGFloat x=self.floatOnLeft?sz/2+6:w.bounds.size.width-sz/2-6;
        CGPoint target=CGPointMake(x,[self floatClampY:v.center.y]);
        CGFloat dist=MAX(fabs(target.x-v.center.x),1);
        CGFloat springVel=MIN(MAX(fabs(vel.x)/dist,0),2);
        [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.75
            initialSpringVelocity:springVel options:UIViewAnimationOptionCurveEaseOut animations:^{
            v.center=target; v.transform=CGAffineTransformIdentity; v.alpha=1;
        } completion:^(BOOL fin){ [self refreshFloatState]; }];
        [UD() setObject:NSStringFromCGPoint(target) forKey:kFloatPos]; LCUCSharedSetValues(@{kFloatPos:NSStringFromCGPoint(target)});
        [self scheduleFloatDock]; // 松手后延迟自动靠边隐藏（默认 3 秒）
    }
}
@end

static IMP origMotionEnded;
static void MotionEnded(id self,SEL _cmd,UIEventSubtype motion,UIEvent *event){
    if(origMotionEnded)((void(*)(id,SEL,UIEventSubtype,UIEvent*))origMotionEnded)(self,_cmd,motion,event);
    if(motion==UIEventSubtypeMotionShake&&TriggerType()==2)[LCUCManager.shared openSettings];
}

// 桌宠首帧安装重试：不要用 __weak 引用正在调度的 block 再传回 dispatch_after，
// block 被 dispatch_after 拷贝后 weak 引用会变 nil，libdispatch 收到 NULL block 直接 trap。
// 用普通递归函数调度，不产生 block 自引用/循环引用，也不可能传入空 block。
static void LCUCScheduleFloatRetry(NSInteger attempt);
static void LCUCRetryFloatInstall(NSInteger attempt){
    if(LCUCManager.shared.floatBtn||TriggerType()!=3||attempt>30)return;
    @try{[LCUCManager.shared installGesture:NO];}@catch(NSException *e){}
    if(!LCUCManager.shared.floatBtn)LCUCScheduleFloatRetry(attempt+1);
}
static void LCUCScheduleFloatRetry(NSInteger attempt){
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        LCUCRetryFloatInstall(attempt);
    });
}

__attribute__((constructor)) static void LCUCInit(void){
    LCUCMigratePluginFiles(); // 旧散落文件收纳进 Documents/LCUpdateChecker/（guest 内部跳过）
    if(LCUCIsGuestProcess()){
        // 多任务 guest：也显示宠物（自定义形象走共享设置）。
        // 只装宠物+认领心跳，不跑检测/角标/安全模式，防与本体重复。
        dispatch_async(dispatch_get_main_queue(),^{
            @try{
                if(TriggerType()==3)[LCUCManager.shared installGesture:NO];
                [LCUCManager.shared startPetClaimTimer];
                [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                        [UD() synchronize];
                        if(TriggerType()==3)[LCUCManager.shared installGesture:NO];
                        [LCUCManager.shared petClaimTick];
                    }];
                [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                        if([SharedOrUD(@"LCUC.petGuestClaimId") integerValue]==(NSInteger)getpid()){
                            LCUCSharedSetValues(@{@"LCUC.petGuestClaimAt":NSNull.null,@"LCUC.petGuestClaimId":NSNull.null});
                            [UD() removeObjectForKey:@"LCUC.petGuestClaimAt"];
                            [UD() removeObjectForKey:@"LCUC.petGuestClaimId"]; [UD() synchronize];
                        }
                        [LCUCManager.shared stopFloatAnimations];
                    }];
                [NSNotificationCenter.defaultCenter addObserverForName:@"LCUCTriggerChanged"
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                        [LCUCManager.shared installGesture];
                        [LCUCManager.shared petClaimTick];
                    }];
                [NSNotificationCenter.defaultCenter addObserverForName:@"LCUCFloatParamsChanged"
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                        @try{[LCUCManager.shared applyFloatParams:[n.userInfo[@"redraw"] boolValue]];}@catch(NSException *e){}
                    }];
                LCUC_LOG(@"guest pet init trigger=%ld",(long)TriggerType());
            }@catch(NSException *e){ LCUC_LOG(@"guest pet init exception: %@",e); }
        });
        return;
    }
    // ctor 只排队到下一个主 runloop（不再固定延迟 0.35 秒，卡通要立即出现）
    dispatch_async(dispatch_get_main_queue(),^{
      @try{
        MigrateFloatDockPreference();
        NSTimeInterval _t0=NSDate.date.timeIntervalSince1970;
        // 卡通立即上屏：初始化第一件事就装桌面宠物（首帧同步绘制、动画帧后台补），
        // 不等 hook/缓存/检测。旧版只靠 DidBecomeActive（注册时已错过本次）+6 秒后兜底，
        // 导致进入 LC 约 6 秒卡通才出现。窗口未就绪时 0.1 秒间隔短重试（最多约 3 秒）。
        // 启动保护：先读上次标记再置位。旧版先 setBool:YES 再判断，标记恒为真，
        // 导致每次启动必进安全模式、手动检测被禁用（0.5.5 实锤 bug）。
        BOOL _prevStarting=[NSUserDefaults.standardUserDefaults boolForKey:@"LCUC.starting"];
        if(_prevStarting)gSafeMode=YES; // 上次初始化未完成就崩了，本次只禁自动/hook
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"LCUC.starting"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{[NSUserDefaults.standardUserDefaults synchronize];});
        if(!gUpdates)gUpdates=[NSMutableDictionary dictionary];
        EnsureNotificationDelegate(); // 前台横幅；角标等 LoadCache 后同步，避免先清零
        @try{[LCUCManager.shared installGesture:NO];}@catch(NSException *e){}
        if(!gSafeMode)[LCUCManager.shared startPetClaimTimer]; // 安全模式停认领判定，先保证 LC 能打开
        if(TriggerType()==3&&!LCUCManager.shared.floatBtn)LCUCScheduleFloatRetry(1);
        DiagReset(); // 旧诊断日志不保留：每次启动清空，只记本次
        if(gSafeMode)
            LCUC_LOG(@"SAFE MODE: previous launch did not finish init, auto-check/hooks disabled, manual check still available");
        LCUC_LOG(@"loaded %@ safeMode=%d trigger=%ld",LCUC_VERSION,gSafeMode,(long)TriggerType());
        // 默认形象=哆啦A梦（未选过形象自动用默认，已选形象保留）
        if(![UD() boolForKey:@"LCUC.v036"]){
            [UD() setBool:YES forKey:@"LCUC.v036"];
            // 清掉旧版永久缓存的空候选，下次检测重新搜索
            NSMutableDictionary *cd=[SafeDict([UD() objectForKey:kCandidates]) mutableCopy];
            for(NSString *k in [cd.allKeys copy]) if(!SafeArray(SafeDict(cd[k])[@"items"]).count)[cd removeObjectForKey:k];
            [UD() setObject:cd forKey:kCandidates];
            LCUC_LOG(@"upgraded to 0.3.6: guard+empty candidates cleared");
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{ if(KeychainGet(@"github-token").length)[UD() setBool:YES forKey:@"LCUC.tokenSet"]; });
        if(!gUpdates)gUpdates=[NSMutableDictionary dictionary];
        // 缓存解析放后台：defaults 里缓存/候选/绑定数据量大，主线程同步解析拖首帧。
        // 解析完回主线程刷角标/桌面宠物状态；hook 先装，期间无更新表也不挂角标，无副作用。
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            @try{LoadCache();}@catch(NSException *e){LCUC_LOG(@"LoadCache exception: %@",e);}
            @try{LoadSelfCache();}@catch(NSException *e){LCUC_LOG(@"LoadSelfCache exception: %@",e);}
            dispatch_async(dispatch_get_main_queue(),^{
                RefreshAllBanners();
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            });
        });
        if(!gSafeMode){
            Swizzle(UIWindow.class,@selector(motionEnded:withEvent:),(IMP)MotionEnded,&origMotionEnded);
            Class banner=NSClassFromString(SafeString([NSUserDefaults.standardUserDefaults objectForKey:@"LCUC.bannerClass"])?:@"")
                ?:NSClassFromString(@"LCAppBannerRootView")
                ?:NSClassFromString(@"LiveContainerSwiftUI.LCAppBannerRootView")
                ?:NSClassFromString(@"LiveContainer.LCAppBannerRootView");
            if(!banner){
                int n=objc_getClassList(NULL,0);
                if(n>0){
                    Class *buf=(__unsafe_unretained Class*)malloc(sizeof(Class)*n);
                    if(buf){objc_getClassList(buf,n);
                        // C 字符串后缀比较，不给上万个类逐个建 NSString（首载卡顿）
                        const char *suffix="LCAppBannerRootView"; size_t sl=strlen(suffix);
                        for(int i=0;i<n;i++){
                            const char *cn=class_getName(buf[i]); size_t cl=strlen(cn);
                            if(cl>=sl&&strcmp(cn+cl-sl,suffix)==0){banner=buf[i];break;}
                        }
                        free(buf);
                    }
                }
            }
            if(banner)[NSUserDefaults.standardUserDefaults setObject:NSStringFromClass(banner) forKey:@"LCUC.bannerClass"]; // 缓存类名，下次启动免全类表扫描
            LCUC_LOG(@"banner class=%@",banner?NSStringFromClass(banner):@"NOT FOUND");
            if(banner&&[banner isSubclassOfClass:UIView.class]){
                Swizzle(banner,@selector(layoutSubviews),(IMP)BannerLayout,&origBannerLayout);
                Swizzle(banner,@selector(didMoveToWindow),(IMP)BannerMove,&origBannerMove);
            }else LCUC_LOG(@"banner not UIView subclass, skip badge hook");
        }
        [NSNotificationCenter.defaultCenter addObserverForName:@"LCUCUpdatesChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            dispatch_async(dispatch_get_main_queue(),^{RefreshAllBanners();ScanForBadges();});}];
        if(!gSafeMode){NSTimer *scanT=[NSTimer scheduledTimerWithTimeInterval:60.0 repeats:YES block:^(NSTimer *t){
            if(UIApplication.sharedApplication.applicationState==UIApplicationStateActive)ScanForBadges();}];
            scanT.tolerance=15.0;} // 30 秒兜底一扫：角标主要靠 banner hook，扫描只是补漏，不必勤扫全窗口树
        [NSNotificationCenter.defaultCenter addObserverForName:@"LCUCTriggerChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            @try{[LCUCManager.shared installGesture];}@catch(NSException *e){LCUC_LOG(@"installGesture exception: %@",e);}}];
        [NSNotificationCenter.defaultCenter addObserverForName:@"LCUCFloatParamsChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            @try{[LCUCManager.shared applyFloatParams:[n.userInfo[@"redraw"] boolValue]];}
            @catch(NSException *e){LCUC_LOG(@"applyFloatParams exception: %@",e);}}];
        [NSNotificationCenter.defaultCenter addObserverForName:@"LCUCFloatStateChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            @try{[LCUCManager.shared refreshFloatState];}@catch(NSException *e){}}];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            [LCUCManager.shared stopFloatAnimations];
            SyncAppBadge(); // 退后台再标记 LC 图标，有更新必有角标
            [UD() synchronize];
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            [UD() synchronize];
            LCUCHostSources();
            @try{[LCUCManager.shared installGesture:NO];}@catch(NSException *e){LCUC_LOG(@"installGesture exception: %@",e);}
            if(!gChecking){
                @synchronized(NSNumber.class){gInstalledCache=nil; gInstalledCacheAt=nil;}
                LoadCache();
                LoadSelfCache();
            }
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCSharedSettingsChanged" object:nil];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            // 回前台只过间隔门：未到只读缓存红点，不扫描不联网
            MaybeAutoCheck(LCUC_L(@"回前台"),nil);
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            [[LCUCThemeRuntimeController shared] handleWindowGeometryChanged];
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            @try{[LCUCManager.shared installGesture:NO];}@catch(NSException *e){LCUC_LOG(@"installGesture exception: %@",e);}
            // 本体自检只随真正发生的检测一起跑，启动不单独联网
            MaybeAutoCheck(LCUC_L(@"启动"),nil);
        });
        // 前台常驻时每 30 分钟醒一次，是否真检由间隔决定（日志记触发来源/跳过原因）
        [NSTimer scheduledTimerWithTimeInterval:1800 repeats:YES block:^(NSTimer *t){MaybeAutoCheck(LCUC_L(@"定时"),nil);}];
        // 启动标记存活 8 秒才清：0.7.11 崩在 init 完成后的 tick 里，标记已清，
        // 下次不进安全模式、反复闪退进不去。8 秒内崩溃下次自动安全模式打开。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(8*NSEC_PER_SEC)),
                       dispatch_get_main_queue(),^{
            [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"LCUC.starting"];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),
                           ^{[NSUserDefaults.standardUserDefaults synchronize];});
        });
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{[NSUserDefaults.standardUserDefaults synchronize];[UD() synchronize];});
        LCUC_LOG(@"init ok %.0fms, startup guard clears in 8s",(NSDate.date.timeIntervalSince1970-_t0)*1000);
      }@catch(NSException *e){
        LCUC_LOG(@"LCUCInit exception: %@",e);
        gSafeMode=YES;
      }
    });
}
