// LCUpdateChecker 0.9.17 — LiveContainer 已安装 App 更新检测插件（源+GitHub+诊断+本体自检）
// 三指按压打开设置；读 LCAltStoreSourceURLs 源，bundleId 匹配版本；图标红点，按压弹菜单。
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <UserNotifications/UserNotifications.h>
#import <BackgroundTasks/BackgroundTasks.h>
#import <compression.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import "LCUCStrings.h"
#import "LCUCDesign.h"
#import "LCUCThemeUI.h"
#import "LCUCProcessPolicy.h"
#import "LCUCBackgroundPolicy.h"
#import "LCUCSelfUpdateVerify.h"
#import "LCUCSearchPolicy.h"
#import "LCUCVersionMapPolicy.h"
#import "LCUCGuestCheckPolicy.h"
#import "LCUCAuditPolicy.h"
#import "LCUCUpdateQueuePolicy.h"
#import "LCUCFullLog.h"
#import "LCUCProgress.h"
#import "LCUCBackup.h"
#import "LCUCWebDAV.h"
#import "LCUCKeychainBackup.h"
#import "LCUCSideloadBackup.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <sys/utsname.h>
#include <time.h>
#include <sys/time.h>
#include <sys/file.h>

#define LCUC_VERSION @"0.9.32"
static NSString *const kLCUCRepo=@"githubdulong/LCUpdateChecker";

static BOOL gSafeMode=NO;
// ===== 全量日志（默认开、无开关）：每行同步 append 写盘，杀后台/崩溃不丢；
// DiagReset 只清诊断日志 LCUC.log，永不清全量。1MB 轮转保留 full.log+full.1.log 两份，
// 最新一次完整记录必在其中。导出入口只在连点版本号 5 次的调试窗，不公开说明。=====
static NSString *LCUCFullLogDir(void){
    NSString *docs=LCUCDocuments();
    return docs?[LCUCPluginRoot(docs) stringByAppendingPathComponent:@"logs"]:nil;
}
static BOOL gFullLogEnabled=NO; // inert/SideStore/扩展进程不写：constructor 同步写盘违背后台零启动、与 SideStore 刷新竞态
static dispatch_queue_t LCUCFullLogQueue(void){
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once,^{ q=dispatch_queue_create("LCUC.fulllog",DISPATCH_QUEUE_SERIAL); });
    return q;
}
static void LCUCFullLogAppendSync(NSString *line, BOOL nonBlockingLock){
    @try{
        static NSString *dir; static dispatch_once_t once;
        dispatch_once(&once,^{ dir=LCUCFullLogDir();
            if(dir)[NSFileManager.defaultManager createDirectoryAtPath:dir
                withIntermediateDirectories:YES attributes:nil error:nil]; });
        if(!dir)return;
        struct timeval tv; gettimeofday(&tv,NULL);
        struct tm tmv; localtime_r(&tv.tv_sec,&tmv);
        char tbuf[64]; strftime(tbuf,sizeof(tbuf),"%Y-%m-%d %H:%M:%S",&tmv);
        char zbuf[16]; strftime(zbuf,sizeof(zbuf),"%z",&tmv);
        NSString *entry=[NSString stringWithFormat:@"[%s.%03d %s pid=%d] %@\n",
            tbuf,(int)(tv.tv_usec/1000),zbuf,(int)getpid(),line];
        NSData *data=[entry dataUsingEncoding:NSUTF8StringEncoding];
        NSString *cur=[dir stringByAppendingPathComponent:@"full.log"];
        NSString *prev=[dir stringByAppendingPathComponent:@"full.1.log"];
        NSString *lockPath=[dir stringByAppendingPathComponent:@"full.lock"];
        int lfd=open(lockPath.fileSystemRepresentation,O_CREAT|O_RDWR,0644);
        if(lfd>=0&&flock(lfd,LOCK_EX|(nonBlockingLock?LOCK_NB:0))!=0){
            close(lfd); return; // 崩溃 handler 拿不到锁直接跳过，防自死锁
        }
        struct stat st;
        unsigned long long size=(stat(cur.fileSystemRepresentation,&st)==0)?(unsigned long long)st.st_size:0;
        if(LCUCFullLogShouldRotate(size,data.length)){
            unlink(prev.fileSystemRepresentation);
            rename(cur.fileSystemRepresentation,prev.fileSystemRepresentation);
        }
        int fd=open(cur.fileSystemRepresentation,O_CREAT|O_WRONLY|O_APPEND,0644);
        if(fd>=0){ const uint8_t *b=data.bytes; NSUInteger left=data.length;
            while(left>0){ ssize_t w=write(fd,b,left); if(w<=0)break; b+=w; left-=w; }
            close(fd); }
        if(lfd>=0){ flock(lfd,LOCK_UN); close(lfd); }
    }@catch(NSException *e){}
}
static void LCUCFullLogAppend(NSString *line){
    if(!gFullLogEnabled)return;
    dispatch_async(LCUCFullLogQueue(),^{ LCUCFullLogAppendSync(line,NO); });
}
static void LCUCFullLogSync(void){ // 退后台/导出前落盘：先排空异步队列再 fsync
    if(gFullLogEnabled)dispatch_sync(LCUCFullLogQueue(),^{});
    @try{ NSString *dir=LCUCFullLogDir(); if(!dir)return;
        int fd=open([dir stringByAppendingPathComponent:@"full.log"].fileSystemRepresentation,O_RDWR);
        if(fd>=0){ fsync(fd); close(fd); } }@catch(NSException *e){}
}
static NSString *LCUCFullLogRawText(void){ // prev+current 拼接，时间序完整
    NSString *dir=LCUCFullLogDir(); if(!dir)return @"";
    NSMutableString *out=[NSMutableString string];
    for(NSString *name in @[@"full.1.log",@"full.log"]){
        // 容错解码：崩溃写一半的尾行不能让整份日志变空白
        NSString *t=LCUCFullLogDecodeData([NSData dataWithContentsOfFile:
            [dir stringByAppendingPathComponent:name]]);
        if(t.length)[out appendString:t];
    }
    return out;
}
static void LCUCFileLog(NSString *line){
    // 全量日志先同步落盘（RESET 标记也记，证明诊断被清过、全量没清）
    LCUCFullLogAppend([line isEqualToString:@"\x01RESET"]?@"--- diag reset (full log kept) ---":line);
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
 *const kSelfNotes=@"LCUC.selfNotes", *const kSelfChecked=@"LCUC.selfChecked",
 *const kSelfAssetSize=@"LCUC.selfAssetSize", *const kSelfAssetDigest=@"LCUC.selfAssetDigest", *const kBuiltinSources=@"LCUC.builtinSources",
 *const kAnimSelected=@"LCUC.animSelected", *const kAnimSelectedTitle=@"LCUC.animSelectedTitle";
static NSString *const kKeychainService=@"com.mutu.lcupdatechecker";
static NSString *const kHintRejected=@"LCUC.hintRejected"; // bid->repo，用户解除的自动绑定不自动绑回
static NSString *const kSourceCovered=@"LCUC.sourceCoveredBids"; // 已由 AltSource 源覆盖的 bid 集合，绑定页标注无需绑定
static NSString *const kChannelPrefs=@"LCUC.channelPrefs"; // bid->auto/source/github，每 App 渠道选择
static NSString *const kSourceCoveredBySource=@"LCUC.sourceCoveredBySource"; // url->[bid] 源覆盖归属
static NSString *const kVersionMapPending=@"LCUC.versionMapPending"; // 下载后待确认版本映射
static NSString *const kNotifiedVersions=@"LCUC.notifiedVersions";
static NSString *const kVersionMap=@"LCUC.versionMap"; // bid->{src,plist,build} 源版本与 IPA plist 不一致映射（iCTRL 死循环）
// ===== 仅测试用：连点版本号5次调试窗+下次刷新后强制后台检测（发布前可整段移除本段+调试窗方法+finish 消费点）=====
static NSString *const kTestForceBGCheck=@"LCUC.testForceBGCheck";
static BOOL LCUCTestForceBGArmed(void){return [UD() boolForKey:kTestForceBGCheck];}
static void LCUCTestForceBGSetArmed(BOOL on){
    if(on)[UD() setBool:YES forKey:kTestForceBGCheck];
    else [UD() removeObjectForKey:kTestForceBGCheck];
    [UD() synchronize];
}
static BOOL LCUCBGHooksInstalled(void); // 定义在后台检测段
static BOOL LCUCBGSchedulerRegistered(void);
static NSString *LCUCBGRegisterDetail(void);
// ===== 测试标记段结束 =====

// ---------- 工具 ----------
// JSON null 防护：GitHub/源 JSON 字段常为 null，NSNull 非 nil，?: 兜不住，必须类型校验
static NSString *SafeString(id v){return [v isKindOfClass:NSString.class]?v:([v isKindOfClass:NSNumber.class]?[v stringValue]:nil);}
static NSString *SafeStringOr(id v,NSString *def){return SafeString(v)?:def;}
static NSArray *SafeArray(id v){return [v isKindOfClass:NSArray.class]?v:@[];}
static NSDictionary *SafeDict(id v){return [v isKindOfClass:NSDictionary.class]?v:@{};}
static BOOL SafeBool(id v){return [v isKindOfClass:NSNumber.class]?[v boolValue]:NO;}
static BOOL BoolOr(id v,BOOL def){return [v isKindOfClass:NSNumber.class]?[v boolValue]:def;}
static NSInteger IntOr(id v,NSInteger def){return [v isKindOfClass:NSNumber.class]?[v integerValue]:def;}
static NSDictionary *LCUCChannelPrefs(void){return SafeDict(LCUCSharedOrUDValue(kChannelPrefs));}
// 检测相关 key 统一共享表：guest 读共享优先、写回共享（本体/guest 同一份设置与结果）
static NSArray<NSString*> *LCUCDetectSharedKeys(void){
    return @[kEnabled,kInterval,kScope,kLastCheck,@"LCUC.lastBGCheck",@"LCUC.lastBGAttempt",
             kLastAutoCheck,kLastAttempt,kCachedUpdates,kBindings,kCandidates,kIgnored,
             kChannelPrefs,kExtraSources,kDisabledSources,kLocalCheck,kNotify,kBuiltinSources,
             kSourceCovered,kSourceCoveredBySource,kHintRejected,kVersionMap,kVersionMapPending,
             kNotifiedVersions,kBadgeStyle];
}
static BOOL LCUCIsDetectSharedKey(NSString *key){return [LCUCDetectSharedKeys() containsObject:key];}
static id LCUCDetectValue(NSString *key){return LCUCSharedOrUDValue(key);}
static double LCUCDetectDouble(NSString *key){id v=LCUCDetectValue(key);
    return [v isKindOfClass:NSNumber.class]?[v doubleValue]:0;}
static void LCUCDetectSet(NSString *key,id value){
    if(value)[UD() setObject:value forKey:key]; else [UD() removeObjectForKey:key];
    if(LCUCIsDetectSharedKey(key))LCUCSharedSetValues(@{key:value?:NSNull.null});
}
static void LCUCDetectRemove(NSString *key){LCUCDetectSet(key,nil);}
static NSArray<NSDictionary*> *InstalledAppsImpl(BOOL verbose,BOOL forceFresh);
static NSArray<NSString*> *LCUCInstalledBids(void){
    NSMutableArray *bids=[NSMutableArray array];
    for(NSDictionary *a in InstalledAppsImpl(NO,NO)){
        NSString *bid=SafeString(a[@"bundleId"]);
        if(bid.length&&![bids containsObject:bid])[bids addObject:bid];
    }
    return bids;
}
// 待确定计数：只数待确定区（与绑定页一致）
static NSSet *LCUCSourceCoveredBids(void);
static NSInteger LCUCPendingCountNow(void){
    return LCUCPendingCount(LCUCInstalledBids(),SafeDict(LCUCDetectValue(kCandidates)),
                            SafeDict(LCUCDetectValue(kBindings)),LCUCChannelPrefs(),
                            LCUCSourceCoveredBids());
}
// 设置忽略列表统一汇总：App 忽略（绑定页/长按忽略）+ 版本忽略（忽略此版本）
static NSArray *LCUCUnifiedIgnoreEntriesNow(void){
    NSMutableDictionary *names=[NSMutableDictionary dictionary];
    for(NSDictionary *a in InstalledAppsImpl(NO,NO)){
        NSString *bid=SafeString(a[@"bundleId"]), *name=SafeString(a[@"name"]);
        if(bid.length&&name.length&&!names[bid])names[bid]=name;
    }
    return LCUCUnifiedIgnoreEntries(SafeDict(LCUCDetectValue(kCandidates)),
                                    SafeDict(LCUCDetectValue(kIgnored)),names);
}
static BOOL Enabled(void){return BoolOr(LCUCDetectValue(kEnabled),YES);}
static NSInteger IntervalHours(void){return MAX(0,MIN(168,IntOr(LCUCDetectValue(kInterval),24)));} // 默认 24 小时（未设置时；已设置不覆盖）
static NSInteger Scope(void){return MAX(0,MIN(2,IntOr(LCUCDetectValue(kScope),0)));} //0源 1全网GitHub 2双开
static id SharedOrUD(NSString *key){return LCUCSharedOrUDValue(key);} // 共享表优先，见 LCUCSharedStorage.h
static NSInteger TriggerType(void){id v=SharedOrUD(kTriggerType);return MAX(0,MIN(3,IntOr(v,3)));} //0多指点按 1长按 2摇一摇 3桌面宠物（默认，未设置时；已设置不覆盖）
static NSInteger TriggerFingers(void){return MAX(2,MIN(5,IntOr([UD() objectForKey:kTriggerFingers],3)));}
static NSInteger BadgeStyle(void){return MAX(0,MIN(1,IntOr(LCUCDetectValue(kBadgeStyle),0)));} //0红点 1版本号
static BOOL NotifyOn(void){return BoolOr(LCUCDetectValue(kNotify),YES);}
static BOOL LocalCheckOn(void){return BoolOr(LCUCDetectValue(kLocalCheck),YES);}
static BOOL BuiltinSourcesOn(void){return BoolOr(LCUCDetectValue(kBuiltinSources),YES);} // 内置大源聚合，默认开可关
// 本体把宠物关键设置同步到共享文件，guest 每秒读文件判定开关/形象/认领
static void LCUCSyncPetShared(void){
    // host 与 guest 都可调用：只同步本进程 UD 里相对基线变过的 key，
    // 首轮基线逻辑保证 guest 空 UD 不冲共享表、guest 设置里改的形象能回写共享表。
    // 调用方只在 Active 的 petClaimTick 里调，后台零启动不变。
    // 只同步本体 UD 里变过的 key：guest 改的开关/形象写共享文件，
    // 本体每 0.5s 全量回写会把 guest 改动冲回旧值（开关在 guest 改无效真因）。
    static NSMutableDictionary *lastSynced;
    if(!lastSynced)lastSynced=[NSMutableDictionary dictionary];
    NSMutableDictionary *v=[NSMutableDictionary dictionary];
    NSMutableArray *syncKeys=[@[kTriggerType,kFloatStyle,kAnimSelected,kAnimSelectedTitle,kFloatSize,kFloatAlpha,kFloatDockDelay,kFloatPeekInterval,kFloatCustomURL,kFloatPos,
                          kLCUCStyle8Mode,kLCUCSelectedThemeId,kLCUCThemeCacheFolder,kLCUCThemeDirectory,kLCUCThemeFolder,kLanguage,
                          kLCUCThemeDirectoryBookmark,kLCUCThemeCacheBookmark,kLCUCActivityFrequencyKey,@"LCUC.theme.selectedFolder"] mutableCopy];
    [syncKeys addObjectsFromArray:LCUCDetectSharedKeys()]; // 检测设置/结果 guest 共享
    for(NSString *k in syncKeys){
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
static BOOL LCUCBoolSignal(NSString *name){
    @try{
        SEL sel=NSSelectorFromString(name);
        if([NSUserDefaults respondsToSelector:sel])
            return ((BOOL(*)(id,SEL))[NSUserDefaults methodForSelector:sel])(NSUserDefaults.class,sel);
    }@catch(NSException *e){}
    return NO;
}
static BOOL LCUCIsSideStoreProcess(void){return LCUCBoolSignal(@"isSideStore");}
static BOOL LCUCIsLiveProcess(void){return LCUCBoolSignal(@"isLiveProcess");}
static BOOL LCUCHasLCSignal(void){
    @try{
        SEL sel=NSSelectorFromString(@"lcMainBundle");
        if([NSUserDefaults respondsToSelector:sel]&&
           ((id(*)(id,SEL))[NSUserDefaults methodForSelector:sel])(NSUserDefaults.class,sel))return YES;
    }@catch(NSException *e){}
    const char *lcHome=getenv("LC_HOME_PATH");
    return lcHome&&lcHome[0];
}
static BOOL LCUCIsExtensionProcess(void){
    NSString *path=NSBundle.mainBundle.bundlePath?:@"";
    return [path containsString:@".appex/"]||[path hasSuffix:@".appex"];
}
static NSInteger LCUCAppStateSignal(void){
    @try{
        UIApplication *app=UIApplication.sharedApplication;
        if(!app)return -1;
        return (NSInteger)app.applicationState; // 0 Active / 1 Inactive / 2 Background
    }@catch(NSException *e){return -1;}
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
    if(style==6){NSString *t=SafeString(SharedOrUD(kAnimSelectedTitle));return t.length?LCUC_L(t):LCUC_L(@"单选动画");}
    return LCUC_L(@"哆啦A梦");
}
static NSString *FloatAppearanceSummary(void){
    static NSString *cached; static NSTimeInterval cachedAt; static NSString *cachedKey;
    // 缓存键带形象 id：同 style 内换主题/动画/自定义图立即失效，不显旧摘要
    NSString *identityKey=[NSString stringWithFormat:@"%ld|%ld|%@|%@|%@|%@",
        (long)LCUCLanguage(),(long)FloatStyle(),SafeString(SharedOrUD(kLCUCSelectedThemeId))?:@"",
        SafeString(SharedOrUD(kAnimSelected))?:@"",SafeString(SharedOrUD(kFloatCustomURL))?:@"",
        SafeString(SharedOrUD(kLCUCThemeFolder))?:@""];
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
    // hash 型恒低于正式版（与 LCUCVMCompareVersions 同口径）：旧逻辑 hash
    // 无数字段走字符串比较，ff3aa... 比已装 1.0.9 还高，每轮重复提示；
    // hash 是否真更新走 LowSourceHasUpdate 的映射/时间证据判定。
    BOOL ha=LCUCVMIsPureTagVersion(a),hb=LCUCVMIsPureTagVersion(b);
    if(ha!=hb)return ha?NSOrderedAscending:NSOrderedDescending;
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
// 忽略判定：只忽略被忽略的那个版本，新版本（不同版本号/hash）重新提醒。
// 纯逻辑在 LCUCAuditPolicy.h：v1.98.16 与 1.98.16 视为同一版（iCTRL 实测），
// hash 版本只认完全相同——旧版按大小比较会把字典序更靠前的新 hash/新版本
// 永久吞掉（Facet b60a95af... 实测风险）。源/GitHub/本地/缓存/后台/终过滤
// 全走这里，红点/角标/通知随 gUpdates 同口径。
static BOOL IsIgnoredVersion(NSDictionary *ignored,NSString *bid,NSString *ver){
    return LCUCIsVersionIgnoredIn(SafeDict(ignored),bid,ver);
}
static NSDictionary *IgnoredVersions(void){return SafeDict(LCUCDetectValue(kIgnored));}
// App 忽略统一出口：源/GitHub/本地/hint/缓存/通知/红点全走这里过滤
static BOOL IsAppIgnored(NSString *bid){
    return LCUCIsAppIgnoredIn(SafeDict(LCUCDetectValue(kCandidates)),bid);
}
// 版本映射判定：源版本与 IPA plist 不一致时记录，同一源版本+已装 plist/build
// 一致判定已是该版不再提示；源再升版/plist/build 变了照常提示。手动忽略独立生效。
static BOOL IsVersionMappedSuppressed(NSString *bid,NSString *srcVer,NSString *installedVer,NSString *installedBuild){
    if(!bid.length)return NO;
    NSDictionary *entry=SafeDict(SafeDict(LCUCDetectValue(kVersionMap))[bid]);
    return LCUCVMIsSuppressed(entry,srcVer,installedVer,installedBuild);
}
static void RecordVersionMap(NSString *bid,NSString *srcVer,NSString *plistVer,NSString *build,NSString *reason){
    if(!bid.length||!LCUCVMShouldRecord(srcVer,plistVer))return;
    NSMutableDictionary *map=[SafeDict(LCUCDetectValue(kVersionMap)) mutableCopy];
    if(!LCUCVMShouldStore(SafeDict(map[bid]),srcVer,plistVer,build))return;
    map[bid]=@{@"src":srcVer,@"plist":plistVer,@"build":build?:@""};
    LCUCDetectSet(kVersionMap,map); [UD() synchronize];
    LCUC_LOG(@"version map recorded (%@): %@ src %@ -> plist %@ build %@, same source version won't prompt again",
             reason?:@"-",bid,srcVer,plistVer,build?:@"?");
}
static BOOL BidMatches(NSString *a,NSString *b);
// 下载后待确认映射：下载完成只记 pending，交给 LC 且装后复检确认才转正式，
// 用户取消安装不抑制下次提示（旧版下载即记正式映射，取消也永不再提示）。
static void RecordVersionMapPending(NSString *bid,NSString *srcVer,NSString *plistVer,
                                    NSString *build,NSString *preVer,NSString *preBuild){
    if(!bid.length||!LCUCVMShouldRecord(srcVer,plistVer))return;
    NSMutableDictionary *map=[SafeDict(LCUCDetectValue(kVersionMapPending)) mutableCopy];
    map[bid]=@{@"src":srcVer,@"plist":plistVer,@"build":build?:@"",
               @"preVer":preVer?:@"",@"preBuild":preBuild?:@"",
               @"ts":@(NSDate.date.timeIntervalSince1970)};
    LCUCDetectSet(kVersionMapPending,map); [UD() synchronize];
    LCUC_LOG(@"version map pending: %@ src %@ -> plist %@ build %@ (confirm after install)",
             bid,srcVer,plistVer,build?:@"?");
}
static void MarkVersionMapHandedToInstall(NSString *bid){
    NSMutableDictionary *map=[SafeDict(LCUCDetectValue(kVersionMapPending)) mutableCopy];
    NSMutableDictionary *e=[SafeDict(map[bid]) mutableCopy];
    if(!e.count)return;
    e[@"handedAt"]=@(NSDate.date.timeIntervalSince1970);
    map[bid]=e; LCUCDetectSet(kVersionMapPending,map); [UD() synchronize];
}
static void ConfirmPendingVersionMaps(NSArray<NSDictionary*> *apps){
    NSMutableDictionary *pending=[SafeDict(LCUCDetectValue(kVersionMapPending)) mutableCopy];
    if(!pending.count)return;
    BOOL changed=NO;
    for(NSString *bid in [pending.allKeys copy]){
        NSDictionary *inst=nil;
        for(NSDictionary *a in apps)
            if(BidMatches(bid,a[@"bundleId"])||BidMatches(bid,a[@"cfBundleId"])){inst=a;break;}
        if(!inst)continue;
        if(LCUCVMPendingConfirmed(SafeDict(pending[bid]),inst[@"version"],inst[@"build"],
                                  [inst[@"mtime"] doubleValue])){
            NSDictionary *e=SafeDict(pending[bid]);
            RecordVersionMap(bid,e[@"src"],e[@"plist"],e[@"build"],@"post-install-confirm");
            [pending removeObjectForKey:bid]; changed=YES;
            LCUC_LOG(@"version map confirmed after install: %@",bid);
        }
    }
    if(changed){LCUCDetectSet(kVersionMapPending,pending);[UD() synchronize];}
}
// bundleId 精确匹配：旧版点边界前缀会把 com.foo 误配 com.foo.bar 另一 App；
// patch 后 cfBundleId 由已安装映射精确解析，不再靠前缀猜。
static BOOL BidMatches(NSString *a,NSString *b){
    return a.length&&b.length&&[a isEqualToString:b];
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
static void SaveCache(NSDictionary<NSString*,LCUCUpdate*> *updates);
static void SyncAppBadge(void);
// App 忽略立即清更新/角标（绑定页忽略动作与各过滤点共用）
static void LCUCApplyAppIgnoreNow(NSString *bid){
    if(bid.length&&gUpdates[bid]){ [gUpdates removeObjectForKey:bid]; SaveCache(gUpdates); }
    SyncAppBadge();
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
}
static void SyncAppBadge(void){ // 通知角标与可更新数同步唯一出口
    // 旧版在此无限递归 dispatch_async：角标从未真正设置，主队列被空转任务
    // 持续占满，通知回调/界面都变慢不灵敏。直接按可更新数设置（通知关则清）。
    void (^apply)(void)=^{
        NSInteger n=0;
        NSDictionary *ignored=IgnoredVersions();
        if(NotifyOn())for(NSString *bid in gUpdates)
            if(!IsAppIgnored(bid)&&!IsIgnoredVersion(ignored,bid,gUpdates[bid].latestVersion))n++;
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
static long long gSelfAssetSize=0;          // GitHub asset 精确 size，0=API 未给/旧缓存
static NSString *gSelfAssetDigest;          // GitHub asset digest（sha256:<hex>），nil=API 未给
static BOOL gSelfChecked=NO,gSelfChecking=NO;
static BOOL gSelfLastCheckOK=NO;            // 最近一次自检是否成功拿到 Release（下载前复检判定用）
static NSMutableArray<void(^)(void)> *gSelfCheckWaiters; // 自检在跑时排队的完成回调
static BOOL SelfUpdateAvailable(void){
    return gSelfLatestVersion.length&&CompareVersions(gSelfLatestVersion,LCUC_VERSION)==NSOrderedDescending;
}
static NSMutableDictionary<NSString*,NSString*> *gSourceLatest; // 本轮源内最新版本 bid->version，交叉验证用
static NSMutableDictionary<NSString*,NSString*> *gGitHubLatest; // 本轮 GitHub 最新版本 bid->version
static NSMutableDictionary<NSString*,NSMutableSet<NSString*>*> *gSourceCoveredByURL; // 本轮 url->覆盖 bid
static NSMutableSet<NSString*> *gCheckSucceededSourceURLs; // 本轮成功源
static NSArray<NSString*> *gCheckSourceURLs; // 本轮启用源快照
// 源已覆盖 bid 集合：按源归属持久化 ∪ 旧无归属集合 ∪ 本轮源内最新。
static NSSet *LCUCSourceCoveredBids(void){
    NSMutableSet *s=[NSMutableSet setWithSet:
        LCUCSourceCoveredUnion(SafeDict(LCUCDetectValue(kSourceCoveredBySource)))];
    [s addObjectsFromArray:SafeArray(LCUCDetectValue(kSourceCovered))];
    if(gSourceLatest)[s addObjectsFromArray:gSourceLatest.allKeys];
    return s;
}
// 源覆盖落盘：前台成功源替换/失败保留/停用剔除；后台成功源合并写入。
static void LCUCUpdateSourceCovered(NSDictionary *roundBySource,NSSet *succeeded,
                                    NSSet *enabled,BOOL foreground){
    NSMutableDictionary *old=[SafeDict(LCUCDetectValue(kSourceCoveredBySource)) mutableCopy];
    if(!old.count){
        NSArray *legacy=SafeArray(LCUCDetectValue(kSourceCovered));
        if(legacy.count)old[@"__legacy__"]=legacy;
    }
    NSDictionary *merged=LCUCMergeSourceCovered(old,roundBySource,succeeded,enabled,foreground);
    LCUCDetectSet(kSourceCoveredBySource,merged);
    LCUCDetectSet(kSourceCovered,LCUCSourceCoveredUnion(merged).allObjects);
}
static NSMutableSet<NSString*> *gCheckFailedGitHubBids; // 本轮 GitHub 失败的 bid（401/404/限流/网络）
static NSMutableSet<NSString*> *gCheckFailedSourceURLs; // 本轮拉取/解析失败的源
static BOOL gCheckLocalFailed=NO;
static NSInteger gCheckErrorCount=0; // 结构化异常计数，不再扫诊断文本猜
static BOOL gCheckRateLimited=NO;
static void NoteCheckFailure(NSMutableSet *set,NSString *key){
    if(!key.length)return;
    @synchronized(NSNumber.class){ if(![set containsObject:key])gCheckErrorCount++; [set addObject:key]; }
}
static NSDate *gLastResult;
static NSMutableArray<NSString*> *gDiagLines;
static void Diag(NSString *fmt,...){
    va_list ap; va_start(ap,fmt);
    NSString *line=[[NSString alloc] initWithFormat:fmt arguments:ap]; va_end(ap);
    if(LCUCIsGuestProcess()){ LCUC_LOG(@"[guest] %@",line); return; } // guest 不污染本体诊断表/持久化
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
    // 待确定数实时算（只数待确定区）：操作后立即归区更新，
    // 不等下次检测；存的 parts.pending 只是检测当时快照。
    pending=LCUCPendingCountNow();
    return [NSString stringWithFormat:LCUC_L(@"可更新 %lu · 待确定 %ld · %.1f秒%@%@"),
        (unsigned long)updates,pending,dur,
        err?[NSString stringWithFormat:LCUC_L(@" · %ld 项异常(看诊断)"),err]:@"",
        rate?LCUC_L(@" · GitHub搜索限额(已节流缓存)"):@""];
}
static NSString *LocalizedTriggerText(NSString *raw){
    if(!raw.length)return @"";
    NSDictionary *map=@{@"手动":@"手动",@"Manual":@"手动",@"间隔变更":@"间隔变更",@"Interval changed":@"间隔变更",
        @"回前台":@"回前台",@"Return to foreground":@"回前台",@"启动":@"启动",@"Launch":@"启动",
        @"定时":@"定时",@"Scheduled":@"定时",@"后台":@"后台",@"Background":@"后台"};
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
            NSString *buildVer=SafeString(info[@"CFBundleVersion"]);
            NSString *disp=SafeString(info[@"CFBundleDisplayName"])?:SafeString(info[@"CFBundleName"])?:[name stringByDeletingPathExtension];
            if(bid&&ver&&![seen containsObject:bid]){
                [seen addObject:bid];
                NSString *hintKey=nil;
                NSString *hint=RepoHintFromDict(lcInfo,&hintKey)?:RepoHintFromDict(info,&hintKey);
                NSDate *mtime=[NSFileManager.defaultManager attributesOfItemAtPath:appPath error:nil][NSFileModificationDate];
                BOOL isShared=!(docs&&[dir isEqualToString:[docs stringByAppendingPathComponent:@"Applications"]]);
                NSMutableDictionary *entry=[@{@"bundleId":bid,@"cfBundleId":cfBid?:bid,@"version":ver,@"build":buildVer?:@"",@"name":disp,
                    @"mtime":@(mtime?mtime.timeIntervalSince1970:0),
                    @"path":appPath,@"folder":name,@"shared":@(isShared),
                    @"hidden":@([info[@"isHidden"] boolValue]||[lcInfo[@"isHidden"] boolValue]),
                    @"jit":@([lcInfo[@"isJITNeeded"] boolValue]),
                    @"container":SafeString(lcInfo[@"LCDataUUID"])?:@""} mutableCopy];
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

static NSArray<NSString*> *AllSourceURLsImpl(BOOL verbose){
    NSMutableArray *out=[NSMutableArray array];
    id stored=LCUCHostSources();
    if(verbose)Diag(LCUC_L(@"LCAltStoreSourceURLs 原始类型: %@"),stored?NSStringFromClass([stored class]):LCUC_L(@"(空，未在LC添加源)"));
    if([stored isKindOfClass:NSArray.class])
        for(id u in stored) if([u isKindOfClass:NSString.class]&&[u length]&&![out containsObject:u])[out addObject:u];
    for(id u in SafeArray(LCUCDetectValue(kExtraSources)))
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
        if(added&&verbose)Diag(LCUC_L(@"内置大源聚合补入 %ld 个源（设置可关）"),(long)added);
    }
    NSArray *disabled=SafeArray(LCUCDetectValue(kDisabledSources));
    [out removeObjectsInArray:disabled];
    if(disabled.count&&verbose)Diag(LCUC_L(@"已停用源 %lu 个（源管理里可恢复）"),(unsigned long)disabled.count);
    if(verbose)Diag(LCUC_L(@"源地址共 %lu 个:"),(unsigned long)out.count);
    if(verbose)for(NSString *u in out)Diag(@"  %@",u);
    return out;
}
static NSArray<NSString*> *AllSourceURLs(void){return AllSourceURLsImpl(YES);}
// 全量日志导出文本：当前状态快照（设备/设置/源/绑定/已安装/缓存更新）+ 全部日志记录。
// token 只记已填/未填，永不写值；脱敏版再过 LCUCFullLogRedact。
static NSString *LCUCFullLogExportText(BOOL redacted){
    NSMutableString *o=[NSMutableString string];
    struct utsname un; uname(&un);
    NSDateFormatter *df=[NSDateFormatter new];
    df.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat=@"yyyy-MM-dd HH:mm:ss Z";
    [o appendFormat:@"===== LCUpdateChecker full log =====\nexported: %@\nplugin: %@\n",
        [df stringFromDate:NSDate.date],LCUC_VERSION];
    [o appendFormat:@"device: %s  os: %@ %@  process: %@ pid=%d\n",
        un.machine,UIDevice.currentDevice.systemName,UIDevice.currentDevice.systemVersion,
        NSProcessInfo.processInfo.processName,(int)getpid()];
    [o appendFormat:@"bundle: %@  guest=%d sideStore=%d liveProcess=%d extension=%d safeMode=%d\n",
        NSBundle.mainBundle.bundleIdentifier?:@"-",LCUCIsGuestProcess(),LCUCIsSideStoreProcess(),
        LCUCIsLiveProcess(),LCUCIsExtensionProcess(),gSafeMode];
    [o appendFormat:@"settings: enabled=%d interval=%ldh scope=%ld trigger=%ld local=%d builtin=%d notify=%d badge=%ld tokenSet=%d\n",
        Enabled(),(long)IntervalHours(),(long)Scope(),(long)TriggerType(),LocalCheckOn(),
        BuiltinSourcesOn(),NotifyOn(),(long)BadgeStyle(),[UD() boolForKey:@"LCUC.tokenSet"]];
    [o appendFormat:@"lastCheck=%.0f lastAuto=%.0f lastAttempt=%.0f lastBG=%.0f summary=%@\n",
        LCUCDetectDouble(kLastCheck),LCUCDetectDouble(kLastAutoCheck),LCUCDetectDouble(kLastAttempt),
        LCUCDetectDouble(@"LCUC.lastBGCheck"),SafeString([UD() objectForKey:kLastSummary])?:@"-"];
    NSArray *srcs=AllSourceURLsImpl(NO);
    [o appendFormat:@"sources(%lu):\n",(unsigned long)srcs.count];
    for(NSString *u in srcs)[o appendFormat:@"  %@\n",u];
    NSDictionary *bind=SafeDict(LCUCDetectValue(kBindings));
    [o appendFormat:@"bindings(%lu):\n",(unsigned long)bind.count];
    for(NSString *k in [bind.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [o appendFormat:@"  %@ -> %@\n",k,bind[k]];
    NSDictionary *ign=SafeDict(LCUCDetectValue(kIgnored));
    [o appendFormat:@"ignored(%lu): %@\n",(unsigned long)ign.count,
        [ign.allKeys sortedArrayUsingSelector:@selector(compare:)]];
    NSArray *apps=InstalledAppsImpl(NO,NO);
    [o appendFormat:@"installed(%lu):\n",(unsigned long)apps.count];
    for(NSDictionary *a in apps)
        [o appendFormat:@"  %@ %@ %@ build=%@\n",a[@"name"]?:@"-",a[@"bundleId"]?:@"-",
            a[@"version"]?:@"-",a[@"build"]?:@"-"];
    // gUpdates 只在主线程改：导出在后台时先回主线程拷快照，防枚举竞态崩溃
    __block NSArray *updKeys=nil;
    if(NSThread.isMainThread) updKeys=gUpdates.allKeys;
    else dispatch_sync(dispatch_get_main_queue(),^{ updKeys=gUpdates.allKeys; });
    [o appendFormat:@"cachedUpdates(%lu): %@\n",(unsigned long)updKeys.count,
        [updKeys sortedArrayUsingSelector:@selector(compare:)]];
    [o appendString:@"===== log records (all) =====\n"];
    [o appendString:LCUCFullLogRawText()];
    return redacted?LCUCFullLogRedact(o):o;
}


// 发布时间解析：GitHub published_at ISO8601 / 源 versions date（ISO 或时间戳）
static NSTimeInterval ParseReleaseTime(id v){
    if([v isKindOfClass:NSNumber.class]){
        double t=[v doubleValue]; return t>1e12?t/1000.0:t;
    }
    NSString *str=SafeString(v); if(!str.length)return 0;
    if([str doubleValue]>1e9 && [str rangeOfCharacterFromSet:
        [NSCharacterSet characterSetWithCharactersInString:@"-/:TZ"]].location==NSNotFound){
        double t=[str doubleValue]; return t>1e12?t/1000.0:t;
    }
    static NSArray *fmts; static dispatch_once_t once;
    dispatch_once(&once,^{fmts=@[@"yyyy-MM-dd'T'HH:mm:ssZZZZZ",@"yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ",
        @"yyyy-MM-dd HH:mm:ss",@"yyyy-MM-dd"];});
    for(NSString *f in fmts){
        NSDateFormatter *df=[NSDateFormatter new];
        df.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.timeZone=[NSTimeZone timeZoneWithAbbreviation:@"UTC"];
        df.dateFormat=f;
        NSDate *d=[df dateFromString:str];
        if(d)return d.timeIntervalSince1970;
    }
    return 0;
}
// 基线映射：时间证据推定已装当前源版本（未实测包内，base=1 标记，
// 后续源升版仍须时间证据放行，防源滞后追赶误报降级）
static void RecordVersionMapBaseline(NSString *bid,NSString *srcVer,NSString *plistVer,NSString *build){
    if(!bid.length||!LCUCVMShouldRecordBaseline(srcVer,plistVer))return;
    @synchronized(NSNumber.class){
        NSMutableDictionary *map=[SafeDict(LCUCDetectValue(kVersionMap)) mutableCopy];
        NSDictionary *old=SafeDict(map[bid]);
        if(old.count&&![old[@"base"] boolValue]&&
           LCUCVMCompareVersions(plistVer,SafeString(old[@"plist"])?:@"")==NSOrderedSame)
            return; // 已有实测映射，不被基线覆盖
        if(!LCUCVMShouldStore(old,srcVer,plistVer,build)&&old.count)return;
        map[bid]=@{@"src":srcVer,@"plist":plistVer,@"build":build?:@"",@"base":@YES};
        LCUCDetectSet(kVersionMap,map); [UD() synchronize];
    }
    LCUC_LOG(@"version map baseline recorded: %@ src %@ -> plist %@ build %@",
             bid,srcVer,plistVer,build?:@"?");
}
// 源滞后基线静默前进：只前进不后退、绝不覆盖实测映射（纯逻辑守卫）。
static void AdvanceVersionMapBaseline(NSString *bid,NSString *srcVer,NSString *plistVer,NSString *build){
    if(!bid.length)return;
    @synchronized(NSNumber.class){
        NSMutableDictionary *map=[SafeDict(LCUCDetectValue(kVersionMap)) mutableCopy];
        NSDictionary *old=SafeDict(map[bid]);
        if(!LCUCVMShouldAdvanceBaseline(old,srcVer,plistVer))return;
        map[bid]=@{@"src":srcVer,@"plist":plistVer,@"build":build?:@"",@"base":@YES};
        LCUCDetectSet(kVersionMap,map); [UD() synchronize];
    }
    LCUC_LOG(@"version map baseline advanced (source lag): %@ src %@ -> plist %@ build %@",
             bid,srcVer,plistVer,build?:@"?");
}
// 源版本低于已装时的统一判定入口（源/GitHub/后台三渠道一致）：
// 返回 YES 才出更新；基线记录与判定原因在此统一落 Diag/日志。
// 相等/更高不进这里（调用层已挡，入口再守一层防日志误导）。
static BOOL LowSourceHasUpdate(NSDictionary *local,NSString *srcVer,
                               NSTimeInterval releaseTime,NSString *channel,BOOL diag){
    if(!LCUCVMShouldEnterLowSource(srcVer,local[@"version"]))return NO;
    NSString *bid=local[@"bundleId"];
    NSDictionary *entry=SafeDict(SafeDict(LCUCDetectValue(kVersionMap))[bid]);
    NSTimeInterval mtime=[local[@"mtime"] doubleValue];
    NSInteger dec=LCUCVMUpdateDecision(entry,srcVer,local[@"version"],local[@"build"],
                                       mtime,releaseTime);
    NSString *msg=nil;
    if(dec==1){
        BOOL byMap=entry.count&&![entry[@"base"] boolValue]&&
            LCUCVMCompareVersions(srcVer,SafeString(entry[@"src"])?:@"")==NSOrderedDescending;
        msg=[NSString stringWithFormat:LCUC_L(@"%@ %@ 源版本 %@ 低于包内 %@，%@判定有更新"),
            channel,local[@"name"],srcVer,local[@"version"],
            byMap?LCUC_L(@"版本映射（源高于记录）"):LCUC_L(@"时间证据（已装早于发布时间）")];
    }else if(dec==2){
        RecordVersionMapBaseline(bid,srcVer,local[@"version"],local[@"build"]);
        msg=[NSString stringWithFormat:LCUC_L(@"%@ %@ 源版本 %@ 低于包内 %@，已装晚于发布时间，记基线映射不提示"),
            channel,local[@"name"],srcVer,local[@"version"]];
    }else if(dec==4){
        AdvanceVersionMapBaseline(bid,srcVer,local[@"version"],local[@"build"]);
        msg=[NSString stringWithFormat:LCUC_L(@"%@ %@ 源版本 %@ 低于包内 %@，源滞后追赶，更新基线不提示"),
            channel,local[@"name"],srcVer,local[@"version"]];
    }else if(dec==3&&(entry.count||releaseTime>0)){
        msg=[NSString stringWithFormat:LCUC_L(@"%@ %@ 源版本 %@ 低于包内 %@，无可靠时间证据无法判定，不提示"),
            channel,local[@"name"],srcVer,local[@"version"]];
    }else if(dec==0&&entry.count&&
             LCUCVMCompareVersions(srcVer,local[@"version"])==NSOrderedAscending){
        msg=[NSString stringWithFormat:LCUC_L(@"%@ %@ 源版本 %@ 低于包内 %@，版本映射判定已是该版，不提示"),
            channel,local[@"name"],srcVer,local[@"version"]];
    }
    if(msg){ if(diag)Diag(@"%@",msg); else LCUC_LOG(@"%@",msg); }
    return dec==1;
}

static NSDictionary *LatestVersionEntry(NSArray *vers,NSDictionary *app){
    // 选最新走纯逻辑：有日期按日期（正式版/hash 混排不靠字典序选旧 hash），
    // 无日期正式版取数字最高、纯 hash 取首条。源/本地/后台三渠道共用。
    NSDictionary *best=LCUCVMSelectLatestEntry(vers);
    if(best)return best;
    return SafeString(app[@"version"])?app:nil;
}
static void CheckSourceMode(NSArray *apps,NSDictionary *ignored,NSMutableDictionary *found,dispatch_group_t group){
    NSMutableDictionary *byBid=[NSMutableDictionary dictionary];
    for(NSDictionary *a in apps){byBid[a[@"bundleId"]]=a; byBid[a[@"cfBundleId"]]=a;}
    NSArray *sourceURLs=AllSourceURLs();
    gCheckSourceURLs=sourceURLs;
    ProgressAddTotal(sourceURLs.count,LCUC_L(@"源检测"));
    if(!sourceURLs.count)Diag(LCUC_L(@"⚠️ 没有任何源地址：请在 LC 源页面添加源，或在插件设置里添加源地址"));
    for(NSString *urlStr in sourceURLs){
        NSURL *url=[NSURL URLWithString:urlStr]; if(!url){Diag(LCUC_L(@"源URL无效: %@"),urlStr);NoteCheckFailure(gCheckFailedSourceURLs,urlStr);ProgressStep(LCUC_L(@"源检测"));continue;}
        dispatch_group_enter(group);
        NSMutableURLRequest *sreq=[NSMutableURLRequest requestWithURL:url]; sreq.timeoutInterval=20;
        [[NSURLSession.sharedSession dataTaskWithRequest:sreq completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
            NSInteger code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
            if(data&&data.length<=12*1024*1024&&!err&&code<400){
                NSError *jerr=nil;
                NSDictionary *json=[NSJSONSerialization JSONObjectWithData:data options:0 error:&jerr];
                if(![json isKindOfClass:NSDictionary.class]){Diag(LCUC_L(@"源 %@ 解析失败 HTTP%ld %@"),urlStr,(long)code,jerr.localizedDescription?:LCUC_L(@"非JSON"));NoteCheckFailure(gCheckFailedSourceURLs,urlStr);ProgressStep(LCUC_L(@"源检测"));dispatch_group_leave(group);return;}
                if(![json[@"apps"] isKindOfClass:NSArray.class]){Diag(LCUC_L(@"源 %@ 响应无 apps 数组，不记成功"),urlStr);NoteCheckFailure(gCheckFailedSourceURLs,urlStr);ProgressStep(LCUC_L(@"源检测"));dispatch_group_leave(group);return;}
                NSString *srcName=SafeString(json[@"name"])?:url.host;
                @synchronized(found){ if(!gCheckSucceededSourceURLs)gCheckSucceededSourceURLs=[NSMutableSet set];
                    [gCheckSucceededSourceURLs addObject:urlStr];
                    if(!gSourceCoveredByURL)gSourceCoveredByURL=[NSMutableDictionary dictionary];
                    if(!gSourceCoveredByURL[urlStr])gSourceCoveredByURL[urlStr]=[NSMutableSet set]; }
                NSArray *srcApps=SafeArray(json[@"apps"]);
                Diag(LCUC_L(@"源「%@」HTTP%ld，含 %lu 个 app"),srcName,(long)code,(unsigned long)srcApps.count);
                NSInteger matched=0;
                for(NSDictionary *app in srcApps){
                    if(![app isKindOfClass:NSDictionary.class])continue;
                    NSString *bid=SafeString(app[@"bundleIdentifier"]); NSDictionary *local=bid?byBid[bid]:nil;
                    if(!local)continue;
                    // 源覆盖先记（渠道过滤/无版本之前，与后台口径一致）：
                    // github-only 或源内无版本的 App 切回自动后不暂落待确定
                    @synchronized(found){ [gSourceCoveredByURL[urlStr] addObject:local[@"bundleId"]]; }
                    if(!LCUCChannelAllowsSource(LCUCChannelPrefs(),local[@"bundleId"]))continue; // 用户选只用 GitHub
                    matched++;
                    NSDictionary *latest=LatestVersionEntry(SafeArray(app[@"versions"]),app);
                    NSString *newVer=SafeString(latest[@"version"])?:SafeString(app[@"version"]);
                    Diag(LCUC_L(@"  匹配 %@ 本地%@ 源内%@"),local[@"name"],local[@"version"],newVer?:LCUC_L(@"(无版本)"));
                    if(!newVer)continue;
                    @synchronized(found){ if(!gSourceLatest)gSourceLatest=[NSMutableDictionary dictionary];
                        NSString *old=gSourceLatest[local[@"bundleId"]];
                        if(!old||CompareVersions(newVer,old)==NSOrderedDescending)gSourceLatest[local[@"bundleId"]]=newVer; }
                    if(IsAppIgnored(local[@"bundleId"]))continue; // App 忽略全渠道过滤
                    if(IsIgnoredVersion(ignored,local[@"bundleId"],newVer)){
                        Diag(LCUC_L(@"  忽略 %@ %@（已忽略此版本，不再提醒）"),local[@"name"],newVer);continue;}
                    { NSString *dlName=[SafeString(latest[@"downloadURL"])?:SafeString(app[@"downloadURL"]) lastPathComponent];
                      if(LCUCVMAssetHintSuppresses(newVer,LCUCVMAssetVersionHint(dlName?@[dlName]:nil),local[@"version"])){
                        Diag(LCUC_L(@"  %@ 纯标签 %@ 资产版本不高于已装 %@，不提示"),local[@"name"],newVer,local[@"version"]);continue;} }
                    if(CompareVersions(newVer,local[@"version"])==NSOrderedDescending){
                        if(IsVersionMappedSuppressed(local[@"bundleId"],newVer,local[@"version"],local[@"build"])){
                            Diag(LCUC_L(@"  版本映射 %@ 源内%@ 对应已安装 plist %@，判定已是该版，不再提示"),local[@"name"],newVer,local[@"version"]);continue;}
                    }else if(LCUCVMShouldEnterLowSource(newVer,local[@"version"])){
                        if(!LowSourceHasUpdate(local,newVer,
                            ParseReleaseTime(latest[@"date"]?:app[@"date"]),LCUC_L(@"源"),YES))continue;
                    }else continue; // 源与已装相等：不提示、不进低源判定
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
static NSMutableURLRequest *GitHubRequestTimeout(NSString *urlStr,NSTimeInterval timeout){
    NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.timeoutInterval=timeout;
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:@"LCUpdateChecker" forHTTPHeaderField:@"User-Agent"];
    NSString *token=KeychainGet(@"github-token");
    if(token.length)[req setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    return req;
}
static NSMutableURLRequest *GitHubRequest(NSString *urlStr){return GitHubRequestTimeout(urlStr,25);}
static NSString *URLEscape(NSString *s){
    NSMutableCharacterSet *cs=[NSCharacterSet.URLQueryAllowedCharacterSet mutableCopy];
    [cs removeCharactersInString:@"&=+"]; // app 名含 &/+ 时 query 被截断改义
    return [SafeStringOr(s,@"") stringByAddingPercentEncodingWithAllowedCharacters:cs];
}


static NSString *NormName(NSString *s){return LCUCSearchNormName(s);} // 纯逻辑在 LCUCSearchPolicy.h，可离线测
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
    gSelfAssetSize=[UD() objectForKey:kSelfAssetSize] ? MAX(0LL,[[UD() objectForKey:kSelfAssetSize] longLongValue]) : 0;
    gSelfAssetDigest=SafeString([UD() objectForKey:kSelfAssetDigest]);
    gSelfChecked=BoolOr([UD() objectForKey:kSelfChecked],NO);
}
static void CheckSelfUpdate(void(^done)(void)){
    // 安全模式只禁自动路径：手动检查本体（done!=nil）永远可用
    if(gSafeMode&&!done)return;
    if(gSelfChecking){ // 已有自检在跑：完成回调排队，等真结果（旧版立即回调会拿到旧缓存）
        if(done){ if(!gSelfCheckWaiters)gSelfCheckWaiters=[NSMutableArray array]; [gSelfCheckWaiters addObject:done]; }
        return;
    }
    // 自动自检节流 6 小时（手动 done!=nil 不节流），且按「尝试」时间记：
    // 旧版只在成功时记时间，联网失败就每次进入 LC 都重试一遍。
    if(!done&&NSDate.date.timeIntervalSince1970-[UD() doubleForKey:@"LCUC.selfCheckedAt"]<6*3600)return;
    [UD() setDouble:NSDate.date.timeIntervalSince1970 forKey:@"LCUC.selfCheckedAt"];
    gSelfChecking=YES;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT,0),^{
        NSInteger code=0;
        NSDictionary *rel=SafeDict(FetchJSONSync([NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest",kLCUCRepo],&code));
        NSString *newVer=nil,*dl=nil,*html=nil,*notes=nil,*digest=nil; long long assetSize=0;
        if(code==200&&!SafeBool(rel[@"draft"])&&!SafeBool(rel[@"prerelease"])){
            NSString *tag=SafeString(rel[@"tag_name"]);
            if(tag.length){
                newVer=[tag hasPrefix:@"v"]||[tag hasPrefix:@"V"]?[tag substringFromIndex:1]:tag;
                html=SafeString(rel[@"html_url"]); notes=SafeString(rel[@"body"]);
                for(id a0 in SafeArray(rel[@"assets"])){
                    NSDictionary *a=SafeDict(a0); NSString *name=SafeString(a[@"name"]);
                    if(![name isEqual:@"LCUpdateChecker.dylib"])continue;
                    NSString *state=SafeString(a[@"state"]);
                    if(state.length&&![state isEqual:@"uploaded"])break; // 资产还在上传，size/digest 不可信
                    dl=SafeString(a[@"browser_download_url"]);
                    if(![[NSURL URLWithString:dl?:@""].scheme.lowercaseString isEqualToString:@"https"])dl=nil; // 自更新只 https
                    assetSize=[a[@"size"] isKindOfClass:NSNumber.class]?MAX(0LL,[a[@"size"] longLongValue]):0; // 精确大小，下载后逐字节比对
                    digest=SafeString(a[@"digest"]);               // "sha256:<hex>"，旧 Release 可能没有
                    break;
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(),^{
            gSelfChecking=NO;
            gSelfLastCheckOK=newVer.length>0;
            if(newVer.length){
                gSelfLatestVersion=newVer; gSelfDownloadURL=dl; gSelfReleaseURL=html; gSelfNotes=notes; gSelfChecked=YES;
                gSelfAssetSize=dl.length?assetSize:0; gSelfAssetDigest=dl.length?digest:nil;
                [UD() setObject:newVer forKey:kSelfLatest];
                if(dl.length)[UD() setObject:dl forKey:kSelfDL];else[UD() removeObjectForKey:kSelfDL];
                if(gSelfAssetSize>0)[UD() setObject:@(gSelfAssetSize) forKey:kSelfAssetSize];else[UD() removeObjectForKey:kSelfAssetSize];
                if(gSelfAssetDigest.length)[UD() setObject:gSelfAssetDigest forKey:kSelfAssetDigest];else[UD() removeObjectForKey:kSelfAssetDigest];
                if(html.length)[UD() setObject:html forKey:kSelfRelease];
                if(notes.length)[UD() setObject:notes forKey:kSelfNotes];else[UD() removeObjectForKey:kSelfNotes];
                [UD() setBool:YES forKey:kSelfChecked]; [UD() setDouble:NSDate.date.timeIntervalSince1970 forKey:@"LCUC.selfCheckedAt"];
                LCUC_LOG(@"self update check: current %@ latest %@ %@%@ assetSize=%lld digest=%@",LCUC_VERSION,newVer,
                    SelfUpdateAvailable()?@"有更新":@"已是最新",
                    (SelfUpdateAvailable()&&!dl.length)?@"（Release 无 .dylib 资产）":@"",
                    gSelfAssetSize,gSelfAssetDigest.length?@"sha256":@"none");
            }else{
                LCUC_LOG(@"self update check failed or no release (http %ld)",(long)code);
            }
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
            NSArray<void(^)(void)> *waiters=gSelfCheckWaiters; gSelfCheckWaiters=nil;
            if(done)done();
            for(void(^w)(void) in waiters)w();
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
// 原子替换：同目录写临时文件→fsync→备份旧版→rename 覆盖→读回全量校验
// （精确 size/digest/Mach-O 结构），任一失败用备份回滚，旧版不丢。
// rename 只换目录项，正在运行的旧 dylib 映射不受影响，重启 LC 后加载新版。
static BOOL AtomicReplaceSelfDylib(NSData *data,NSString *target,long long expectedSize,NSString *expectedDigest,NSString **errMsg){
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
    // 读回落盘文件全量校验（防写坏/截断），不过则用备份回滚
    NSData *back=[NSData dataWithContentsOfFile:target];
    LCUCVerifyResult vr=back?LCUCVerifySelfDylib(back.bytes,back.length,(uint64_t)MAX(0LL,expectedSize),
        expectedDigest.UTF8String,NULL):LCUCVerifyTruncated;
    if(vr!=LCUCVerifyOK||back.length!=data.length){
        LCUC_LOG(@"self update post-replace verify failed: %s, rolling back",LCUCVerifyResultName(vr));
        BOOL rolledBack=NO;
        if(hadOld){
            rolledBack=rename(bak.fileSystemRepresentation,target.fileSystemRepresentation)==0;
            if(!rolledBack){ // rename 回滚失败再 copy 兜底，结果必查不假装已回滚
                [fm removeItemAtPath:target error:nil];
                rolledBack=[fm copyItemAtPath:bak toPath:target error:nil];
                if(rolledBack)[fm removeItemAtPath:bak error:nil];
            }
        }else rolledBack=[fm removeItemAtPath:target error:nil]||![fm fileExistsAtPath:target];
        LCUC_LOG(@"self update rollback ok=%d",rolledBack);
        if(errMsg)*errMsg=rolledBack?LCUC_L(@"替换后校验失败，已回滚旧版")
                                     :LCUC_L(@"替换后校验失败且回滚失败，请手动恢复 LCUpdateChecker.dylib");
        return NO;
    }
    [fm removeItemAtPath:bak error:nil];
    int dfd=open(dir.fileSystemRepresentation,O_RDONLY); // fsync 目录，rename 落盘更稳
    if(dfd>=0){fsync(dfd);close(dfd);}
    return YES;
}
// 清理带版本号的旧本体残留（LCUpdateChecker-x.y.z.dylib），只留固定文件名，
// 防新旧两份在 Tweaks 里共存被双加载。只在替换成功后调用（固定名新版已落盘）。
// 文件名判定严格（LCUCIsVersionedSelfDylibName）：备份/其他 tweak 一律不碰。
static void CleanupVersionedSelfDownloads(NSString *targetDir){
    NSFileManager *fm=NSFileManager.defaultManager;
    NSMutableArray<NSString*> *dirs=[NSMutableArray array];
    if(targetDir.length)[dirs addObject:targetDir];
    NSString *docs=LCUCDocuments();
    if(docs.length&&![dirs containsObject:docs])[dirs addObject:docs];
    for(NSString *dir in dirs){
        for(NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil]?:@[]){
            BOOL versioned=LCUCIsVersionedSelfDylibName(name.UTF8String);
            BOOL staleTmp=[name hasPrefix:@".LCUpdateChecker.dylib.tmp-"]; // 自己上次崩溃的临时文件
            if(!versioned&&!staleTmp)continue;
            NSString *path=[dir stringByAppendingPathComponent:name];
            BOOL isDir=NO;
            if([fm fileExistsAtPath:path isDirectory:&isDir]&&isDir)continue;
            if([fm removeItemAtPath:path error:nil])
                LCUC_LOG(@"self update cleanup removed %@",path);
        }
    }
}
static BOOL gSelfDownloading=NO;
static void DownloadSelfUpdateVerified(NSString *dlVersion,NSString *urlStr,long long expectedSize,NSString *expectedDigest);
// 下载前复检：缓存提示可能已过期（Release 被撤/资产被换/其实已是最新）。
// 复检成功且版本不再高于当前→中止；资产身份变了→中止并让用户重新确认；
// 复检联网失败→用缓存继续（落盘前 size/digest/Mach-O 校验仍兜底完整性）。
static void DownloadSelfUpdate(void){
    if(gSelfDownloading)return; gSelfDownloading=YES;
    NSString *cachedVer=gSelfLatestVersion,*cachedURL=gSelfDownloadURL,*cachedDigest=gSelfAssetDigest;
    long long cachedSize=gSelfAssetSize;
    CheckSelfUpdate(^{
        if(gSelfLastCheckOK){
            if(!SelfUpdateAvailable()){
                gSelfDownloading=NO;
                LCUC_LOG(@"self update download aborted: latest %@ not newer than %@",gSelfLatestVersion?:@"-",LCUC_VERSION);
                UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"本体已是最新")
                    message:[NSString stringWithFormat:LCUC_L(@"当前版本 %@，没有检测到更新的 GitHub Release。"),LCUC_VERSION]
                    preferredStyle:UIAlertControllerStyleAlert];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil];
                return;
            }
            // 资产身份：版本/URL 变了算变；size/digest 从无到有是信息补全不算变，
            // 从有到无或数值变化算变（资产可能被替换过）
            BOOL changed=![SafeStringOr(gSelfLatestVersion,@"") isEqual:SafeStringOr(cachedVer,@"")]
                ||![SafeStringOr(gSelfDownloadURL,@"") isEqual:SafeStringOr(cachedURL,@"")]
                ||(cachedSize>0&&gSelfAssetSize!=cachedSize)
                ||(cachedDigest.length&&![SafeStringOr(gSelfAssetDigest,@"") isEqual:cachedDigest]);
            if(changed){
                gSelfDownloading=NO;
                LCUC_LOG(@"self update download aborted: asset changed %@/%lld -> %@/%lld",
                    cachedVer?:@"-",cachedSize,gSelfLatestVersion?:@"-",gSelfAssetSize);
                UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"更新信息已变化")
                    message:LCUC_L(@"GitHub 上的最新版本或下载文件刚发生变化，已取消本次下载。请重新打开本体更新确认后再下载。")
                    preferredStyle:UIAlertControllerStyleAlert];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                LCUCApplyAppearance(ac); [TopVC() presentViewController:ac animated:YES completion:nil];
                return;
            }
        }else{
            LCUC_LOG(@"self update recheck failed, proceeding with cached asset (integrity verify still enforced)");
        }
        DownloadSelfUpdateVerified(gSelfLatestVersion,SafeString(gSelfDownloadURL),gSelfAssetSize,gSelfAssetDigest);
    });
}
static void DownloadSelfUpdateVerified(NSString *dlVersion,NSString *urlStr,long long expectedSize,NSString *expectedDigest){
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
    if(!url||![url.scheme.lowercaseString isEqualToString:@"https"]){ // 自更新只允许 https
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
            // 落盘前全量校验：asset 精确 size + digest sha256（API 有才验）+ Mach-O 结构。
            // 任一失败不写任何文件、不覆盖旧版（旧版只验 magic，截断文件也能覆盖）。
            int digestChecked=0;
            LCUCVerifyResult vr=LCUCVerifySelfDylib(data.bytes,data.length,(uint64_t)MAX(0LL,expectedSize),
                expectedDigest.UTF8String,&digestChecked);
            LCUC_LOG(@"self update verify: %s len=%lu expectedSize=%lld digest=%s",
                LCUCVerifyResultName(vr),(unsigned long)data.length,expectedSize,
                digestChecked?"checked":(expectedDigest.length?"unparseable-skipped":"absent-skipped"));
            if(vr==LCUCVerifySizeMismatch)
                msg=LCUC_L(@"下载不完整（大小与 GitHub 记录不符），已取消替换，旧版未动。请重试。");
            else if(vr==LCUCVerifyDigestMismatch)
                msg=LCUC_L(@"下载校验失败（SHA-256 与 GitHub 记录不符），已取消替换，旧版未动。");
            else if(vr==LCUCVerifyTruncated||vr==LCUCVerifySegmentOutOfRange)
                msg=LCUC_L(@"下载文件不完整或已损坏（Mach-O 结构校验失败），已取消替换，旧版未动。请重试。");
            else if(vr!=LCUCVerifyOK)
                msg=LCUC_L(@"下载内容不是可用的 arm64 动态库，已取消替换，旧版未动。");
            else if(!LCUCSelfUpdateAutoReplaceAllowed(urlStr,expectedDigest)){
                // digest 缺失/不可解析不自动替换：存 Documents 手动替换，完整性靠用户确认
                NSString *docs=LCUCDocuments();
                saved=docs?[docs stringByAppendingPathComponent:@"LCUpdateChecker.dylib"]:nil;
                NSError *we=nil;
                ok=saved&&[data writeToFile:saved options:NSDataWritingAtomic error:&we];
                msg=ok?LCUC_L(@"GitHub 未提供 SHA-256 校验值，未自动替换，请手动确认后替换")
                      :(we.localizedDescription?:LCUC_L(@"写入失败"));
                LCUC_LOG(@"self update digest missing, no auto replace saved=%@",saved?:@"-");
            }else{
                // 固定文件名 LCUpdateChecker.dylib，下载后直接自动覆盖 Tweaks 里的旧版
                NSString *target=SelfDylibTargetPath();
                NSString *replaceErr=nil;
                if(target.length&&AtomicReplaceSelfDylib(data,target,expectedSize,expectedDigest,&replaceErr)){
                    ok=YES; replaced=YES; saved=target; msg=nil;
                    CleanupVersionedSelfDownloads(target.stringByDeletingLastPathComponent);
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
                    message:[NSString stringWithFormat:LCUC_L(@"已自动替换为 v%@（LCUpdateChecker.dylib）。\n\n请在 LiveContainer 里点几下签名，然后重启 LiveContainer 生效。"),dlVersion?:@""]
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
// 候选评分：纯逻辑在 LCUCSearchPolicy.h（0.9.10 含中文名/bundleId 尾段路径，封顶99不自动绑）
static NSInteger CandidateScore(NSDictionary *repo,NSString *appName,NSString *bid){
    return LCUCCandidateScore(repo,appName,bid);
}

static void CheckGitHubMode(NSArray *apps,NSDictionary *ignored,NSMutableDictionary *found,dispatch_group_t group,BOOL force){
    NSString *token=KeychainGet(@"github-token");
    Diag(LCUC_L(@"GitHub 模式，token: %@"),token.length?LCUC_L(@"已填写"):LCUC_L(@"⚠️未填写（60次/小时，搜索易限流，请在设置填写）"));
    ProgressAddTotal(apps.count,LCUC_L(@"GitHub 检测"));
    NSDictionary *bindings=SafeDict(LCUCDetectValue(kBindings));
    NSMutableDictionary *candidates=[SafeDict(LCUCDetectValue(kCandidates)) mutableCopy];
    { // 已绑定 app 的旧候选条目清掉，不再挂待确认列表（ignored/handled 保留，绑定本身不动）
        BOOL pruned=NO;
        for(NSString *b0 in [candidates.allKeys copy]){
            NSDictionary *c0=SafeDict(candidates[b0]);
            if(SafeString(bindings[b0]).length&&![c0[@"ignored"] boolValue]&&![c0[@"handled"] boolValue]){
                [candidates removeObjectForKey:b0]; pruned=YES;
            }
        }
        if(pruned)LCUCDetectSet(kCandidates,candidates);
    }
    // 搜索接口单独限额（已填 token 30次/分钟，未填 10次/分钟），与核心 API 额度无关。
    // 串行队列 + 请求间隔节流 + 本轮限额后剩余 app 直接跳过，避免并行打爆。
    static dispatch_queue_t searchQueue; static dispatch_once_t sqOnce;
    dispatch_once(&sqOnce,^{searchQueue=dispatch_queue_create("LCUC.githubSearch",DISPATCH_QUEUE_SERIAL);});
    __block BOOL searchRateLimited=NO;
    __block NSTimeInterval lastSearchAt=0;
    NSTimeInterval searchInterval=token.length?2.1:6.1;
    for(NSDictionary *local in apps){
        NSString *bid=local[@"bundleId"];
        if(IsAppIgnored(bid)){ProgressStep(LCUC_L(@"GitHub 检测"));continue;} // App 忽略：hint/绑定/搜索全跳过
        if(!LCUCChannelAllowsGitHub(LCUCChannelPrefs(),bid)){ProgressStep(LCUC_L(@"GitHub 检测"));continue;} // 用户选只用源
        NSString *repo=SanitizeRepo(SafeString(bindings[bid]));
        if(!repo.length&&SafeString(local[@"repoHint"]).length){
            // 高置信：包内 Info.plist/LCAppInfo 链接直接指向仓库，自动绑定并本轮就检测
            // 用户解除过同一仓库则不再自动绑回（误绑可解除）
            repo=SanitizeRepo(local[@"repoHint"]);
            if(repo.length&&[SafeString(SafeDict(LCUCDetectValue(kHintRejected))[bid]) isEqual:repo]){
                Diag(LCUC_L(@"GitHub %@ 包内仓库 %@ 已被用户解除，不自动绑回"),local[@"name"],repo);
                repo=nil;
            }
            if(repo.length){
                NSMutableDictionary *b=[SafeDict(LCUCDetectValue(kBindings)) mutableCopy];
                b[bid]=repo; LCUCDetectSet(kBindings,b);
                @synchronized(candidates){ if(candidates[bid]){ [candidates removeObjectForKey:bid];
                    LCUCDetectSet(kCandidates,candidates); } }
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
                        NSDictionary *rel=LCUCSelectRelease((NSArray*)json,NO,NULL,NULL);
                        NSString *tag=SafeString(rel[@"tag_name"]);
                        if(tag)@synchronized(found){ if(!gGitHubLatest)gGitHubLatest=[NSMutableDictionary dictionary];
                            NSString *oldG=gGitHubLatest[bid];
                            if(!oldG||CompareVersions(tag,oldG)==NSOrderedDescending)gGitHubLatest[bid]=tag; }
                        NSString *srcVer; @synchronized(found){ srcVer=gSourceLatest[bid]; }
                        BOOL crossOK=tag&&CompareVersions(srcVer?:@"",tag)==NSOrderedSame;
                        Diag(LCUC_L(@"GitHub %@(%@) 本地%@ 最新%@%@ 剩余额度%@"),local[@"name"],repo,local[@"version"],tag?:LCUC_L(@"(无Release)"),
                            crossOK?LCUC_L(@"（源+GitHub一致，已交叉验证）"):(VersionJumpSuspicious(local[@"version"],tag)?LCUC_L(@" ⚠️版本跨度异常疑似误匹配"):@""),remain?:@"?");
                        if(tag&&CompareVersions(tag,local[@"version"])==NSOrderedDescending
                           &&IsVersionMappedSuppressed(bid,tag,local[@"version"],local[@"build"]))
                            Diag(LCUC_L(@"GitHub %@ tag %@ 对应已安装 plist %@（版本映射），判定已是该版，不再提示"),local[@"name"],tag,local[@"version"]);
                        NSMutableArray *ghAssetNames=[NSMutableArray array];
                        for(id a0 in SafeArray(rel[@"assets"])){NSString *an=SafeString(SafeDict(a0)[@"name"]); if(an)[ghAssetNames addObject:an];}
                        NSDictionary *selAsset=LCUCSelectAsset(SafeArray(rel[@"assets"]),local[@"name"]);
                        NSString *assetHint=LCUCVMIsPureTagVersion(tag)
                            ?LCUCVMAssetVersionHint(SafeString(selAsset[@"name"])?@[SafeString(selAsset[@"name"])]:nil):nil;
                        BOOL assetHintUpdate=assetHint&&
                            CompareVersions(assetHint,local[@"version"])==NSOrderedDescending&&
                            !IsVersionMappedSuppressed(bid,tag,local[@"version"],local[@"build"]);
                        BOOL ghHasUpdate=tag&&!IsIgnoredVersion(ignored,bid,tag)&&
                            !LCUCVMAssetHintSuppresses(tag,assetHint,local[@"version"])&&
                            (assetHintUpdate||
                            (CompareVersions(tag,local[@"version"])==NSOrderedDescending
                                ? !IsVersionMappedSuppressed(bid,tag,local[@"version"],local[@"build"])
                                : (LCUCVMShouldEnterLowSource(tag,local[@"version"]) &&
                                   LowSourceHasUpdate(local,tag,ParseReleaseTime(rel[@"published_at"]),
                                                     @"GitHub",YES))));
                        if(ghHasUpdate){
                            LCUCUpdate *up=[LCUCUpdate new];
                            up.bundleId=bid; up.appName=local[@"name"]; up.localVersion=local[@"version"];
                            up.latestVersion=tag; up.kind=1; up.sourceName=[@"GitHub " stringByAppendingString:repo];
                            up.sourceURL=SafeString(rel[@"html_url"])?:[@"https://github.com/" stringByAppendingString:repo];
                            NSMutableArray *assetNames=[NSMutableArray array];
                            for(id asset0 in SafeArray(rel[@"assets"])){NSString *an2=SafeString(SafeDict(asset0)[@"name"]); if(an2)[assetNames addObject:an2];}
                            NSDictionary *bestAsset=LCUCSelectAsset(SafeArray(rel[@"assets"]),local[@"name"]);
                            if(bestAsset)up.downloadURL=SafeString(bestAsset[@"browser_download_url"]);
                            if(!up.downloadURL.length){up.downloadURL=nil;Diag(LCUC_L(@"GitHub %@ Release 无 IPA/TIPA 直装资产（资产:%@），只能看版本，更新需手动处理"),local[@"name"],assetNames.count?[assetNames componentsJoinedByString:@","]:LCUC_L(@"无"));}
                            up.notes=SafeString(rel[@"body"]);
                            @synchronized(found){ LCUCUpdate *old=found[bid];
                                if(LCUCShouldReplaceUpdate(old.latestVersion,old.downloadURL,tag,up.downloadURL))found[bid]=up; }
                        }
                    }
                } else { Diag(LCUC_L(@"GitHub 请求失败 %@ %@"),repo,err.localizedDescription?:@"");
                    NoteCheckFailure(gCheckFailedGitHubBids,bid); }
                ProgressStep(LCUC_L(@"GitHub 检测"));
                dispatch_group_leave(group);
            }] resume];
        }else if(LCUCShouldResearchCandidate(SafeDict(candidates[bid]).count?candidates[bid]:nil,
                                             NSDate.date.timeIntervalSince1970,force)){
            // 未绑定才搜索；有候选未处理不重搜；空候选/已忽略/已处理降频重搜
            // （手动1小时/自动24小时），只为发现新合格仓库重新进待确认，防打爆搜索限额
            dispatch_group_enter(group);
            dispatch_async(searchQueue,^{
                if(searchRateLimited){
                    NoteCheckFailure(gCheckFailedGitHubBids,bid);
                    @synchronized(NSNumber.class){gCheckRateLimited=YES;}
                    Diag(LCUC_L(@"GitHub %@ 跳过搜索（本轮已达搜索限额，1小时后手动检测再试）"),local[@"name"]);
                    // 失败不缓存空候选、不淘汰旧候选，下次检测重试
                    ProgressStep(LCUC_L(@"GitHub 检测")); dispatch_group_leave(group); return;
                }
                NSMutableDictionary *pool=[NSMutableDictionary dictionary];
                // 查询计划（LCUCSearchPolicy.h）：bundleId 反查保留；英文名先按名查
                // 再 ios 描述查，中文名查尾段+中文名。按名查询没跑过绝不停，
                // 无关结果/同名 fork 不再短路真仓库（WCLab/Dylix/玻璃助手漏检根因）。
                NSArray *plan=LCUCSearchPlan(local[@"name"],bid);
                Diag(LCUC_L(@"GitHub %@ 搜索计划 %@"),local[@"name"],
                     [[plan valueForKey:@"q"] componentsJoinedByString:@" | "]);
                BOOL rateLimited=NO; BOOL searchFailed=NO;
                for(NSUInteger qi=0;qi<plan.count;qi++){
                    if(LCUCSearchShouldStopBefore(plan,qi,pool.allValues,local[@"name"],bid))break;
                    NSString *qq=plan[qi][@"q"];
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
                        @synchronized(NSNumber.class){gCheckRateLimited=YES;}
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
                    BOOL iosSignal=LCUCRepoHasIOSSignal(item,local[@"name"],bid);
                    if(sc>=50&&iosSignal)[scored addObject:@{@"item":item,@"score":@(sc)}];
                    else Diag(LCUC_L(@"GitHub 淘汰候选 %@ -> %@（评分%ld %@，同名无关/非iOS）"),local[@"name"],SafeString(item[@"full_name"]),(long)sc,iosSignal?LCUC_L(@"有iOS信号"):LCUC_L(@"无iOS信号"));
                }
                [scored sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
                    return [b[@"score"] compare:a[@"score"]];}];
                NSMutableArray *verified=[NSMutableArray array];
                BOOL verifyFailed=NO;
                for(NSDictionary *entry in [scored subarrayWithRange:NSMakeRange(0,MIN(scored.count,5U))]){
                    NSDictionary *item=SafeDict(entry[@"item"]);
                    NSInteger code=0;
                    NSArray *rels=FetchJSONSync([NSString stringWithFormat:@"https://api.github.com/repos/%@/releases?per_page=10",SafeStringOr(item[@"full_name"],@"")],&code);
                    if(code>=400||![rels isKindOfClass:NSArray.class]){
                        // 验证请求失败不淘汰候选、不缓存空，整轮保留旧条目下次重试
                        verifyFailed=YES;
                        if(code==403||code==429){rateLimited=YES;searchRateLimited=YES;
                            @synchronized(NSNumber.class){gCheckRateLimited=YES;}}
                        Diag(LCUC_L(@"GitHub 候选验证请求失败 %@ -> %@ HTTP%ld，保留旧候选下次重试"),
                            local[@"name"],SafeString(item[@"full_name"]),(long)code);
                        continue;
                    }
                    NSString *kindCode=nil,*dlURL=nil;
                    NSDictionary *rel=LCUCSelectRelease(rels,YES,&kindCode,&dlURL);
                    NSMutableArray *assetNames=[NSMutableArray array];
                    for(id r0 in rels)for(id asset0 in SafeArray(SafeDict(r0)[@"assets"])){
                        NSString *an2=SafeString(SafeDict(asset0)[@"name"]);
                        if(an2&&assetNames.count<8)[assetNames addObject:an2];}
                    if(!rel){Diag(LCUC_L(@"GitHub 淘汰候选 %@ -> %@（Release 无可安装资产，资产:%@；确认是它可手动绑定）"),
                        local[@"name"],SafeString(item[@"full_name"]),assetNames.count?[assetNames componentsJoinedByString:@","]:LCUC_L(@"无"));continue;}
                    NSString *assetKind=[kindCode isEqualToString:@"ipa"]?LCUC_L(@"IPA直装"):LCUC_L(@"压缩包/插件包");
                    NSInteger sc=[entry[@"score"] integerValue];
                    [verified addObject:@{@"repo":SafeStringOr(item[@"full_name"],@""),@"stars":[item[@"stargazers_count"] isKindOfClass:NSNumber.class]?item[@"stargazers_count"]:@0,
                        @"desc":SafeStringOr(item[@"description"],@""),@"language":SafeStringOr(item[@"language"],@""),
                        @"latestTag":SafeStringOr(rel[@"tag_name"],@""),@"publishedAt":SafeStringOr(rel[@"published_at"],@""),@"score":entry[@"score"]?:@0,@"assetKind":assetKind?:@"",@"assetKindCode":kindCode?:@"",
                        @"downloadURL":dlURL?:@"",@"confidence":sc>=100?LCUC_L(@"高"):(sc>=75?LCUC_L(@"中"):LCUC_L(@"低"))}];
                    Diag(LCUC_L(@"GitHub 候选 %@ -> %@ ★%@ %@ %@（待逐个确认）"),local[@"name"],SafeString(item[@"full_name"]),item[@"stargazers_count"],SafeString(rel[@"tag_name"]),assetKind);
                }
                // 置信度分级：高置信（评分≥100 且领先第二名≥25）自动绑定并本轮出更新；其余待确认，防同名误绑
                // 已忽略/已处理过的 app 重搜只为发现新候选进待确认，绝不自动绑回
                NSDictionary *oldEntry=SafeDict(candidates[bid]);
                BOOL wasHandledOrIgnored=[oldEntry[@"ignored"] boolValue]||[oldEntry[@"handled"] boolValue];
                BOOL autoBound=NO;
                if(verified.count&&!wasHandledOrIgnored&&!verifyFailed&&!searchFailed){ // 搜索不完整时领先差不可靠，不自动绑
                    NSDictionary *top=verified[0];
                    NSInteger topScore=[top[@"score"] integerValue];
                    NSInteger secondScore=verified.count>1?[verified[1][@"score"] integerValue]:0;
                    if(topScore>=100&&topScore-secondScore>=25&&SafeString(top[@"repo"]).length&&
                       LCUCCandidateAutoBindAllowed(SafeString(top[@"assetKindCode"]),SafeString(top[@"downloadURL"]))&&
                       ![SafeString(SafeDict(LCUCDetectValue(kHintRejected))[bid]) isEqual:SafeString(top[@"repo"])]){
                        NSMutableDictionary *b=[SafeDict(LCUCDetectValue(kBindings)) mutableCopy];
                        b[bid]=top[@"repo"]; LCUCDetectSet(kBindings,b);
                        Diag(LCUC_L(@"GitHub %@ 高置信自动绑定 %@（评分%ld，领先%ld）"),local[@"name"],top[@"repo"],(long)topScore,(long)(topScore-secondScore));
                        NSString *tag=SafeString(top[@"latestTag"]);
                        BOOL abHasUpdate=tag.length&&!IsIgnoredVersion(ignored,bid,tag)&&
                            !LCUCVMAssetHintSuppresses(tag,LCUCVMAssetVersionHint([SafeString(top[@"downloadURL"]) lastPathComponent]?@[[SafeString(top[@"downloadURL"]) lastPathComponent]]:nil),local[@"version"])&&
                            (CompareVersions(tag,local[@"version"])==NSOrderedDescending
                                ? !IsVersionMappedSuppressed(bid,tag,local[@"version"],local[@"build"])
                                : (LCUCVMShouldEnterLowSource(tag,local[@"version"]) &&
                                   LowSourceHasUpdate(local,tag,ParseReleaseTime(top[@"publishedAt"]),
                                                     @"GitHub",YES)));
                        if(abHasUpdate){
                            LCUCUpdate *up=[LCUCUpdate new];
                            up.bundleId=bid; up.appName=local[@"name"]; up.localVersion=local[@"version"];
                            up.latestVersion=tag; up.kind=1; up.sourceName=[@"GitHub " stringByAppendingString:top[@"repo"]];
                            up.sourceURL=[@"https://github.com/" stringByAppendingString:top[@"repo"]];
                            up.downloadURL=SafeString(top[@"downloadURL"]);
                            @synchronized(found){ LCUCUpdate *old=found[bid];
                                if(LCUCShouldReplaceUpdate(old.latestVersion,old.downloadURL,tag,up.downloadURL))found[bid]=up; }
                        }
                        autoBound=YES;
                        [verified removeAllObjects]; // 已绑定，不再待确认
                    }else Diag(LCUC_L(@"GitHub %@ 候选置信度不足自动绑定（最高评分%ld），待逐个确认"),local[@"name"],(long)topScore);
                }
                if(searchFailed||rateLimited||verifyFailed)NoteCheckFailure(gCheckFailedGitHubBids,bid);
                if(autoBound)@synchronized(candidates){
                    [candidates removeObjectForKey:bid]; // 已绑定不留空候选挂待确认列表
                    LCUCDetectSet(kCandidates,candidates);
                }else if(verifyFailed){
                    Diag(LCUC_L(@"GitHub %@ 候选验证失败，保留旧候选不淘汰，下次检测重试"),local[@"name"]);
                }else if(!(searchFailed&&!verified.count))@synchronized(candidates){
                    // 与旧条目对账：已忽略/已处理且无新仓库不复活，新合格仓库才重进待确认
                    candidates[bid]=LCUCReconcileCandidateEntry(oldEntry,local[@"name"],local[@"version"],
                                                                 verified,NSDate.date.timeIntervalSince1970);
                    LCUCDetectSet(kCandidates,candidates);
                }else Diag(LCUC_L(@"GitHub %@ 搜索请求失败，不缓存空候选，下次检测重试"),local[@"name"]);
                if(!verified.count)Diag(LCUC_L(@"GitHub %@ 无合格候选（可手动绑定 owner/repo）"),local[@"name"]);
                ProgressStep(LCUC_L(@"GitHub 检测"));
                dispatch_group_leave(group);
            });
        }else{
            NSDictionary *candNow=SafeDict(candidates[bid]);
            if(SafeArray(candNow[@"items"]).count&&![candNow[@"ignored"] boolValue]&&![candNow[@"handled"] boolValue]
               &&![LCUCSourceCoveredBids() containsObject:bid])
                Diag(LCUC_L(@"GitHub %@ 有待确认候选，去设置「GitHub 绑定」逐个确认"),local[@"name"]);
            else if([candNow[@"ignored"] boolValue]||[candNow[@"handled"] boolValue])
                Diag(LCUC_L(@"GitHub %@ 候选已处理，不再挂待确认（出现新合格仓库才重新提醒）"),local[@"name"]);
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
    if(IsAppIgnored(local[@"bundleId"]))return;
    if(IsIgnoredVersion(ignored,local[@"bundleId"],newVer))return;
    if(IsVersionMappedSuppressed(local[@"bundleId"],newVer,local[@"version"],local[@"build"])){
        Diag(LCUC_L(@"  版本映射 %@ %@ 对应已安装 plist %@，判定已是该版，不再提示"),local[@"name"],newVer,local[@"version"]);return;}
    LCUCUpdate *up=[LCUCUpdate new];
    up.bundleId=local[@"bundleId"]; up.appName=local[@"name"]; up.localVersion=local[@"version"];
    up.latestVersion=newVer; up.sourceName=srcName; up.sourceURL=srcURL; up.downloadURL=dl; up.notes=notes;
    up.origin=1; up.kind=2; // 本地 IPA/本地源
    @synchronized(found){ LCUCUpdate *old=found[up.bundleId];
        NSComparisonResult cmp=old?CompareVersions(newVer,old.latestVersion):NSOrderedDescending;
        if(!old||cmp==NSOrderedDescending||
           (cmp==NSOrderedSame&&(old.origin!=1||LCUCShouldReplaceUpdate(old.latestVersion,old.downloadURL,newVer,dl))))
            found[up.bundleId]=up; }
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
                if(CompareVersions(fnVer,ver)!=NSOrderedSame){
                    Diag(LCUC_L(@"本地IPA %@ 文件名版本 %@ 与 Info.plist %@ 不一致，以 Info.plist 为准（多为 Release tag 与 App 版本号不同，非解析错误）"),
                        rel.lastPathComponent,fnVer,ver);
                    // 已安装 plist 与包内一致：实测映射成立，记录后同源版本不再死循环提示
                    if(local&&CompareVersions(local[@"version"],ver)==NSOrderedSame)
                        RecordVersionMap(local[@"bundleId"],fnVer,ver,buildVer,@"local-ipa");
                }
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
    NSDictionary *ignoredAll=IgnoredVersions();
    for(LCUCUpdate *u in updates.allValues){
        if(IsAppIgnored(u.bundleId))continue;
        if(IsIgnoredVersion(ignoredAll,u.bundleId,u.latestVersion))continue;
        [arr addObject:@{@"bundleId":u.bundleId?:@"",@"appName":u.appName?:@"",@"localVersion":u.localVersion?:@"",
            @"latestVersion":u.latestVersion?:@"",@"sourceName":u.sourceName?:@"",@"sourceURL":u.sourceURL?:@"",
            @"downloadURL":u.downloadURL?:@"",@"notes":(u.notes.length>4000?[u.notes substringToIndex:4000]:(u.notes?:@"")),
            @"crossValidated":@(u.crossValidated),@"origin":@(u.origin),@"kind":@(u.kind)}];}
    LCUCDetectSet(kCachedUpdates,arr);
}
// 同步解析缓存更新表（后台轻量检测合并旧结果用，不碰 gUpdates）
static NSMutableDictionary<NSString*,LCUCUpdate*> *CachedUpdatesFromDefaults(id *rawOut){
    NSDictionary *ignoredAll=IgnoredVersions(); // 循环外读一次，旧版每条缓存都读一遍 defaults
    NSMutableDictionary *m=[NSMutableDictionary dictionary];
    id _cache=LCUCDetectValue(kCachedUpdates);
    if(rawOut)*rawOut=_cache;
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
        if(u.bundleId.length&&!IsAppIgnored(u.bundleId)&&!IsIgnoredVersion(ignoredAll,u.bundleId,u.latestVersion))m[u.bundleId]=u;
        else if(u.bundleId.length)LCUC_LOG(@"loadCache: %@ %@ 已忽略此版本，缓存不恢复提醒",u.appName,u.latestVersion);
    }
    return m;
}
static void LoadCache(void){
    id _cache=nil;
    NSMutableDictionary *m=CachedUpdatesFromDefaults(&_cache);
    BOOL filtered=m.count!=([_cache isKindOfClass:NSArray.class]?((NSArray*)_cache).count:0);
    void (^assign)(void)=^{
        id latest=LCUCDetectValue(kCachedUpdates);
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
    if(!gUpdates.count&&!SafeDict(LCUCDetectValue(kVersionMapPending)).count)return NO;
    // 扫描后台、改 gUpdates 只在主线程：旧版后台直接改字典，主线程读角标/列表竞态可崩
    if(NSThread.isMainThread){
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            @try{RevalidateUpdatesAgainstInstalled(reason,post);}
            @catch(NSException *e){LCUC_LOG(@"revalidate exception: %@",e);} });
        return NO;
    }
    gLastRevalidate=NSDate.date;
    NSMutableDictionary<NSString*,NSString*> *verByBid=[NSMutableDictionary dictionary];
    NSMutableDictionary<NSString*,NSString*> *buildByBid=[NSMutableDictionary dictionary];
    // 安装后校验绕过已安装缓存，覆盖安装新版立即清红点
    NSArray<NSDictionary*> *installedApps=InstalledAppsImpl(NO,[reason containsString:@"安装后"]);
    ConfirmPendingVersionMaps(installedApps); // 装后复检确认待确认版本映射
    for(NSDictionary *a in installedApps){
        if(a[@"bundleId"]&&a[@"version"]){verByBid[a[@"bundleId"]]=a[@"version"];buildByBid[a[@"bundleId"]]=a[@"build"]?:@"";}
        if(a[@"cfBundleId"]&&a[@"version"]&&!verByBid[a[@"cfBundleId"]]){verByBid[a[@"cfBundleId"]]=a[@"version"];buildByBid[a[@"cfBundleId"]]=a[@"build"]?:@"";}
    }
    NSDictionary *ignored=IgnoredVersions();
    dispatch_async(dispatch_get_main_queue(),^{
        BOOL changed=NO;
        for(NSString *bid in [gUpdates.allKeys copy]){
            LCUCUpdate *up=gUpdates[bid]; if(!up)continue;
            if(IsAppIgnored(bid)){
                [gUpdates removeObjectForKey:bid]; changed=YES; continue;
            }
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
            if(IsVersionMappedSuppressed(bid,up.latestVersion,installed,buildByBid[bid])){
                LCUC_LOG(@"revalidate(%@): %@ 源版本 %@ 对应已安装 plist %@（版本映射），清除",reason,up.appName,up.latestVersion,installed);
                [gUpdates removeObjectForKey:bid]; changed=YES; continue;
            }
            if(LCUCVMShouldClearCachedUpdateForLocal(installed,up.latestVersion,up.localVersion)){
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
static void NotifyNewUpdatesImpl(NSDictionary *old,NSDictionary *found,BOOL manual,BOOL installDelegate){
    // 角标同步（LC 图标右上角数字）；无角标权限时系统自动忽略
    SyncAppBadge();
    if(!NotifyOn()){LCUC_LOG(@"notify off, skip notification");return;}
    NSMutableArray *fresh=[NSMutableArray array];
    NSDictionary *notified=SafeDict(LCUCDetectValue(kNotifiedVersions));
    NSDictionary *ignored=IgnoredVersions();
    for(NSString *bid in found){
        if(IsAppIgnored(bid))continue;
        if(IsIgnoredVersion(ignored,bid,((LCUCUpdate*)found[bid]).latestVersion))continue;
        LCUCUpdate *u=found[bid],*o=old[bid];
        BOOL isNew=!o||![SafeString(o.latestVersion) isEqualToString:SafeString(u.latestVersion)];
        BOOL neverNotified=![SafeString(notified[bid]) isEqualToString:SafeString(u.latestVersion)];
        if(isNew||neverNotified)[fresh addObject:u];
    }
    // 新发现必发；已通知同版本不重复发（手动检测也一样，避免每点一次弹一条）。
    if(!fresh.count){
        LCUC_LOG(@"notify: no fresh updates (found=%lu manual=%d), skip",(unsigned long)found.count,manual);
        return;
    }
    NSArray *list=fresh;
    if(installDelegate)EnsureNotificationDelegate(); // 后台检测不替换通知 delegate，不抢宿主行为
    UNUserNotificationCenter *nc=UNUserNotificationCenter.currentNotificationCenter;
    void (^schedule)(void)=^{
        UNMutableNotificationContent *c=[UNMutableNotificationContent new];
        c.title=LCUC_L(@"LCUpdateChecker 有更新");
        NSMutableArray *names=[NSMutableArray array];
        for(LCUCUpdate *u in list)[names addObject:[NSString stringWithFormat:@"%@ %@→%@",u.appName,u.localVersion,u.latestVersion]];
        c.body=[names componentsJoinedByString:@"\n"];
        SyncAppBadge();
        NSInteger badgeN=0; NSDictionary *igNow=IgnoredVersions();
        for(NSString *bid in gUpdates)
            if(!IsAppIgnored(bid)&&!IsIgnoredVersion(igNow,bid,gUpdates[bid].latestVersion))badgeN++;
        c.badge=@(badgeN);
        c.sound=UNNotificationSound.defaultSound;
        // 确定性 identifier：同批 bid+版本重复调度只替换同一条，不在通知中心堆叠
        NSMutableArray *identParts=[NSMutableArray array];
        for(LCUCUpdate *u in list)[identParts addObject:[NSString stringWithFormat:@"%@:%@",u.bundleId,u.latestVersion]];
        [identParts sortUsingSelector:@selector(compare:)];
        NSString *ident=[@"LCUC.update." stringByAppendingString:[identParts componentsJoinedByString:@","]];
        [nc addNotificationRequest:[UNNotificationRequest requestWithIdentifier:ident content:c trigger:nil]
            withCompletionHandler:^(NSError *err){
                LCUC_LOG(@"notify scheduled id=%@ err=%@",ident,err.localizedDescription?:@"-");
                if(!err){ // 成功才记已通知，失败下轮自动补发
                    NSMutableDictionary *n=[SafeDict(LCUCDetectValue(kNotifiedVersions)) mutableCopy];
                    for(LCUCUpdate *u in list)if(u.bundleId.length)n[u.bundleId]=u.latestVersion?:@"";
                    LCUCDetectSet(kNotifiedVersions,n); [UD() synchronize];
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

static void NotifyNewUpdates(NSDictionary *old,NSDictionary *found,BOOL manual){NotifyNewUpdatesImpl(old,found,manual,YES);}
static BOOL gForceGitHubOnce=NO;
// 清候选缓存不能连带删 App 忽略/已处理标记（忽略列表会丢）
static void LCUCClearCandidatesPreservingIgnored(void){
    NSMutableDictionary *c=[SafeDict(LCUCDetectValue(kCandidates)) mutableCopy];
    NSMutableDictionary *keep=[NSMutableDictionary dictionary];
    for(NSString *bid in c){
        NSDictionary *e=SafeDict(c[bid]);
        if([e[@"ignored"] boolValue]||[e[@"handled"] boolValue])keep[bid]=e;
    }
    if(keep.count)LCUCDetectSet(kCandidates,keep); else LCUCDetectRemove(kCandidates);
}
static BOOL gChecking=NO, gPendingForce=NO;
static void LCUCBGSubmitRequest(void); // 前置声明：全量检测完成后按最新时间重排 BG earliest
static void CheckUpdatesImpl(BOOL force,NSString *source,void(^done)(void)){
    if(!Enabled()){Diag(LCUC_L(@"检测未启用"));SetProgress(LCUC_L(@"未启用更新检测"));if(done)done();return;}
    // 节流基准取三者最新：上次完成、上次自动开始、上次任意开始。
    // 旧版只看完成时间，检测没跑完就退出 LC，下次进入又从头全量检。
    // 统一口径：最新一次完成检测（手动/自动/后台轻量）都重置自动计时，
    // 与设置页「上次检测/下次自动检测」显示一致；attempt/auto 开始时间防未跑完重检。
    NSTimeInterval last=MAX(MAX(MAX(LCUCDetectDouble(kLastCheck),LCUCDetectDouble(kLastAutoCheck)),
                            LCUCDetectDouble(kLastAttempt)),LCUCDetectDouble(@"LCUC.lastBGCheck"));
    if(!force){
        // 自动检测：间隔=0 表示手动，绝不自动跑（旧版条件写反，手动时反而每次回前台都检）
        if(IntervalHours()<=0){LCUC_LOG(@"auto check skipped (%@): interval=manual",source);if(done)done();return;}
        NSTimeInterval remain=IntervalHours()*3600-(NSDate.date.timeIntervalSince1970-last);
        if(last>0&&remain>0){
            LCUC_LOG(@"auto check skipped (%@): next in %.0f min",source,remain/60);
            if(done)done();return;
        }
        LCUCDetectSet(kLastAutoCheck,@(NSDate.date.timeIntervalSince1970));
        [UD() setObject:source?:@"" forKey:kLastAutoTrigger];
    }
    LCUCDetectSet(kLastAttempt,@(NSDate.date.timeIntervalSince1970));
    [UD() setObject:source?:@"" forKey:kLastTrigger];
    dispatch_async(dispatch_get_main_queue(),^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];});
    gCheckStart=NSDate.date; ProgressReset(); SetProgress(LCUC_L(@"扫描已安装 App…"));
    if(!LCUCIsGuestProcess())DiagReset(); // guest 不清本体诊断日志
    // 本进程观测表每轮重置（guest 也重置；旧版赋值被 // 注释吞掉永不执行，交叉验证/覆盖集合用旧值）
    gSourceLatest=[NSMutableDictionary dictionary]; gGitHubLatest=[NSMutableDictionary dictionary];
    gSourceCoveredByURL=[NSMutableDictionary dictionary];
    gCheckSucceededSourceURLs=[NSMutableSet set]; gCheckSourceURLs=@[];
    @synchronized(NSNumber.class){ gCheckFailedGitHubBids=[NSMutableSet set];
        gCheckFailedSourceURLs=[NSMutableSet set]; gCheckLocalFailed=NO;
        gCheckErrorCount=0; gCheckRateLimited=NO; }
    if(!LCUCIsGuestProcess())CheckSelfUpdate(nil); // guest 不查本体更新，只补 App 更新检测
    Diag(LCUC_L(@"开始检测 %@ 触发:%@ 范围:%@"),[NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle],
         LocalizedTriggerText(source),@[LCUC_L(@"已安装的源地址"),LCUC_L(@"全网 GitHub"),LCUC_L(@"源+GitHub 双开")][MIN(Scope(),2)]);
    NSArray *apps=InstalledAppsImpl(YES,force); // 手动检测绕过已安装缓存
    ConfirmPendingVersionMaps(apps); // 装后未复检的 pending 先确认，防同版重复提示
    NSDictionary *ignored=SafeDict(LCUCDetectValue(kIgnored));
    dispatch_group_t group=dispatch_group_create();
    NSMutableDictionary *found=[NSMutableDictionary dictionary];
    if(Scope()==0||Scope()==2)CheckSourceMode(apps,ignored,found,group);
    BOOL githubChecked=(Scope()==1||Scope()==2||gForceGitHubOnce);
    if(githubChecked)CheckGitHubMode(apps,ignored,found,group,force);
    gForceGitHubOnce=NO;
    if(LocalCheckOn()){ProgressAddTotal(1,LCUC_L(@"本地检测"));CheckLocalMode(apps,ignored,found);ProgressStep(LCUC_L(@"本地检测"));}
    NSDictionary *prev=gUpdates?:@{};
    dispatch_group_notify(group,dispatch_get_main_queue(),^{
        // 写入前终过滤：重读忽略表（检测期间刚忽略的也算），源/GitHub/本地所有来源统一过滤，
        // 保证红点/可更新列表/通知/闪烁都不出已忽略版本，直到更高版本出现。
        NSDictionary *ignoredNow=IgnoredVersions();
        for(NSString *bid in [found.allKeys copy]){
            LCUCUpdate *up=found[bid];
            if(IsAppIgnored(bid)){[found removeObjectForKey:bid];continue;}
            if(IsIgnoredVersion(ignoredNow,bid,up.latestVersion)){
                Diag(LCUC_L(@"忽略过滤 %@ %@（已忽略此版本，不再提醒）"),up.appName,up.latestVersion);
                [found removeObjectForKey:bid]; continue;
            }
            NSDictionary *inst=nil;
            for(NSDictionary *a in apps)if(BidMatches(bid,a[@"bundleId"])||BidMatches(bid,a[@"cfBundleId"])){inst=a;break;}
            if(inst&&IsVersionMappedSuppressed(bid,up.latestVersion,inst[@"version"],inst[@"build"])){
                Diag(LCUC_L(@"版本映射过滤 %@ 源版本 %@ 对应已安装 plist %@，判定已是该版，不再提示"),up.appName,up.latestVersion,inst[@"version"]);
                [found removeObjectForKey:bid]; continue;
            }
            // GitHub 交叉验证：最新正式版与已装相等 -> 源内 hash 是旧构建，不提示
            // （Facet 型：本地 0.4.0、GitHub v0.4.0，ryP0 旧 hash 曾被映射误判更新）
            if(inst&&LCUCVMHashSuppressedByFormalLatest(up.latestVersion,inst[@"version"],gGitHubLatest[bid])){
                Diag(LCUC_L(@"交叉验证过滤 %@ GitHub 最新 %@ 与已装 %@ 一致，源 hash %@ 不再提示"),up.appName,gGitHubLatest[bid],inst[@"version"],up.latestVersion);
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
            if(!old||IsAppIgnored(bid)||IsIgnoredVersion(ignoredNow,bid,old.latestVersion))continue;
            { NSDictionary *inst=nil;
              for(NSDictionary *a in apps)if(BidMatches(bid,a[@"bundleId"])||BidMatches(bid,a[@"cfBundleId"])){inst=a;break;}
              if(inst&&IsVersionMappedSuppressed(bid,old.latestVersion,inst[@"version"],inst[@"build"]))continue;
              if(inst&&LCUCVMHashSuppressedByFormalLatest(old.latestVersion,inst[@"version"],gGitHubLatest[bid]))continue; }
            BOOL stillInstalled=NO;
            for(NSString *ib in installedBids)if(BidMatches(bid,ib)){stillInstalled=YES;break;}
            if(apps.count&&!stillInstalled)continue; // 已卸载不清保留
            BOOL channelFailed=(old.kind==1&&[failedGitHub containsObject:bid])||
                (old.kind==0&&old.sourceURL.length&&[failedSources containsObject:old.sourceURL])||
                (old.kind==2&&localFailed);
            // 与后台一致：本轮范围外渠道、本地未检的旧更新保留，不被范围切换清掉
            if(!LCUCForegroundKeepOldUpdate(old.kind,Scope(),githubChecked,LocalCheckOn(),
                                            channelFailed,stillInstalled,NO))continue;
            LCUCUpdate *cur=found[bid];
            if(!cur||CompareVersions(old.latestVersion,cur.latestVersion)==NSOrderedDescending||
               LCUCShouldReplaceUpdate(cur.latestVersion,cur.downloadURL,old.latestVersion,old.downloadURL)){
                found[bid]=old; keptCount++;
            }
        }
        if(keptCount)Diag(LCUC_L(@"保留旧更新 %ld 个（渠道失败或本轮范围外）"), (long)keptCount);
        BOOL _keptOld=NO;
        gUpdates=found; SaveCache(found);
        NotifyNewUpdatesImpl(prev,found,[source isEqualToString:@"手动"],!LCUCIsGuestProcess()); // guest 不替换通知 delegate
        gLastResult=NSDate.date;
        LCUCDetectSet(kLastCheck,@(NSDate.date.timeIntervalSince1970));
        if(Scope()==0||Scope()==2){
            // 前台：成功源覆盖集替换、失败源保留旧覆盖、停用/移除源剔除（旧版只增不减）
            LCUCUpdateSourceCovered(gSourceCoveredByURL,gCheckSucceededSourceURLs,
                                    [NSSet setWithArray:gCheckSourceURLs?:@[]],YES);
        }
        LCUCBGSubmitRequest(); // 最新一次检测刷新 BG earliest=最新+间隔（手动/自动同口径）
        // 结果汇总：可更新 / 待确认候选 / 耗时 / 错误数
        NSDictionary *cdAll=SafeDict(LCUCDetectValue(kCandidates));
        NSDictionary *bdAll=SafeDict(LCUCDetectValue(kBindings));
        NSMutableArray *allBids=[NSMutableArray array];
        for(NSDictionary *a in apps){NSString *b0=SafeString(a[@"bundleId"]);
            if(b0.length&&![allBids containsObject:b0])[allBids addObject:b0];}
        NSInteger pending=LCUCPendingCount(allBids,cdAll,bdAll,LCUCChannelPrefs(),LCUCSourceCoveredBids());
        NSInteger errCount=0; BOOL rateLimited=NO;
        @synchronized(NSNumber.class){errCount=gCheckErrorCount;rateLimited=gCheckRateLimited;}
        NSTimeInterval dur=gCheckStart?[NSDate.date timeIntervalSinceDate:gCheckStart]:0;
        NSString *summary=[NSString stringWithFormat:LCUC_L(@"可更新 %lu · 待确定 %ld · %.1f秒%@%@"),
            (unsigned long)(_keptOld?gUpdates.count:found.count),(long)pending,dur,
            errCount?[NSString stringWithFormat:LCUC_L(@" · %ld 项异常(看诊断)"),(long)errCount]:@"",
            rateLimited?LCUC_L(@" · GitHub搜索限额(已节流缓存)"):@""];
        [UD() setObject:summary forKey:kLastSummary];
        [UD() setObject:@{@"updates":@(_keptOld?gUpdates.count:found.count),@"pending":@(pending),
                          @"dur":@(dur),@"err":@(errCount),@"rate":@(rateLimited)} forKey:kLastSummaryParts];
        SetProgress([LCUC_L(@"完成：") stringByAppendingString:summary]);
        Diag(LCUC_L(@"检测完成（%@）：%@"),source,summary);
        { // 未匹配原因汇总：每个未出更新的 app 说明卡在哪一步
            NSDictionary *bd2=SafeDict(LCUCDetectValue(kBindings));
            for(NSDictionary *a in apps){
                NSString *bid2=a[@"bundleId"];
                if(found[bid2])continue;
                NSString *why;
                NSDictionary *cd2=SafeDict(cdAll[bid2]);
                if(SafeString(bd2[bid2]).length)why=[NSString stringWithFormat:LCUC_L(@"已绑定 %@，无新版或 Release 无 IPA"),bd2[bid2]];
                else if(SafeArray(cd2[@"items"]).count&&![cd2[@"ignored"] boolValue]&&![cd2[@"handled"] boolValue]
                        &&LCUCChannelAllowsGitHub(LCUCChannelPrefs(),bid2)&&!gSourceLatest[bid2])
                    why=LCUC_L(@"有候选待确认（GitHub 绑定页确认/全部绑定）");
                else if(gSourceLatest[bid2])why=[NSString stringWithFormat:LCUC_L(@"源内版本 %@ 不高于本地"),gSourceLatest[bid2]];
                else why=LCUC_L(@"源/GitHub/本地均未匹配（可手动绑定 owner/repo）");
                Diag(LCUC_L(@"  未更新 %@：%@"),a[@"name"],why);
            }
        }
        for(LCUCUpdate *up in found.allValues)Diag(@"  🔴 %@ %@→%@",up.appName,up.localVersion,up.latestVersion);
        if(!LCUCIsGuestProcess())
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

static void LCUCBGAbort(NSString *reason,BOOL recordAttempt);
static BOOL LCUCBGIsChecking(void);
static void LCUCBGSubmitRequest(void);

// 跨进程检测锁：host/guest/BG 同时到期只跑一个。flock 随进程退出自动释放，
// 不会因崩溃卡死。返回 fd>=0 持锁；-1 被占；-2 锁文件不可用（降级无锁跑并记日志）。
static int LCUCAcquireCheckLock(void){
    NSString *docs=LCUCDocuments();
    if(!docs.length)return -2;
    NSString *dir=[LCUCPluginRoot(docs) stringByAppendingPathComponent:@"config"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path=[dir stringByAppendingPathComponent:@"check.lock"];
    int fd=open(path.fileSystemRepresentation,O_CREAT|O_RDWR,0644);
    if(fd<0)return -2;
    if(flock(fd,LOCK_EX|LOCK_NB)!=0){close(fd);return -1;}
    return fd;
}
static void LCUCReleaseCheckLock(int fd){ if(fd>=0){flock(fd,LOCK_UN);close(fd);} }
static int gCheckLockFd=-2;
static BOOL gGuestDelayedCheckAllowed=NO;
static NSUInteger gManualCheckGeneration=0;
static void CheckUpdates(BOOL force,NSString *source,void(^done)(void));
static void CheckUpdatesRetry(BOOL force,NSString *source,void(^done)(void),NSInteger attempt,NSUInteger gen){
    // guest 自动只走 30 秒延迟到期；guest 手动立即检测放行，走同一把跨进程 flock
    if(LCUCIsGuestProcess()&&!gGuestDelayedCheckAllowed&&!force){ if(done)done(); return; }
    if(force)LCUCBGAbort(@"manual foreground check",NO); // 手动全量检测优先，后台轻量让路
    // 安全模式只禁自动检测/hook 危险路径，手动立即检测永远可用、随时可触发
    if(gSafeMode&&!force){LCUC_LOG(@"safe mode: skip auto check");if(done)done();return;}
    if(gSafeMode&&force)LCUC_LOG(@"safe mode: manual check allowed");
    if(gChecking){ if(force)gPendingForce=YES; LCUC_LOG(@"check already running, queued force=%d",force);
        SetProgress(ProgressText()?:LCUC_L(@"检测进行中…")); if(done)done(); return; }
    int lockFd=LCUCAcquireCheckLock();
    if(lockFd==-1){ // 另一进程正在检：自动跳过；手动最多重试 6 次且代次未被新请求取代
        LCUC_LOG(@"check lock held by another process (force=%d attempt=%ld)",force,(long)attempt);
        if(force&&LCUCManualLockShouldRetry(attempt,gen,gManualCheckGeneration)){
            SetProgress(LCUC_L(@"另一进程正在检测，稍后重试…"));
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                if(LCUCManualLockShouldRetry(attempt,gen,gManualCheckGeneration))
                    CheckUpdatesRetry(YES,source,done,attempt+1,gen);
                else if(done)done();
            });
        }else{
            if(force){ gForceGitHubOnce=NO; SetProgress(LCUC_L(@"另一进程正在检测，本轮跳过")); }
            if(done)done();
        }
        return;
    }
    if(lockFd==-2)LCUC_LOG(@"check lock unavailable, run without cross-process lock");
    gCheckLockFd=lockFd;
    gChecking=YES;
    gActiveCheckBatchId=++gCheckBatchCounter;
    dispatch_async(dispatch_get_main_queue(),^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];});
    // 检测全程后台队列：已安装扫描/本地 IPA 解析/源拉取都是同步重活，
    // 旧版在主线程跑，启动后约 4 秒起冻住界面约 5 秒，设置页首开跟着卡。
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
      @try{CheckUpdatesImpl(force,source,^{
        dispatch_async(dispatch_get_main_queue(),^{
            gChecking=NO; LCUCReleaseCheckLock(gCheckLockFd); gCheckLockFd=-2;
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            if(done)done();
            if(gPendingForce){gPendingForce=NO; gForceGitHubOnce=YES; CheckUpdates(YES,@"手动",nil);}
        });});}
      @catch(NSException *e){
        dispatch_async(dispatch_get_main_queue(),^{
            gChecking=NO; LCUCReleaseCheckLock(gCheckLockFd); gCheckLockFd=-2;
            LCUC_LOG(@"CheckUpdates exception: %@",e);
            NoteCheckFinished(YES);
            SetProgress(LCUC_L(@"检测异常，看诊断"));if(done)done();});}
    });
}
static void CheckUpdates(BOOL force,NSString *source,void(^done)(void)){
    NSUInteger gen=force?++gManualCheckGeneration:gManualCheckGeneration;
    CheckUpdatesRetry(force,source,done,0,gen);
}
// 严格按设置间隔自动检测：启动/回前台/定时/间隔变更都先过这道门。
// 间隔未到（或手动模式）直接返回：只读缓存显示红点，不联网、不扫已安装 App、
// 不拉源、不搜 GitHub。手动「立即检测」走 CheckUpdates(YES) 强制，不受此门限制。
static void MaybeAutoCheck(NSString *source,void(^done)(void)){
    // 后台绝不联网检测：快捷指令/AppIntent 后台刷新 SideStore 时，
    // 插件检测会抢后台执行预算并与证书刷新竞态。回前台后 DidBecomeActive 会再过间隔门。
    if(LCUCAppStateSignal()!=0){
        LCUC_LOG(@"auto check skipped (%@): app not active (state=%ld)",source,(long)LCUCAppStateSignal());
        if(done)done();return;
    }
    if(gSafeMode||!Enabled()){if(done)done();return;}
    if(LCUCBGIsChecking()){ // 后台轻量检测在跑，前台自动检测本轮让路，下个触发点补
        LCUC_LOG(@"auto check skipped (%@): background light check running",source);
        if(done)done();return;
    }
    if(IntervalHours()<=0){
        LCUC_LOG(@"auto check skipped (%@): manual mode, cache only",source);
        if(done)done();return;
    }
    // 统一口径：最新一次完成检测（手动/自动/后台轻量）都重置自动计时，
    // 与设置页「上次检测/下次自动检测」显示一致；attempt/auto 开始时间防未跑完重检。
    NSTimeInterval last=MAX(MAX(MAX(LCUCDetectDouble(kLastCheck),LCUCDetectDouble(kLastAutoCheck)),
                            LCUCDetectDouble(kLastAttempt)),LCUCDetectDouble(@"LCUC.lastBGCheck"));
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
@property BOOL noRetry; @property BOOL localSamePath;
// 一键更新队列：queueUpdates 非空即队列模式。先顺序下载全部（失败跳过），
// 再依次交 LC 安装（等版本变化/用户继续，不叠弹窗），最后汇总。
@property NSArray<LCUCUpdate*> *queueUpdates;
@property NSInteger queueIndex, installIndex;
@property NSMutableDictionary *queueFiles;    // bundleId -> NSURL
@property NSMutableArray *queueFailures;      // "App名：原因"
@property NSMutableArray *queueInstalled;     // 已交 LC 安装的 App 名
@property BOOL queueInstalling;
- (void)queueAdvanceDownload;
- (void)queueBeginInstall;
- (void)queueHandNextInstall;
- (void)queueFinishSummary;
@end
@implementation LCUCDownloadVC
- (void)viewDidLoad{
    [super viewDidLoad];
    self.view.backgroundColor=LCUCPageBackground();
    self.title=self.queueUpdates.count
        ?[NSString stringWithFormat:LCUC_L(@"一键更新（%lu 个）"),(unsigned long)self.queueUpdates.count]
        :[NSString stringWithFormat:LCUC_L(@"更新 %@"),self.update.appName];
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
- (void)cancel{ self.cancelled=YES; self.handled=YES; [self.task cancel]; [self.session invalidateAndCancel];
    if(self.queueUpdates.count){ [self queueFinishSummary]; return; }
    [self dismissViewControllerAnimated:YES completion:nil]; }
// 队列：下载完/失败后推进到下一个；全部下载完进安装阶段
- (void)queueAdvanceDownload{
    NSInteger next=LCUCQueueNextIndex(self.queueIndex,(NSInteger)self.queueUpdates.count,self.cancelled);
    if(next<0){ if(!self.cancelled)[self queueBeginInstall]; return; }
    self.queueIndex=next; self.update=self.queueUpdates[next];
    self.attempt=0; self.noRetry=NO; self.localSamePath=NO; self.handled=NO;
    [self start];
}
- (void)queueBeginInstall{
    self.queueInstalling=YES; self.installIndex=-1;
    if(!self.queueFiles.count){ [self queueFinishSummary]; return; }
    self.statusLabel.text=LCUC_L(@"下载完成，正在依次交给 LiveContainer 安装…");
    [self queueHandNextInstall];
}
- (void)queueHandNextInstall{
    // 找下一个已下载成功的
    NSInteger i=self.installIndex;
    LCUCUpdate *up=nil; NSURL *file=nil;
    while((i=LCUCQueueNextIndex(i,(NSInteger)self.queueUpdates.count,self.cancelled))>=0){
        up=self.queueUpdates[i]; file=self.queueFiles[up.bundleId];
        if(file)break; up=nil;
    }
    self.installIndex=i;
    if(!up||!file){ [self queueFinishSummary]; return; }
    [self.queueInstalled addObject:up.appName?:@""];
    LCUC_LOG(@"queue install %ld/%lu %@",(long)(i+1),(unsigned long)self.queueUpdates.count,up.appName);
    // 先关本页再交 LC（安装弹窗不叠加），交完轮询已安装版本变化再回本页继续
    UIViewController *presenter=self.navigationController?:self;
    [presenter dismissViewControllerAnimated:YES completion:^{
        MarkVersionMapHandedToInstall(up.bundleId);
        HandToLCInstall(file);
        __block NSInteger waited=0;
        __block void (^poll)(void);
        poll=^{
            if(self.cancelled)return;
            waited+=2;
            RevalidateUpdatesAgainstInstalled(@"一键更新安装后",YES);
            BOOL done=!gUpdates[up.bundleId];
            if(done||waited>=120){
                // 回到队列页继续下一个（用户取消安装则超时回来，可点取消停队列）
                UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:self];
                LCUCApplyAppearance(nav); nav.modalPresentationStyle=UIModalPresentationPageSheet;
                self.statusLabel.text=[NSString stringWithFormat:
                    LCUC_L(@"已交给 LiveContainer 安装 %@（%ld/%lu）\n确认安装后自动继续下一个；若已取消，可点左上角取消停止队列"),
                    up.appName,(long)(self.installIndex+1),(unsigned long)self.queueUpdates.count];
                [TopVC() presentViewController:nav animated:YES completion:^{
                    if(done)[self queueHandNextInstall];
                    else dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),
                        dispatch_get_main_queue(),^{ if(!self.cancelled)[self queueHandNextInstall]; });
                }];
            }else dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),
                dispatch_get_main_queue(),poll);
        };
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),poll);
    }];
}
- (void)queueFinishSummary{
    NSDictionary *s=LCUCQueueSummary((NSInteger)self.queueUpdates.count,
        (NSInteger)self.queueInstalled.count,(NSInteger)self.queueFailures.count,self.cancelled);
    NSMutableString *msg=[NSMutableString stringWithFormat:
        LCUC_L(@"共 %ld 个：已交安装 %ld 个，失败 %ld 个%@"),
        (long)[s[@"total"] integerValue],(long)[s[@"succeeded"] integerValue],
        (long)[s[@"failed"] integerValue],
        self.cancelled?LCUC_L(@"（已取消，未处理的跳过）"):@""];
    if(self.queueFailures.count)
        [msg appendFormat:@"\n\n%@",[self.queueFailures componentsJoinedByString:@"\n"]];
    LCUC_LOG(@"queue summary %@",msg);
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"一键更新完成")
        message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *a){
            UIViewController *p=self.navigationController?:self;
            if(p.presentingViewController)[p dismissViewControllerAnimated:YES completion:nil];
        }]];
    LCUCApplyAppearance(ac);
    UIViewController *host=self.view.window?self:TopVC();
    [host presentViewController:ac animated:YES completion:nil];
}
- (void)start{
    if(self.cancelled)return;
    self.handled=NO;
    self.attempt++;
    NSString *dl=self.update.downloadURL;
    if(!dl.length){[self fail:LCUC_L(@"下载地址为空")];return;}
    self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"正在下载 %@ %@%@…"),self.update.appName,LCUCShortVersionForDisplay(self.update.latestVersion),
        self.attempt>1?[NSString stringWithFormat:LCUC_L(@"（第 %ld 次尝试）"),(long)self.attempt]:@""];
    self.progress.progress=0;
    // 本地 IPA：直接复制到下载目录交 LC
    if([dl hasPrefix:@"/"]||[dl hasPrefix:@"file://"]){
        NSString *src=[dl hasPrefix:@"file://"]?[NSURL URLWithString:dl].path:dl;
        NSString *dst=DownloadPathForUpdate(self.update);
        NSError *e=nil;
        if(src&&[src isEqualToString:dst]){ // 同路径不能先删；校验失败也不能删用户原始 IPA
            self.localSamePath=YES;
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
        self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"正在下载 %@ %@\n%.1f / %.1f MB（%d%%）"),self.update.appName,LCUCShortVersionForDisplay(self.update.latestVersion),
            total/1048576.0,exp/1048576.0,(int)(100.0*total/exp)];
    }else self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"正在下载 %@ %@\n已下载 %.1f MB"),self.update.appName,LCUCShortVersionForDisplay(self.update.latestVersion),total/1048576.0];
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
        if(!self.localSamePath)[NSFileManager.defaultManager removeItemAtURL:fileURL error:nil];
        self.noRetry=YES;
        [self fail:[NSString stringWithFormat:LCUC_L(@"下载的 IPA 与 %@ 不匹配（包内 %@），已取消安装"),
            self.update.appName,ipaBid?:LCUC_L(@"无法解析")]];
        return;
    }
    NSString *ipaVer=SafeString(info[@"CFBundleShortVersionString"])?:SafeString(info[@"CFBundleVersion"]);
    NSString *installedVer=LiveLocalVersion(self.update);
    NSInteger dlDecision=LCUCDownloadVersionDecision(ipaVer,self.update.latestVersion,installedVer);
    if(dlDecision==1&&LCUCVMDownloadAllowedByMap(
        SafeDict(SafeDict(LCUCDetectValue(kVersionMap))[self.update.bundleId]),
        self.update.latestVersion,ipaVer,installedVer)){
        // 映射证明两套版本体系且源版本已升版（Filza/iCTRL/hash 类包内恒定）：
        // 包内等于已装是真更新，放行安装，装后 pending 映射确认更新记录
        LCUC_LOG(@"ipa version map allowed: pkg %@ installed %@ target %@",
                 ipaVer,installedVer,self.update.latestVersion);
        dlDecision=0;
    }
    if(dlDecision!=0){
        LCUC_LOG(@"ipa version rejected: pkg %@ installed %@ target %@",
                 ipaVer?:@"(解析失败)",installedVer,self.update.latestVersion);
        if(!self.localSamePath)[NSFileManager.defaultManager removeItemAtURL:fileURL error:nil];
        self.noRetry=YES;
        if(dlDecision==1&&ipaVer.length&&installedVer.length&&
           CompareVersions(ipaVer,installedVer)==NSOrderedSame){
            // 实测包内版本不高于已装（如 ryP0 hash 源版本、包内实为已装 1.0.6）：
            // 自动记版本映射 handled，同一源版本/hash 不再提醒（源再发新 hash/
            // 新版本照常提醒）。旧版只取消安装不记录，下一轮检测又冒出来，
            // 用户忽略此版本也压不住。清当前更新/缓存/角标立即生效。
            NSString *ipaBuild=SafeString(info[@"CFBundleVersion"]);
            RecordVersionMap(self.update.bundleId,self.update.latestVersion,ipaVer,
                             ipaBuild,@"download-not-newer");
            dispatch_async(dispatch_get_main_queue(),^{
                [gUpdates removeObjectForKey:self.update.bundleId];
                SaveCache(gUpdates); SyncAppBadge();
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            });
        }
        [self fail:[NSString stringWithFormat:LCUC_L(@"下载的 IPA 版本 %@ 不高于已安装 %@，已取消安装"),
            ipaVer?:LCUC_L(@"无法解析"),installedVer?:@""]];
        return;
    }
    // 源版本与包内 plist 不一致（iCTRL 类）：只记待确认映射，装后复检确认才正式，
    // 用户在 LC 取消安装不会抑制下次提示。
    NSString *preBuild=nil;
    for(NSDictionary *a in InstalledAppsImpl(NO,NO))
        if(BidMatches(a[@"bundleId"],self.update.bundleId)||BidMatches(a[@"cfBundleId"],self.update.bundleId)){
            preBuild=a[@"build"];break;}
    if(LCUCVMShouldRecordPendingMap(self.update.latestVersion,ipaVer))
    RecordVersionMapPending(self.update.bundleId,self.update.latestVersion,ipaVer,
                            SafeString(info[@"CFBundleVersion"]),installedVer,preBuild);
    if(self.queueUpdates.count){ // 队列：先存文件顺序下完，安装阶段再依次交 LC
        self.queueFiles[self.update.bundleId]=fileURL;
        [self.session finishTasksAndInvalidate];
        self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"%@ 下载完成（%ld/%lu）"),
            self.update.appName,(long)(self.queueIndex+1),(unsigned long)self.queueUpdates.count];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),
            dispatch_get_main_queue(),^{ if(!self.cancelled)[self queueAdvanceDownload]; });
        return;
    }
    self.statusLabel.text=LCUC_L(@"下载完成，正在交给 LiveContainer 安装…");
    self.progress.progress=1;
    [self.session finishTasksAndInvalidate];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(!self.cancelled){MarkVersionMapHandedToInstall(self.update.bundleId);HandToLCInstall(fileURL);} });
}
- (void)fail:(NSString*)msg{
    [self.session invalidateAndCancel];
    if(self.cancelled)return;
    if(!self.noRetry&&self.attempt<3){ // 自动重试 2 次（错包等确定性失败不重试）
        self.statusLabel.text=[NSString stringWithFormat:LCUC_L(@"%@\n正在自动重试…"),msg];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ if(!self.cancelled)[self start]; });
        return;
    }
    if(self.queueUpdates.count){ // 队列单个失败跳过继续，最后汇总
        [self.queueFailures addObject:[NSString stringWithFormat:@"%@：%@",self.update.appName,msg]];
        LCUC_LOG(@"queue skip %@ %@",self.update.appName,msg);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),
            dispatch_get_main_queue(),^{ if(!self.cancelled)[self queueAdvanceDownload]; });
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
static void StartUpdateQueue(NSArray<LCUCUpdate*> *updates){
    if(!updates.count)return;
    LCUCDownloadVC *vc=[LCUCDownloadVC new];
    vc.queueUpdates=updates; vc.queueIndex=0; vc.update=updates.firstObject;
    vc.queueFiles=[NSMutableDictionary dictionary];
    vc.queueFailures=[NSMutableArray array];
    vc.queueInstalled=[NSMutableArray array];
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
    ver.text=[NSString stringWithFormat:@"%@  →  %@",LiveLocalVersion(self.update),LCUCShortVersionForDisplay(self.update.latestVersion)];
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
static NSString *LCUCResolveUpdateKey(NSString *bid);
@interface LCUCBadgeHandler : NSObject
+ (instancetype)shared;
- (void)showMenuForBid:(NSString*)bid;
@end
@implementation LCUCBadgeHandler
+ (instancetype)shared{static id s;static dispatch_once_t t;dispatch_once(&t,^{s=[self new];});return s;}
- (void)showMenuForBid:(NSString*)bid{
    if(!bid)return;
    LCUCUpdate *up=gUpdates[bid];
    if(!up){ // badge 可能带 patch 后 cfBundleId，解析回原始 bundleId，
             // 否则忽略写到 cf 键、检测按原始键查，忽略永不生效
        NSString *key=LCUCResolveUpdateKey(bid); if(key){bid=key;up=gUpdates[bid];} }
    if(!up){ // 回读缓存双向解析原始/cf 键，整表合并防 SaveCache 截断
        NSMutableDictionary *cached=CachedUpdatesFromDefaults(nil);
        up=cached[bid];
        if(!up)for(NSDictionary *a in InstalledAppsImpl(NO,NO)){
            if([a[@"bundleId"] isEqualToString:bid]&&cached[a[@"cfBundleId"]]){up=cached[a[@"cfBundleId"]];break;}
            if([a[@"cfBundleId"] isEqualToString:bid]&&cached[a[@"bundleId"]]){up=cached[a[@"bundleId"]];break;}
        }
        if(up){ if(!gUpdates)gUpdates=[NSMutableDictionary dictionary];
            for(NSString *k in cached)if(!gUpdates[k])gUpdates[k]=cached[k]; }
    }
    if(!up){LCUC_LOG(@"badge tap: %@ 无更新记录,重新检测",bid);
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"正在重新检测更新…")
            message:nil preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
        LCUCApplyAppearance(ac);
        dispatch_async(dispatch_get_main_queue(),^{[TopVC() presentViewController:ac animated:YES completion:nil];});
        CheckUpdates(YES,LCUC_L(@"手动"),nil);
        return;}
    bid=up.bundleId;
    NSString *warn=(VersionJumpSuspicious(up.localVersion,up.latestVersion)&&!up.crossValidated)?LCUC_L(@"\n⚠️ 版本跨度异常，可能误匹配，请核对来源"):(up.crossValidated?LCUC_L(@"\n源与 GitHub 版本一致，已交叉验证"):@"");
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:up.appName
        message:[NSString stringWithFormat:LCUC_L(@"%@ → %@\n来源：%@%@"),LiveLocalVersion(up),LCUCShortVersionForDisplay(up.latestVersion),up.sourceName?:@"",warn]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"更新") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        StartUpdateDownload(up); // 插件内下载 -> 交 LC 安装（覆盖/新建由 LC 弹），不跳 Web
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"查看更新详情") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        ShowUpdateDetail(up); // 插件内展示 Release notes / 源说明，不跳浏览器
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"忽略此版本") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        NSMutableDictionary *ig=[SafeDict(LCUCDetectValue(kIgnored)) mutableCopy];
        // hash 版本规范化存储（去空白/小写），源大小写漂移也持久命中忽略
        NSString *igVer=[up.latestVersion stringByTrimmingCharactersInSet:
                         NSCharacterSet.whitespaceCharacterSet];
        if(LCUCVMIsHashLikeVersion(igVer))igVer=igVer.lowercaseString;
        ig[bid]=igVer; LCUCDetectSet(kIgnored,ig); [UD() synchronize];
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
static NSString *LCUCResolveUpdateKey(NSString *bid){
    if(!bid.length)return nil;
    if(gUpdates[bid])return bid;
    // label 可能是 patch 后 cfBundleId：用已安装 cf->bundle 精确映射解析，不靠前缀猜
    static NSDictionary *cfMap; static NSTimeInterval cfMapAt;
    if(!cfMap||NSDate.date.timeIntervalSince1970-cfMapAt>60){
        NSMutableDictionary *m=[NSMutableDictionary dictionary];
        for(NSDictionary *a in InstalledAppsImpl(NO,NO))
            if(a[@"cfBundleId"]&&a[@"bundleId"])m[a[@"cfBundleId"]]=a[@"bundleId"];
        cfMap=m; cfMapAt=NSDate.date.timeIntervalSince1970;
    }
    NSString *orig=cfMap[bid];
    return orig&&gUpdates[orig]?orig:nil;
}
static void AttachBadge(UIView *host,CGRect iconFrame,NSString *bid){
    UIView *badge=objc_getAssociatedObject(host,kBadgeKey);
    LCUCUpdate *up=bid&&!IsAppIgnored(bid)?gUpdates[bid]:nil;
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
    NSString *key=LCUCResolveUpdateKey(bid);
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
            if(labelVer.length&&up&&LCUCVMShouldClearCachedUpdateForLocal(labelVer,up.latestVersion,up.localVersion)){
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
    if(LCUCAppStateSignal()!=0)return; // 后台不扫窗口树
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
            NSString *key=LCUCResolveUpdateKey(bid);
            if(!key)continue;
            [seenBid addObject:bid];
            // 标签自带实际版本「1.3.4 - com.sngx.getipa」：已达最新版即时清缓存+藏角标
            {
                NSString *lt=[(UILabel*)v text]?:@"";
                NSRange dr=[lt rangeOfString:@" - " options:NSBackwardsSearch];
                NSString *labelVer=dr.location!=NSNotFound?[[lt substringToIndex:dr.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]:nil;
                LCUCUpdate *up=gUpdates[key];
                if(labelVer.length&&up&&LCUCVMShouldClearCachedUpdateForLocal(labelVer,up.latestVersion,up.localVersion)){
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
@property NSArray *snapBindingKeys,*snapCandidateKeys,*snapOtherKeys;
@property NSDictionary *snapInstalledByBid;
@property NSDictionary *snapBindings,*snapCandidates,*snapChannelPrefs;
@property NSSet *snapCovered;
@end
@implementation LCUCBindingVC
- (instancetype)init{ return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad{ [super viewDidLoad]; self.title=LCUC_L(@"GitHub 绑定");
    LCUCStyleTable(self.tableView); self.tableView.rowHeight=LCUCRowHeightSubtitle; }
- (void)refreshSnapshots{ // count/cell/select 共用同一快照，数据变化不越界
    NSMutableDictionary *byBid=[NSMutableDictionary dictionary];
    for(NSDictionary *app in InstalledApps()){
        NSString *bid=SafeString(app[@"bundleId"]);
        if(bid.length&&!byBid[bid])byBid[bid]=app;
    }
    self.snapInstalledByBid=byBid;
    self.snapBindings=SafeDict(LCUCDetectValue(kBindings));
    self.snapCandidates=SafeDict(LCUCDetectValue(kCandidates));
    self.snapChannelPrefs=LCUCChannelPrefs();
    self.snapCovered=LCUCSourceCoveredBids();
    // 三区不重叠、总数=已安装数-已忽略数：GitHub 匹配 / 其他 App / 待确定；
    // 已忽略不分组，统一在设置忽略列表汇总
    NSSet *covered=self.snapCovered;
    self.snapBindingKeys=LCUCBindingBoundKeys(byBid.allKeys,self.snapCandidates,self.snapBindings,self.snapChannelPrefs,covered);
    self.snapCandidateKeys=LCUCBindingPendingKeys(byBid.allKeys,self.snapCandidates,self.snapBindings,self.snapChannelPrefs,covered);
    self.snapOtherKeys=LCUCBindingOtherKeys(byBid.allKeys,self.snapCandidates,self.snapBindings,self.snapChannelPrefs,covered);
}
- (NSString*)pendingReasonText:(NSString*)bid{
    NSDictionary *cand=SafeDict(self.candidates[bid]);
    NSArray *items=[cand[@"items"] isKindOfClass:NSArray.class]?cand[@"items"]:@[];
    NSString *r=LCUCBindingPendingReason(bid,self.snapCandidates,self.snapCovered);
    if([r isEqualToString:@"candidates-source"])
        return [NSString stringWithFormat:LCUC_L(@"%lu 个合格候选，源已匹配"),(unsigned long)items.count];
    if([r isEqualToString:@"candidates-nosource"])
        return [NSString stringWithFormat:LCUC_L(@"%lu 个合格候选，源未匹配"),(unsigned long)items.count];
    if([r isEqualToString:@"source-covered"])return LCUC_L(@"已由源覆盖，无需绑定");
    if([r isEqualToString:@"not-searched-nosource"])return LCUC_L(@"尚未搜索候选，源未匹配，点立即检测后更新");
    return LCUC_L(@"无合格候选，源未匹配，可手动绑定");
}
- (NSString*)otherReasonText:(NSString*)bid{
    NSString *r=LCUCBindingOtherReason(bid,self.snapChannelPrefs,self.snapCovered);
    if([r isEqualToString:@"auto-nosource"])return LCUC_L(@"已选自动，源未匹配");
    if([r isEqualToString:@"source-only"])return LCUC_L(@"只用源，源已匹配");
    return LCUC_L(@"自动，源已匹配，无需绑定");
}
- (void)viewWillAppear:(BOOL)animated{ [super viewWillAppear:animated];
    [self refreshSnapshots]; [self.tableView reloadData]; }
- (void)reloadBinding{ [self refreshSnapshots]; [self.tableView reloadData]; }
- (CGFloat)tableView:(UITableView*)t heightForFooterInSection:(NSInteger)s{ return 2; }
- (UIView*)tableView:(UITableView*)t viewForFooterInSection:(NSInteger)s{ return [UIView new]; }
- (NSDictionary*)bindings{ return self.snapBindings?:@{}; }
- (NSDictionary*)candidates{ return self.snapCandidates?:@{}; }
- (NSDictionary*)liveBindings{ return SafeDict(LCUCDetectValue(kBindings)); }
- (NSDictionary*)liveCandidates{ return SafeDict(LCUCDetectValue(kCandidates)); }
- (NSArray*)candidateKeys{ return self.snapCandidateKeys?:@[]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView*)t{ return 4; }
- (NSInteger)tableView:(UITableView*)t numberOfRowsInSection:(NSInteger)s{
    if(s==0)return MAX((NSInteger)self.snapBindingKeys.count,1);
    if(s==1)return MAX((NSInteger)self.snapOtherKeys.count,1);
    if(s==2)return MAX((NSInteger)self.snapCandidateKeys.count,1);
    return 4;
}
- (UIView*)tableView:(UITableView*)t viewForHeaderInSection:(NSInteger)s{
    NSArray *titles=@[LCUC_L(@"GitHub 匹配"),LCUC_L(@"其他 App"),LCUC_L(@"待确定"),LCUC_L(@"操作")];
    NSArray *descs=@[LCUC_L(@"已绑定 GitHub 仓库"),LCUC_L(@"源已匹配或已选自动，点开可改"),
                     LCUC_L(@"未匹配，点开处理"),LCUC_L(@"绑定管理")];
    s=MAX(0,MIN(3,s));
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
    }else if(ip.section==2){
        if(!self.snapCandidateKeys.count||ip.row>=(NSInteger)self.snapCandidateKeys.count){c.textLabel.text=LCUC_L(@"暂无待确定");c.textLabel.textColor=LCUCColorRowDetail();
            c.textLabel.textAlignment=NSTextAlignmentCenter;c.selectionStyle=UITableViewCellSelectionStyleNone;}
        else{NSString *bid=self.snapCandidateKeys[ip.row]; NSDictionary *cand=SafeDict(self.candidates[bid]);
            NSDictionary *app=self.snapInstalledByBid[bid];
            c.textLabel.text=SafeString(app[@"name"])?:(SafeString(cand[@"appName"])?:bid);
            c.detailTextLabel.text=[self pendingReasonText:bid];
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;}
    }else if(ip.section==1){
        NSArray *keys=self.snapOtherKeys;
        if(!keys.count||ip.row>=(NSInteger)keys.count){
            c.textLabel.text=LCUC_L(@"暂无其他 App");
            c.textLabel.textColor=LCUCColorRowDetail();
            c.textLabel.textAlignment=NSTextAlignmentCenter;c.selectionStyle=UITableViewCellSelectionStyleNone;}
        else{NSString *bid=keys[ip.row];
            NSDictionary *app=self.snapInstalledByBid[bid];
            NSDictionary *cand=SafeDict(self.candidates[bid]);
            c.textLabel.text=SafeString(app[@"name"])?:(SafeString(cand[@"appName"])?:bid);
            c.detailTextLabel.text=[self otherReasonText:bid];
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;}
    }else{
        c.textLabel.text=@[LCUC_L(@"全部绑定最佳候选"),LCUC_L(@"手动绑定"),LCUC_L(@"清除全部绑定并重新匹配"),LCUC_L(@"清除候选缓存")][MAX(0,MIN(3,ip.row))];
        c.textLabel.textColor=ip.row==2?UIColor.systemRedColor:self.view.tintColor;
    }
    return c;
}
- (void)addChannelActionsTo:(UIAlertController*)ac bid:(NSString*)bid mode:(NSInteger)mode{
    NSString *cur=LCUCChannelPref(LCUCChannelPrefs(),bid);
    NSArray *opts=@[@[@"auto",LCUC_L(@"渠道：自动（源/GitHub 取最新）")],
                    @[@"source",LCUC_L(@"渠道：只用源")],
                    @[@"github",LCUC_L(@"渠道：只用 GitHub")]];
    for(NSArray *o in opts){
        NSString *title=[cur isEqualToString:o[0]]?[NSString stringWithFormat:@"✓ %@",o[1]]:o[1];
        [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            NSMutableDictionary *p=[LCUCChannelPrefs() mutableCopy];
            p[bid]=o[0]; // 主动选自动也显式存 auto，与默认状态区分（进其他 App）
            LCUCDetectSet(kChannelPrefs,p); [UD() synchronize];
            if(mode==1){
                // 渠道口径：主动选自动 -> 其他 App（源未匹配也进）；源已匹配 -> 其他 App；
                // 默认状态源未匹配才待确定。清旧 handled 标记让分区按当前状态判定
                // （已忽略不自动解除）。
                NSMutableDictionary *cd=[self.liveCandidates mutableCopy];
                NSMutableDictionary *e=[SafeDict(cd[bid]) mutableCopy];
                if(e.count&&!LCUCBoolFlag(e,@"ignored")&&LCUCBoolFlag(e,@"handled")){
                    [e removeObjectForKey:@"handled"];[e removeObjectForKey:@"handledRepos"];
                    cd[bid]=e;LCUCDetectSet(kCandidates,cd);[UD() synchronize];
                    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
                }
            }
            [self reloadBinding];
        }]];
    }
}
- (void)confirmRepo:(NSString*)repo bid:(NSString*)bid appName:(NSString*)appName{
    NSMutableDictionary *b=[self.liveBindings mutableCopy]; b[bid]=repo;
    LCUCDetectSet(kBindings,b);
    NSMutableDictionary *cd=[self.liveCandidates mutableCopy]; [cd removeObjectForKey:bid];
    LCUCDetectSet(kCandidates,cd);
    NSMutableDictionary *rej=[SafeDict(LCUCDetectValue(kHintRejected)) mutableCopy];
    [rej removeObjectForKey:bid]; LCUCDetectSet(kHintRejected,rej);
    [UD() synchronize];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
    [self reloadBinding];
    gForceGitHubOnce=YES; CheckUpdates(YES,@"手动",nil);
}
- (void)tableView:(UITableView*)t didSelectRowAtIndexPath:(NSIndexPath*)ip{
    [t deselectRowAtIndexPath:ip animated:YES];
    if(ip.section==0&&ip.row<(NSInteger)self.snapBindingKeys.count){
        NSString *bid=self.snapBindingKeys[ip.row];
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:SafeString(self.bindings[bid])
            message:bid preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"解除绑定") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
            NSMutableDictionary *b=[self.liveBindings mutableCopy];
            NSString *oldRepo=SafeString(b[bid]); [b removeObjectForKey:bid];
            LCUCDetectSet(kBindings,b);
            if(oldRepo.length){ // 记住解除的仓库，包内 hint/高置信不再自动绑回
                NSMutableDictionary *rej=[SafeDict(LCUCDetectValue(kHintRejected)) mutableCopy];
                rej[bid]=oldRepo; LCUCDetectSet(kHintRejected,rej);
            }
            [UD() synchronize]; [self reloadBinding];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"打开 GitHub") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:[@"https://github.com/" stringByAppendingString:SafeStringOr(self.bindings[bid],@"")]] options:@{} completionHandler:nil];}]];
        [self addChannelActionsTo:ac bid:bid mode:0];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }else if(ip.section==2&&ip.row<(NSInteger)self.snapCandidateKeys.count){
        NSString *bid=self.snapCandidateKeys[ip.row]; NSDictionary *cand=SafeDict(self.candidates[bid]);
        NSDictionary *app=self.snapInstalledByBid[bid];
        NSString *name=SafeString(app[@"name"])?:(SafeString(cand[@"appName"])?:bid);
        NSArray *items=[cand[@"items"] isKindOfClass:NSArray.class]?cand[@"items"]:@[];
        NSMutableString *msg=[NSMutableString stringWithFormat:LCUC_L(@"本地版本 %@\n%@\n只列出 Release 带可安装资产（IPA/TIPA/ZIP/DEB）的 iOS 仓库，请核对描述再绑定。\n"),
            SafeString(app[@"version"])?:(SafeString(cand[@"localVersion"])?:@"?"),[self pendingReasonText:bid]];
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:name message:msg preferredStyle:UIAlertControllerStyleAlert];
        for(NSDictionary *it in items){
            NSString *warn=(VersionJumpSuspicious(SafeString(cand[@"localVersion"]),SafeString(it[@"latestTag"]))&&CompareVersions(gSourceLatest[bid]?:@"",SafeString(it[@"latestTag"]))!=NSOrderedSame)?LCUC_L(@" ⚠️版本跨度异常"):@"";
            NSString *title=[NSString stringWithFormat:@"%@ ★%@ %@%@\n%@",
                SafeString(it[@"repo"]),it[@"stars"],SafeString(it[@"latestTag"]),warn,
                SafeString(it[@"desc"]).length?SafeString(it[@"desc"]):LCUC_L(@"（无描述）")];
            [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                [self confirmRepo:SafeString(it[@"repo"]) bid:bid appName:name];}]];
        }
        [ac addAction:[UIAlertAction actionWithTitle:items.count?LCUC_L(@"去手动绑定"):LCUC_L(@"无合格候选，去手动绑定") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            // 去手动绑定不算处理完：绑上进已绑定区，取消仍回待确认
            [self.navigationController.viewControllers.firstObject performSelector:@selector(manualBind)];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"都不对，忽略此 App") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
            NSMutableDictionary *cd=[self.liveCandidates mutableCopy];
            NSMutableDictionary *e=[LCUCHandledCandidateEntry(cand.count?cand:nil,name,SafeString(app[@"version"]),NSDate.date.timeIntervalSince1970) mutableCopy];
            e[@"ignored"]=@YES; cd[bid]=e; // 保留候选与 handledRepos，新仓库出现才重新提醒
            LCUCDetectSet(kCandidates,cd); [UD() synchronize];
            LCUCApplyAppIgnoreNow(bid); // 立即清更新/角标/红点
            [self reloadBinding];}]];
        [self addChannelActionsTo:ac bid:bid mode:1];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }else if(ip.section==1&&ip.row<(NSInteger)self.snapOtherKeys.count){
        NSString *bid=self.snapOtherKeys[ip.row];
        NSDictionary *app=self.snapInstalledByBid[bid];
        NSDictionary *cand=SafeDict(self.candidates[bid]);
        NSString *name=SafeString(app[@"name"])?:(SafeString(cand[@"appName"])?:bid);
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:name
            message:[NSString stringWithFormat:@"%@\n%@",bid,[self otherReasonText:bid]]
            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"去手动绑定") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            [self.navigationController.viewControllers.firstObject performSelector:@selector(manualBind)];}]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"忽略此 App") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
            NSMutableDictionary *cd=[self.liveCandidates mutableCopy];
            NSMutableDictionary *e=[LCUCHandledCandidateEntry(cand,name,SafeString(app[@"version"]),NSDate.date.timeIntervalSince1970) mutableCopy];
            e[@"ignored"]=@YES; cd[bid]=e; // 忽略后不在绑定页显示，进设置忽略列表
            LCUCDetectSet(kCandidates,cd); [UD() synchronize];
            LCUCApplyAppIgnoreNow(bid); // 立即清更新/角标/红点
            [self reloadBinding];}]];
        [self addChannelActionsTo:ac bid:bid mode:1];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }else if(ip.section==3){
        if(ip.row==0){
            NSMutableArray *lines=[NSMutableArray array]; NSInteger n=0;
            for(NSString *bid in self.candidateKeys){
                NSArray *items=[self.candidates[bid][@"items"] isKindOfClass:NSArray.class]?self.candidates[bid][@"items"]:@[];
                if(items.count){n++;[lines addObject:[NSString stringWithFormat:@"%@ → %@ ★%@ %@",SafeString(self.snapInstalledByBid[bid][@"name"])?:(SafeString(self.candidates[bid][@"appName"])?:bid),SafeString(items.firstObject[@"repo"]),items.firstObject[@"stars"],SafeString(items.firstObject[@"latestTag"])]];}
            }
            UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"全部绑定最佳候选？")
                message:n?[NSString stringWithFormat:LCUC_L(@"只绑定通过严格过滤（iOS+Release带可安装资产）的最佳候选 %ld 个：\n%@"),(long)n,[lines componentsJoinedByString:@"\n"]]:LCUC_L(@"没有合格候选，先点立即检测")
                preferredStyle:UIAlertControllerStyleAlert];
            if(n)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"全部绑定") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                NSMutableDictionary *b=[self.liveBindings mutableCopy];
                NSMutableDictionary *cd=[self.liveCandidates mutableCopy];
                for(NSString *bid in self.candidateKeys){
                    NSArray *items=[self.candidates[bid][@"items"] isKindOfClass:NSArray.class]?self.candidates[bid][@"items"]:@[];
                    NSString *bestRepo=SafeString(items.firstObject[@"repo"]); if(items.count&&bestRepo.length){b[bid]=bestRepo;[cd removeObjectForKey:bid];}
                }
                LCUCDetectSet(kBindings,b);LCUCDetectSet(kCandidates,cd);
                [self reloadBinding];gForceGitHubOnce=YES; CheckUpdates(YES,@"手动",nil);}]];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        }
        if(ip.row==1)[self.navigationController.viewControllers.firstObject performSelector:@selector(manualBind)];
        if(ip.row==2){
            UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"清除全部绑定？")
                message:LCUC_L(@"旧版可能误绑的仓库会全部清除，候选缓存一并清空，然后重新检测匹配。手动绑定的也会被清。") preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"清除并重新匹配") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
                LCUCDetectRemove(kBindings); LCUCClearCandidatesPreservingIgnored();
                LCUCDetectRemove(kHintRejected);
                LCUCDetectRemove(kCachedUpdates); gUpdates=[NSMutableDictionary dictionary]; SyncAppBadge();
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
                [self reloadBinding]; CheckUpdates(YES,@"手动",^{ [self reloadBinding]; });}]];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        }
        if(ip.row==3){LCUCClearCandidatesPreservingIgnored();[self reloadBinding];}
    }
}
@end



// ---------- 通用原生卡片列表页（调试/全量日志共用）----------
static UIImage *LCUCRoundIcon(NSString *symbol,UIColor *color){
    static NSMutableDictionary *cache; if(!cache)cache=[NSMutableDictionary dictionary];
    NSString *key=[NSString stringWithFormat:@"%@-%@",symbol,color];
    if(cache[key])return cache[key];
    CGSize sz=CGSizeMake(29,29);
    UIGraphicsBeginImageContextWithOptions(sz,NO,0);
    UIBezierPath *bg=[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0,0,29,29) cornerRadius:7];
    [color setFill]; [bg fill];
    UIImage *sym=[UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightMedium]];
    sym=[sym imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    CGSize ss=sym.size; [sym drawInRect:CGRectMake((29-ss.width)/2,(29-ss.height)/2,ss.width,ss.height)];
    UIImage *img=UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
    if(img)cache[key]=img; return img;
}
// 真实 App 图标：按 Info.plist CFBundleIcons 声明找图标文件，兜底扫包内
// AppIcon*.png；29pt 圆角原色（不 tint）。Assets.car-only 的包读不到返回 nil，
// 调用方用占位。结果缓存，调用方在后台队列加载别卡列表。
static UIImage *LCUCAppIconImage(NSString *appPath){
    if(!appPath.length)return nil;
    static NSMutableDictionary *cache; static dispatch_once_t once;
    dispatch_once(&once,^{cache=[NSMutableDictionary dictionary];});
    @synchronized(cache){ if(cache[appPath])return cache[appPath]==NSNull.null?nil:cache[appPath]; }
    NSFileManager *fm=NSFileManager.defaultManager;
    NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:
        [appPath stringByAppendingPathComponent:@"Info.plist"]];
    NSMutableArray *bases=[NSMutableArray array];
    NSDictionary *icons=[info[@"CFBundleIcons"] isKindOfClass:NSDictionary.class]?info[@"CFBundleIcons"]:nil;
    NSDictionary *primary=[icons[@"CFBundlePrimaryIcon"] isKindOfClass:NSDictionary.class]
        ?icons[@"CFBundlePrimaryIcon"]:nil;
    for(id v in @[primary[@"CFBundleIconFiles"]?:@[],info[@"CFBundleIconFiles"]?:@[]])
        if([v isKindOfClass:NSArray.class])for(id n in v)
            if([n isKindOfClass:NSString.class])[bases addObject:n];
    if([primary[@"CFBundleIconName"] isKindOfClass:NSString.class])
        [bases addObject:primary[@"CFBundleIconName"]];
    NSMutableArray *candidates=[NSMutableArray array];
    for(NSString *base in bases){
        NSString *stem=[base stringByDeletingPathExtension];
        for(NSString *suffix in @[@"@3x.png",@"@2x.png",@".png",@"@3x.jpg",@"@2x.jpg",@".jpg"])
            [candidates addObject:[stem stringByAppendingString:suffix]];
        [candidates addObject:base];
    }
    NSString *found=nil;
    for(NSString *name in candidates){
        NSString *p=[appPath stringByAppendingPathComponent:name];
        if([fm fileExistsAtPath:p]){found=p;break;}
    }
    if(!found){ // 兜底：包内 AppIcon/Icon 开头的 png，优先大尺寸命名、再按文件大小
        NSMutableArray *scan=[NSMutableArray array];
        for(NSString *name in [fm contentsOfDirectoryAtPath:appPath error:nil]?:@[]){
            NSString *low=name.lowercaseString;
            if(![low hasSuffix:@".png"])continue;
            if([low hasPrefix:@"appicon"]||[low hasPrefix:@"icon"])
                [scan addObject:name];
        }
        [scan sortUsingComparator:^NSComparisonResult(NSString *a,NSString *b){
            int sa=0,sb=0;
            for(NSString *k in @[@"180",@"167",@"152",@"120",@"87",@"80",@"60",@"40"]){
                if([a containsString:k])sa=MAX(sa,k.intValue);
                if([b containsString:k])sb=MAX(sb,k.intValue);
            }
            if(sa!=sb)return sa>sb?NSOrderedAscending:NSOrderedDescending;
            unsigned long long fa=[[fm attributesOfItemAtPath:
                [appPath stringByAppendingPathComponent:a] error:nil] fileSize];
            unsigned long long fb=[[fm attributesOfItemAtPath:
                [appPath stringByAppendingPathComponent:b] error:nil] fileSize];
            return fa>fb?NSOrderedAscending:(fa<fb?NSOrderedDescending:NSOrderedSame);
        }];
        if(scan.count)found=[appPath stringByAppendingPathComponent:scan.firstObject];
    }
    UIImage *raw=found?[UIImage imageWithContentsOfFile:found]:nil;
    UIImage *img=nil;
    if(raw){
        CGSize sz=CGSizeMake(29,29);
        UIGraphicsBeginImageContextWithOptions(sz,NO,0);
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0,0,29,29) cornerRadius:7] addClip];
        [raw drawInRect:CGRectMake(0,0,29,29)];
        img=UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
        img=[img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }
    @synchronized(cache){ cache[appPath]=img?:NSNull.null; }
    return img;
}
// 备份/恢复/校验进度卡：iOS 原生风格居中卡片，进度条+百分比+文件/大小+
// 已用/预计剩余。更新可从后台线程调用，内部节流 150ms 并切主线程；
// 1 秒定时器让已用时间在钥匙串/校验等无字节进度阶段也持续走。
@interface LCUCProgressVC : UIViewController
@property NSString *titleText;
@property NSDate *startDate;
@property UILabel *stageLabel, *pctLabel, *detailLabel, *timeLabel, *fileLabel;
@property UIProgressView *bar;
@property NSLayoutConstraint *cardWidth;
@property NSTimer *timer;
@property double maxFraction, lastETA, lastShownAt;
@property unsigned long long lastDone, lastTotal, lastFiles, lastTotalFiles;
@property NSString *lastStage, *lastFile;
@property BOOL etaActive;
- (instancetype)initWithTitle:(NSString*)t;
- (void)updateStage:(NSString*)stage fraction:(double)fraction
    files:(unsigned long long)files totalFiles:(unsigned long long)totalFiles
    bytes:(unsigned long long)bytes totalBytes:(unsigned long long)totalBytes
    current:(NSString*)current eta:(BOOL)eta;
- (void)finish:(void(^)(void))done;
@end
@implementation LCUCProgressVC
- (instancetype)initWithTitle:(NSString*)t{
    if((self=[super init])){ _titleText=t; _startDate=NSDate.date; _lastETA=-1;
        self.modalPresentationStyle=UIModalPresentationOverFullScreen;
        self.modalTransitionStyle=UIModalTransitionStyleCrossDissolve; }
    return self;
}
- (void)viewDidLoad{ [super viewDidLoad];
    self.view.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:0.35];
    UIView *card=[UIView new]; card.backgroundColor=LCUCCardBackground();
    card.layer.cornerRadius=20; card.layer.cornerCurve=kCACornerCurveContinuous;
    card.translatesAutoresizingMaskIntoConstraints=NO; [self.view addSubview:card];
    UILabel *title=[UILabel new]; title.text=self.titleText;
    title.font=[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    title.textColor=LCUCColorRowTitle(); title.textAlignment=NSTextAlignmentCenter;
    self.stageLabel=[UILabel new]; self.stageLabel.font=LCUCFontRowDetail();
    self.stageLabel.textColor=LCUCColorRowDetail(); self.stageLabel.textAlignment=NSTextAlignmentCenter;
    self.bar=[[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.bar.progressTintColor=UIColor.systemBlueColor;
    self.bar.trackTintColor=[UIColor.systemGrayColor colorWithAlphaComponent:0.25];
    // 数字等宽：百分比/文件数/大小/时间变化时文字宽度不跳
    self.pctLabel=[UILabel new];
    self.pctLabel.font=[UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
    self.pctLabel.textColor=LCUCColorRowTitle(); self.pctLabel.textAlignment=NSTextAlignmentCenter;
    self.pctLabel.text=@"0%";
    self.detailLabel=[UILabel new];
    self.detailLabel.font=[UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    self.detailLabel.textColor=LCUCColorRowTitle(); self.detailLabel.textAlignment=NSTextAlignmentCenter;
    self.timeLabel=[UILabel new];
    self.timeLabel.font=[UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    self.timeLabel.textColor=LCUCColorRowDetail(); self.timeLabel.textAlignment=NSTextAlignmentCenter;
    self.fileLabel=[UILabel new]; self.fileLabel.font=[UIFont systemFontOfSize:12];
    self.fileLabel.textColor=LCUCColorRowDetail(); self.fileLabel.textAlignment=NSTextAlignmentCenter;
    self.fileLabel.lineBreakMode=NSLineBreakByTruncatingMiddle;
    // 固定窗口：所有标签单行固定行高，长文件名中间截断不撑宽，
    // 阶段/数字变化不改变卡片尺寸（此前宽度由最长标签决定，一大一小跳）
    NSArray<UILabel*> *labels=@[title,self.stageLabel,self.pctLabel,
        self.detailLabel,self.timeLabel,self.fileLabel];
    NSArray<NSNumber*> *heights=@[@20,@18,@18,@18,@18,@16];
    for(NSUInteger i=0;i<labels.count;i++){
        UILabel *l=labels[i];
        l.numberOfLines=1;
        if(l!=self.fileLabel)l.lineBreakMode=NSLineBreakByTruncatingTail;
        l.adjustsFontSizeToFitWidth=YES; l.minimumScaleFactor=0.85;
        [l setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
            forAxis:UILayoutConstraintAxisHorizontal];
        [l.heightAnchor constraintEqualToConstant:heights[i].doubleValue].active=YES;
    }
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:
        @[title,self.stageLabel,self.bar,self.pctLabel,self.detailLabel,self.timeLabel,self.fileLabel]];
    stack.axis=UILayoutConstraintAxisVertical; stack.spacing=8;
    stack.translatesAutoresizingMaskIntoConstraints=NO; [card addSubview:stack];
    // 宽度固定 320（窄屏按屏宽-48 收缩，viewWillLayoutSubviews 里更新），高度固定
    self.cardWidth=[card.widthAnchor constraintEqualToConstant:320];
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        self.cardWidth,
        [card.heightAnchor constraintEqualToConstant:202],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:20],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-20],
        [self.bar.heightAnchor constraintEqualToConstant:6]]];
    __weak typeof(self) ws=self;
    self.timer=[NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t){ [ws refreshTime]; }];
}
- (void)viewWillLayoutSubviews{ [super viewWillLayoutSubviews];
    // 固定宽 320，屏宽不足时留左右各 24 边距收缩，不溢出也不随内容变
    CGFloat w=MIN(320.0,MAX(0.0,CGRectGetWidth(self.view.bounds)-48.0));
    if(w>0&&fabs(self.cardWidth.constant-w)>0.5)self.cardWidth.constant=w;
}
- (NSString*)durationText:(double)sec{
    long long h,m,s; LCUCProgressDurationParts(sec,&h,&m,&s);
    if(h>0)return [NSString stringWithFormat:LCUC_L(@"%lld 小时 %lld 分"),h,m];
    if(m>0)return [NSString stringWithFormat:LCUC_L(@"%lld 分 %lld 秒"),m,s];
    return [NSString stringWithFormat:LCUC_L(@"%lld 秒"),s];
}
- (void)refreshTime{
    double elapsed=-self.startDate.timeIntervalSinceNow;
    if(self.etaActive&&self.lastTotal>0){
        double eta=LCUCProgressETA(self.lastDone,self.lastTotal,elapsed,self.lastETA);
        if(eta>=0)self.lastETA=eta;
        self.timeLabel.text=[NSString stringWithFormat:LCUC_L(@"已用 %@ · 预计剩余 %@"),
            [self durationText:elapsed],
            eta>=0?[self durationText:eta]:LCUC_L(@"计算中…")];
    }else{
        self.timeLabel.text=[NSString stringWithFormat:LCUC_L(@"已用 %@"),[self durationText:elapsed]];
    }
}
- (void)updateStage:(NSString*)stage fraction:(double)fraction
    files:(unsigned long long)files totalFiles:(unsigned long long)totalFiles
    bytes:(unsigned long long)bytes totalBytes:(unsigned long long)totalBytes
    current:(NSString*)current eta:(BOOL)eta{
  @synchronized(self){ // 后台拷贝线程与主线程 refreshTime 共用状态，加锁防竞态
    NSTimeInterval now=NSDate.date.timeIntervalSinceReferenceDate;
    BOOL stageChanged=stage&&![stage isEqual:self.lastStage];
    if(!stageChanged&&now-self.lastShownAt<0.15&&fraction<0.99)return; // 节流，别拖慢拷贝
    self.lastShownAt=now;
    if(stage)self.lastStage=stage;
    self.lastDone=bytes; self.lastTotal=totalBytes;
    self.lastFiles=files; self.lastTotalFiles=totalFiles;
    self.lastFile=current; self.etaActive=eta;
    double f=fraction>=0?fraction:LCUCProgressFraction(bytes,totalBytes,NO);
    if(f<self.maxFraction)f=self.maxFraction; // 不倒退（阶段权重切换也不回跳）
    if(f>0.99)f=0.99;
    self.maxFraction=f;
    __weak typeof(self) ws=self;
    dispatch_async(dispatch_get_main_queue(),^{
        if(!ws.viewLoaded)return;
        if(stage)ws.stageLabel.text=stage;
        [ws.bar setProgress:(float)ws.maxFraction animated:YES];
        ws.pctLabel.text=[NSString stringWithFormat:@"%d%%",(int)lround(ws.maxFraction*100)];
        NSByteCountFormatter *fmt=[NSByteCountFormatter new];
        fmt.countStyle=NSByteCountFormatterCountStyleFile;
        if(totalFiles>0||totalBytes>0)
            ws.detailLabel.text=[NSString stringWithFormat:LCUC_L(@"%llu / %llu 个文件 · %@ / %@"),
                files,totalFiles,
                [fmt stringFromByteCount:(long long)bytes],
                [fmt stringFromByteCount:(long long)totalBytes]];
        else if(files>0||bytes>0)
            ws.detailLabel.text=[NSString stringWithFormat:LCUC_L(@"已扫描 %llu 个文件 · %@"),
                files,[fmt stringFromByteCount:(long long)bytes]];
        ws.fileLabel.text=current?:@"";
        [ws refreshTime];
    });
  }
}
- (void)finish:(void(^)(void))done{
    dispatch_async(dispatch_get_main_queue(),^{
        [self.timer invalidate]; self.timer=nil;
        // 不无条件闪 100%：失败也 finish，假 100% 误导；成功路径进度已到 99%+
        [self dismissViewControllerAnimated:YES completion:done];
    });
}
@end

@interface LCUCListVC : UITableViewController <UITextFieldDelegate>
@property NSArray *sections; // [{title,desc,rows:[{icon,color,title,detail,red,chevron,action,switchOn,switchAction,checkOn,field}]}]
@property NSArray *(^rebuild)(void);
@end

static NSAttributedString *LCUCGradientText(NSString *text){
    NSMutableAttributedString *as=[[NSMutableAttributedString alloc] initWithString:text];
    // 蓝→紫→粉平滑渐变（逐字插值，非五颜六色跳色），深浅色都清晰
    NSArray *stops=@[UIColor.systemBlueColor,UIColor.systemPurpleColor,UIColor.systemPinkColor];
    for(NSUInteger i=0;i<as.length;i++){
        CGFloat t=as.length>1?(CGFloat)i/(as.length-1):0;
        NSUInteger seg=t<0.5?0:1; CGFloat lt=t<0.5?t*2:(t-0.5)*2;
        CGFloat r1,g1,b1,a1,r2,g2,b2,a2;
        [stops[seg] getRed:&r1 green:&g1 blue:&b1 alpha:&a1];
        [stops[seg+1] getRed:&r2 green:&g2 blue:&b2 alpha:&a2];
        UIColor *c=[UIColor colorWithRed:r1+(r2-r1)*lt green:g1+(g2-g1)*lt
                                    blue:b1+(b2-b1)*lt alpha:1];
        [as addAttribute:NSForegroundColorAttributeName value:c range:NSMakeRange(i,1)];
    }
    [as addAttribute:NSFontAttributeName
        value:[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]
        range:NSMakeRange(0,as.length)];
    return as;
}
@implementation LCUCListVC
- (instancetype)init{ return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad{ [super viewDidLoad]; LCUCStyleTable(self.tableView);
    self.tableView.rowHeight=LCUCRowHeightPlain;
    self.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever;
}
- (void)refresh{ if(self.rebuild)self.sections=self.rebuild(); [self.tableView reloadData]; }
- (void)viewWillAppear:(BOOL)a{ [super viewWillAppear:a]; if(self.rebuild)[self refresh]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView*)t{ return self.sections.count; }
- (NSInteger)tableView:(UITableView*)t numberOfRowsInSection:(NSInteger)s{
    return [self.sections[s][@"rows"] count]; }
- (UIView*)tableView:(UITableView*)t viewForHeaderInSection:(NSInteger)s{
    return LCUCSectionHeader(self.sections[s][@"title"],self.sections[s][@"desc"]?:@"",s==0); }
- (CGFloat)tableView:(UITableView*)t heightForHeaderInSection:(NSInteger)s{
    return LCUCSectionHeaderHeightForDesc(self.sections[s][@"desc"]?:@"",s==0,
        t.bounds.size.width>0?t.bounds.size.width:390); }
- (CGFloat)tableView:(UITableView*)t heightForFooterInSection:(NSInteger)s{ return 2; }
- (UIView*)tableView:(UITableView*)t viewForFooterInSection:(NSInteger)s{ return [UIView new]; }
- (CGFloat)tableView:(UITableView*)t heightForRowAtIndexPath:(NSIndexPath*)ip{
    return [self.sections[ip.section][@"rows"][ip.row][@"pair"] boolValue]?64:LCUCRowHeightPlain; }
- (void)pairTapped:(UIButton*)b{
    void (^act)(void)=objc_getAssociatedObject(b,"lcucAct"); if(act)act(); }
- (UITableViewCell*)tableView:(UITableView*)t cellForRowAtIndexPath:(NSIndexPath*)ip{
    NSDictionary *r=self.sections[ip.section][@"rows"][ip.row];
    if([r[@"pair"] boolValue]){
        UITableViewCell *c=[t dequeueReusableCellWithIdentifier:@"pair"]?:
            [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"pair"];
        c.backgroundColor=LCUCCardBackground(); c.selectionStyle=UITableViewCellSelectionStyleNone;
        for(UIView *v in [c.contentView.subviews copy])if(v.tag==77)[v removeFromSuperview];
        UIButton *l=[UIButton buttonWithType:UIButtonTypeSystem];
        UIButton *rr=[UIButton buttonWithType:UIButtonTypeSystem];
        for(UIButton *b in @[l,rr]){
            b.tag=77; b.translatesAutoresizingMaskIntoConstraints=NO;
            b.titleLabel.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
            b.layer.cornerRadius=12; b.layer.cornerCurve=kCACornerCurveContinuous;
            [b addTarget:self action:@selector(pairTapped:) forControlEvents:UIControlEventTouchUpInside];
            [c.contentView addSubview:b]; }
        [l setTitle:r[@"leftTitle"] forState:UIControlStateNormal];
        [l setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        l.backgroundColor=UIColor.systemGreenColor;
        objc_setAssociatedObject(l,"lcucAct",r[@"leftAction"],OBJC_ASSOCIATION_COPY_NONATOMIC);
        [rr setTitle:r[@"rightTitle"] forState:UIControlStateNormal];
        [rr setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        rr.backgroundColor=UIColor.systemRedColor;
        objc_setAssociatedObject(rr,"lcucAct",r[@"rightAction"],OBJC_ASSOCIATION_COPY_NONATOMIC);
        [NSLayoutConstraint activateConstraints:@[
            [l.leadingAnchor constraintEqualToAnchor:c.contentView.leadingAnchor constant:16],
            [l.centerYAnchor constraintEqualToAnchor:c.contentView.centerYAnchor],
            [l.heightAnchor constraintEqualToConstant:44],
            [rr.trailingAnchor constraintEqualToAnchor:c.contentView.trailingAnchor constant:-16],
            [rr.centerYAnchor constraintEqualToAnchor:c.contentView.centerYAnchor],
            [rr.heightAnchor constraintEqualToConstant:44],
            [rr.leadingAnchor constraintEqualToAnchor:l.trailingAnchor constant:12],
            [rr.widthAnchor constraintEqualToAnchor:l.widthAnchor]]];
        return c;
    }
    UITableViewCell *c=[t dequeueReusableCellWithIdentifier:@"lc"]?:
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"lc"];
    c.backgroundColor=LCUCCardBackground();
    c.textLabel.font=LCUCFontRowTitle();
    c.textLabel.textColor=[r[@"red"] boolValue]?UIColor.systemRedColor:LCUCColorRowTitle();
    c.textLabel.text=r[@"title"];
    if([r[@"rainbow"] boolValue]&&r[@"title"]){
        c.textLabel.attributedText=LCUCGradientText(c.textLabel.text);
    }
    c.detailTextLabel.font=LCUCFontRowDetail(); c.detailTextLabel.textColor=LCUCColorRowDetail();
    c.detailTextLabel.text=r[@"detail"];
    c.imageView.image=[r[@"image"] isKindOfClass:UIImage.class]?r[@"image"]
        :(r[@"icon"]?LCUCRoundIcon(r[@"icon"],r[@"color"]?:UIColor.systemBlueColor):nil);
    c.imageView.contentMode=UIViewContentModeScaleAspectFill;
    c.imageView.layer.cornerRadius=7; c.imageView.layer.masksToBounds=YES;
    c.accessoryType=[r[@"chevron"] boolValue]?UITableViewCellAccessoryDisclosureIndicator:UITableViewCellAccessoryNone;
    c.selectionStyle=r[@"action"]?UITableViewCellSelectionStyleDefault:UITableViewCellSelectionStyleNone;
    c.contentView.alpha=[r[@"dim"] boolValue]?0.35:1; // 保留项开启时排除项失效置灰
    if([r[@"dim"] boolValue])c.selectionStyle=UITableViewCellSelectionStyleNone;
    // 开关/勾选/输入行（排除项与 WebDAV 配置共用，cell 复用先清旧控件）
    for(UIView *v in [c.contentView.subviews copy])if(v.tag==78)[v removeFromSuperview];
    c.accessoryView=nil;
    if(r[@"switchOn"]){
        UISwitch *sw=[UISwitch new]; sw.on=[r[@"switchOn"] boolValue];
        sw.enabled=![r[@"dim"] boolValue];
        objc_setAssociatedObject(sw,"lcucSwAct",r[@"switchAction"],OBJC_ASSOCIATION_COPY_NONATOMIC);
        [sw addTarget:self action:@selector(listSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        c.accessoryView=sw; c.selectionStyle=UITableViewCellSelectionStyleNone;
    }else if(r[@"checkOn"]){
        c.accessoryType=[r[@"checkOn"] boolValue]?UITableViewCellAccessoryCheckmark:UITableViewCellAccessoryNone;
    }else if(r[@"field"]){
        NSDictionary *f=r[@"field"];
        UITextField *tf=[UITextField new]; tf.tag=78;
        tf.placeholder=f[@"placeholder"]; tf.text=f[@"value"];
        tf.secureTextEntry=[f[@"secure"] boolValue];
        tf.keyboardType=[f[@"keyboard"] integerValue];
        tf.autocapitalizationType=UITextAutocapitalizationTypeNone;
        tf.autocorrectionType=UITextAutocorrectionTypeNo;
        tf.font=LCUCFontRowDetail(); tf.textColor=LCUCColorRowTitle();
        tf.textAlignment=NSTextAlignmentRight; tf.delegate=self;
        tf.translatesAutoresizingMaskIntoConstraints=NO;
        objc_setAssociatedObject(tf,"lcucFieldAct",f[@"onChange"],OBJC_ASSOCIATION_COPY_NONATOMIC);
        [tf addTarget:self action:@selector(listFieldChanged:) forControlEvents:UIControlEventEditingChanged];
        [c.contentView addSubview:tf];
        [NSLayoutConstraint activateConstraints:@[
            [tf.trailingAnchor constraintEqualToAnchor:c.contentView.trailingAnchor constant:-16],
            [tf.centerYAnchor constraintEqualToAnchor:c.contentView.centerYAnchor],
            [tf.widthAnchor constraintEqualToConstant:190],
            [tf.heightAnchor constraintEqualToConstant:36]]];
        c.selectionStyle=UITableViewCellSelectionStyleNone;
    }
    return c;
}
- (void)listSwitchChanged:(UISwitch*)sw{
    [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    void (^act)(BOOL)=objc_getAssociatedObject(sw,"lcucSwAct"); if(act)act(sw.on);
    if(self.rebuild)dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.35*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[self refresh];});
}
- (void)listFieldChanged:(UITextField*)tf{
    void (^act)(NSString*)=objc_getAssociatedObject(tf,"lcucFieldAct"); if(act)act(tf.text?:@"");
}
- (BOOL)textFieldShouldReturn:(UITextField*)tf{ [tf resignFirstResponder]; return YES; }
- (void)showFeedback:(NSString*)msg{
    [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    UILabel *lb=[UILabel new]; lb.text=[NSString stringWithFormat:@"  ✓ %@  ",msg?:LCUC_L(@"已执行")];
    lb.font=[UIFont systemFontOfSize:13 weight:UIFontWeightMedium]; lb.textColor=UIColor.whiteColor;
    lb.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:0.78]; lb.textAlignment=NSTextAlignmentCenter;
    lb.layer.cornerRadius=16; lb.layer.cornerCurve=kCACornerCurveContinuous; lb.clipsToBounds=YES;
    lb.translatesAutoresizingMaskIntoConstraints=NO; lb.alpha=0;
    [self.view addSubview:lb];
    [NSLayoutConstraint activateConstraints:@[
        [lb.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [lb.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-18],
        [lb.heightAnchor constraintEqualToConstant:32]]];
    [UIView animateWithDuration:0.18 animations:^{lb.alpha=1;} completion:^(BOOL f){
        [UIView animateWithDuration:0.25 delay:1.1 options:0 animations:^{lb.alpha=0;}
            completion:^(BOOL f2){[lb removeFromSuperview];}];}];
}
- (void)tableView:(UITableView*)t didSelectRowAtIndexPath:(NSIndexPath*)ip{
    [t deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *r=self.sections[ip.section][@"rows"][ip.row];
    if([r[@"dim"] boolValue])return;
    void (^act)(void)=r[@"action"];
    if(!act)return;
    act();
    if(![r[@"chevron"] boolValue])[self showFeedback:r[@"feedback"]];
    if(self.rebuild)dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.35*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[self refresh];});
}
@end

// 隐藏功能开关：连点版本号5次调试窗开启后持久化保持（手动关闭才关），诊断与关于出现本地备份。不公开说明。
static NSArray *LCUCBackupRoots(void){ // @[名称, 路径]
    NSMutableArray *roots=[NSMutableArray array];
    NSString *docs=LCUCDocuments();
    NSString *home=docs.stringByDeletingLastPathComponent;
    if(docs.length)[roots addObject:@[@"Documents",docs]];
    if(home.length){
        [roots addObject:@[@"Library",[home stringByAppendingPathComponent:@"Library"]]];
        [roots addObject:@[@"tmp",[home stringByAppendingPathComponent:@"tmp"]]];
    }
    for(NSString *gid in @[@"group.com.SideStore.SideStore",@"group.com.kdt.livecontainer"]){
        NSURL *u=[NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:gid];
        NSString *g=u.path;
        if(g.length&&[NSFileManager.defaultManager fileExistsAtPath:g])
            [roots addObject:@[LCUCBackupGroupRootName(gid),g]];
    }
    NSString *group=[NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)]?NSUserDefaults.lcAppGroupPath:nil;
    if(group.length&&[NSFileManager.defaultManager fileExistsAtPath:group])
        [roots addObject:@[@"AppGroup-Shared",group]];
    // 根目录去重（总量真实性）：lcAppGroupPath 可能与某 AppGroup 容器是同一
    // 目录的别名（/var 与 /private/var、符号链接），只按字符串去重会整份
    // 重复计数+重复备份。按规范路径与 dev:ino 双重判重，后来根落在已有
    // 根子树内也丢弃。
    NSMutableArray *dedup=[NSMutableArray array];
    NSMutableSet *seenCanon=[NSMutableSet set],*seenInode=[NSMutableSet set];
    for(NSArray *root in roots){
        NSString *canon=LCUCBackupCanonLoose(root[1]);
        struct stat st; NSString *ino=nil;
        if(stat(((NSString*)root[1]).fileSystemRepresentation,&st)==0)
            ino=[NSString stringWithFormat:@"%llu:%llu",
                (unsigned long long)st.st_dev,(unsigned long long)st.st_ino];
        BOOL dup=[seenCanon containsObject:canon]||(ino&&[seenInode containsObject:ino]);
        if(!dup)for(NSString *kept in seenCanon)
            if([canon hasPrefix:[kept stringByAppendingString:@"/"]]){dup=YES;break;}
        if(dup){ LCUC_LOG(@"backup root %@ duplicate of kept root, skipped (%@)",root[0],canon); continue; }
        [seenCanon addObject:canon]; if(ino)[seenInode addObject:ino];
        [dedup addObject:root];
    }
    return dedup;
}
// 是否二合一（带 SideStore）：内置 SideStore 类或 SideStore AppGroup 容器存在。
// 单 LiveContainer 时备份照常（备 LC 全部数据），名称自适应为 LiveContainer 备份。
static BOOL LCUCBackupHasSideStore(void){
    if(NSClassFromString(@"SideStoreSupport.RefreshHandler"))return YES;
    for(NSArray *root in LCUCBackupRoots())
        if([root[0] isEqual:@"AppGroup-SideStore"])return YES;
    return NO;
}
static NSString *LCUCBackupTitle(void){return LCUC_L(LCUCBackupTitleKey(LCUCBackupHasSideStore()));}
// 宿主是否内嵌 SideStore（二合一）：类已加载或主包内有 SideStore.app/支持框架。
// 单机版即使残留 SideStore AppGroup 容器也不算内嵌，不显示本体排除项。
static BOOL LCUCEmbeddedSideStore(void){
    if(NSClassFromString(@"SideStoreSupport.RefreshHandler"))return YES;
    NSString *bundle=NSBundle.mainBundle.bundlePath;
    if(!bundle.length)return NO;
    NSFileManager *fm=NSFileManager.defaultManager;
    for(NSString *rel in @[@"SideStore.app",@"Frameworks/SideStoreSupport.framework",
                            @"PlugIns/SideStore.appex"])
        if([fm fileExistsAtPath:[bundle stringByAppendingPathComponent:rel]])return YES;
    return NO;
}

// ---- 备份排除项：缓存/tmp/SideStore 三开关（默认全开=不全量）+ 按 App 勾选 ----
// App 映射：本体 Documents/Applications 或 AppGroup LiveContainer[/Shared]/Applications；
// 数据容器 Documents/Data/Application/<UUID> 或 AppGroup 对应 Data 目录，
// 靠 LCContainerInfo.plist 的 appIdentifier 与 LCAppInfo 的 LCDataUUID/containers 对应。
// 映射不确定只排除本体，UI 标注，不误排别的 App 数据。钥匙串/设置/账户不在选项内。
// 三开关未设置过默认开；用户显式关过（存了 @NO）才关。
static BOOL LCUCExcludeDefaultOn(NSString *key){
    id v=[UD() objectForKey:key]; return v?[v boolValue]:YES;
}
static BOOL LCUCExcludeCacheOn(void){return LCUCExcludeDefaultOn(@"LCUC.backupExcludeCache");}
static BOOL LCUCExcludeTmpOn(void){return LCUCExcludeDefaultOn(@"LCUC.backupExcludeTmp");}
static BOOL LCUCExcludeSideStoreOn(void){return LCUCExcludeDefaultOn(@"LCUC.backupExcludeSideStore");}
static NSArray *LCUCExcludedBundleIds(void){
    id v=[UD() objectForKey:@"LCUC.backupExcludeApps"];
    return [v isKindOfClass:NSArray.class]?v:@[];
}
// 扫描现存 App + 数据容器，一次出 entries 与孤儿残留清单（判定见
// LCUCBackupIsOrphanDataContainer：不确定一律保留，宁可多备不可误删）。
static NSDictionary *LCUCBackupScanApps(void){
    NSFileManager *fm=NSFileManager.defaultManager;
    NSArray *roots=LCUCBackupRoots();
    NSMutableArray *containers=[NSMutableArray array];
    NSMutableSet *installedIds=[NSMutableSet set],*referencedUUIDs=[NSMutableSet set];
    BOOL scanReliable=YES;
    // 先扫数据容器：appIdentifier/UUID -> prefix+path
    NSMutableDictionary *dataByBid=[NSMutableDictionary dictionary];
    NSMutableDictionary *dataByUUID=[NSMutableDictionary dictionary];
    for(NSArray *root in roots){
        NSArray *dataDirs=nil;
        if([root[0] isEqual:@"Documents"])dataDirs=@[@"Data/Application"];
        else if([root[0] hasPrefix:@"AppGroup"])
            dataDirs=@[@"LiveContainer/Data/Application",@"LiveContainer/Shared/Data",@"Shared/Data"];
        for(NSString *dd in dataDirs){
            NSString *dir=[root[1] stringByAppendingPathComponent:dd];
            for(NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil]?:@[]){
                NSString *path=[dir stringByAppendingPathComponent:name];
                BOOL isDir=NO; if(![fm fileExistsAtPath:path isDirectory:&isDir]||!isDir)continue;
                NSDictionary *ci=[NSDictionary dictionaryWithContentsOfFile:
                    [path stringByAppendingPathComponent:@"LCContainerInfo.plist"]];
                NSString *aid0=SafeString(ci[@"appIdentifier"]);
                NSDictionary *item=@{@"prefix":[NSString stringWithFormat:@"%@/%@/%@",root[0],dd,name],
                                     @"path":path,@"uuid":name,
                                     @"appIdentifier":aid0?:@"",
                                     @"shared":@([dd containsString:@"Shared"])};
                dataByUUID[name]=item;
                [containers addObject:item];
                NSString *aid=aid0;
                if(aid.length){
                    if(!dataByBid[aid])dataByBid[aid]=[NSMutableArray array];
                    [dataByBid[aid] addObject:item];
                }
            }
        }
    }
    NSMutableDictionary *byBid=[NSMutableDictionary dictionary];
    NSMutableArray *order=[NSMutableArray array];
    for(NSArray *root in roots){
        NSArray *appDirs=nil;
        if([root[0] isEqual:@"Documents"])appDirs=@[@"Applications"];
        else if([root[0] hasPrefix:@"AppGroup"])
            appDirs=@[@"LiveContainer/Applications",@"LiveContainer/Shared/Applications",@"Shared/Applications"];
        for(NSString *ad in appDirs){
            NSString *dir=[root[1] stringByAppendingPathComponent:ad];
            NSArray *appNames=[fm contentsOfDirectoryAtPath:dir error:nil];
            if(!appNames&&[fm fileExistsAtPath:dir])scanReliable=NO; // 读不出≠没有，不确证不排
            for(NSString *name in appNames?:@[]){
                if(![name hasSuffix:@".app"])continue;
                NSString *appPath=[dir stringByAppendingPathComponent:name];
                NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:
                    [appPath stringByAppendingPathComponent:@"Info.plist"]];
                NSDictionary *lcInfo=[NSDictionary dictionaryWithContentsOfFile:
                    [appPath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
                NSString *bid=SafeString(lcInfo[@"LCOrignalBundleIdentifier"])
                    ?:SafeString(info[@"LCOrignalBundleIdentifier"])?:SafeString(info[@"CFBundleIdentifier"]);
                if(!bid.length){ scanReliable=NO; continue; } // 有 .app 读不出标识：整轮不排残留
                NSString *cfBid=SafeString(info[@"CFBundleIdentifier"]);
                [installedIds addObject:bid]; if(cfBid.length)[installedIds addObject:cfBid];
                NSMutableDictionary *entry=byBid[bid];
                if(!entry){
                    entry=[@{@"bundleId":bid,
                        @"name":SafeString(info[@"CFBundleDisplayName"])?:SafeString(info[@"CFBundleName"])
                            ?:[name stringByDeletingPathExtension],
                        @"prefixes":[NSMutableArray array],@"paths":[NSMutableArray array],
                        @"appPath":appPath,
                        @"dataConfirmed":@NO} mutableCopy];
                    byBid[bid]=entry; [order addObject:entry];
                }
                NSString *prefix=[NSString stringWithFormat:@"%@/%@/%@",root[0],ad,name];
                if(![entry[@"prefixes"] containsObject:prefix]){
                    [entry[@"prefixes"] addObject:prefix]; [entry[@"paths"] addObject:appPath];
                }
                NSMutableArray *dataItems=[NSMutableArray array];
                for(NSString *k in @[bid,cfBid?:@""])if(dataByBid[k])[dataItems addObjectsFromArray:dataByBid[k]];
                NSMutableSet *uuids=[NSMutableSet set];
                if(SafeString(lcInfo[@"LCDataUUID"]))[uuids addObject:lcInfo[@"LCDataUUID"]];
                for(id c in [lcInfo[@"containers"] isKindOfClass:NSArray.class]?lcInfo[@"containers"]:@[]){
                    if([c isKindOfClass:NSString.class])[uuids addObject:c];
                    else if([c isKindOfClass:NSDictionary.class]){
                        if(SafeString(c[@"folderName"]))[uuids addObject:c[@"folderName"]];
                        if(SafeString(c[@"uuid"]))[uuids addObject:c[@"uuid"]];
                    }
                }
                [referencedUUIDs unionSet:uuids];
                for(NSString *u in uuids)if(dataByUUID[u])[dataItems addObject:dataByUUID[u]];
                for(NSDictionary *item in dataItems){
                    if(![entry[@"prefixes"] containsObject:item[@"prefix"]]){
                        [entry[@"prefixes"] addObject:item[@"prefix"]];
                        [entry[@"paths"] addObject:item[@"path"]];
                    }
                    entry[@"dataConfirmed"]=@YES;
                }
            }
        }
    }
    [order sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        return [a[@"name"] localizedCompare:b[@"name"]]; }];
    if(!installedIds.count)scanReliable=NO; // 一个现存 App 都没扫到：布局/扫描异常，不排
    NSMutableArray *orphans=[NSMutableArray array];
    for(NSDictionary *c in containers)
        if(LCUCBackupIsOrphanDataContainer(c[@"appIdentifier"],c[@"uuid"],
                installedIds,referencedUUIDs,scanReliable,[c[@"shared"] boolValue]))
            [orphans addObject:@{@"bundleId":c[@"appIdentifier"],@"prefix":c[@"prefix"]}];
    return @{@"entries":order,@"orphans":orphans,@"scanReliable":@(scanReliable)};
}
static NSArray *LCUCBackupAppEntries(void){ return LCUCBackupScanApps()[@"entries"]; }
// 当前排除设置解析成核心口径（备份/预扫描共用）；无排除返回 nil
static NSDictionary *LCUCBackupCurrentExclusions(void){
    NSArray *bids=LCUCExcludedBundleIds();
    // 恒返回非空：核心凭 excl 非空排除插件本体旧签名 dylib 不入包
    NSMutableArray *prefixes=[NSMutableArray array],*apps=[NSMutableArray array];
    NSDictionary *scan=LCUCBackupScanApps();
    // 已删除 App 残留数据容器：并入现有排除判定恒生效（不新增开关）；
    // 只排确证孤儿，恢复镜像凭 prefixes 保护现有数据不删。
    NSArray *orphans=scan[@"orphans"]?:@[];
    for(NSDictionary *o in orphans)
        if(![prefixes containsObject:o[@"prefix"]])[prefixes addObject:o[@"prefix"]];
    if(bids.count)for(NSDictionary *e in scan[@"entries"])
        if([bids containsObject:e[@"bundleId"]]){
            [prefixes addObjectsFromArray:e[@"prefixes"]];
            [apps addObject:@{@"bundleId":e[@"bundleId"],@"name":e[@"name"],
                @"dataConfirmed":e[@"dataConfirmed"]}];
        }
    return @{@"cache":@(LCUCExcludeCacheOn()),@"tmp":@(LCUCExcludeTmpOn()),
             @"sidestore":@(LCUCEmbeddedSideStore()&&LCUCExcludeSideStoreOn()),
             @"prefixes":prefixes,@"apps":apps,@"orphans":orphans};
}
static NSString *LCUCExclusionSummary(NSDictionary *manifest){
    NSDictionary *ex=[manifest[@"exclusions"] isKindOfClass:NSDictionary.class]
        ?manifest[@"exclusions"]:nil;
    if(!ex)return nil;
    NSMutableArray *parts=[NSMutableArray array];
    if([ex[@"cache"] boolValue])[parts addObject:LCUC_L(@"缓存")];
    if([ex[@"tmp"] boolValue])[parts addObject:LCUC_L(@"临时文件")];
    if([ex[@"sidestore"] boolValue])[parts addObject:@"SideStore"];
    for(NSDictionary *a in [ex[@"apps"] isKindOfClass:NSArray.class]?ex[@"apps"]:@[])
        [parts addObject:a[@"name"]?:a[@"bundleId"]?:@"App"];
    NSUInteger orphanCount=[ex[@"orphans"] isKindOfClass:NSArray.class]?[ex[@"orphans"] count]:0;
    if(orphanCount)[parts addObject:[NSString stringWithFormat:
        LCUC_L(@"已删除 App 残留数据 %lu 项"),(unsigned long)orphanCount]];
    if(!parts.count)return nil;
    return [NSString stringWithFormat:LCUC_L(@"\n该备份排除了：%@（恢复时这些内容保留现状，不会被删）。"),
        [parts componentsJoinedByString:@"、"]];
}
// ---- 侧载信息单独备份：SideStore 账户/签名证书/Anisette 配置单文件 ----
// 保留项反选：勾选=备份写入且恢复导入，取消勾选=不写不导、保留现状。默认全选。
// 保留项模式（自定义页开关，默认关）：开启后所有排除项失效，仅备份保留项三项。
// 单 LC 无 SideStore 时无保留项，恒关。
static BOOL LCUCBackupHasSideStore(void);
static BOOL LCUCKeepModeOn(void){
    return LCUCBackupHasSideStore()&&[UD() boolForKey:@"LCUC.backupKeepOnly"];
}
static BOOL LCUCSideloadKeep(NSString *cat){
    id v=[UD() objectForKey:[@"LCUC.sideloadKeep." stringByAppendingString:cat]];
    return v?[v boolValue]:YES;
}
static void LCUCSideloadSetKeep(NSString *cat,BOOL on){
    [UD() setBool:on forKey:[@"LCUC.sideloadKeep." stringByAppendingString:cat]];
    [UD() synchronize];
}
static NSDictionary *LCUCSideloadKeepDict(void){
    return @{LCUCSideloadCatAccount:@(LCUCSideloadKeep(LCUCSideloadCatAccount)),
             LCUCSideloadCatCert:@(LCUCSideloadKeep(LCUCSideloadCatCert)),
             LCUCSideloadCatAnisette:@(LCUCSideloadKeep(LCUCSideloadCatAnisette))};
}
// Anisette 配置收集：备份根偏好 plist + defaults/suite 扫描 anisette 键。
// 找不到专用配置时就只有这些相关键（如实计数，UI 说明注明口径）。
static NSArray *LCUCSideloadCollectAllPrefs(void){
    NSMutableArray *out=[LCUCSideloadCollectPrefs(LCUCBackupRoots()) mutableCopy];
    NSMutableSet *seen=[NSMutableSet set];
    for(NSDictionary *e in out)
        [seen addObject:[NSString stringWithFormat:@"%@|%@",e[@"key"],e[@"value"]]];
    NSMutableArray *defsList=[NSMutableArray arrayWithObjects:UD(),
        NSUserDefaults.standardUserDefaults,nil];
    NSMutableArray *sources=[NSMutableArray arrayWithObjects:@"defaults",@"defaults",nil];
    for(NSString *suite in @[@"group.com.SideStore.SideStore",@"com.SideStore.SideStore"]){
        NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
        if(d){ [defsList addObject:d];
               [sources addObject:[@"suite:" stringByAppendingString:suite]]; }
    }
    for(NSUInteger i=0;i<defsList.count;i++){
        NSDictionary *vals=[defsList[i] dictionaryRepresentation];
        for(NSString *key in vals){
            if(!LCUCSideloadIsAnisettePrefKey(key,nil))continue;
            id safe=LCUCSideloadJSONSafeValue(vals[key]); if(!safe)continue;
            NSString *dedupe=[NSString stringWithFormat:@"%@|%@",key,safe];
            if([seen containsObject:dedupe])continue;
            [seen addObject:dedupe];
            [out addObject:@{@"source":sources[i],@"key":key,@"value":safe}];
        }
    }
    return out;
}
// 导出当前侧载信息写单文件到 folder。返回 @{path,counts,prefs,failed}；
// 无可备份内容返回 @{empty:@YES} 不生成文件；写失败返回 nil。
static NSDictionary *LCUCSideloadWriteToFolder(NSString *folder,NSString *prefix,
                                               NSDictionary *keep){
    NSDictionary *dump=LCUCKeychainExport();
    NSArray *items=LCUCSideloadFilterItems(dump[@"items"],keep);
    NSArray *prefs=[keep[LCUCSideloadCatAnisette] boolValue]
        ?LCUCSideloadCollectAllPrefs():@[];
    NSDictionary *counts=LCUCSideloadCounts(items);
    // 勾了哪类哪类就必须抓到：账户/证书任一为 0=抓取不全，绝不生成残包冒充成功
    if((!items.count&&!prefs.count)
       ||([keep[LCUCSideloadCatAccount] boolValue]&&![counts[LCUCSideloadCatAccount] unsignedIntegerValue])
       ||([keep[LCUCSideloadCatCert] boolValue]&&![counts[LCUCSideloadCatCert] unsignedIntegerValue]))
        return @{@"empty":@YES,@"counts":counts,
        @"failed":dump[@"failed"]?:@0,@"diag":dump[@"diag"]?:@{}};
    NSDictionary *payload=@{
        @"format":@"lcuc-sideload-1",
        @"created":@(NSDate.date.timeIntervalSince1970),
        @"version":LCUC_VERSION,
        @"warning":@"Contains Apple ID password and certificate private keys. "
                    "Keep safe, never share. / 含 Apple ID 密码与证书私钥，务必保管好，不要外传。",
        @"keep":keep,
        @"counts":@{LCUCSideloadCatAccount:counts[LCUCSideloadCatAccount],
                    LCUCSideloadCatCert:counts[LCUCSideloadCatCert],
                    LCUCSideloadCatAnisette:counts[LCUCSideloadCatAnisette],
                    @"prefs":@(prefs.count)},
        @"keychain":@{@"format":dump[@"format"]?:@"lcuc-keychain-1",
                      @"team":dump[@"team"]?:@"",@"items":items,
                      @"failed":dump[@"failed"]?:@0},
        @"anisettePrefs":prefs};
    NSData *data=[NSJSONSerialization dataWithJSONObject:payload
        options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];
    if(!data)return nil;
    NSDateFormatter *df=[NSDateFormatter new];
    df.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat=@"yyyyMMdd-HHmmss";
    NSString *base=[NSString stringWithFormat:@"%@-%@",prefix,
        [df stringFromDate:NSDate.date]];
    for(int n=1;n<=99;n++){
        NSString *name=n==1?[base stringByAppendingString:@".json"]
            :[NSString stringWithFormat:@"%@-%d.json",base,n];
        NSString *path=[folder stringByAppendingPathComponent:name];
        if(LCUCSideloadWritePrivateFile(path,data))
            return @{@"path":path,@"counts":counts,@"prefs":@(prefs.count),
                     @"failed":dump[@"failed"]?:@0,@"diag":dump[@"diag"]?:@{}};
        if(![NSFileManager.defaultManager fileExistsAtPath:path])return nil; // 非撞名失败
    }
    return nil;
}

// ---- WebDAV 配置：地址/用户名/文件夹存偏好，密码存钥匙串不落明文 ----
static NSString *LCUCWebDAVPassword(BOOL write,NSString *value){
    NSDictionary *q=@{(id)kSecClass:(id)kSecClassGenericPassword,
        (id)kSecAttrService:@"com.githubdulong.LCUpdateChecker.webdav",
        (id)kSecAttrAccount:@"webdav"};
    if(write){
        SecItemDelete((CFDictionaryRef)q);
        if(!value.length)return nil;
        NSMutableDictionary *add=[q mutableCopy];
        add[(id)kSecValueData]=[value dataUsingEncoding:NSUTF8StringEncoding];
        add[(id)kSecAttrAccessible]=(id)kSecAttrAccessibleAfterFirstUnlock;
        SecItemAdd((CFDictionaryRef)add,NULL);
        return value;
    }
    NSMutableDictionary *get=[q mutableCopy];
    get[(id)kSecReturnData]=@YES; get[(id)kSecMatchLimit]=(id)kSecMatchLimitOne;
    CFTypeRef out=NULL;
    if(SecItemCopyMatching((CFDictionaryRef)get,&out)!=errSecSuccess||!out)return nil;
    NSString *s=[[NSString alloc] initWithData:(__bridge_transfer NSData*)out
        encoding:NSUTF8StringEncoding];
    return s;
}
static NSDictionary *LCUCWebDAVConfig(void){
    return @{@"url":[UD() stringForKey:@"LCUC.webdavURL"]?:@"",
             @"username":[UD() stringForKey:@"LCUC.webdavUser"]?:@"",
             @"password":LCUCWebDAVPassword(NO,nil)?:@"",
             @"folder":[UD() stringForKey:@"LCUC.webdavFolder"]?:@"LCUpdateChecker"};
}
static BOOL LCUCWebDAVConfigured(void){
    return [[UD() stringForKey:@"LCUC.webdavURL"] length]>0;
}

// 恢复后把偏好文件同步进 cfprefsd：只换 plist 文件的话，cfprefsd 内存里
// 缓存的旧值（重装后的默认设置）可能在退出/重开时写回覆盖恢复结果。
// 只同步宿主 Library 与 AppGroup 的偏好（guest 偏好在其数据容器里，
// guest 没运行时文件即真相）；逐键 setObject 只覆盖不删键，避免误删系统键。
static NSUInteger LCUCBackupSyncPrefs(NSArray *restoredRoots){ // @[根名, 当前路径]
    NSUInteger synced=0;
    for(NSArray *root in restoredRoots){
        if([root[0] isEqual:@"tmp"])continue;
        NSString *prefDir=[root[1] stringByAppendingPathComponent:@"Library/Preferences"];
        for(NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:prefDir error:nil]?:@[]){
            if(![f hasSuffix:@".plist"])continue;
            NSString *suite=[f stringByDeletingPathExtension];
            NSDictionary *vals=[NSDictionary dictionaryWithContentsOfFile:
                [prefDir stringByAppendingPathComponent:f]];
            if(![vals isKindOfClass:NSDictionary.class]||!vals.count)continue;
            NSUserDefaults *defs=[suite isEqual:NSBundle.mainBundle.bundleIdentifier]
                ? NSUserDefaults.standardUserDefaults
                : [[NSUserDefaults alloc] initWithSuiteName:suite];
            if(!defs)continue;
            for(NSString *k in vals){
                @try{ [defs setObject:vals[k] forKey:k]; }@catch(NSException *e){}
            }
            [defs synchronize]; synced++;
        }
    }
    return synced;
}

// ---------- 设置页 ----------
@interface LCUCSettingsVC : UITableViewController <UITextFieldDelegate,UIDocumentPickerDelegate>
@property NSInteger backupMode; // 1备份选目录 2恢复选备份 3校验(本体/侧载自动识别) 4账户备份选目录 5账户恢复选文件
@property NSString *notifStatus;
@property void (^backupFinishHook)(BOOL ok,NSString *dest,NSString *msg,id prog); // WebDAV 上传接力
@property NSString *pendingTempCleanup; // WebDAV 下载临时包，校验/恢复后清理
@property id webdavClient; // 强引用防回调前释放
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
@property NSInteger versionTapCount; // 仅测试：连点版本号计数
@property NSTimeInterval lastVersionTapAt;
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
    NSMutableArray *diagM=[NSMutableArray arrayWithArray:gSafeMode?@[@22,@24,@100,@101,@102,@103]:@[@22,@100,@101,@102,@103]];
    if(LCUCHiddenOn())[diagM insertObject:@31 atIndex:1];
    NSArray *diag=diagM;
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
    return s==1?(gUpdates.count?(NSInteger)gUpdates.count+1:1):(NSInteger)[self.sectionItems[s] count];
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
    [[c.contentView viewWithTag:79] setHidden:YES];
    if(item>=0&&item<100){
        static NSArray *titles; static NSInteger titlesLang=-1; if(!titles||titlesLang!=LCUCLanguage()){titlesLang=LCUCLanguage();titles=@[LCUC_L(@"启用更新检测"),LCUC_L(@"触发方式"),LCUC_L(@"触发指数"),LCUC_L(@"检测间隔"),LCUC_L(@"检测范围"),LCUC_L(@"本地检测（IPA/本地源）"),@"GitHub Token",LCUC_L(@"验证 Token / 额度"),LCUC_L(@"源管理"),LCUC_L(@"GitHub 绑定"),LCUC_L(@"忽略列表"),LCUC_L(@"红点样式"),LCUC_L(@"更新通知"),LCUC_L(@"测试通知"),LCUC_L(@"诊断信息"),LCUC_L(@"立即检测"),LCUC_L(@"宠物形象"),LCUC_L(@"自定义形象地址"),LCUC_L(@"桌面宠物大小"),LCUC_L(@"靠边后透明度"),LCUC_L(@"靠边隐藏延迟"),LCUC_L(@"探头间隔"),LCUC_L(@"检查本体更新"),LCUC_L(@"内置大源聚合"),LCUC_L(@"退出安全模式"),@"",@"",@"",LCUC_L(@"语言"),LCUC_L(@"显示模式"),LCUC_L(@"恢复默认设置"),LCUCBackupTitle()];}
        c.textLabel.attributedText=nil;
        c.textLabel.text=item<(NSInteger)titles.count?titles[item]:@"";
        if(item==31&&c.textLabel.text.length){ // 隐藏开启后外层备份入口彩色渐变，与调试页一致
            c.textLabel.attributedText=LCUCGradientText(c.textLabel.text);
        }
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
        if(item==8)c.detailTextLabel.text=[NSString stringWithFormat:LCUC_L(@"额外%lu 停用%lu"),(unsigned long)[SafeArray(LCUCDetectValue(kExtraSources)) count],(unsigned long)[SafeArray(LCUCDetectValue(kDisabledSources)) count]];
        if(item==9){NSDictionary *b=SafeDict(LCUCDetectValue(kBindings));NSDictionary *cd=SafeDict(LCUCDetectValue(kCandidates));
            NSArray *bids=LCUCInstalledBids();
            c.detailTextLabel.text=[NSString stringWithFormat:LCUC_L(@"GitHub 匹配%lu 待确定%ld"),
                (unsigned long)LCUCBindingBoundKeys(bids,cd,b,LCUCChannelPrefs(),LCUCSourceCoveredBids()).count,
                (long)LCUCPendingCount(bids,cd,b,LCUCChannelPrefs(),LCUCSourceCoveredBids())];}
        if(item==10){NSUInteger n=LCUCUnifiedIgnoreEntriesNow().count;c.detailTextLabel.text=n==1?LCUC_L(@"1 个"):[NSString stringWithFormat:LCUC_L(@"%lu 个"),(unsigned long)n];}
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
        static NSSet *disc; if(!disc)disc=[NSSet setWithArray:@[@1,@2,@3,@6,@7,@8,@9,@10,@13,@14,@16,@22,@30,@31]]; if([disc containsObject:@(item)])
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
        if(item==15)c.textLabel.font=LCUCFontRowTitleMedium();
        if(item==30)c.textLabel.textColor=UIColor.systemRedColor; // 单独红卡红字，不带图标
    }else if(ip.section==1){
        if(!gUpdates.count){c.textLabel.text=LCUC_L(@"暂无更新");c.textLabel.textColor=LCUCColorRowDetail();
            c.textLabel.textAlignment=NSTextAlignmentCenter;c.selectionStyle=UITableViewCellSelectionStyleNone;}
        else if(ip.row==0){ // 一键更新：顺序下载全部再依次安装（无更新时整区只有暂无更新）
            c.textLabel.text=[NSString stringWithFormat:LCUC_L(@"一键更新（%lu 个）"),(unsigned long)gUpdates.count];
            c.textLabel.textColor=self.view.tintColor;
            c.textLabel.font=LCUCFontRowTitleMedium();
            c.detailTextLabel.text=LCUC_L(@"顺序下载，依次安装");
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;}
        else if(ip.row-1<(NSInteger)SortedUpdates().count){LCUCUpdate *up=SortedUpdates()[ip.row-1];
            c.textLabel.text=up.appName;
            c.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
            c.detailTextLabel.text=[NSString stringWithFormat:@"%@ → %@",up.localVersion,LCUCShortVersionForDisplay(up.latestVersion)];}
    }else if(item>=100){
        c.textLabel.font=LCUCFontRowDetail();c.textLabel.textColor=LCUCColorRowDetail();
        c.selectionStyle=UITableViewCellSelectionStyleNone;
        static NSDateFormatter *df; static dispatch_once_t dfOnce; dispatch_once(&dfOnce,^{df=[NSDateFormatter new];df.dateFormat=@"MM-dd HH:mm";});
        NSTimeInterval lastFull=LCUCDetectDouble(kLastCheck);
        NSTimeInterval lastBGDone=LCUCDetectDouble(@"LCUC.lastBGCheck");
        NSTimeInterval lastAny=MAX(lastFull,lastBGDone);
        // 下次口径与自动门一致：完成/auto开始/任意开始/BG完成取最新
        NSTimeInterval gateBase=MAX(MAX(MAX(lastFull,LCUCDetectDouble(kLastAutoCheck)),
            LCUCDetectDouble(kLastAttempt)),lastBGDone);
        NSString *lastSource=lastBGDone>lastFull?@"后台":
            (SafeString([UD() objectForKey:kLastTrigger])?:SafeString([UD() objectForKey:kLastAutoTrigger]));
        if(item==100){
            NSString *sum=LastSummaryText();
            c.textLabel.text=sum?[NSString stringWithFormat:LCUC_L(@"上次结果：%@"),sum]:LCUC_L(@"上次结果：尚未检测");
        }else if(item==101){
            c.textLabel.text=lastAny>0?[NSString stringWithFormat:LCUC_L(@"上次检测：%@（%@）"),
                [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:lastAny]],
                LocalizedTriggerText(lastSource)]:
                LCUC_L(@"上次检测：尚无（间隔未到/未触发）");
        }else if(item==102){
            if(IntervalHours()<=0)c.textLabel.text=LCUC_L(@"下次自动检测：手动模式，不自动检");
            else if(gateBase<=0)c.textLabel.text=LCUC_L(@"下次自动检测：启动/回前台时");
            else{
                NSTimeInterval next=gateBase+IntervalHours()*3600;
                c.textLabel.text=next<=NSDate.date.timeIntervalSince1970
                    ?LCUC_L(@"下次自动检测：已到期，回前台即检")
                    :[NSString stringWithFormat:LCUC_L(@"下次自动检测：%@（间隔 %ld 小时）"),
                        [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:next]],(long)IntervalHours()];
            }
        }else{ c.textLabel.text=[NSString stringWithFormat:@"LCUpdateChecker %@",LCUC_VERSION];
            c.selectionStyle=UITableViewCellSelectionStyleDefault;
            // 右侧 © MuTu 单点跳仓库；左侧版本号行连点 5 次仍进调试，互不干扰
            UIButton *copyBtn=[c.contentView viewWithTag:79];
            if(!copyBtn){
                copyBtn=[UIButton buttonWithType:UIButtonTypeSystem]; copyBtn.tag=79;
                [copyBtn setTitle:@"© MuTu ↗" forState:UIControlStateNormal];
                copyBtn.titleLabel.font=LCUCFontRowDetail();
                [copyBtn setTitleColor:[UIColor colorWithDynamicProvider:^UIColor*(UITraitCollection *tc){
                    // 比版本号次要灰略深一档，深浅色都成立，不抢眼
                    return tc.userInterfaceStyle==UIUserInterfaceStyleDark
                        ?[UIColor colorWithWhite:0.78 alpha:1]
                        :[UIColor colorWithWhite:0.32 alpha:1];
                }] forState:UIControlStateNormal];
                [copyBtn addTarget:self action:@selector(openRepoPage)
                    forControlEvents:UIControlEventTouchUpInside];
                copyBtn.translatesAutoresizingMaskIntoConstraints=NO;
                [c.contentView addSubview:copyBtn];
                [NSLayoutConstraint activateConstraints:@[
                    [copyBtn.trailingAnchor constraintEqualToAnchor:c.contentView.trailingAnchor constant:-16],
                    [copyBtn.centerYAnchor constraintEqualToAnchor:c.contentView.centerYAnchor]]];
            }
            copyBtn.hidden=NO;
        } // 连点5次开调试窗（仅测试）
    }
    return c;
}
- (void)openRepoPage{
    [[UIApplication sharedApplication]
        openURL:[NSURL URLWithString:@"https://github.com/githubdulong/LCUpdateChecker"]
        options:@{} completionHandler:nil];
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
        LCUCBGAbort(@"reset defaults",NO);
        LCUCBGSubmitRequest(); // 默认 enabled/interval 重排 BG
        SyncAppBadge();
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
        [self refreshNotifStatus]; [self reload];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (NSArray*)debugSections{
    BOOL armed=LCUCTestForceBGArmed();
    NSDateFormatter *df=[NSDateFormatter new]; df.dateFormat=@"MM-dd HH:mm";
    NSTimeInterval lastBG=LCUCDetectDouble(@"LCUC.lastBGCheck");
    unsigned long long fullSize=0;
    for(NSString *n in @[@"full.log",@"full.1.log"]){
        NSDictionary *at=[NSFileManager.defaultManager attributesOfItemAtPath:
            [LCUCFullLogDir() stringByAppendingPathComponent:n] error:nil];
        fullSize+=[at[NSFileSize] unsignedLongLongValue]; }
    __weak typeof(self) ws=self;
    NSMutableArray *statusRows=[NSMutableArray arrayWithArray:@[
        @{@"icon":@"arrow.down.circle",@"color":UIColor.systemOrangeColor,@"title":LCUC_L(@"可更新 / 待确定"),
          @"detail":[NSString stringWithFormat:@"%lu / %ld",(unsigned long)gUpdates.count,(long)LCUCPendingCountNow()]},
        @{@"icon":@"square.grid.2x2",@"color":UIColor.systemIndigoColor,@"title":LCUC_L(@"已安装 / 源 / 绑定"),
          @"detail":[NSString stringWithFormat:@"%lu / %lu / %lu",
            (unsigned long)gInstalledCache.count,(unsigned long)AllSourceURLsImpl(NO).count,
            (unsigned long)SafeDict(LCUCDetectValue(kBindings)).count]},
        @{@"icon":@"moon",@"color":UIColor.systemGrayColor,@"title":LCUC_L(@"后台检测"),
          @"detail":LCUCBGSchedulerRegistered()
            ? (lastBG>0?[NSString stringWithFormat:@"%@ · %@",LCUC_L(@"已注册"),
                [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:lastBG]]]:LCUC_L(@"已注册"))
            : LCUC_L(@"未注册")},
    ]];
    if(gSafeMode)[statusRows addObject:
        @{@"icon":@"shield",@"color":UIColor.systemRedColor,@"title":LCUC_L(@"安全模式"),
          @"detail":LCUC_L(@"开")}];
    NSDictionary *status=@{@"title":LCUC_L(@"状态"),
        @"desc":[NSString stringWithFormat:@"v%@",LCUC_VERSION],@"rows":statusRows};
    NSDictionary *ops=@{@"title":LCUC_L(@"操作"),@"desc":@"",@"rows":@[
        @{@"icon":@"wrench.and.screwdriver",@"color":UIColor.systemOrangeColor,
          @"title":armed?LCUC_L(@"取消调试"):LCUC_L(@"下次刷新后强制后台检测"),
          @"detail":armed?LCUC_L(@"开"):LCUC_L(@"关"),
          @"feedback":armed?LCUC_L(@"已取消"):LCUC_L(@"调试已开启"),
          @"action":^{ BOOL now=!LCUCTestForceBGArmed(); LCUCTestForceBGSetArmed(now);
              LCUC_LOG(@"test force bg check debug=%d (debug window)",now); }},
        @{@"icon":@"magnifyingglass",@"color":UIColor.systemBlueColor,@"title":LCUC_L(@"立即全量检测"),
          @"feedback":LCUC_L(@"检测中…"),
          @"action":^{ LCUC_LOG(@"debug manual full check");
              CheckUpdates(YES,@"手动",^{ [ws reload]; }); }},
        @{@"icon":@"arrow.down.circle",@"color":UIColor.systemGreenColor,@"title":LCUC_L(@"检查本体更新"),
          @"feedback":LCUC_L(@"检查中…"),
          @"action":^{ LCUC_LOG(@"debug self update check"); CheckSelfUpdate(^{ [ws reload]; }); }},
        @{@"icon":@"bell.badge",@"color":UIColor.systemRedColor,@"title":LCUC_L(@"刷新红点/角标"),
          @"feedback":LCUC_L(@"已刷新"),
          @"action":^{ LCUC_LOG(@"debug refresh badges");
              RefreshAllBanners(); ScanForBadges(); SyncAppBadge(); }},
        @{@"icon":@"pawprint",@"color":UIColor.systemPinkColor,@"title":LCUC_L(@"重装宠物/手势"),
          @"feedback":LCUC_L(@"已重装"),
          @"action":^{ LCUC_LOG(@"debug reinstall pet/gesture");
              id mgr=[NSClassFromString(@"LCUCManager") performSelector:@selector(shared)];
              if([mgr respondsToSelector:@selector(installGesture)])
                  [mgr performSelector:@selector(installGesture)];
              if([mgr respondsToSelector:@selector(refreshFloatState)])
                  [mgr performSelector:@selector(refreshFloatState)]; }},
        @{@"icon":@"trash",@"color":UIColor.systemGrayColor,@"title":LCUC_L(@"清除缓存"),
          @"feedback":LCUC_L(@"已清除"),
          @"action":^{ LCUC_LOG(@"debug clear caches");
              LCUCClearCandidatesPreservingIgnored(); LCUCDetectRemove(kCachedUpdates);
              LCUCDetectRemove(kVersionMap); LCUCDetectRemove(kVersionMapPending);
              LCUCDetectRemove(kNotifiedVersions); LCUCDetectRemove(kSourceCovered);
              LCUCDetectRemove(kSourceCoveredBySource); LCUCDetectRemove(kLastCheck);
              gUpdates=[NSMutableDictionary dictionary];
              @synchronized(NSNumber.class){ gInstalledCache=nil; gInstalledCacheAt=nil; }
              SyncAppBadge(); RefreshAllBanners(); [ws reload]; }},
    ]};
    NSDictionary *logs=@{@"title":LCUC_L(@"日志与隐藏"),@"desc":@"",@"rows":@[
        @{@"icon":@"doc.text.magnifyingglass",@"color":UIColor.systemIndigoColor,@"title":LCUC_L(@"全量日志"),
          @"detail":[NSString stringWithFormat:@"%llu KB",fullSize/1024],
          @"chevron":@YES,@"action":^{ [ws showFullLogOptions]; }},
        @{@"icon":LCUCHiddenOn()?@"eye":@"eye.slash",@"color":UIColor.systemPurpleColor,
          @"title":LCUC_L(@"隐藏功能"),@"rainbow":@(LCUCHiddenOn()),
          @"detail":LCUCHiddenOn()?LCUC_L(@"开"):LCUC_L(@"关"),
          @"feedback":LCUCHiddenOn()?LCUC_L(@"隐藏功能已关"):LCUC_L(@"隐藏功能已开"),
          @"action":^{ LCUCHiddenSetOn(!LCUCHiddenOn());
              LCUC_LOG(@"debug hidden features=%d (persisted)",LCUCHiddenOn());
              [ws reload]; }},
    ]};
    return @[status,ops,logs];
}
- (void)showTestDebugWindow{
    LCUCListVC *vc=[LCUCListVC new]; vc.title=LCUC_L(@"调试");
    __weak typeof(self) ws=self;
    vc.rebuild=^{ return [ws debugSections]; };
    vc.sections=[self debugSections];
    [self.navigationController pushViewController:vc animated:YES];
}
// 全量日志：查看/复制/导出，各可选脱敏或不脱敏。生成放后台（快照扫描+读文件），完成回主线程。
- (void)withFullLogText:(BOOL)redacted done:(void(^)(NSString *))done{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        LCUCFullLogSync();
        NSString *t=LCUCFullLogExportText(redacted);
        dispatch_async(dispatch_get_main_queue(),^{ if(done)done(t); });
    });
}

- (NSArray*)backupSections{
    __weak typeof(self) ws=self;
    BOOL keepOnly=LCUCKeepModeOn();
    NSString *davDetail=LCUCWebDAVConfigured()
        ?([NSURL URLWithString:[UD() stringForKey:@"LCUC.webdavURL"]].host?:LCUC_L(@"已配置"))
        :LCUC_L(@"未配置");
    NSUInteger exclCount=(LCUCExcludeCacheOn()?1:0)+(LCUCExcludeTmpOn()?1:0)
        +((LCUCEmbeddedSideStore()&&LCUCExcludeSideStoreOn())?1:0)+LCUCExcludedBundleIds().count;
    NSMutableArray *rows=[NSMutableArray arrayWithObjects:
        @{@"pair":@YES,
          @"leftTitle":keepOnly?LCUC_L(@"侧载备份"):LCUC_L(@"立即备份"),
          @"rightTitle":keepOnly?LCUC_L(@"侧载恢复"):LCUC_L(@"恢复备份"),
          @"leftAction":^{ if(LCUCKeepModeOn())[ws sideloadPick:4];
              else{ ws.backupMode=1; [ws pickBackupFolder]; } },
          @"rightAction":^{ if(LCUCKeepModeOn())[ws sideloadPick:5];
              else{ ws.backupMode=2; [ws pickBackupFolder]; } }},
        @{@"icon":@"checkmark.shield",@"color":UIColor.systemPurpleColor,
          @"title":LCUC_L(@"校验备份"),@"detail":LCUC_L(@"只校验，不恢复"),@"chevron":@YES,
          @"action":^{ ws.backupMode=3; [ws pickBackupFolder]; }},nil];
    if(!keepOnly&&LCUCBackupLoadCheckpoint())
        [rows addObject:@{@"icon":@"arrow.clockwise",@"color":UIColor.systemGreenColor,
            @"title":LCUC_L(@"继续未完成备份"),@"detail":LCUC_L(@"断点续备，不从头来"),
            @"chevron":@YES,@"action":^{
                NSDictionary *cp=LCUCBackupLoadCheckpoint();
                if(cp)[ws runBackupTo:cp[@"folder"] scoped:nil scopedOn:NO
                         overwriteOld:cp[@"oldPaths"] resume:cp];
            }}];
    [rows addObject:@{@"icon":@"slider.horizontal.3",@"color":UIColor.systemOrangeColor,
          @"title":LCUC_L(@"自定义"),
          @"detail":keepOnly?LCUC_L(@"保留项已开启")
              :(exclCount?[NSString stringWithFormat:LCUC_L(@"已排除 %lu 项"),(unsigned long)exclCount]
                         :LCUC_L(@"未排除")),
          @"chevron":@YES,@"action":^{ [ws showBackupCustom]; }}];
    [rows addObject:@{@"icon":@"cloud",@"color":UIColor.systemBlueColor,
          @"title":@"WebDAV",@"detail":davDetail,@"chevron":@YES,
          @"action":^{ [ws showWebDAVOptionsForMode:LCUCKeepModeOn()?1:0]; }}];
    return @[
      @{@"title":LCUC_L(@"备份与恢复"),
        @"desc":keepOnly
            ?LCUC_L(@"保留项已开启：仅备份账户、证书与 Anisette 配置到单个文件，排除项失效。含 Apple ID 密码与证书私钥，勿外传。")
            :LCUC_L(@"含账户与证书私钥，勿外传；备份前关闭多任务里的 App。可切后台，系统暂停后会自动续备。"),
        @"rows":rows},
      @{@"title":@"SMB",@"desc":LCUC_L(@"在「文件」App 连接 SMB 服务器后，备份选位置时选它的文件夹即可。"),
        @"rows":@[]}];
}
- (void)showBackupOptions{
    __weak typeof(self) ws=self;
    LCUCListVC *vc=[LCUCListVC new]; vc.title=LCUCBackupTitle();
    vc.rebuild=^{ return [ws backupSections]; };
    vc.sections=[self backupSections];
    [self.navigationController pushViewController:vc animated:YES];
}
// 自定义页：上方保留项开关（默认关）+ 排除项（缓存/tmp + 按 App 勾选，大小异步算）
- (void)showBackupCustom{
    LCUCListVC *vc=[LCUCListVC new]; vc.title=LCUC_L(@"自定义");
    __block NSArray *entries=nil;
    __block NSMutableDictionary *sizes=[NSMutableDictionary dictionary];
    __block NSMutableDictionary *appIcons=[NSMutableDictionary dictionary];
    vc.rebuild=^NSArray*{
        BOOL keepOnly=LCUCKeepModeOn();
        NSMutableArray *rows=[NSMutableArray arrayWithObjects:
          @{@"icon":@"trash",@"color":UIColor.systemOrangeColor,@"title":LCUC_L(@"缓存"),
            @"detail":LCUC_L(@"Library/Caches 等可再生缓存"),@"switchOn":@(LCUCExcludeCacheOn()),@"dim":@(keepOnly),
            @"switchAction":^(BOOL on){ [UD() setBool:on forKey:@"LCUC.backupExcludeCache"];
                [UD() synchronize]; }},
          @{@"icon":@"clock",@"color":UIColor.systemGrayColor,@"title":LCUC_L(@"临时文件 tmp"),
            @"detail":LCUC_L(@"tmp 目录"),@"switchOn":@(LCUCExcludeTmpOn()),@"dim":@(keepOnly),
            @"switchAction":^(BOOL on){ [UD() setBool:on forKey:@"LCUC.backupExcludeTmp"];
                [UD() synchronize]; }},nil];
        if(LCUCEmbeddedSideStore())
            [rows addObject:@{@"icon":@"app.badge",@"color":UIColor.systemPurpleColor,@"title":@"SideStore",
              @"detail":LCUC_L(@"仅排除 SideStore 本体，账户与数据保留，避免旧签名"),
              @"switchOn":@(LCUCExcludeSideStoreOn()),@"dim":@(keepOnly),
              @"switchAction":^(BOOL on){ [UD() setBool:on forKey:@"LCUC.backupExcludeSideStore"];
                  [UD() synchronize]; }}];
        NSArray *excluded=LCUCExcludedBundleIds();
        NSMutableArray *appRows=[NSMutableArray array];
        if(!entries){
            [appRows addObject:@{@"title":LCUC_L(@"正在计算 App 大小…")}];
        }else for(NSDictionary *e in entries){
            NSString *bid=e[@"bundleId"];
            NSNumber *sz=sizes[bid];
            NSString *detail=sz?[[NSByteCountFormatter new] stringFromByteCount:sz.longLongValue]
                                :LCUC_L(@"计算中…");
            if(![e[@"dataConfirmed"] boolValue])
                detail=[detail stringByAppendingString:LCUC_L(@" · 数据容器未确认，仅排除本体")];
            NSMutableDictionary *row=[@{@"icon":@"app",@"color":UIColor.systemIndigoColor,
                @"title":e[@"name"],@"detail":detail,@"dim":@(keepOnly)} mutableCopy];
            if(appIcons[bid])row[@"image"]=appIcons[bid];
            [appRows addObject:row];
            [row addEntriesFromDictionary:@{
                @"checkOn":@([excluded containsObject:bid]),
                @"action":^{
                    NSMutableArray *cur=[LCUCExcludedBundleIds() mutableCopy];
                    if([cur containsObject:bid])[cur removeObject:bid];
                    else [cur addObject:bid];
                    [UD() setObject:cur forKey:@"LCUC.backupExcludeApps"];
                    [UD() synchronize];
                }}];
        }
        NSMutableArray *sections=[NSMutableArray array];
        if(LCUCBackupHasSideStore()){
            NSMutableArray *keepRows=[NSMutableArray arrayWithObject:
              @{@"icon":@"person.badge.key",@"color":UIColor.systemTealColor,
                @"title":LCUC_L(@"保留项"),@"detail":keepOnly?LCUC_L(@"开"):LCUC_L(@"关"),
                @"switchOn":@(keepOnly),
                @"switchAction":^(BOOL on){ [UD() setBool:on forKey:@"LCUC.backupKeepOnly"];
                    [UD() synchronize]; }}];
            if(keepOnly){
                NSArray *cats=@[
                  @[LCUCSideloadCatAccount,@"person.crop.circle",UIColor.systemBlueColor,
                    LCUC_L(@"SideStore 账户"),LCUC_L(@"Apple ID 邮箱与密码等")],
                  @[LCUCSideloadCatCert,@"rosette",UIColor.systemOrangeColor,
                    LCUC_L(@"签名证书"),LCUC_L(@"签名证书与私钥、导入证书")],
                  @[LCUCSideloadCatAnisette,@"server.rack",UIColor.systemIndigoColor,
                    LCUC_L(@"Anisette 服务器"),LCUC_L(@"服务器地址与 adiPb 等配置")]];
                for(NSArray *c in cats){
                    NSString *cat=c[0];
                    [keepRows addObject:@{@"icon":c[1],@"color":c[2],@"title":c[3],
                        @"detail":c[4],@"checkOn":@(LCUCSideloadKeep(cat)),
                        @"action":^{ LCUCSideloadSetKeep(cat,!LCUCSideloadKeep(cat)); }}];
                }
            }
            [sections addObject:@{@"title":LCUC_L(@"保留项"),
                @"desc":LCUC_L(@"默认关闭。开启后所有排除项失效，仅备份勾选的保留项到单个文件（不含 App 与数据），恢复与 WebDAV 备份/恢复也只处理这份账户备份，校验本体包与侧载包都能选。文件含 Apple ID 密码与证书私钥，务必保管好，不要外传。"),
                @"rows":keepRows}];
        }
        [sections addObject:@{@"title":LCUC_L(@"排除项"),
            @"desc":keepOnly?LCUC_L(@"保留项已开启，排除项已失效。")
                :(LCUCEmbeddedSideStore()
                    ?LCUC_L(@"默认排除缓存、临时文件与 SideStore 本体。被排除内容恢复时保留现状，不会被删。钥匙串、账户与设置永不排除。")
                    :LCUC_L(@"默认排除缓存与临时文件。被排除内容恢复时保留现状，不会被删。钥匙串、账户与设置永不排除。")),
            @"rows":rows}];
        [sections addObject:@{@"title":LCUC_L(@"按 App 排除（本体+数据）"),@"desc":@"",@"rows":appRows}];
        return sections;
    };
    vc.sections=vc.rebuild();
    [self.navigationController pushViewController:vc animated:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSArray *found=LCUCBackupAppEntries();
        dispatch_async(dispatch_get_main_queue(),^{ entries=found; [vc refresh]; });
        for(NSDictionary *e in found){ // 图标后台读+缓存，读到再刷新，不卡列表
            UIImage *icon=LCUCAppIconImage(e[@"appPath"]);
            if(icon)dispatch_async(dispatch_get_main_queue(),^{
                appIcons[e[@"bundleId"]]=icon; [vc refresh]; });
        }
        for(NSDictionary *e in found){
            unsigned long long f=0,b=0;
            for(NSString *path in e[@"paths"])
                LCUCBackupCountTreeP(path,nil,&f,&b,nil,nil);
            dispatch_async(dispatch_get_main_queue(),^{
                sizes[e[@"bundleId"]]=@(b); [vc refresh]; });
        }
    });
}
// 账户备份走自定义页保留项模式（LCUCKeepModeOn），不再单独成页
- (void)sideloadPick:(NSInteger)mode{
    NSDictionary *keep=LCUCSideloadKeepDict();
    if(![keep[LCUCSideloadCatAccount] boolValue]&&![keep[LCUCSideloadCatCert] boolValue]
       &&![keep[LCUCSideloadCatAnisette] boolValue]){
        [self webdavAlert:LCUC_L(@"侧载信息备份")
            message:LCUC_L(@"请至少勾选一项保留项。")];
        return;
    }
    self.backupMode=mode; [self pickBackupFolder];
}
// 同本体备份：同目录已有侧载包才问覆盖/保留两者/取消，没有直接备份。
// 覆盖也绝不先删旧——新包写成并自校验通过后才删（见 runSideloadBackupTo 收尾）。
- (void)confirmSideloadBackupTo:(NSString*)folder scoped:(NSURL*)url scopedOn:(BOOL)scoped{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSArray *existing=LCUCSideloadExistingInFolder(folder);
        dispatch_async(dispatch_get_main_queue(),^{
            if(!existing.count){
                [self runSideloadBackupTo:folder scoped:url scopedOn:scoped overwriteOld:nil];
                return;
            }
            NSDictionary *latest=existing.firstObject;
            NSDateFormatter *df=[NSDateFormatter new]; df.dateFormat=@"yyyy-MM-dd HH:mm";
            NSString *when=[df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[latest[@"created"] longLongValue]]];
            NSMutableArray *oldPaths=[NSMutableArray array];
            for(NSDictionary *b in existing)[oldPaths addObject:b[@"path"]];
            UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"已有备份")
                message:[NSString stringWithFormat:LCUC_L(@"该位置已有 %lu 份侧载备份，最新一份：%@（%@）。覆盖将只保留新备份；保留两者则新建一份，旧备份不动。"),
                    (unsigned long)existing.count,latest[@"name"],when]
                preferredStyle:UIAlertControllerStyleAlert];
            __weak typeof(self) ws=self;
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"覆盖") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
                [ws runSideloadBackupTo:folder scoped:url scopedOn:scoped overwriteOld:oldPaths]; }]];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"保留两者") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                [ws runSideloadBackupTo:folder scoped:url scopedOn:scoped overwriteOld:nil]; }]];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:^(UIAlertAction *a){
                if(scoped)[url stopAccessingSecurityScopedResource]; }]];
            [(self.navigationController.topViewController?:self) presentViewController:ac animated:YES completion:nil];
        });
    });
}
- (void)runSideloadBackupTo:(NSString*)folder scoped:(NSURL*)url scopedOn:(BOOL)scoped
               overwriteOld:(NSArray*)oldPaths{
    NSDictionary *keep=LCUCSideloadKeepDict();
    LCUCProgressVC *prog=[self presentBackupProgress:LCUC_L(@"侧载信息备份")];
    [prog updateStage:LCUC_L(@"导出钥匙串…") fraction:0.3 files:0 totalFiles:0
        bytes:0 totalBytes:0 current:nil eta:NO];
    __weak typeof(self) ws=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSDictionary *r=LCUCSideloadWriteToFolder(folder,@"SideStoreInfoBackup",keep);
        NSDictionary *counts=r[@"counts"];
        LCUC_LOG(@"sideload diag exported=%lu generic=%lu queriesOK=%lu missingEnt=%lu notFound=%lu team=%d",
            (unsigned long)[r[@"diag"][@"exported"] unsignedIntegerValue],
            (unsigned long)[r[@"diag"][@"generic"] unsignedIntegerValue],
            (unsigned long)[r[@"diag"][@"queriesOK"] unsignedIntegerValue],
            (unsigned long)[r[@"diag"][@"missingEntitlement"] unsignedIntegerValue],
            (unsigned long)[r[@"diag"][@"notFound"] unsignedIntegerValue],
            [r[@"diag"][@"teamFound"] boolValue]);
        LCUC_LOG(@"sideload backup account=%lu cert=%lu anisette=%lu prefs=%lu failed=%lu empty=%d ok=%d",
            (unsigned long)[counts[LCUCSideloadCatAccount] unsignedIntegerValue],
            (unsigned long)[counts[LCUCSideloadCatCert] unsignedIntegerValue],
            (unsigned long)[counts[LCUCSideloadCatAnisette] unsignedIntegerValue],
            (unsigned long)[r[@"prefs"] unsignedIntegerValue],
            (unsigned long)[r[@"failed"] unsignedIntegerValue],
            [r[@"empty"] boolValue],r[@"path"]!=nil);
        // 覆盖收尾：新包写成且回读自校验（format 合法）才删旧包，失败/空包旧包不动
        BOOL succeeded=r[@"path"]&&![r[@"empty"] boolValue]
            &&LCUCSideloadPayloadAtPath(r[@"path"])!=nil;
        NSArray *overwriteFailed=LCUCSideloadFinishOverwrite(folder,oldPaths,r[@"path"],succeeded);
        LCUC_LOG(@"sideload overwrite old=%lu failed=%lu succeeded=%d",
            (unsigned long)oldPaths.count,(unsigned long)overwriteFailed.count,succeeded);
        [prog updateStage:nil fraction:0.99 files:0 totalFiles:0
            bytes:0 totalBytes:0 current:nil eta:NO];
        [prog finish:^{
            if(scoped)[url stopAccessingSecurityScopedResource];
            if(!r){ [ws webdavAlert:LCUC_L(@"侧载信息备份未完成")
                message:[LCUC_L(@"无法在所选位置创建侧载信息文件。")
                    stringByAppendingString:oldPaths.count?LCUC_L(@"\n旧备份未动。"):@""]]; return; }
            if([r[@"empty"] boolValue]){ [ws webdavAlert:LCUC_L(@"没找到侧载信息")
                message:[LCUC_L(@"未检测到已勾选保留项的 SideStore 账户/证书/Anisette 配置，未生成文件。")
                    stringByAppendingString:oldPaths.count?LCUC_L(@"\n旧备份未动。"):@""]];
                return; }
            NSMutableString *msg=[NSMutableString stringWithFormat:
                LCUC_L(@"账户 %lu 项 · 证书 %lu 项 · Anisette %lu 项（配置 %lu 项）\n%@\n含 Apple ID 密码与证书私钥，务必保管好，不要外传。"),
                (unsigned long)[counts[LCUCSideloadCatAccount] unsignedIntegerValue],
                (unsigned long)[counts[LCUCSideloadCatCert] unsignedIntegerValue],
                (unsigned long)[counts[LCUCSideloadCatAnisette] unsignedIntegerValue],
                (unsigned long)[r[@"prefs"] unsignedIntegerValue],r[@"path"]];
            if([r[@"failed"] unsignedIntegerValue])
                [msg appendFormat:LCUC_L(@"\n钥匙串导出有 %lu 项不可导出（如 SEP 密钥，可能与侧载无关）。"),
                    (unsigned long)[r[@"failed"] unsignedIntegerValue]];
            if(oldPaths.count&&!overwriteFailed.count)
                [msg appendFormat:LCUC_L(@"\n已覆盖旧备份 %lu 份。"),(unsigned long)oldPaths.count];
            else if(overwriteFailed.count)
                [msg appendFormat:LCUC_L(@"\n新备份已完成，但 %lu 份旧备份没删掉：%@。"),
                    (unsigned long)overwriteFailed.count,[overwriteFailed componentsJoinedByString:@"、"]];
            [ws webdavAlert:overwriteFailed.count?LCUC_L(@"备份完成（旧备份未删净）")
                :LCUC_L(@"侧载信息备份完成") message:msg];
        }];
    });
}
- (void)validateSideloadFrom:(NSString*)path scoped:(NSURL*)url scopedOn:(BOOL)scoped{
    NSData *data=[NSData dataWithContentsOfFile:path];
    id payload=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    NSArray *items=[payload isKindOfClass:NSDictionary.class]
        ?payload[@"keychain"][@"items"]:nil;
    if(scoped)[url stopAccessingSecurityScopedResource];
    if(![payload isKindOfClass:NSDictionary.class]
       ||![payload[@"format"] isEqual:@"lcuc-sideload-1"]
       ||![items isKindOfClass:NSArray.class]){
        [self webdavAlert:LCUC_L(@"侧载信息文件无效")
            message:LCUC_L(@"请选择「仅备份侧载信息」生成的 SideStoreInfoBackup-*.json 文件。")];
        return;
    }
    NSDictionary *counts=LCUCSideloadCounts(items);
    NSUInteger prefs=[payload[@"anisettePrefs"] isKindOfClass:NSArray.class]
        ?[payload[@"anisettePrefs"] count]:0;
    if(LCUCSideloadCountsAreEmpty(counts)){
        [self webdavAlert:LCUC_L(@"侧载信息文件无效")
            message:LCUC_L(@"该文件是空包（账户/证书/Anisette 均为 0 项），不能用于恢复。")];
        return;
    }
    NSDateFormatter *df=[NSDateFormatter new]; df.dateFormat=@"yyyy-MM-dd HH:mm";
    NSString *when=[payload[@"created"] isKindOfClass:NSNumber.class]
        ?[df stringFromDate:[NSDate dateWithTimeIntervalSince1970:
            [payload[@"created"] doubleValue]]]:@"";
    [self webdavAlert:LCUC_L(@"校验通过")
        message:[NSString stringWithFormat:
            LCUC_L(@"%@\n备份时间：%@\n账户 %lu 项 · 证书 %lu 项 · Anisette %lu 项（配置 %lu 项）。只校验，未恢复。"),
            path.lastPathComponent,when,
            (unsigned long)[counts[LCUCSideloadCatAccount] unsignedIntegerValue],
            (unsigned long)[counts[LCUCSideloadCatCert] unsignedIntegerValue],
            (unsigned long)[counts[LCUCSideloadCatAnisette] unsignedIntegerValue],
            (unsigned long)prefs]];
}
- (void)confirmSideloadRestoreFrom:(NSString*)path scoped:(NSURL*)url scopedOn:(BOOL)scoped{
    NSData *data=[NSData dataWithContentsOfFile:path];
    id payload=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    NSArray *items=[payload isKindOfClass:NSDictionary.class]
        ?payload[@"keychain"][@"items"]:nil;
    if(![payload isKindOfClass:NSDictionary.class]
       ||![payload[@"format"] isEqual:@"lcuc-sideload-1"]
       ||![items isKindOfClass:NSArray.class]){
        if(scoped)[url stopAccessingSecurityScopedResource];
        [self webdavAlert:LCUC_L(@"侧载信息文件无效")
            message:LCUC_L(@"请选择「仅备份侧载信息」生成的 SideStoreInfoBackup-*.json 文件。")];
        return;
    }
    NSDictionary *keep=LCUCSideloadKeepDict();
    NSArray *filtered=LCUCSideloadFilterItems(items,keep);
    NSArray *prefs=[keep[LCUCSideloadCatAnisette] boolValue]
        &&[payload[@"anisettePrefs"] isKindOfClass:NSArray.class]
        ?payload[@"anisettePrefs"]:@[];
    NSDictionary *counts=LCUCSideloadCounts(filtered);
    if(LCUCSideloadCountsAreEmpty(counts)){
        if(scoped)[url stopAccessingSecurityScopedResource];
        [self webdavAlert:LCUC_L(@"侧载信息文件无效")
            message:LCUC_L(@"该文件里没有已勾选保留项的内容，现有数据未动。")];
        return;
    }
    NSDateFormatter *df=[NSDateFormatter new]; df.dateFormat=@"yyyy-MM-dd HH:mm";
    NSString *when=[payload[@"created"] isKindOfClass:NSNumber.class]
        ?[df stringFromDate:[NSDate dateWithTimeIntervalSince1970:
            [payload[@"created"] doubleValue]]]:@"";
    UIAlertController *ac=[UIAlertController
        alertControllerWithTitle:LCUC_L(@"仅恢复侧载信息")
        message:[NSString stringWithFormat:
            LCUC_L(@"%@\n备份时间：%@\n将导入已勾选保留项：账户 %lu 项 · 证书 %lu 项 · Anisette %lu 项（配置 %lu 项）。未勾选项保留现状。\n恢复前会自动备份当前侧载信息到同目录 pre-restore 文件。"),
            path.lastPathComponent,when,
            (unsigned long)[counts[LCUCSideloadCatAccount] unsignedIntegerValue],
            (unsigned long)[counts[LCUCSideloadCatCert] unsignedIntegerValue],
            (unsigned long)[counts[LCUCSideloadCatAnisette] unsignedIntegerValue],
            (unsigned long)prefs.count]
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws=self;
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消")
        style:UIAlertActionStyleCancel handler:^(UIAlertAction *a){
            if(scoped)[url stopAccessingSecurityScopedResource]; }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"恢复")
        style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
            [ws runSideloadRestorePayload:payload path:path scoped:url scopedOn:scoped];
        }]];
    [(self.navigationController.topViewController?:self)
        presentViewController:ac animated:YES completion:nil];
}
- (void)runSideloadRestorePayload:(NSDictionary*)payload path:(NSString*)path
                           scoped:(NSURL*)url scopedOn:(BOOL)scoped{
    NSDictionary *keep=LCUCSideloadKeepDict();
    LCUCProgressVC *prog=[self presentBackupProgress:LCUC_L(@"仅恢复侧载信息")];
    [prog updateStage:LCUC_L(@"备份当前侧载信息…") fraction:0.2 files:0 totalFiles:0
        bytes:0 totalBytes:0 current:nil eta:NO];
    __weak typeof(self) ws=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        // 先自动备份当前全部侧载信息（不按保留项过滤，方便完整回滚）到同目录；
        // 单文件授权写不了同目录时落插件目录，绝不跳过这步直接恢复。
        NSDictionary *allKeep=@{LCUCSideloadCatAccount:@YES,LCUCSideloadCatCert:@YES,
                                LCUCSideloadCatAnisette:@YES};
        NSDictionary *pre=LCUCSideloadWriteToFolder(path.stringByDeletingLastPathComponent,
            @"SideStoreInfo-pre-restore",allKeep);
        BOOL preFallback=NO;
        if(!pre[@"path"]){
            NSString *dir=[LCUCPluginRoot(LCUCDocuments())
                stringByAppendingPathComponent:@"sideload"];
            [NSFileManager.defaultManager createDirectoryAtPath:dir
                withIntermediateDirectories:YES attributes:nil error:nil];
            pre=LCUCSideloadWriteToFolder(dir,@"SideStoreInfo-pre-restore",allKeep);
            preFallback=pre[@"path"]!=nil;
        }
        if(!pre[@"path"]&&![pre[@"empty"] boolValue]){
            LCUC_LOG(@"sideload restore aborted: pre-restore backup failed");
            [prog finish:^{
                if(scoped)[url stopAccessingSecurityScopedResource];
                [ws webdavAlert:LCUC_L(@"侧载信息恢复未完成")
                    message:LCUC_L(@"恢复前备份当前侧载信息失败，已取消恢复，现有数据未动。")];
            }];
            return;
        }
        [prog updateStage:LCUC_L(@"导入钥匙串…") fraction:0.6 files:0 totalFiles:0
            bytes:0 totalBytes:0 current:nil eta:NO];
        // 重新分类过滤：文件里混入的非 SideStore 项/未勾选项一律不导入
        NSArray *filtered=LCUCSideloadFilterItems(payload[@"keychain"][@"items"],keep);
        NSDictionary *imp=filtered.count
            ?LCUCKeychainImport(@{@"items":filtered})
            :@{@"ok":@0,@"failed":@0,@"fallback":@0};
        NSUInteger prefOk=0,prefFailed=0;
        if([keep[LCUCSideloadCatAnisette] boolValue]
           &&[payload[@"anisettePrefs"] isKindOfClass:NSArray.class]){
            NSArray *entries=payload[@"anisettePrefs"];
            NSDictionary *pr=LCUCSideloadRestorePrefs(entries,LCUCBackupRoots());
            prefOk=[pr[@"ok"] unsignedIntegerValue];
            prefFailed=[pr[@"failed"] unsignedIntegerValue];
            // fallback（defaults/suite 来源或根不存在）写回 defaults/suite；
            // 文件落点的键也同步进对应 suite，防 cfprefsd 缓存旧值覆盖恢复结果
            for(NSDictionary *e in entries){
                if(!LCUCSideloadIsAnisettePrefKey(e[@"key"],
                       [e[@"source"] lastPathComponent]))continue;
                id value=LCUCSideloadValueFromJSONSafe(e[@"value"]); if(!value)continue;
                NSString *source=e[@"source"];
                BOOL isFallback=[pr[@"fallback"] containsObject:e];
                if([source hasPrefix:@"suite:"]){
                    NSUserDefaults *d=[[NSUserDefaults alloc]
                        initWithSuiteName:[source substringFromIndex:6]];
                    if(d){ [d setObject:value forKey:e[@"key"]]; [d synchronize];
                           if(isFallback)prefOk++; }
                    else if(isFallback)prefFailed++;
                }else if([source isEqual:@"defaults"]||isFallback){
                    [UD() setObject:value forKey:e[@"key"]];
                    [NSUserDefaults.standardUserDefaults setObject:value forKey:e[@"key"]];
                    if(isFallback)prefOk++;
                }else{
                    NSString *suite=[[source lastPathComponent] stringByDeletingPathExtension];
                    NSUserDefaults *d=[suite isEqual:NSBundle.mainBundle.bundleIdentifier]
                        ?NSUserDefaults.standardUserDefaults
                        :[[NSUserDefaults alloc] initWithSuiteName:suite];
                    if(d){ [d setObject:value forKey:e[@"key"]]; [d synchronize]; }
                }
            }
            [UD() synchronize]; [NSUserDefaults.standardUserDefaults synchronize];
        }
        NSUInteger ok=[imp[@"ok"] unsignedIntegerValue];
        NSUInteger failed=[imp[@"failed"] unsignedIntegerValue]+prefFailed;
        LCUC_LOG(@"sideload restore ok=%lu failed=%lu prefOk=%lu prefFailed=%lu preFallback=%d preEmpty=%d",
            (unsigned long)ok,(unsigned long)[imp[@"failed"] unsignedIntegerValue],
            (unsigned long)prefOk,(unsigned long)prefFailed,preFallback,
            [pre[@"empty"] boolValue]);
        [prog updateStage:nil fraction:0.99 files:0 totalFiles:0
            bytes:0 totalBytes:0 current:nil eta:NO];
        [prog finish:^{
            if(scoped)[url stopAccessingSecurityScopedResource];
            NSMutableString *msg=[NSMutableString stringWithFormat:
                LCUC_L(@"导入钥匙串 %lu 项，失败 %lu 项；Anisette 配置 %lu 项。"),
                (unsigned long)ok,(unsigned long)failed,(unsigned long)prefOk];
            if(pre[@"path"])
                [msg appendFormat:LCUC_L(@"\n恢复前备份：%@%@"),pre[@"path"],
                    preFallback?LCUC_L(@"（同目录不可写，已改存插件目录）"):@""];
            else
                [msg appendString:LCUC_L(@"\n恢复前无现有侧载信息，未生成 pre-restore 文件。")];
            [msg appendString:LCUC_L(@"\n请重启 LiveContainer / SideStore 后再刷新确认。")];
            [ws webdavAlert:failed?LCUC_L(@"侧载信息恢复完成（有失败）")
                                   :LCUC_L(@"侧载信息恢复完成") message:msg];
        }];
    });
}
// WebDAV 页：配置 + 测试/备份/恢复/校验
- (void)showWebDAVOptionsForMode:(NSInteger)mode{
    __weak typeof(self) ws=self;
    LCUCListVC *vc=[LCUCListVC new]; vc.title=@"WebDAV";
    vc.rebuild=^NSArray*{
        NSDictionary *cfg=LCUCWebDAVConfig();
        return @[
          @{@"title":LCUC_L(@"WebDAV 服务器"),
            @"desc":LCUC_L(@"密码存钥匙串，不落明文。支持 Basic/Digest 认证。"),@"rows":@[
            @{@"icon":@"link",@"color":UIColor.systemBlueColor,@"title":LCUC_L(@"服务器地址"),
              @"field":@{@"placeholder":@"https://dav.example.com",@"value":cfg[@"url"],
                @"keyboard":@(UIKeyboardTypeURL),
                @"onChange":^(NSString *v){ [UD() setObject:v forKey:@"LCUC.webdavURL"]; [UD() synchronize]; }}},
            @{@"icon":@"person",@"color":UIColor.systemTealColor,@"title":LCUC_L(@"用户名"),
              @"field":@{@"placeholder":LCUC_L(@"用户名"),@"value":cfg[@"username"],
                @"onChange":^(NSString *v){ [UD() setObject:v forKey:@"LCUC.webdavUser"]; [UD() synchronize]; }}},
            @{@"icon":@"key",@"color":UIColor.systemOrangeColor,@"title":LCUC_L(@"密码"),
              @"field":@{@"placeholder":LCUC_L(@"密码"),@"value":cfg[@"password"],@"secure":@YES,
                @"onChange":^(NSString *v){ LCUCWebDAVPassword(YES,v); }}},
            @{@"icon":@"folder",@"color":UIColor.systemGrayColor,@"title":LCUC_L(@"远程文件夹"),
              @"field":@{@"placeholder":@"LCUpdateChecker",@"value":cfg[@"folder"],
                @"onChange":^(NSString *v){ [UD() setObject:v forKey:@"LCUC.webdavFolder"]; [UD() synchronize]; }}},
            @{@"icon":@"checkmark.circle",@"color":UIColor.systemGreenColor,
              @"title":LCUC_L(@"测试连接"),@"chevron":@YES,
              @"action":^{ [ws webdavTest]; }}]},
          @{@"title":LCUC_L(@"WebDAV 备份"),@"desc":@"",@"rows":@[
            @{@"icon":@"icloud.and.arrow.up",@"color":UIColor.systemGreenColor,
              @"title":LCUC_L(@"备份到 WebDAV"),@"chevron":@YES,
              @"action":^{ mode==1?[ws webdavSideloadBackup]:[ws webdavBackup]; }},
            @{@"icon":@"icloud.and.arrow.down",@"color":UIColor.systemRedColor,
              @"title":LCUC_L(@"从 WebDAV 恢复"),@"chevron":@YES,
              @"action":^{ mode==1?[ws webdavSideloadRestoreList]:[ws webdavRestoreList]; }},
            @{@"icon":@"checkmark.shield",@"color":UIColor.systemPurpleColor,
              @"title":LCUC_L(@"校验 WebDAV 最新包"),@"detail":LCUC_L(@"只校验，不恢复"),
              @"chevron":@YES,@"action":^{ [ws webdavValidateLatest]; }}]}];
    };
    vc.sections=vc.rebuild();
    [self.navigationController pushViewController:vc animated:YES];
}
- (LCUCWebDAVClient*)webdavClientOrAlert{
    if(!LCUCWebDAVConfigured()){
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:@"WebDAV"
            message:LCUC_L(@"请先填写服务器地址。") preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
        [(self.navigationController.topViewController?:self) presentViewController:ac animated:YES completion:nil];
        return nil;
    }
    LCUCWebDAVClient *client=[[LCUCWebDAVClient alloc] initWithConfig:LCUCWebDAVConfig()];
    self.webdavClient=client;
    return client;
}
- (void)webdavAlert:(NSString*)title message:(NSString*)msg{
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:title
        message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
    [(self.navigationController.topViewController?:self) presentViewController:ac animated:YES completion:nil];
}
- (void)webdavTest{
    LCUCWebDAVClient *client=[self webdavClientOrAlert]; if(!client)return;
    LCUCProgressVC *prog=[self presentBackupProgress:@"WebDAV"];
    [prog updateStage:LCUC_L(@"测试连接…") fraction:0 files:0 totalFiles:0
        bytes:0 totalBytes:0 current:nil eta:NO];
    __weak typeof(self) ws=self;
    [client testConnection:^(BOOL ok,NSString *error){
        [prog finish:^{
            [ws webdavAlert:ok?LCUC_L(@"连接成功"):LCUC_L(@"连接失败")
                message:ok?LCUC_L(@"WebDAV 服务器可达，远程文件夹可用。"):error];
        }];
    }];
}
- (void)webdavBackup{
    LCUCWebDAVClient *client=[self webdavClientOrAlert]; if(!client)return;
    __weak typeof(self) ws=self;
    [client listBackups:^(NSArray *entries,NSString *error){
        if(error){ [ws webdavAlert:LCUC_L(@"备份未完成") message:error]; return; }
        NSArray *backups=LCUCWebDAVBackupEntries(entries);
        if(!backups.count){ [ws webdavGenerateAndUpload:client overwriteOld:@[]]; return; }
        NSDictionary *latest=backups.firstObject;
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"已有备份")
            message:[NSString stringWithFormat:LCUC_L(@"WebDAV 上已有 %lu 份备份，最新一份：%@。覆盖将只保留新备份；保留两者则新建一份，旧备份不动。"),
                (unsigned long)backups.count,latest[@"name"]]
            preferredStyle:UIAlertControllerStyleAlert];
        NSMutableArray *oldNames=[NSMutableArray array];
        for(NSDictionary *b in backups)[oldNames addObject:b[@"name"]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"覆盖") style:UIAlertActionStyleDestructive
            handler:^(UIAlertAction *a){ [ws webdavGenerateAndUpload:client overwriteOld:oldNames]; }]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"保留两者") style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *a){ [ws webdavGenerateAndUpload:client overwriteOld:@[]]; }]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [(ws.navigationController.topViewController?:ws) presentViewController:ac animated:YES completion:nil];
    }];
}
- (void)webdavGenerateAndUpload:(LCUCWebDAVClient*)client overwriteOld:(NSArray*)oldNames{
    NSString *tmpDir=[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lcuc-webdav-%@",NSUUID.UUID.UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtPath:tmpDir
        withIntermediateDirectories:YES attributes:nil error:nil];
    __weak typeof(self) ws=self;
    self.backupFinishHook=^(BOOL ok,NSString *dest,NSString *summary,id progObj){
        LCUCProgressVC *prog=progObj;
        if(!ok){
            [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
            [prog finish:^{ [ws webdavAlert:LCUC_L(@"备份未完成") message:summary]; }];
            return;
        }
        unsigned long long total=[[NSFileManager.defaultManager
            attributesOfItemAtPath:dest error:nil][NSFileSize] unsignedLongLongValue];
        [prog updateStage:LCUC_L(@"上传到 WebDAV…") fraction:0 files:0 totalFiles:1
            bytes:0 totalBytes:total current:dest.lastPathComponent eta:YES];
        [client uploadFile:dest filename:dest.lastPathComponent
            progress:^(unsigned long long sent,unsigned long long tot){
                [prog updateStage:nil fraction:LCUCProgressFraction(sent,tot?:total,NO)
                    files:0 totalFiles:1 bytes:sent totalBytes:tot?:total
                    current:dest.lastPathComponent eta:YES];
            } done:^(BOOL upOk,NSString *error){
                if(!upOk){
                    [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
                    [prog finish:^{ [ws webdavAlert:LCUC_L(@"上传失败，旧备份未动")
                        message:error]; }];
                    return;
                }
                [client verifyRemoteSize:dest.lastPathComponent expected:total
                    done:^(BOOL vOk,NSString *vErr){
                    if(!vOk){
                        [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
                        [prog finish:^{ [ws webdavAlert:LCUC_L(@"上传校验失败，旧备份未动")
                            message:vErr]; }];
                        return;
                    }
                    // 新包上传成功并校验大小后才删旧包（覆盖模式）
                    __block NSUInteger left=oldNames.count;
                    __block NSMutableArray *delFailed=[NSMutableArray array];
                    void (^finishAll)(void)=^{
                        [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
                        [prog finish:^{
                            NSString *msg=[summary stringByAppendingFormat:@"\n%@",
                                [NSString stringWithFormat:LCUC_L(@"已上传到 WebDAV：%@"),dest.lastPathComponent]];
                            if(oldNames.count&&!delFailed.count)
                                msg=[msg stringByAppendingFormat:LCUC_L(@"\n已覆盖旧备份 %lu 份。"),
                                    (unsigned long)oldNames.count];
                            else if(delFailed.count)
                                msg=[msg stringByAppendingFormat:LCUC_L(@"\n新备份已上传，但 %lu 份旧备份没删掉：%@。"),
                                    (unsigned long)delFailed.count,[delFailed componentsJoinedByString:@"、"]];
                            [ws webdavAlert:LCUC_L(@"备份完成") message:msg];
                        }];
                    };
                    if(!left){ finishAll(); return; }
                    for(NSString *name in oldNames)
                        [client deleteFile:name done:^(BOOL dOk,NSString *dErr){
                            if(!dOk)[delFailed addObject:name];
                            if(--left==0)finishAll();
                        }];
                }];
            }];
    };
    [self runBackupTo:tmpDir scoped:nil scopedOn:NO overwriteOld:nil];
}
- (void)webdavDownload:(NSDictionary*)entry then:(void(^)(NSString *path))then{
    LCUCWebDAVClient *client=[self webdavClientOrAlert]; if(!client)return;
    NSString *tmp=[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lcuc-webdav-%@-%@",NSUUID.UUID.UUIDString,entry[@"name"]]];
    unsigned long long total=[entry[@"size"] unsignedLongLongValue];
    LCUCProgressVC *prog=[self presentBackupProgress:@"WebDAV"];
    [prog updateStage:LCUC_L(@"从 WebDAV 下载…") fraction:0 files:0 totalFiles:1
        bytes:0 totalBytes:total current:entry[@"name"] eta:YES];
    __weak typeof(self) ws=self;
    [client downloadFile:entry[@"name"] toPath:tmp
        progress:^(unsigned long long got,unsigned long long tot){
            [prog updateStage:nil fraction:LCUCProgressFraction(got,tot?:total,NO)
                files:0 totalFiles:1 bytes:got totalBytes:tot?:total
                current:entry[@"name"] eta:YES];
        } done:^(BOOL ok,NSString *error){
            [prog finish:^{
                if(!ok){
                    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
                    [ws webdavAlert:LCUC_L(@"下载失败，现有数据未动") message:error];
                    return;
                }
                unsigned long long got=[[NSFileManager.defaultManager
                    attributesOfItemAtPath:tmp error:nil][NSFileSize] unsignedLongLongValue];
                if(total&&got!=total){
                    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
                    [ws webdavAlert:LCUC_L(@"下载不完整，现有数据未动")
                        message:[NSString stringWithFormat:LCUC_L(@"大小对不上（远程 %@，下载 %@）。"),
                            [[NSByteCountFormatter new] stringFromByteCount:(long long)total],
                            [[NSByteCountFormatter new] stringFromByteCount:(long long)got]]];
                    return;
                }
                ws.pendingTempCleanup=tmp;
                if(then)then(tmp);
            }];
        }];
}
- (void)webdavSideloadBackup{
    NSDictionary *keep=LCUCSideloadKeepDict();
    if(![keep[LCUCSideloadCatAccount] boolValue]&&![keep[LCUCSideloadCatCert] boolValue]
       &&![keep[LCUCSideloadCatAnisette] boolValue]){
        [self webdavAlert:LCUC_L(@"账户备份") message:LCUC_L(@"请至少勾选一项保留项。")];
        return;
    }
    LCUCWebDAVClient *client=[self webdavClientOrAlert]; if(!client)return;
    __weak typeof(self) ws=self;
    [client listEntries:^(NSArray *entries,NSString *error){
        if(error){ [ws webdavAlert:LCUC_L(@"备份未完成") message:error]; return; }
        NSArray *old=LCUCWebDAVSideloadEntries(entries);
        if(!old.count){ [ws webdavSideloadGenerateAndUpload:client overwriteOld:@[]]; return; }
        NSMutableArray *oldNames=[NSMutableArray array];
        for(NSDictionary *b in old)[oldNames addObject:b[@"name"]];
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"已有备份")
            message:[NSString stringWithFormat:LCUC_L(@"WebDAV 上已有 %lu 份账户备份，最新一份：%@。覆盖将只保留新备份；保留两者则新建一份，旧备份不动。"),
                (unsigned long)old.count,old.firstObject[@"name"]]
            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"覆盖") style:UIAlertActionStyleDestructive
            handler:^(UIAlertAction *a){ [ws webdavSideloadGenerateAndUpload:client overwriteOld:oldNames]; }]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"保留两者") style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *a){ [ws webdavSideloadGenerateAndUpload:client overwriteOld:@[]]; }]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [(ws.navigationController.topViewController?:ws) presentViewController:ac animated:YES completion:nil];
    }];
}
- (void)webdavSideloadGenerateAndUpload:(LCUCWebDAVClient*)client overwriteOld:(NSArray*)oldNames{
    __weak typeof(self) ws=self;
    LCUCProgressVC *prog=[self presentBackupProgress:LCUC_L(@"账户备份")];
    [prog updateStage:LCUC_L(@"导出钥匙串…") fraction:0.2 files:0 totalFiles:1
        bytes:0 totalBytes:0 current:nil eta:NO];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSString *tmpDir=[NSTemporaryDirectory() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"lcuc-webdav-sideload-%@",NSUUID.UUID.UUIDString]];
        [NSFileManager.defaultManager createDirectoryAtPath:tmpDir
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSDictionary *r=LCUCSideloadWriteToFolder(tmpDir,@"SideStoreInfoBackup",LCUCSideloadKeepDict());
        NSString *path=r[@"path"];
        if(!path||[r[@"empty"] boolValue]){
            [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
            [prog finish:^{ [ws webdavAlert:LCUC_L(@"没找到侧载信息")
                message:LCUC_L(@"未检测到已勾选保留项的 SideStore 账户/证书/Anisette 配置，未生成文件。")]; }];
            return;
        }
        unsigned long long total=[[NSFileManager.defaultManager
            attributesOfItemAtPath:path error:nil][NSFileSize] unsignedLongLongValue];
        [prog updateStage:LCUC_L(@"上传到 WebDAV…") fraction:0.5 files:0 totalFiles:1
            bytes:0 totalBytes:total current:path.lastPathComponent eta:YES];
        [client uploadFile:path filename:path.lastPathComponent
            progress:^(unsigned long long sent,unsigned long long tot){
                [prog updateStage:nil fraction:0.5+0.5*LCUCProgressFraction(sent,tot?:total,NO)
                    files:0 totalFiles:1 bytes:sent totalBytes:tot?:total
                    current:path.lastPathComponent eta:YES];
            } done:^(BOOL upOk,NSString *error){
                if(!upOk){
                    [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
                    [prog finish:^{ [ws webdavAlert:LCUC_L(@"上传失败，旧备份未动") message:error]; }];
                    return;
                }
                [client verifyRemoteSize:path.lastPathComponent expected:total
                    done:^(BOOL vOk,NSString *vErr){
                    if(!vOk){
                        [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
                        [prog finish:^{ [ws webdavAlert:LCUC_L(@"上传校验失败，旧备份未动") message:vErr]; }];
                        return;
                    }
                    __block NSUInteger left=oldNames.count;
                    NSMutableArray *delFailed=[NSMutableArray array];
                    void (^finishAll)(void)=^{
                        [NSFileManager.defaultManager removeItemAtPath:tmpDir error:nil];
                        [prog finish:^{
                            NSString *msg=[NSString stringWithFormat:LCUC_L(@"已上传到 WebDAV：%@"),path.lastPathComponent];
                            if(oldNames.count&&!delFailed.count)
                                msg=[msg stringByAppendingFormat:LCUC_L(@"\n已覆盖旧备份 %lu 份。"),
                                    (unsigned long)oldNames.count];
                            else if(delFailed.count)
                                msg=[msg stringByAppendingFormat:LCUC_L(@"\n新备份已上传，但 %lu 份旧备份没删掉：%@。"),
                                    (unsigned long)delFailed.count,[delFailed componentsJoinedByString:@"、"]];
                            [ws webdavAlert:LCUC_L(@"备份完成") message:msg];
                        }];
                    };
                    if(!left){ finishAll(); return; }
                    for(NSString *name in oldNames)
                        [client deleteFile:name done:^(BOOL dOk,NSString *dErr){
                            if(!dOk)[delFailed addObject:name];
                            if(--left==0)finishAll();
                        }];
                }];
            }];
    });
}
- (void)webdavSideloadRestoreList{
    LCUCWebDAVClient *client=[self webdavClientOrAlert]; if(!client)return;
    __weak typeof(self) ws=self;
    [client listEntries:^(NSArray *entries,NSString *error){
        if(error){ [ws webdavAlert:LCUC_L(@"读取 WebDAV 失败") message:error]; return; }
        NSArray *backups=LCUCWebDAVSideloadEntries(entries);
        if(!backups.count){ [ws webdavAlert:LCUC_L(@"没找到备份包")
            message:LCUC_L(@"WebDAV 远程文件夹里没有账户备份文件。")]; return; }
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"从 WebDAV 恢复")
            message:LCUC_L(@"选择要恢复的备份包") preferredStyle:UIAlertControllerStyleActionSheet];
        NSDateFormatter *df=[NSDateFormatter new]; df.dateFormat=@"yyyy-MM-dd HH:mm";
        for(NSDictionary *b in backups){
            NSString *when=[b[@"modified"] longLongValue]
                ?[df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[b[@"modified"] doubleValue]]]:@"";
            NSString *title=[NSString stringWithFormat:@"%@\n%@ · %@",b[@"name"],when,
                [[NSByteCountFormatter new] stringFromByteCount:(long long)[b[@"size"] unsignedLongLongValue]]];
            [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *a){
                    [ws webdavDownload:b then:^(NSString *path){
                        [ws confirmSideloadRestoreFrom:path scoped:nil scopedOn:NO];
                    }];
                }]];
        }
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        UIViewController *top=ws.navigationController.topViewController?:ws;
        ac.popoverPresentationController.sourceView=top.view;
        ac.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(top.view.bounds),CGRectGetMidY(top.view.bounds),1,1);
        ac.popoverPresentationController.permittedArrowDirections=0;
        [top presentViewController:ac animated:YES completion:nil];
    }];
}
- (void)webdavRestoreList{
    LCUCWebDAVClient *client=[self webdavClientOrAlert]; if(!client)return;
    __weak typeof(self) ws=self;
    [client listBackups:^(NSArray *entries,NSString *error){
        if(error){ [ws webdavAlert:LCUC_L(@"读取 WebDAV 失败") message:error]; return; }
        NSArray *backups=LCUCWebDAVBackupEntries(entries);
        if(!backups.count){ [ws webdavAlert:LCUC_L(@"没找到备份包")
            message:LCUC_L(@"WebDAV 远程文件夹里没有备份包。")]; return; }
        UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"从 WebDAV 恢复")
            message:LCUC_L(@"选择要恢复的备份包") preferredStyle:UIAlertControllerStyleActionSheet];
        NSDateFormatter *df=[NSDateFormatter new]; df.dateFormat=@"yyyy-MM-dd HH:mm";
        for(NSDictionary *b in backups){
            NSString *when=[b[@"modified"] longLongValue]
                ?[df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[b[@"modified"] doubleValue]]]:@"";
            NSString *title=[NSString stringWithFormat:@"%@\n%@ · %@",b[@"name"],when,
                [[NSByteCountFormatter new] stringFromByteCount:(long long)[b[@"size"] unsignedLongLongValue]]];
            [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *a){
                    [ws webdavDownload:b then:^(NSString *path){
                        [ws confirmRestoreFrom:path scoped:nil scopedOn:NO];
                    }];
                }]];
        }
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        UIViewController *top=ws.navigationController.topViewController?:ws;
        ac.popoverPresentationController.sourceView=top.view;
        ac.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(top.view.bounds),CGRectGetMidY(top.view.bounds),1,1);
        ac.popoverPresentationController.permittedArrowDirections=0;
        [top presentViewController:ac animated:YES completion:nil];
    }];
}
- (void)webdavValidateLatest{
    LCUCWebDAVClient *client=[self webdavClientOrAlert]; if(!client)return;
    __weak typeof(self) ws=self;
    [client listEntries:^(NSArray *entries,NSString *error){
        if(error){ [ws webdavAlert:LCUC_L(@"读取 WebDAV 失败") message:error]; return; }
        NSArray *backups=LCUCWebDAVAllBackupEntries(entries);
        if(!backups.count){ [ws webdavAlert:LCUC_L(@"没找到备份包")
            message:LCUC_L(@"WebDAV 远程文件夹里没有备份包。")]; return; }
        NSDictionary *latest=backups.firstObject;
        [ws webdavDownload:latest then:^(NSString *path){
            if([latest[@"name"] hasSuffix:@".json"])
                [ws validateSideloadFrom:path scoped:nil scopedOn:NO];
            else [ws validateBackupFrom:path scoped:nil scopedOn:NO];
        }];
    }];
}
- (void)cleanupPendingTemp{
    if(self.pendingTempCleanup.length)
        [NSFileManager.defaultManager removeItemAtPath:self.pendingTempCleanup error:nil];
    self.pendingTempCleanup=nil;
}
- (void)pickBackupFolder{
    // 备份/侧载备份选目标文件夹；恢复/校验选 .zip 包（兼容旧文件夹备份）；
    // 侧载恢复选单文件 .json
    // 校验(3)本体包与侧载包都能选，自动识别；恢复本体只选 zip/文件夹
    NSArray *types=(self.backupMode==1||self.backupMode==4)?@[UTTypeFolder]
        :(self.backupMode==5?@[UTTypeJSON]
        :(self.backupMode==3?@[UTTypeFolder,UTTypeZIP,UTTypeJSON]:@[UTTypeFolder,UTTypeZIP]));
    UIDocumentPickerViewController *pk=[[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:types asCopy:NO];
    pk.delegate=self; pk.allowsMultipleSelection=NO;
    [(self.navigationController.topViewController?:self) presentViewController:pk animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController*)c didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls{
    NSURL *url=urls.firstObject; if(!url)return;
    BOOL scoped=[url startAccessingSecurityScopedResource];
    if(self.backupMode==1)[self confirmBackupTo:url.path scoped:url scopedOn:scoped];
    else if(self.backupMode==3){
        if([url.path.pathExtension.lowercaseString isEqual:@"json"])
            [self validateSideloadFrom:url.path scoped:url scopedOn:scoped];
        else [self validateBackupFrom:url.path scoped:url scopedOn:scoped];
    }
    else if(self.backupMode==4)[self confirmSideloadBackupTo:url.path scoped:url scopedOn:scoped];
    else if(self.backupMode==5)[self confirmSideloadRestoreFrom:url.path scoped:url scopedOn:scoped];
    else [self confirmRestoreFrom:url.path scoped:url scopedOn:scoped];
}
- (LCUCProgressVC*)presentBackupProgress:(NSString*)title{
    LCUCProgressVC *vc=[[LCUCProgressVC alloc] initWithTitle:title];
    UIViewController *top=self.navigationController.topViewController?:self;
    [top presentViewController:vc animated:YES completion:nil];
    return vc;
}

// ---- 后台备份：checkpoint 断点续备 + BGProcessingTask + 完成通知 ----
static NSString *LCUCBackupCheckpointPath(void){
    NSString *dir=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/LCUpdateChecker"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
        withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"backup-checkpoint.json"];
}
static NSDictionary *LCUCBackupLoadCheckpoint(void){
    NSData *d=[NSData dataWithContentsOfFile:LCUCBackupCheckpointPath()];
    id o=d?[NSJSONSerialization JSONObjectWithData:d options:0 error:nil]:nil;
    if(![o isKindOfClass:NSDictionary.class])return nil;
    if(![NSFileManager.defaultManager fileExistsAtPath:o[@"part"]?:@""])return nil;
    return o;
}
static void LCUCBackupSaveCheckpoint(NSDictionary *cp){
    NSData *d=[NSJSONSerialization dataWithJSONObject:cp options:0 error:nil];
    if(d)[d writeToFile:LCUCBackupCheckpointPath() atomically:YES];
}
static void LCUCBackupClearCheckpoint(void){
    [NSFileManager.defaultManager removeItemAtPath:LCUCBackupCheckpointPath() error:nil];
}
static void LCUCBackupNotify(BOOL ok,NSString *body){
    UNMutableNotificationContent *c=[UNMutableNotificationContent new];
    c.title=ok?LCUC_L(@"备份完成"):LCUC_L(@"备份未完成");
    c.body=body?:@""; c.sound=UNNotificationSound.defaultSound;
    [UNUserNotificationCenter.currentNotificationCenter
        addNotificationRequest:[UNNotificationRequest
            requestWithIdentifier:@"LCUC.backup.done" content:c trigger:nil]
        withCompletionHandler:nil];
}
static NSString *const kBGBackupTaskId=@"com.kdt.livecontainer.bgtask.lcupdatechecker.backup";
static void LCUCBackupSubmitBGTask(void){
    @try{
        BGProcessingTaskRequest *req=[[BGProcessingTaskRequest alloc]
            initWithIdentifier:kBGBackupTaskId];
        req.requiresNetworkConnectivity=NO; req.requiresExternalPower=NO;
        NSError *err=nil;
        BOOL ok=[[BGTaskScheduler sharedScheduler] submitTaskRequest:req error:&err];
        LCUC_LOG(@"backup bg processing submit ok=%d err=%@",ok,err.localizedDescription?:@"-");
    }@catch(NSException *e){ LCUC_LOG(@"backup bg submit exception %@",e); }
}
// Files 式选择：目标位置已有有效备份才问覆盖/保留两者/取消，没有直接备份。
// 覆盖也绝不先删旧——新备份完成并自校验通过后才删（见 runBackupTo 收尾）。
- (void)confirmBackupTo:(NSString*)folder scoped:(NSURL*)url scopedOn:(BOOL)scoped{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSArray *existing=LCUCBackupExistingInFolder(folder);
        dispatch_async(dispatch_get_main_queue(),^{
            if(!existing.count){
                [self runBackupTo:folder scoped:url scopedOn:scoped overwriteOld:nil];
                return;
            }
            NSDictionary *latest=existing.firstObject;
            NSDateFormatter *df=[NSDateFormatter new]; df.dateFormat=@"yyyy-MM-dd HH:mm";
            NSString *when=[df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[latest[@"created"] longLongValue]]];
            NSMutableArray *oldPaths=[NSMutableArray array];
            for(NSDictionary *b in existing)[oldPaths addObject:b[@"path"]];
            UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"已有备份")
                message:[NSString stringWithFormat:LCUC_L(@"该位置已有 %lu 份备份，最新一份：%@（%@）。覆盖将只保留新备份；保留两者则新建一份，旧备份不动。"),
                    (unsigned long)existing.count,latest[@"name"],when]
                preferredStyle:UIAlertControllerStyleAlert];
            __weak typeof(self) ws=self;
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"覆盖") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
                [ws runBackupTo:folder scoped:url scopedOn:scoped overwriteOld:oldPaths]; }]];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"保留两者") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                [ws runBackupTo:folder scoped:url scopedOn:scoped overwriteOld:nil]; }]];
            [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:^(UIAlertAction *a){
                if(scoped)[url stopAccessingSecurityScopedResource]; }]];
            [(self.navigationController.topViewController?:self) presentViewController:ac animated:YES completion:nil];
        });
    });
}
- (void)runBackupTo:(NSString*)folder scoped:(NSURL*)url scopedOn:(BOOL)scoped overwriteOld:(NSArray*)oldPaths{
    [self runBackupTo:folder scoped:url scopedOn:scoped overwriteOld:oldPaths resume:nil];
}
- (void)runBackupTo:(NSString*)folder scoped:(NSURL*)url scopedOn:(BOOL)scoped
       overwriteOld:(NSArray*)oldPaths resume:(NSDictionary*)resumeCp{
    [UD() synchronize]; [NSUserDefaults.standardUserDefaults synchronize];
    LCUCProgressVC *prog=[self presentBackupProgress:LCUC_L(@"正在备份")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        __block NSArray *overwriteOld=oldPaths;
        NSFileManager *fm=NSFileManager.defaultManager;
        NSDateFormatter *df=[NSDateFormatter new]; df.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.dateFormat=@"yyyyMMdd-HHmmss";
        // 同秒重复备份不能撞名合并：撞名会让旧 manifest 在拷贝中途冒充完整
        NSString *base=[NSString stringWithFormat:@"%@%@",LCUCBackupPrefix(LCUCBackupHasSideStore()),[df stringFromDate:NSDate.date]];
        __block NSString *dest=resumeCp[@"dest"]?:[folder stringByAppendingPathComponent:[base stringByAppendingString:@".zip"]];
        if(!resumeCp)for(int n=2;[fm fileExistsAtPath:dest];n++)
            dest=[folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%d.zip",base,n]];
        // 临时包 + checkpoint：完成才改名正式包；被杀/挂起后可断点续备
        NSString *part=resumeCp[@"part"]?:[dest stringByAppendingString:@".lcuc-part"];
        if(resumeCp[@"overwriteOld"])overwriteOld=resumeCp[@"overwriteOld"];
        __block UIBackgroundTaskIdentifier bgIdent=UIBackgroundTaskInvalid;
        dispatch_async(dispatch_get_main_queue(),^{
            bgIdent=[UIApplication.sharedApplication
                beginBackgroundTaskWithName:@"LCUCBackup" expirationHandler:^{
                    LCUCBackupSubmitBGTask(); // 系统要挂起：checkpoint 已周期落盘，BG 续跑
                    if(bgIdent!=UIBackgroundTaskInvalid){
                        [UIApplication.sharedApplication endBackgroundTask:bgIdent];
                        bgIdent=UIBackgroundTaskInvalid;
                    }
                }];
        });
        NSArray *roots=LCUCBackupRoots();
        // 先估总量查空间：空间不足拷一半的残缺备份最危险（恢复会镜像删数据）
        [prog updateStage:LCUC_L(@"计算总量…") fraction:0 files:0 totalFiles:0
            bytes:0 totalBytes:0 current:nil eta:NO];
        NSDictionary *excl=[resumeCp[@"excl"] isKindOfClass:NSDictionary.class]&&[resumeCp[@"excl"] count]?resumeCp[@"excl"]:LCUCBackupCurrentExclusions(); // 旧 checkpoint excl 空时用当前口径，保证本体旧签名不入包
        if(excl&&!excl[@"sidestore"]){ // 旧 checkpoint 无 SideStore 开关：补当前口径，防旧签名本体入包
            NSMutableDictionary *m=[excl mutableCopy];
            m[@"sidestore"]=@(LCUCEmbeddedSideStore()&&LCUCExcludeSideStoreOn()); excl=m;
        }
        if(excl)LCUC_LOG(@"backup exclusions cache=%d tmp=%d sidestore=%d apps=%lu prefixes=%lu orphans=%lu",
            [excl[@"cache"] boolValue],[excl[@"tmp"] boolValue],[excl[@"sidestore"] boolValue],
            (unsigned long)[excl[@"apps"] count],(unsigned long)[excl[@"prefixes"] count],
            (unsigned long)[excl[@"orphans"] count]);
        for(NSDictionary *o in [excl[@"orphans"] isKindOfClass:NSArray.class]?excl[@"orphans"]:@[])
            LCUC_LOG(@"backup orphan excluded %@ (%@)",o[@"prefix"],o[@"bundleId"]);
        unsigned long long needFiles=0,needBytes=0;
        NSMutableDictionary *cats=[NSMutableDictionary dictionary];
        NSMutableSet *seenInodes=[NSMutableSet set];
        for(NSArray *root in roots)
            LCUCBackupCountRoot(root[0],root[1],part,&needFiles,&needBytes,
                ^(unsigned long long f,unsigned long long b,NSString *cur){
                [prog updateStage:nil fraction:0 files:f totalFiles:0
                    bytes:b totalBytes:0 current:cur eta:NO]; },cats,seenInodes,excl);
        NSMutableArray *rootNameList=[NSMutableArray array];
        for(NSArray *root in roots)[rootNameList addObject:root[0]];
        LCUC_LOG(@"backup composition files=%llu logical=%llu disk=%llu hardlinkDup=%llu apps=%llu appData=%llu tweaks=%llu cacheTmp=%llu settings=%llu appGroup=%llu other=%llu roots=%@",
            needFiles,needBytes,[cats[@"diskBytes"] unsignedLongLongValue],
            [cats[@"hardlinkDupBytes"] unsignedLongLongValue],
            [cats[@"apps"] unsignedLongLongValue],[cats[@"appData"] unsignedLongLongValue],
            [cats[@"tweaks"] unsignedLongLongValue],[cats[@"cacheTmp"] unsignedLongLongValue],
            [cats[@"settings"] unsignedLongLongValue],[cats[@"appGroup"] unsignedLongLongValue],
            [cats[@"other"] unsignedLongLongValue],
            [rootNameList componentsJoinedByString:@","]);
        NSNumber *avail=nil;
        [[NSURL fileURLWithPath:folder] getResourceValue:&avail
            forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
        NSString *failReason=nil;
        // 压缩后体积未知：按原始 70% 粗估预检，写包失败会作废新包、旧备份不动
        if(avail&&needBytes*0.7>[avail unsignedLongLongValue]&&needBytes>64*1024*1024)
            failReason=[NSString stringWithFormat:LCUC_L(@"目标位置空间不足：需要约 %.1f MB，可用约 %.1f MB。"),
                needBytes*0.7/1048576.0,[avail unsignedLongLongValue]/1048576.0];
        LCUCZipWriter *zw=nil;
        unsigned long long files=0,bytes=0;
        NSMutableArray *errors=[NSMutableArray array];
        NSMutableArray *skipped=[NSMutableArray array];
        if(!failReason&&resumeCp){
            // 续备对账：已完成条目源文件变了（size/mtime）就从该条截断重拷
            NSArray *cpEntries=resumeCp[@"entries"]?:@[];
            NSMutableDictionary *rootByName=[NSMutableDictionary dictionary];
            for(NSArray *r in roots)rootByName[r[0]]=r[1];
            NSUInteger keep=cpEntries.count;
            for(NSUInteger i=0;i<cpEntries.count;i++){
                NSDictionary *e=cpEntries[i]; NSString *name=e[@"name"];
                if([name hasSuffix:@"/"]||[name isEqual:@"keychain.json"]||
                   [name isEqual:@"manifest.json"])continue;
                NSArray *parts=[name componentsSeparatedByString:@"/"];
                NSString *rootPath=rootByName[parts.firstObject];
                if(!rootPath){keep=i;break;}
                NSString *src=[rootPath stringByAppendingPathComponent:
                    [[parts subarrayWithRange:NSMakeRange(1,parts.count-1)]
                        componentsJoinedByString:@"/"]];
                struct stat st;
                if(lstat(src.fileSystemRepresentation,&st)!=0||
                   (S_ISREG(st.st_mode)&&((unsigned long long)st.st_size!=
                        [e[@"size"] unsignedLongLongValue]||
                        st.st_mtime!=[e[@"mtime"] longLongValue]))){keep=i;break;}
            }
            NSArray *keepEntries=[cpEntries subarrayWithRange:NSMakeRange(0,keep)];
            unsigned long long keepOffset=keep<cpEntries.count
                ?[cpEntries[keep][@"offset"] unsignedLongLongValue]
                :[resumeCp[@"offset"] unsignedLongLongValue];
            zw=[[LCUCZipWriter alloc] initResumeWithPath:part entries:keepEntries
                                                  offset:keepOffset];
            if(zw){
                NSMutableSet *skipNames=[NSMutableSet set];
                for(NSDictionary *e in keepEntries){
                    [skipNames addObject:e[@"name"]];
                    BOOL isDir=[e[@"name"] hasSuffix:@"/"];
                    BOOL isLink=([e[@"mode"] unsignedIntValue]&0170000)==0120000;
                    if(!isDir&&!isLink){files++;bytes+=[e[@"size"] unsignedLongLongValue];}
                }
                gLCUCBackupSkipNames=skipNames;
                skipped=[(resumeCp[@"skipped"]?:@[]) mutableCopy];
                LCUC_LOG(@"backup resume keep=%lu/%lu files=%llu bytes=%llu",
                    (unsigned long)keep,(unsigned long)cpEntries.count,files,bytes);
            }else failReason=LCUC_L(@"无法在所选位置创建备份包。");
        }else if(!failReason){
            zw=[[LCUCZipWriter alloc] initWithPath:part];
            if(!zw)failReason=LCUC_L(@"无法在所选位置创建备份包。");
        }
        // checkpoint 节流落盘：每 200 文件或 5 秒
        __block NSTimeInterval lastCpAt=0; __block unsigned long long lastCpFiles=0;
        gLCUCBackupCheckpointBlock=^(LCUCZipWriter *w,unsigned long long f,
                                     unsigned long long b,NSMutableArray *sk){
            NSTimeInterval now=NSDate.date.timeIntervalSince1970;
            if(f-lastCpFiles<200&&now-lastCpAt<5)return;
            lastCpAt=now; lastCpFiles=f;
            LCUCBackupSaveCheckpoint(@{@"dest":dest,@"part":part,@"folder":folder,
                @"overwriteOld":overwriteOld?:@[],@"excl":excl?:@{},
                @"entries":[w checkpointEntries],@"offset":@(w.offset),
                @"skipped":sk?:@[],@"created":@(now)});
        };
        NSMutableArray *rootNames=[NSMutableArray array];
        NSDictionary *kc=nil;
        if(!failReason){
            for(NSArray *root in roots){
                [rootNames addObject:root[0]];
                LCUCZipBackupTree(zw,root[1],root[0],part,&files,&bytes,skipped,
                    ^(unsigned long long f,unsigned long long b,NSString *cur){
                    // 压缩占 0-92%，钥匙串/自校验/删旧备份留尾段，进度不假满
                    [prog updateStage:LCUC_L(@"压缩备份中")
                        fraction:LCUCProgressFraction(b,needBytes,NO)*0.92
                        files:f totalFiles:needFiles bytes:b totalBytes:needBytes
                        current:cur eta:YES]; },excl);
            }
            [prog updateStage:LCUC_L(@"导出钥匙串…") fraction:0.93
                files:files totalFiles:needFiles bytes:bytes totalBytes:needBytes
                current:nil eta:NO];
            kc=LCUCKeychainExport();
            NSData *kcd=[NSJSONSerialization dataWithJSONObject:kc options:0 error:nil];
            // 包文件本身 0600（writer 创建时），keychain 条目权限 0600
            if(!kcd||![zw addData:kcd name:@"keychain.json" mode:0100600])
                failReason=LCUC_L(@"钥匙串导出写入失败，备份作废。");
        }
        for(NSDictionary *e in skipped)LCUC_LOG(@"backup skipped %@",LCUCBackupErrText(e));
        if(!failReason){
            NSDictionary *manifest=@{@"format":@"lcuc-lc-backup-1",@"created":@((long long)NSDate.date.timeIntervalSince1970),
                @"plugin":LCUC_VERSION,@"roots":rootNames,@"files":@(files),@"bytes":@(bytes),
                @"errors":@0,@"tmpErrors":@(skipped.count),
                @"skipped":@(skipped.count),
                @"skippedFiles":[[skipped subarrayWithRange:NSMakeRange(0,MIN(skipped.count,(NSUInteger)50))]
                    valueForKey:@"path"],
                @"skippedCritical":@([[skipped valueForKey:@"path"] indexesOfObjectsPassingTest:
                    ^BOOL(NSString *rp,NSUInteger i,BOOL *stop){ return LCUCBackupIsCritical(rp); }].count),
                @"keychainItems":@([kc[@"items"] count]),@"keychainFailed":kc[@"failed"]?:@0,
                @"composition":cats,@"exclusions":excl?:@{}};
            NSData *md=[NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:nil];
            // manifest 最后入包：它在包里才代表备份完整，恢复端靠它对账
            if(!md||![zw addData:md name:@"manifest.json" mode:0100600]||![zw finish])
                failReason=LCUC_L(@"manifest 写入失败，备份作废。");
            // 自校验通过才算成功：覆盖模式下这是删旧备份的前提，校验不过
            // 整份作废、旧备份原样保留，绝不两头空。
            if(!failReason){
                [prog updateStage:LCUC_L(@"自校验中…") fraction:0.95
                    files:files totalFiles:needFiles bytes:bytes totalBytes:needBytes
                    current:nil eta:NO];
                LCUCZipReader *zr=[LCUCZipReader readerWithPath:part];
                NSString *invalid=LCUCZipValidateDirectory(zr,manifest);
                if(invalid)failReason=[NSString stringWithFormat:LCUC_L(@"新备份自校验未通过（%@），已作废。"),invalid];
            }
        }
        gLCUCBackupSkipNames=nil; gLCUCBackupCheckpointBlock=nil;
        if(failReason){
            [zw abort];
            if([fm fileExistsAtPath:part]){
                NSString *bad=[[dest stringByDeletingPathExtension] stringByAppendingString:@"-incomplete.zip"];
                if([fm fileExistsAtPath:bad])bad=[bad stringByAppendingFormat:@"-%d",(int)getpid()];
                [fm moveItemAtPath:part toPath:bad error:nil];
            }
            LCUCBackupClearCheckpoint();
        }else{
            if([fm fileExistsAtPath:dest])[fm removeItemAtPath:dest error:nil];
            if(![fm moveItemAtPath:part toPath:dest error:nil])
                failReason=LCUC_L(@"无法在所选位置创建备份包。");
            else LCUCBackupClearCheckpoint();
        }
        dispatch_async(dispatch_get_main_queue(),^{
            if(bgIdent!=UIBackgroundTaskInvalid){
                [UIApplication.sharedApplication endBackgroundTask:bgIdent];
                bgIdent=UIBackgroundTaskInvalid;
            }
        });
        LCUCBackupNotify(!failReason,failReason?:
            [NSString stringWithFormat:LCUC_L(@"%llu 个文件 · %@"),files,dest.lastPathComponent]);
        // 覆盖收尾：只有走到这里且无 failReason（已自校验）才删旧备份；
        // 空间估算按新旧共存算（avail 未扣旧备份），不够就上面直接失败不删旧。
        if(!failReason&&overwriteOld.count)
            [prog updateStage:LCUC_L(@"删除旧备份…") fraction:0.99
                files:files totalFiles:needFiles bytes:bytes totalBytes:needBytes
                current:nil eta:NO];
        NSArray *overwriteFailed=LCUCBackupFinishOverwrite(folder,overwriteOld,dest,!failReason);
        LCUC_LOG(@"backup %@ files=%llu bytes=%llu errors=%lu skipped=%lu keychain=%lu/%@ dest=%@ overwriteOld=%lu overwriteFailed=%lu",
            failReason?@"FAILED":@"done",files,bytes,(unsigned long)errors.count,
            (unsigned long)skipped.count,(unsigned long)[kc[@"items"] count],kc[@"failed"]?:@0,
            dest.lastPathComponent,(unsigned long)overwriteOld.count,(unsigned long)overwriteFailed.count);
        if(self.backupFinishHook){ // WebDAV：同一进度卡继续上传阶段，不弹本地完成窗
            void (^hook)(BOOL,NSString*,NSString*,id)=self.backupFinishHook;
            self.backupFinishHook=nil;
            NSString *summary=failReason?:[NSString stringWithFormat:
                LCUC_L(@"%llu 个文件 · 原始 %@ → 压缩包 %@"),files,
                [[NSByteCountFormatter new] stringFromByteCount:(long long)bytes],
                [[NSByteCountFormatter new] stringFromByteCount:(long long)
                    [[fm attributesOfItemAtPath:dest error:nil][NSFileSize] unsignedLongLongValue]]];
            if(!failReason&&skipped.count)
                summary=[summary stringByAppendingFormat:LCUC_L(@"\n跳过 %lu 个文件（详见全量日志）。"),
                    (unsigned long)skipped.count];
            dispatch_async(dispatch_get_main_queue(),^{ hook(!failReason,dest,summary,prog); });
            return;
        }
        [prog finish:^{
                if(scoped)[url stopAccessingSecurityScopedResource];
                UIAlertController *done;
                if(failReason){
                    NSString *msg=overwriteOld.count?[failReason stringByAppendingString:LCUC_L(@"\n旧备份未动。")]:failReason;
                    done=[UIAlertController alertControllerWithTitle:LCUC_L(@"备份未完成")
                        message:msg preferredStyle:UIAlertControllerStyleAlert];
                }else{
                    NSString *msg=[NSString stringWithFormat:LCUC_L(@"%llu 个文件 · %.1f MB\n钥匙串 %lu 项%@\n%@\n含账户密码与证书私钥，务必保管好，不要外传。"),
                            files,bytes/1048576.0,(unsigned long)[kc[@"items"] count],
                            [kc[@"failed"] unsignedIntegerValue]
                                ?[NSString stringWithFormat:LCUC_L(@"（%lu 项不可导出，如 SEP 密钥）"),
                                    (unsigned long)[kc[@"failed"] unsignedIntegerValue]]:@"",
                            dest.lastPathComponent];
                    unsigned long long zipSize=[[fm attributesOfItemAtPath:dest error:nil][NSFileSize] unsignedLongLongValue];
                    NSByteCountFormatter *bfmt=[NSByteCountFormatter new];
                    bfmt.countStyle=NSByteCountFormatterCountStyleFile;
                    msg=[msg stringByAppendingFormat:@"\n%@",
                        [NSString stringWithFormat:LCUC_L(@"原始 %@ → 压缩包 %@（节省 %d%%）"),
                            [bfmt stringFromByteCount:(long long)bytes],
                            [bfmt stringFromByteCount:(long long)zipSize],
                            bytes?(int)lround(100.0*(1.0-(double)zipSize/(double)bytes)):0]];
                    unsigned long long otherBytes=[cats[@"tweaks"] unsignedLongLongValue]
                        +[cats[@"settings"] unsignedLongLongValue]
                        +[cats[@"appGroup"] unsignedLongLongValue]
                        +[cats[@"other"] unsignedLongLongValue];
                    msg=[msg stringByAppendingFormat:@"\n%@",
                        [NSString stringWithFormat:LCUC_L(@"构成：App 本体 %@ · App 数据 %@ · 缓存/tmp %@ · 其他 %@"),
                            [bfmt stringFromByteCount:(long long)[cats[@"apps"] unsignedLongLongValue]],
                            [bfmt stringFromByteCount:(long long)[cats[@"appData"] unsignedLongLongValue]],
                            [bfmt stringFromByteCount:(long long)[cats[@"cacheTmp"] unsignedLongLongValue]],
                            [bfmt stringFromByteCount:(long long)otherBytes]]];
                    NSUInteger critSkipped=0;
                    if(skipped.count){
                        NSMutableArray *sl=[NSMutableArray array];
                        for(NSDictionary *e in skipped){
                            if(LCUCBackupIsCritical(e[@"path"]))critSkipped++;
                            if(sl.count<5)[sl addObject:LCUCBackupErrText(e)]; }
                        msg=[msg stringByAppendingFormat:critSkipped
                            ?LCUC_L(@"\n⚠️ 跳过 %lu 个文件（其中 %lu 个关键文件，多次重试仍失败）：\n%@%@")
                            :LCUC_L(@"\n跳过 %lu 个文件（多次重试仍失败）：\n%@%@"),
                            (unsigned long)skipped.count,(unsigned long)critSkipped,
                            [sl componentsJoinedByString:@"\n"],
                            skipped.count>5?LCUC_L(@"\n等，详见全量日志。"):@""];
                    }
                    if(overwriteOld.count&&!overwriteFailed.count)
                        msg=[msg stringByAppendingFormat:LCUC_L(@"\n已覆盖旧备份 %lu 份。"),(unsigned long)overwriteOld.count];
                    else if(overwriteFailed.count)
                        msg=[msg stringByAppendingFormat:LCUC_L(@"\n新备份已完成，但 %lu 份旧备份没删掉：%@。"),
                            (unsigned long)overwriteFailed.count,[overwriteFailed componentsJoinedByString:@"、"]];
                    done=[UIAlertController alertControllerWithTitle:critSkipped?LCUC_L(@"备份完成（有关键文件跳过）")
                        :(overwriteFailed.count?LCUC_L(@"备份完成（旧备份未删净）"):LCUC_L(@"备份完成"))
                        message:msg preferredStyle:UIAlertControllerStyleAlert];
                }
                [done addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                [self presentViewController:done animated:YES completion:nil];
        }];
    });
}
static BOOL LCUCIsZipBackup(NSString *path){
    struct stat st;
    return [path.lowercaseString hasSuffix:@".zip"] &&
        lstat(path.fileSystemRepresentation,&st)==0 && S_ISREG(st.st_mode);
}
- (void)validateBackupFrom:(NSString*)folder scoped:(NSURL*)url scopedOn:(BOOL)scoped{
    // 校验永远只针对最新那个包：选位置则扫最新一份，旧包不验不报；
    // 直接选单个 .zip 就验该包。恢复不受此影响（用户选具体包）。
    struct stat vst;
    BOOL pickedDir=lstat(folder.fileSystemRepresentation,&vst)==0&&S_ISDIR(vst.st_mode);
    if(pickedDir){
        NSString *latest=LCUCBackupLatestInFolder(folder);
        if(!latest){
            if(scoped)[url stopAccessingSecurityScopedResource];
            UIAlertController *bad=[UIAlertController alertControllerWithTitle:LCUC_L(@"没找到备份包")
                message:LCUC_L(@"该位置没有 SideStoreLiveContainerBackup- 开头的备份包。")
                preferredStyle:UIAlertControllerStyleAlert];
            [bad addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
            [(self.navigationController.topViewController?:self) presentViewController:bad animated:YES completion:nil];
            return;
        }
        folder=latest;
    }
    BOOL isZip=LCUCIsZipBackup(folder);
    LCUCZipReader *zr=isZip?[LCUCZipReader readerWithPath:folder]:nil;
    NSDictionary *manifest=isZip?LCUCZipManifest(zr):LCUCBackupManifest(folder);
    LCUCProgressVC *prog=[self presentBackupProgress:LCUC_L(@"正在校验备份")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        unsigned long long mf=[manifest[@"files"] unsignedLongLongValue];
        unsigned long long mb=[manifest[@"bytes"] unsignedLongLongValue];
        [prog updateStage:LCUC_L(@"校验中…") fraction:0 files:0 totalFiles:mf
            bytes:0 totalBytes:mb current:nil eta:NO];
        LCUCBackupProgress vprog=^(unsigned long long f,unsigned long long b,NSString *cur){
            [prog updateStage:nil fraction:LCUCProgressFraction(b,mb,NO)*0.98
                files:f totalFiles:mf bytes:b totalBytes:mb current:cur eta:YES]; };
        NSString *invalid=!manifest?LCUC_L(@"不是有效的备份")
            :(isZip?LCUCZipValidate(zr,manifest,vprog)
                   :LCUCBackupValidateP(folder,manifest,vprog));
        [prog finish:^{
            if(scoped)[url stopAccessingSecurityScopedResource];
                NSDateFormatter *vdf=[NSDateFormatter new]; vdf.dateFormat=@"yyyy-MM-dd HH:mm";
                NSString *vwhen=manifest?[vdf stringFromDate:[NSDate dateWithTimeIntervalSince1970:
                    [manifest[@"created"] doubleValue]]]:@"";
                NSString *vhead=[NSString stringWithFormat:LCUC_L(@"校验的是最新包：%@（%@）\n"),
                    folder.lastPathComponent,vwhen];
                NSString *vmsg=invalid;
                if(!vmsg){
                    vmsg=[NSString stringWithFormat:LCUC_L(@"%llu 个文件 · %.1f MB，钥匙串 %llu 项，可放心恢复。"),
                        [manifest[@"files"] unsignedLongLongValue],
                        [manifest[@"bytes"] unsignedLongLongValue]/1048576.0,
                        [manifest[@"keychainItems"] unsignedLongLongValue]];
                    if(isZip)vmsg=[vmsg stringByAppendingFormat:LCUC_L(@"\n原始 %@ → 压缩包 %@"),
                        [[NSByteCountFormatter new] stringFromByteCount:(long long)[manifest[@"bytes"] unsignedLongLongValue]],
                        [[NSByteCountFormatter new] stringFromByteCount:(long long)[[NSFileManager.defaultManager attributesOfItemAtPath:folder error:nil][NSFileSize] unsignedLongLongValue]]];
                    if([manifest[@"skipped"] unsignedLongLongValue])
                        vmsg=[vmsg stringByAppendingFormat:LCUC_L(@"\n这份备份跳过了 %llu 个文件（恢复后缺这几个）。"),
                            [manifest[@"skipped"] unsignedLongLongValue]];
                    vmsg=[vmsg stringByAppendingString:LCUCExclusionSummary(manifest)?:@""];
                }
                UIAlertController *ac=[UIAlertController
                    alertControllerWithTitle:invalid?LCUC_L(@"备份不完整"):LCUC_L(@"备份完整 ✓")
                    message:[vhead stringByAppendingString:vmsg]
                    preferredStyle:UIAlertControllerStyleAlert];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                [self cleanupPendingTemp];
                [self presentViewController:ac animated:YES completion:nil];
        }];
    });
}
- (void)confirmRestoreFrom:(NSString*)folder scoped:(NSURL*)url scopedOn:(BOOL)scoped{
    BOOL isZip=LCUCIsZipBackup(folder);
    LCUCZipReader *zr=isZip?[LCUCZipReader readerWithPath:folder]:nil;
    NSDictionary *manifest=isZip?LCUCZipManifest(zr):LCUCBackupManifest(folder);
    if(!manifest){
        [self cleanupPendingTemp];
        if(scoped)[url stopAccessingSecurityScopedResource];
        UIAlertController *bad=[UIAlertController alertControllerWithTitle:LCUC_L(@"不是有效的备份")
            message:LCUC_L(@"请选择备份包 .zip（旧版备份文件夹亦可）。")
            preferredStyle:UIAlertControllerStyleAlert];
        [bad addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:bad animated:YES completion:nil];
        return;
    }
    // 恢复前先全量对账（文件数/字节/根目录/钥匙串条数），残缺备份直接拒绝：
    // 镜像恢复会把当前数据删成残缺备份的样子，校验必须在动任何文件之前。
    LCUCProgressVC *prog=[self presentBackupProgress:LCUC_L(@"正在校验备份")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        unsigned long long mf=[manifest[@"files"] unsignedLongLongValue];
        unsigned long long mb=[manifest[@"bytes"] unsignedLongLongValue];
        [prog updateStage:LCUC_L(@"校验中…") fraction:0 files:0 totalFiles:mf
            bytes:0 totalBytes:mb current:nil eta:NO];
        LCUCBackupProgress vprog=^(unsigned long long f,unsigned long long b,NSString *cur){
            [prog updateStage:nil fraction:LCUCProgressFraction(b,mb,NO)*0.98
                files:f totalFiles:mf bytes:b totalBytes:mb current:cur eta:YES]; };
        NSString *invalid=isZip?LCUCZipValidate(zr,manifest,vprog)
                               :LCUCBackupValidateP(folder,manifest,vprog);
        [prog finish:^{
                if(invalid){
                    [self cleanupPendingTemp];
                    if(scoped)[url stopAccessingSecurityScopedResource];
                    UIAlertController *bad=[UIAlertController alertControllerWithTitle:LCUC_L(@"备份不完整，已拒绝恢复")
                        message:invalid preferredStyle:UIAlertControllerStyleAlert];
                    [bad addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                    [self presentViewController:bad animated:YES completion:nil];
                    return;
                }
                NSDateFormatter *df=[NSDateFormatter new];
                df.dateFormat=@"yyyy-MM-dd HH:mm";
                NSString *when=[df stringFromDate:[NSDate dateWithTimeIntervalSince1970:
                    [manifest[@"created"] doubleValue]]];
                NSString *rmsg=[NSString stringWithFormat:LCUC_L(@"备份于 %@（插件 %@）：%llu 个文件 · %.1f MB，钥匙串 %llu 项%@。\n将覆盖当前全部设置、App、插件与缓存，当前数据会被替换。恢复后 LiveContainer 会自动退出，重新打开即生效。"),
                        when,manifest[@"plugin"]?:@"?",
                        [manifest[@"files"] unsignedLongLongValue],
                        [manifest[@"bytes"] unsignedLongLongValue]/1048576.0,
                        [manifest[@"keychainItems"] unsignedLongLongValue],
                        [manifest[@"keychainFailed"] unsignedLongLongValue]
                            ?[NSString stringWithFormat:LCUC_L(@"（备份时 %llu 项不可导出）"),
                                [manifest[@"keychainFailed"] unsignedLongLongValue]]:@""];
                if([manifest[@"skipped"] unsignedLongLongValue])
                    rmsg=[rmsg stringByAppendingFormat:LCUC_L(@"\n⚠️ 这份备份跳过了 %llu 个文件，恢复后缺这几个。"),
                        [manifest[@"skipped"] unsignedLongLongValue]];
                rmsg=[rmsg stringByAppendingString:LCUCExclusionSummary(manifest)?:@""];
                UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"恢复备份？")
                    message:rmsg preferredStyle:UIAlertControllerStyleAlert];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"恢复并退出") style:UIAlertActionStyleDestructive
                    handler:^(UIAlertAction *a){ [self runRestoreFrom:folder scoped:url scopedOn:scoped]; }]];
                [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel
                    handler:^(UIAlertAction *a){ [self cleanupPendingTemp];
                        if(scoped)[url stopAccessingSecurityScopedResource]; }]];
                [self presentViewController:ac animated:YES completion:nil];
        }];
    });
}
- (void)runRestoreFrom:(NSString*)folder scoped:(NSURL*)url scopedOn:(BOOL)scoped{
    LCUCProgressVC *prog=[self presentBackupProgress:LCUC_L(@"正在恢复")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        unsigned long long files=0,bytes=0; NSMutableArray *errors=[NSMutableArray array];
        NSArray *curRoots=LCUCBackupRoots();
        NSMutableArray *curNames=[NSMutableArray array];
        NSMutableDictionary *curByName=[NSMutableDictionary dictionary];
        for(NSArray *r in curRoots){[curNames addObject:r[0]];curByName[r[0]]=r[1];}
        BOOL isZip=LCUCIsZipBackup(folder);
        LCUCZipReader *zr=isZip?[LCUCZipReader readerWithPath:folder]:nil;
        NSDictionary *manifest=isZip?LCUCZipManifest(zr):LCUCBackupManifest(folder);
        NSArray *backupNames=[manifest[@"roots"] isKindOfClass:NSArray.class]
            ? manifest[@"roots"] : @[];
        // 两个备份根映射到同一当前根时（如新装只剩一个 AppGroup）不做镜像
        // 删除：后恢复的根会把先恢复的当垃圾删掉。合并恢复、宁可留垃圾。
        NSMutableDictionary *mapCount=[NSMutableDictionary dictionary];
        NSMutableDictionary *mapping=[NSMutableDictionary dictionary];
        for(NSString *bName in backupNames){
            NSString *mapped=LCUCBackupMapRoot(bName,curNames);
            if(!mapped||!curByName[mapped]){
                [errors addObject:@{@"path":bName,@"stage":@"map-root",@"errno":@0,
                    @"reason":LCUC_L(@"当前容器没有对应的恢复位置")}];
                continue;
            }
            mapping[bName]=mapped;
            mapCount[mapped]=@([mapCount[mapped] unsignedIntegerValue]+1);
        }
        unsigned long long mf=[manifest[@"files"] unsignedLongLongValue];
        unsigned long long mb=[manifest[@"bytes"] unsignedLongLongValue];
        // 恢复空间预检：备份比当前数据大多少就至少要多少空闲，不够拒绝、
        // 不动现有数据（中途失败+镜像删除会把 LC 弄残缺）
        unsigned long long curFiles=0,curBytes=0;
        for(NSArray *r in curRoots)LCUCBackupCountTreeP(r[1],folder,&curFiles,&curBytes,nil,nil);
        NSNumber *avail=[NSFileManager.defaultManager
            attributesOfFileSystemForPath:NSHomeDirectory() error:nil][NSFileSystemFreeSize];
        unsigned long long needMore=mb>curBytes?mb-curBytes:0;
        if(avail&&needMore>[avail unsignedLongLongValue]){
            [prog finish:^{
                if(scoped)[url stopAccessingSecurityScopedResource];
                UIAlertController *bad=[UIAlertController alertControllerWithTitle:LCUC_L(@"空间不足，未恢复")
                    message:[NSString stringWithFormat:LCUC_L(@"恢复还差约 %.0f MB 空闲空间，当前数据未改动。清理空间后重试。"),
                        (needMore-[avail unsignedLongLongValue])/1048576.0]
                    preferredStyle:UIAlertControllerStyleAlert];
                [bad addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
                [self presentViewController:bad animated:YES completion:nil];
            }];
            return;
        }
        [prog updateStage:LCUC_L(@"恢复中") fraction:0 files:0 totalFiles:mf
            bytes:0 totalBytes:mb current:nil eta:NO];
        NSMutableArray *restoredRoots=[NSMutableArray array];
        if(isZip){
            LCUCZipRestore(zr,manifest,curByName,mapping,mapCount,folder,&files,&bytes,errors,restoredRoots,
                ^(unsigned long long f,unsigned long long b,NSString *cur){
                [prog updateStage:LCUC_L(@"恢复中")
                    fraction:LCUCProgressFraction(b,mb,NO)*0.92
                    files:f totalFiles:mf bytes:b totalBytes:mb current:cur eta:YES]; });
        }
        for(NSString *bName in isZip?@[]:backupNames){
            NSString *mapped=mapping[bName]; if(!mapped)continue;
            NSString *src=[folder stringByAppendingPathComponent:bName];
            if(![NSFileManager.defaultManager fileExistsAtPath:src])continue;
            NSUInteger errBefore=errors.count;
            gLCUCRestoreSkipSideStore=LCUCBackupSkipSideStoreOnRestore(
                [manifest[@"exclusions"] isKindOfClass:NSDictionary.class]
                    ?manifest[@"exclusions"]:nil);
            LCUCBackupCopyTreeR(src,curByName[mapped],folder,bName,&files,&bytes,errors,nil,
                ^(unsigned long long f,unsigned long long b,NSString *cur){
                [prog updateStage:LCUC_L(@"恢复中")
                    fraction:LCUCProgressFraction(b,mb,NO)*0.92
                    files:f totalFiles:mf bytes:b totalBytes:mb current:cur eta:YES]; });
            // 该根有拷贝失败绝不镜像删除：删掉的可能是没拷回来的唯一副本
            if(errors.count>errBefore)
                LCUC_LOG(@"restore root %@ copy errors, mirror delete skipped",bName);
            else if([mapCount[mapped] unsignedIntegerValue]==1)
                LCUCBackupMirrorDeleteExcl(src,curByName[mapped],folder,bName,manifest[@"exclusions"],mapping);
            else LCUC_LOG(@"restore root %@ -> %@ shared target, mirror delete skipped",bName,mapped);
            [restoredRoots addObject:@[mapped,curByName[mapped]]];
        }
        [prog updateStage:LCUC_L(@"同步设置…") fraction:0.94
            files:files totalFiles:mf bytes:bytes totalBytes:mb current:nil eta:NO];
        NSUInteger prefs=LCUCBackupSyncPrefs(restoredRoots);
        [prog updateStage:LCUC_L(@"导入钥匙串…") fraction:0.97
            files:files totalFiles:mf bytes:bytes totalBytes:mb current:nil eta:NO];
        NSUInteger kcOk=0,kcFail=0,kcFallback=0;
        NSData *kcd=isZip?[zr dataForEntry:[zr entryNamed:@"keychain.json"] maxSize:64*1024*1024]
            :[NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"keychain.json"]];
        if(kcd){
            id dump=[NSJSONSerialization JSONObjectWithData:kcd options:0 error:nil];
            if([dump isKindOfClass:NSDictionary.class]){
                NSDictionary *r=LCUCKeychainImport(dump);
                kcOk=[r[@"ok"] unsignedIntegerValue]; kcFail=[r[@"failed"] unsignedIntegerValue];
                kcFallback=[r[@"fallback"] unsignedIntegerValue];
            }else kcFail=1;
        }
        for(NSDictionary *e in errors)LCUC_LOG(@"restore FAILED file %@",LCUCBackupErrText(e));
        LCUC_LOG(@"restore done files=%llu bytes=%llu errors=%lu prefs=%lu keychain=%lu/%lu fallback=%lu",
            files,bytes,(unsigned long)errors.count,(unsigned long)prefs,
            (unsigned long)kcOk,(unsigned long)kcFail,(unsigned long)kcFallback);
        [prog finish:^{
            [self cleanupPendingTemp];
            if(scoped)[url stopAccessingSecurityScopedResource];
                UIAlertController *done=[UIAlertController alertControllerWithTitle:
                    errors.count?LCUC_L(@"恢复完成（有失败）"):LCUC_L(@"恢复完成")
                    message:[NSString stringWithFormat:LCUC_L(@"%llu 个文件已恢复%@，钥匙串 %lu 项%@%@。点好退出 LiveContainer，重新打开即与备份时一致。%@"),
                        files,errors.count?[NSString stringWithFormat:LCUC_L(@"，%lu 个失败"),
                            (unsigned long)errors.count]:@"",
                        (unsigned long)kcOk,
                        kcFail?[NSString stringWithFormat:LCUC_L(@"，%lu 项失败"),(unsigned long)kcFail]:@"",
                        kcFallback?[NSString stringWithFormat:LCUC_L(@"（%lu 项退到默认组）"),
                            (unsigned long)kcFallback]:@"",
                        errors.count?LCUC_L(@"\n失败项可重新打开后再次恢复同一份备份重试。"):@""]
                    preferredStyle:UIAlertControllerStyleAlert];
                [done addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleDefault
                    handler:^(UIAlertAction *a){ exit(0); }]];
                [self presentViewController:done animated:YES completion:nil];
        }];
    });
}
- (void)chooseFullLogRedacted:(void(^)(BOOL))done{
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"全量日志")
        message:LCUC_L(@"发给开发者建议用脱敏版") preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"脱敏") style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *a){ if(done)done(YES); }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"不脱敏") style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *a){ if(done)done(NO); }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    UIViewController *top=self.navigationController.topViewController?:self;
    ac.popoverPresentationController.sourceView=top.view;
    ac.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(top.view.bounds),CGRectGetMidY(top.view.bounds),1,1);
    ac.popoverPresentationController.permittedArrowDirections=0;
    [top presentViewController:ac animated:YES completion:nil];
}
- (void)showFullLogOptions{
    __weak typeof(self) ws=self;
    LCUCListVC *vc=[LCUCListVC new]; vc.title=LCUC_L(@"全量日志");
    vc.sections=@[
      @{@"title":LCUC_L(@"全量日志"),@"desc":LCUC_L(@"含状态快照与全部记录，杀后台也保留；超过 1MB 自动替换旧日志"),@"rows":@[
        @{@"icon":@"doc.text",@"color":UIColor.systemBlueColor,@"title":LCUC_L(@"查看"),
          @"chevron":@YES,@"action":^{ [ws showFullLogViewer]; }},
        @{@"icon":@"doc.on.doc",@"color":UIColor.systemGreenColor,@"title":LCUC_L(@"复制"),
          @"action":^{ [ws chooseFullLogRedacted:^(BOOL red){
              [ws withFullLogText:red done:^(NSString *t){
                  UIPasteboard.generalPasteboard.string=t;
                  id top=ws.navigationController.topViewController;
                  if([top respondsToSelector:@selector(showFeedback:)])
                      [top performSelector:@selector(showFeedback:) withObject:LCUC_L(@"已复制")]; }]; }]; }},
        @{@"icon":@"square.and.arrow.up",@"color":UIColor.systemIndigoColor,@"title":LCUC_L(@"导出文件"),
          @"action":^{ [ws chooseFullLogRedacted:^(BOOL red){ [ws exportFullLog:red]; }]; }},
      ]}];
    [self.navigationController pushViewController:vc animated:YES];
}
- (void)exportFullLog:(BOOL)redacted{
    [self withFullLogText:redacted done:^(NSString *t){
        NSString *dir=[LCUCFullLogDir() stringByAppendingPathComponent:@"export"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        for(NSString *old in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]?:@[])
            [NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:old] error:nil]; // 只留最新一份导出
        NSString *path=[dir stringByAppendingPathComponent:LCUCFullLogExportName(redacted,NSDate.date)];
        [t writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        UIActivityViewController *share=[[UIActivityViewController alloc]
            initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
        share.popoverPresentationController.sourceView=self.view;
        share.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);
        share.popoverPresentationController.permittedArrowDirections=0;
        [self presentViewController:share animated:YES completion:nil];
    }];
}
- (void)showFullLogViewer{
    UIViewController *vc=[UIViewController new]; vc.title=LCUC_L(@"全量日志");
    vc.view.backgroundColor=LCUCPageBackground();
    UITextView *tv=[[UITextView alloc] initWithFrame:vc.view.bounds];
    tv.editable=NO; tv.font=[UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    tv.textColor=LCUCColorRowTitle(); tv.backgroundColor=LCUCPageBackground();
    tv.textContainerInset=UIEdgeInsetsMake(16,12,32,12);
    tv.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [vc.view addSubview:tv];
    __weak UITextView *wtv=tv;
    vc.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LCUC_L(@"复制")
        style:UIBarButtonItemStylePlain target:self action:@selector(copyFullLogFromViewer:)];
    vc.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever;
    [self.navigationController pushViewController:vc animated:YES];
    [self withFullLogText:YES done:^(NSString *t){ wtv.text=t.length?t:LCUC_L(@"尚无全量日志记录。"); }];
}
- (void)copyFullLogFromViewer:(UIBarButtonItem*)item{
    [self chooseFullLogRedacted:^(BOOL red){
        [self withFullLogText:red done:^(NSString *t){ UIPasteboard.generalPasteboard.string=t; }]; }];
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
    NSDictionary *boundNow=SafeDict(LCUCDetectValue(kBindings));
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
                if(repo.length){NSMutableDictionary *b=[SafeDict(LCUCDetectValue(kBindings)) mutableCopy];
                    b[app[@"bundleId"]]=repo; LCUCDetectSet(kBindings,b);
                    NSMutableDictionary *rej=[SafeDict(LCUCDetectValue(kHintRejected)) mutableCopy];
                    [rej removeObjectForKey:app[@"bundleId"]]; LCUCDetectSet(kHintRejected,rej);
                    NSMutableDictionary *cd=[SafeDict(LCUCDetectValue(kCandidates)) mutableCopy];
                    [cd removeObjectForKey:app[@"bundleId"]]; LCUCDetectSet(kCandidates,cd);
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
    if(sg.tag==4){LCUCDetectSet(kScope,@(sg.selectedSegmentIndex));LCUCBGSubmitRequest();}
    else if(sg.tag==11){LCUCDetectSet(kBadgeStyle,@(sg.selectedSegmentIndex));
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];}
    [UD() synchronize]; [self reload];
}
- (void)toggle:(UISwitch*)sw{
    LCUCDetectSet(kEnabled,@(sw.on)); [UD() synchronize];
    if(sw.on){LCUCBGSubmitRequest();MaybeAutoCheck(LCUC_L(@"启用检测"),^{ [self reload]; });}
    else{LCUCBGAbort(@"disabled in settings",NO);LCUCBGSubmitRequest();SyncAppBadge();}
    [self reload];
}
- (void)toggleLocal:(UISwitch*)sw{LCUCDetectSet(kLocalCheck,@(sw.on));[UD() synchronize];[self reload];}
- (void)toggleBuiltin:(UISwitch*)sw{LCUCDetectSet(kBuiltinSources,@(sw.on));[UD() synchronize];[self reload];}
- (void)toggleNotify:(UISwitch*)sw{LCUCDetectSet(kNotify,@(sw.on));[UD() synchronize];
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
            if([key isEqualToString:kInterval])LCUCDetectSet(kInterval,vals[i]); // guest 读共享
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
            if([key isEqualToString:kInterval]){LCUCBGSubmitRequest();MaybeAutoCheck(LCUC_L(@"间隔变更"),^{ [self reload]; });}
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
    NSArray *extra=SafeArray(LCUCDetectValue(kExtraSources));
    NSArray *disabled=SafeArray(LCUCDetectValue(kDisabledSources));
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
                LCUCDetectSet(kDisabledSources,d);[self reload];}]];
        [pick addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        pick.popoverPresentationController.sourceView=self.view;pick.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);pick.popoverPresentationController.permittedArrowDirections=0;
        [self presentViewController:pick animated:YES completion:nil];}]];
    if(extra.count)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"删除全部额外源") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        LCUCDetectRemove(kExtraSources);[self reload];}]];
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
            NSMutableArray *arr=[SafeArray(LCUCDetectValue(kExtraSources)) mutableCopy];
            if(![arr containsObject:u])[arr addObject:u];
            LCUCDetectSet(kExtraSources,arr);
            NSMutableArray *dis=[SafeArray(LCUCDetectValue(kDisabledSources)) mutableCopy];
            if([dis containsObject:u]){[dis removeObject:u];LCUCDetectSet(kDisabledSources,dis);}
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
    // 唯一忽略汇总：App 忽略 + 版本忽略，分别标注、分别取消
    NSArray *entries=LCUCUnifiedIgnoreEntriesNow();
    NSMutableString *msg=[NSMutableString string];
    if(!entries.count)[msg appendString:LCUC_L(@"（无忽略项）")];
    for(NSDictionary *e in entries){
        if([e[@"type"] isEqualToString:@"app"])
            [msg appendFormat:LCUC_L(@"%@（App 忽略）\n"),e[@"appName"]];
        else
            [msg appendFormat:LCUC_L(@"%@（版本忽略 %@）\n"),e[@"appName"],
                LCUCShortVersionForDisplay(e[@"version"])];
    }
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:LCUC_L(@"忽略列表") message:msg preferredStyle:UIAlertControllerStyleAlert];
    for(NSDictionary *e in entries){
        NSString *bid=e[@"bid"]; BOOL isApp=[e[@"type"] isEqualToString:@"app"];
        NSString *title=isApp?[NSString stringWithFormat:LCUC_L(@"取消 App 忽略：%@"),e[@"appName"]]
                             :[NSString stringWithFormat:LCUC_L(@"恢复提醒：%@ %@"),e[@"appName"],
                                 LCUCShortVersionForDisplay(e[@"version"])];
        [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            if(isApp){ // 取消后按状态回绑定页对应区
                NSMutableDictionary *cd=[SafeDict(LCUCDetectValue(kCandidates)) mutableCopy];
                NSMutableDictionary *ce=[SafeDict(cd[bid]) mutableCopy];
                [ce removeObjectForKey:@"ignored"]; // 保留 handled/handledRepos：回待确定且防高置信自动绑回
                cd[bid]=ce;
                LCUCDetectSet(kCandidates,cd);
            }else{
                NSMutableDictionary *m=[IgnoredVersions() mutableCopy]; [m removeObjectForKey:bid];
                LCUCDetectSet(kIgnored,m);
            }
            [UD() synchronize];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
            CheckUpdates(YES,@"手动",^{ [self reload]; });}]];
    }
    if(entries.count)[ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"全部恢复提醒") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        LCUCDetectRemove(kIgnored);
        NSMutableDictionary *cd=[SafeDict(LCUCDetectValue(kCandidates)) mutableCopy];
        for(NSString *bid in cd.allKeys){
            NSMutableDictionary *ce=[SafeDict(cd[bid]) mutableCopy];
            if(LCUCBoolFlag(ce,@"ignored")){
                [ce removeObjectForKey:@"ignored"]; cd[bid]=ce; // 同上保留 handled 防自动绑回
            }
        }
        LCUCDetectSet(kCandidates,cd); [UD() synchronize];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
        CheckUpdates(YES,@"手动",^{ [self reload]; });}]];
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
    if(ip.section==1&&ip.row==0&&gUpdates.count){
        StartUpdateQueue(SortedUpdates());
        return;
    }
    if(ip.section==1&&ip.row-1>=0&&ip.row-1<(NSInteger)SortedUpdates().count){
        LCUCUpdate *up=SortedUpdates()[ip.row-1];
        [LCUCBadgeHandler.shared showMenuForBid:up.bundleId];
        return;
    }
    NSInteger item=[self itemForIndexPath:ip];
    if(item==103){ // 仅测试：连点版本号5次（2秒窗口）弹调试窗
        NSTimeInterval now=NSDate.date.timeIntervalSince1970;
        if(now-self.lastVersionTapAt>2)self.versionTapCount=0;
        self.lastVersionTapAt=now;
        if(++self.versionTapCount>=5){ self.versionTapCount=0; [self showTestDebugWindow]; }
        return;
    }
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
    if(item==31)[self showBackupOptions];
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
// guest 形象诊断：区分读不到设置 / 文件不可达 / 已刷新，同一结论只记一次防刷屏。
// 日志走本体 Documents（LCUCDocuments 已反推），本体设置里能看到 guest 的记录。
static void LCUCGuestPetDiag(NSString *when){
    if(!LCUCIsGuestProcess())return;
    NSInteger style=FloatStyle();
    NSString *mode=LCUCSharedOrUDString(kLCUCStyle8Mode);
    NSString *tid=LCUCSharedOrUDString(kLCUCSelectedThemeId);
    NSString *folder=LCUCSharedOrUDString(kLCUCThemeFolder);
    NSString *anim=SafeString(SharedOrUD(kAnimSelected));
    NSString *verdict=@"ok";
    NSString *detail=@"";
    if(style==8){
        if(![mode isEqual:@"theme"]||!tid.length)verdict=@"settings-missing";
        else if(!LCUCSelectedPermittedThemeId()){verdict=@"folder-mismatch";
            detail=[NSString stringWithFormat:@"dir=%@ localFolder=%@",LCUCThemeDirectory(),
                    LCUCSharedThemeStore().localEntry[@"folder"]?:@"-"];}
        else if(![LCUCSharedThemeStore() loadInstalledSnapshotForThemeId:tid error:nil]){
            verdict=@"file-unreachable";
            detail=[NSString stringWithFormat:@"storeRoot=%@",LCUCSharedThemeStore().animCacheRootDir?:@"-"];}
    }else if(style==6){
        NSArray *parts=[anim componentsSeparatedByString:@":"];
        if(parts.count!=2)verdict=@"settings-missing";
        else{
            NSString *path=AnimFilePath(AnimProjectFromKey(parts[0]),parts[1]);
            if(!path||![NSFileManager.defaultManager fileExistsAtPath:path]){
                verdict=@"file-unreachable"; detail=[NSString stringWithFormat:@"animPath=%@",path?:@"-"];}
        }
    }else if(style==5){
        NSString *path=FloatCustomCachePath();
        if(!path||![NSFileManager.defaultManager fileExistsAtPath:path]){
            verdict=@"file-unreachable"; detail=[NSString stringWithFormat:@"customPath=%@",path?:@"-"];}
    }else verdict=@"default-selected";
    NSString *key=[NSString stringWithFormat:@"%ld|%@|%@|%@|%@|%@|%@",
        (long)style,verdict,mode?:@"",tid?:@"",folder?:@"",anim?:@"",detail];
    static NSString *lastKey;
    if([key isEqual:lastKey])return;
    lastKey=[key copy];
    LCUC_LOG(@"guest pet diag when=%@ style=%ld verdict=%@ sharedStyle=%@ udStyle=%@ mode=%@ tid=%@ folder=%@ anim=%@ docs=%@ %@",
        when,(long)style,verdict,LCUCSharedValue(kFloatStyle)?:@"-",[UD() objectForKey:kFloatStyle]?:@"-",
        mode?:@"-",tid?:@"-",folder?:@"-",anim?:@"-",LCUCDocuments()?:@"-",detail);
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
static NSArray *gDoraemonFrames; static BOOL gDoraemonBuilding=NO;
// 72 帧预绘制缓存复用（4 段动作），播放零绘制。首装只同步画首帧上屏，
// 其余 71 帧后台补齐再换帧序列——旧版主线程同步画满 72 帧，打开 App 卡一拍。
static NSArray<UIImage*> *DoraemonFrames(void){
    if(gDoraemonFrames)return gDoraemonFrames;
    UIImage *first=DoraemonFrame(0,72);
    if(!gDoraemonBuilding){
        gDoraemonBuilding=YES;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSDate *t0=NSDate.date;
            NSMutableArray *out=[NSMutableArray arrayWithCapacity:72];
            for(NSInteger i=0;i<72;i++){UIImage *f=DoraemonFrame(i,72); if(f)[out addObject:f];}
            dispatch_async(dispatch_get_main_queue(),^{
                gDoraemonFrames=[out copy]; gDoraemonBuilding=NO;
                LCUC_LOG(@"pet load doraemon frames=%lu built in %.0fms",(unsigned long)out.count,
                         [NSDate.date timeIntervalSinceDate:t0]*1000);
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
            });
        });
    }
    return first?@[first]:@[];
}

// ---- 前台 owner（0.9.19 根因修复）----
// LC 源码实锤：多任务 guest scene settings.foreground 恒 YES（AppSceneViewController/
// Decorated didUpdateFromSettings），切换只 bringSubviewToFront + minimize 隐藏，
// guest 不收 DidBecomeActive/ResignActive，靠激活时间认领必然时行时不行。
// LCFloatingMenu 借鉴：每 guest 场景内 overlay 靠合成遮挡天然只显当前页。
// 本插件：host 100ms 判定 VirtualWindowsHostView 最前可见 Decorated 窗口
// （appSceneVC.pid=LiveProcess pid），写专用小文件 + Darwin 通知，guest 即时跟随；
// host 宠物压到多任务层之下自然遮挡。owner 过期回退旧认领，绝不全藏。
static NSString *LCUCFrontOwnerPath(void){
    NSString *docs=LCUCDocuments();
    return docs?[LCUCPluginRoot(docs) stringByAppendingPathComponent:@"config/pet-front.txt"]:nil;
}
static void LCUCFrontOwnerRead(NSInteger *pid,NSString **uuid,NSTimeInterval *at){
    *pid=0; *uuid=nil; *at=0;
    NSString *path=LCUCFrontOwnerPath(); if(!path)return;
    NSString *txt=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSArray *parts=[txt componentsSeparatedByString:@"|"];
    if(parts.count>=3){ *pid=[parts[0] integerValue]; *uuid=parts[1]; *at=[parts[2] doubleValue]; }
}
static void LCUCFrontOwnerWrite(NSInteger pid,NSString *uuid){
    NSString *path=LCUCFrontOwnerPath(); if(!path)return;
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *txt=[NSString stringWithFormat:@"%ld|%@|%.3f",(long)pid,uuid?:@"",
                   NSDate.date.timeIntervalSince1970];
    [txt writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.lcuc.petFrontChanged"),NULL,NULL,true);
}
static UIView *LCUCFindVirtualHostView(UIView *root,int depth){
    if(!root||depth<0)return nil;
    if([NSStringFromClass(root.class) hasSuffix:@"VirtualWindowsHostView"])return root;
    for(UIView *v in root.subviews){
        UIView *found=LCUCFindVirtualHostView(v,depth-1);
        if(found)return found;
    }
    return nil;
}
static UIView *LCUCVirtualHostView(void){
    static __weak UIView *cached;
    if(cached&&cached.window)return cached;
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes){
        if(![scene isKindOfClass:UIWindowScene.class])continue;
        for(UIWindow *w in ((UIWindowScene*)scene).windows){
            UIView *found=LCUCFindVirtualHostView(w,8);
            if(found){cached=found;return found;}
        }
    }
    cached=nil; return nil;
}
// host 判定最前 guest：VirtualWindowsHostView 子视图最后可见者（LC handleStatusBarTap 同口径）
static NSDictionary *LCUCFrontGuestInfo(void){
    UIView *host=LCUCVirtualHostView(); if(!host)return nil;
    for(UIView *v in host.subviews.reverseObjectEnumerator){
        if(v.hidden||v.alpha<0.1)continue;
        id delegate=nil;
        @try{
            SEL sel=NSSelectorFromString(@"_viewDelegate");
            if([v respondsToSelector:sel])
                delegate=((id(*)(id,SEL))[v methodForSelector:sel])(v,sel);
        }@catch(NSException *e){}
        if(!delegate||![NSStringFromClass([delegate class]) containsString:@"DecoratedAppSceneViewController"])continue;
        id appVC=nil; NSInteger pid=0; NSString *uuid=nil,*bundle=nil;
        @try{ appVC=[delegate valueForKey:@"appSceneVC"]; }@catch(NSException *e){}
        @try{ pid=[[appVC valueForKey:@"pid"] integerValue]; }@catch(NSException *e){}
        @try{ bundle=[appVC valueForKey:@"bundleId"]; }@catch(NSException *e){}
        @try{ uuid=[delegate valueForKey:@"dataUUID"]; }@catch(NSException *e){}
        if(!uuid.length){ @try{ uuid=[appVC valueForKey:@"dataUUID"]; }@catch(NSException *e){} }
        return @{@"pid":@(pid),@"uuid":uuid?:@"",@"bundle":bundle?:@""};
    }
    return nil;
}
static NSString *LCUCMyGuestUUID(void){
    @try{
        SEL sel=NSSelectorFromString(@"lcGuestAppId");
        if([NSUserDefaults respondsToSelector:sel]){
            id v=((id(*)(id,SEL))[NSUserDefaults methodForSelector:sel])(NSUserDefaults.class,sel);
            if([v isKindOfClass:NSString.class])return v;
        }
    }@catch(NSException *e){}
    return nil;
}
static void LCUCFrontDarwinCallback(CFNotificationCenterRef c,void *o,CFStringRef n,const void *obj,CFDictionaryRef i){
    dispatch_async(dispatch_get_main_queue(),^{
        // 防新旧两份 dylib 混装：旧版 LCUCManager 类先注册时，
        // NSClassFromString 拿到的是没有 petFrontTick 的旧类，直接 perform 会崩。
        @try{
            id mgr=[NSClassFromString(@"LCUCManager") performSelector:@selector(shared)];
            if([mgr respondsToSelector:@selector(petFrontTick)])
                [mgr performSelector:@selector(petFrontTick)];
        }@catch(NSException *e){}
    });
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
@property NSUInteger floatPeekGeneration;
@property NSTimer *petClaimTimer,*petFrontTimer;
@property BOOL floatHiddenByClaim;
@property NSTimeInterval petActiveAt; // 本进程最近一次 DidBecomeActive，跟随接管判定
@property BOOL settingsOpen;
@property CGPoint floatTouchStartPoint;
- (void)installGesture:(BOOL)force;
- (void)refreshFloatState;
- (void)updatePetVisibility;
- (void)removePetCompletely;
- (void)petClaimTick;
- (void)petFrontTick;
- (void)petReleaseClaim:(NSString *)reason;
- (void)petHideForResign:(NSString *)reason;
- (void)applyFloatParams:(BOOL)redraw;
- (void)stopFloatAnimations;
- (void)setPetFrames:(NSArray<UIImage*>*)frames interval:(NSTimeInterval)iv fade:(NSTimeInterval)fd;
- (void)cancelFloatPeek;
@end
static NSDictionary *LCUCFloatPreferences(void){
    NSArray *keys=@[kTriggerType,kTriggerFingers,kFloatStyle,kFloatSize,kFloatAlpha,kFloatDockDelay,
                    kFloatPos,kFloatCustomURL,kLCUCStyle8Mode,kLCUCSelectedThemeId,kAnimSelected,kAnimSelectedTitle,
                    kFloatPeekInterval,kLCUCThemeAutoPeek,kLCUCActivityFrequencyKey,kLCUCThemeCacheFolder,kLCUCThemeDirectory,kLCUCThemeFolder];
    NSMutableDictionary *values=[NSMutableDictionary dictionary];
    // 共享表优先：旧版只读 UD，guest 里形象键恒空，变化检测永远"没变"，不刷新
    for(NSString *key in keys)values[key]=SharedOrUD(key);
    return values;
}

@implementation LCUCManager
+ (instancetype)shared{static id s;static dispatch_once_t t;dispatch_once(&t,^{s=[self new];});return s;}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)o{return YES;}
- (void)openSettings{
    if(self.settingsOpen){ LCUC_LOG(@"openSettings blocked reason=settingsOpen"); return; } // 防 picker 上叠开第二层设置
    UIViewController *top=TopVC();
    if([top isKindOfClass:UIAlertController.class]){ LCUC_LOG(@"openSettings blocked reason=alert"); return; } // 弹窗在前台时不叠加 present
    if([top isKindOfClass:UINavigationController.class])
        for(UIViewController *vc in ((UINavigationController*)top).viewControllers)
            if([vc isKindOfClass:LCUCSettingsVC.class]){ LCUC_LOG(@"openSettings blocked reason=inStack"); return; } // 已在设置栈内不叠开
    if(!top){ LCUC_LOG(@"openSettings blocked reason=noTopVC"); return; } // 无可呈现 VC 时不先隐藏宠物/停时钟再 present 失败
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
// 释放自己认领（仅当认领还是自己的，防误删新前台刚接管的认领）
- (void)petReleaseClaim:(NSString *)reason{
    if([SharedOrUD(@"LCUC.petGuestClaimId") integerValue]==(NSInteger)getpid()){
        LCUCSharedSetValues(@{@"LCUC.petGuestClaimAt":NSNull.null,@"LCUC.petGuestClaimId":NSNull.null,@"LCUC.petGuestClaimActiveAt":NSNull.null});
        [UD() removeObjectForKey:@"LCUC.petGuestClaimAt"];
        [UD() removeObjectForKey:@"LCUC.petGuestClaimId"];
        [UD() removeObjectForKey:@"LCUC.petGuestClaimActiveAt"]; [UD() synchronize];
        LCUC_LOG(@"pet claim release pid=%d reason=%@",(int)getpid(),reason?:@"-");
    }
}
// ResignActive/进后台：立即隐藏+释放，宠物只留在当前前台页面，快照/多任务预览不留影
- (void)petHideForResign:(NSString *)reason{
    if(TriggerType()==3){
        self.floatHiddenByClaim=YES; [self updatePetVisibility];
    }
    [self stopFloatAnimations];
    [self petReleaseClaim:reason];
}

- (void)petOrderBelowMultitask{
    // host 宠物压到 LC 多任务层之下：guest 全屏自然遮挡，回主页自然露出
    if(LCUCIsGuestProcess()||!self.floatBtn||!self.floatBtn.superview)return;
    UIView *host=LCUCVirtualHostView();
    if(host&&host.superview&&self.floatBtn.superview==host.superview){
        [host.superview insertSubview:self.floatBtn belowSubview:host];
    }else if(host&&host.superview&&self.floatBtn.superview!=host.superview){
        CGRect f=[self.floatBtn.superview convertRect:self.floatBtn.frame toView:host.superview];
        [host.superview insertSubview:self.floatBtn belowSubview:host];
        self.floatBtn.frame=f;
    }
}
- (void)petFrontTick{
    @try{
        if(TriggerType()!=3||self.settingsOpen)return;
        NSTimeInterval now=NSDate.date.timeIntervalSince1970;
        if(!LCUCIsGuestProcess()){
            if(LCUCAppStateSignal()==2)return; // LC 后台不扫不写
            NSDictionary *front=LCUCFrontGuestInfo();
            NSInteger ownerPid=front?[front[@"pid"] integerValue]:(NSInteger)getpid();
            NSString *ownerUUID=front?front[@"uuid"]:@"host";
            static NSInteger lastPid=-1; static NSString *lastUUID; static NSTimeInterval lastWrite=0;
            BOOL changed=ownerPid!=lastPid||![ownerUUID isEqual:lastUUID?:@""];
            if(changed||now-lastWrite>=0.5){
                LCUCFrontOwnerWrite(ownerPid,ownerUUID);
                lastPid=ownerPid; lastUUID=[ownerUUID copy]; lastWrite=now;
                if(changed)LCUC_LOG(@"pet front owner pid=%ld uuid=%@ bundle=%@ signal=virtual-host-frontmost",
                    (long)ownerPid,ownerUUID,front?front[@"bundle"]:@"LC-home");
            }
            BOOL hide=front!=nil;
            if(hide!=self.floatHiddenByClaim){
                self.floatHiddenByClaim=hide; [self updatePetVisibility];
                if(!hide){self.lastFloatState=nil;[self refreshFloatState];}
            }
            [self petOrderBelowMultitask];
            return;
        }
        NSInteger ownerPid; NSString *ownerUUID; NSTimeInterval ownerAt;
        LCUCFrontOwnerRead(&ownerPid,&ownerUUID,&ownerAt);
        NSString *myUUID=LCUCMyGuestUUID();
        BOOL byUUID=myUUID.length&&ownerUUID.length&&[ownerUUID isEqual:myUUID];
        LCUCPetFrontDecision dec=LCUCPetFrontDecisionFor(ownerPid,ownerAt,(NSInteger)getpid(),byUUID,now);
        if(dec==LCUCPetFrontUnknown)return; // 回退旧认领/自然遮挡
        BOOL hide=dec==LCUCPetFrontHide;
        if(!hide&&!self.floatBtn&&!self.settingsOpen)[self installGesture:NO];
        if(hide!=self.floatHiddenByClaim){
            self.floatHiddenByClaim=hide; [self updatePetVisibility];
            if(!hide){self.lastFloatState=nil;[self refreshFloatState];}
            LCUC_LOG(@"pet front guest pid=%d show=%d owner=%ld age=%.2fs signal=darwin-or-poll",
                (int)getpid(),!hide,(long)ownerPid,now-ownerAt);
        }
    }@catch(NSException *e){ LCUC_LOG(@"petFrontTick exception: %@",e); }
}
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
    // 后台零工作：认领 timer 在后台执行窗口里每 0.5/1 秒同步 defaults/共享文件，
    // 会与 SideStore 后台刷新抢主线程与执行预算。退后台时认领自然过期，host 自动恢复。
    if(LCUCAppStateSignal()!=0)return;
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
        if(!self.settingsOpen)LCUCSyncPetShared(); // guest 设置里改的形象回写共享表
        // 跨进程没有通知：本体改形象后 guest 靠签名比对刷新。
        // 旧版 guest tick 只写认领心跳、从不重刷形象，init 时读不到/读旧值就一直哆啦A梦。
        {
            NSString *identity=[NSString stringWithFormat:@"%ld|%ld|%@|%@|%@|%@|%@|%@|%@",
                (long)TriggerType(),(long)FloatStyle(),
                SafeString(SharedOrUD(kAnimSelected))?:@"",LCUCSharedOrUDString(kLCUCStyle8Mode)?:@"",
                LCUCSharedOrUDString(kLCUCSelectedThemeId)?:@"",LCUCSharedOrUDString(kLCUCThemeFolder)?:@"",
                LCUCSharedOrUDString(kLCUCThemeCacheFolder)?:@"",LCUCSharedOrUDString(kLCUCThemeDirectory)?:@"",
                SafeString(SharedOrUD(kFloatCustomURL))?:@""];
            NSString *params=[NSString stringWithFormat:@"%.1f|%.2f|%.1f|%.1f|%@",
                FloatSize(),FloatDockAlpha(),FloatDockDelay(),FloatPeekInterval(),
                LCUCSharedOrUDString(kLCUCActivityFrequencyKey)?:@""];
            static NSString *lastIdentity,*lastParams;
            if(!lastIdentity){
                lastIdentity=[identity copy]; lastParams=[params copy];
                LCUCGuestPetDiag(@"first-tick");
                // init 可能在共享表播种前装了默认形象/空 store：首 tick 强制重刷一次
                if(self.floatBtn&&TriggerType()==3&&!self.settingsOpen){
                    if(FloatStyle()==8&&![LCUCThemeRuntimeController shared].isControllingButton)
                        @synchronized(LCUCThemeCacheStore.class){LCUCThemeStore=nil;}
                    self.lastFloatState=nil; [self refreshFloatState];
                }
            }else if(![identity isEqual:lastIdentity]){
                LCUC_LOG(@"guest pet refresh identity %@ -> %@",lastIdentity,identity);
                lastIdentity=[identity copy]; lastParams=[params copy];
                @synchronized(LCUCThemeCacheStore.class){LCUCThemeStore=nil;} // folder/根可能已变，旧 store 的 localEntry 作废
                AnimInvalidateFrames();
                self.lastFloatState=nil;
                if(TriggerType()==3)[self installGesture:YES];
                LCUCGuestPetDiag(@"identity-changed");
            }else if(![params isEqual:lastParams]){
                lastParams=[params copy];
                if(self.floatBtn&&TriggerType()==3)[self applyFloatParams:YES];
            }
        }
        if(TriggerType()!=3){
            [self petReleaseClaim:@"trigger-off"];
            if(self.floatBtn)[self removePetCompletely];
            return;
        }
        {
            // 前台 owner 新鲜时以它为准（100ms 判定），旧激活认领只作回退
            NSInteger _op; NSString *_ou; NSTimeInterval _oa;
            LCUCFrontOwnerRead(&_op,&_ou,&_oa);
            NSString *_my=LCUCMyGuestUUID();
            if(LCUCPetFrontDecisionFor(_op,_oa,(NSInteger)getpid(),
                _my.length&&_ou.length&&[_ou isEqual:_my],
                NSDate.date.timeIntervalSince1970)!=LCUCPetFrontUnknown){
                [self petFrontTick]; return;
            }
            BOOL appActive=UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
            if(appActive&&!self.floatBtn&&!self.settingsOpen)[self installGesture:NO];
            if(appActive&&self.petActiveAt<=0)self.petActiveAt=now; // init 已 Active 兜底
            NSTimeInterval claimAt=[SharedOrUD(@"LCUC.petGuestClaimAt") doubleValue];
            NSInteger claimId=[SharedOrUD(@"LCUC.petGuestClaimId") integerValue];
            NSTimeInterval claimActiveAt=[SharedOrUD(@"LCUC.petGuestClaimActiveAt") doubleValue];
            BOOL hasFloat=self.floatBtn&&self.floatBtn.superview;
            LCUCPetClaimDecision dec=LCUCPetFollowDecision(
                TriggerType()==3,self.settingsOpen,hasFloat,appActive,
                claimId,claimAt,claimActiveAt,(NSInteger)getpid(),self.petActiveAt,now);
            if(dec==LCUCPetClaimHideSelf){
                [self petHideForResign:@"not-active"];
            }else if(dec==LCUCPetClaimHideOther){
                if(!self.floatHiddenByClaim){
                    self.floatHiddenByClaim=YES; [self updatePetVisibility];
                    [self stopFloatAnimations];
                    LCUC_LOG(@"pet claim hide pid=%d owner=%ld",(int)getpid(),(long)claimId);
                }
            }else if(dec==LCUCPetClaimRelease){
                [self petReleaseClaim:self.settingsOpen?@"settings-open":@"no-float"];
            }else{ // Write：续期或立即接管（新前台不等旧心跳过期）
                if(self.floatHiddenByClaim){
                    self.floatHiddenByClaim=NO; [self updatePetVisibility];
                    self.lastFloatState=nil; [self refreshFloatState];
                }
                if(self.floatBtn&&!self.floatBtn.hidden&&self.floatBtn.superview&&!self.settingsOpen){
                    BOOL takeover=claimId>0&&claimId!=(NSInteger)getpid();
                    LCUCSharedSetValues(@{@"LCUC.petGuestClaimAt":@(now),
                        @"LCUC.petGuestClaimId":@((NSInteger)getpid()),
                        @"LCUC.petGuestClaimActiveAt":@(self.petActiveAt)});
                    [UD() setDouble:now forKey:@"LCUC.petGuestClaimAt"];
                    [UD() setInteger:(NSInteger)getpid() forKey:@"LCUC.petGuestClaimId"];
                    [UD() setDouble:self.petActiveAt forKey:@"LCUC.petGuestClaimActiveAt"];
                    [UD() synchronize];
                    if(takeover)LCUC_LOG(@"pet claim takeover pid=%d from=%ld",(int)getpid(),(long)claimId);
                }
            }
        }
        return;
    }
    // host：guest 认领新鲜 -> 隐藏自己那只，保证同屏只一只
    if(!self.settingsOpen)LCUCSyncPetShared(); // 设置内跳过全量同步比对，关设置后恢复
    [self petFrontTick]; // host 前台判定优先，写 owner 供 guest 跟随
    NSTimeInterval claim=[SharedOrUD(@"LCUC.petGuestClaimAt") doubleValue];
    NSInteger claimId=[SharedOrUD(@"LCUC.petGuestClaimId") integerValue];
    BOOL guestShowing=LCUCFrontGuestInfo()!=nil||
        LCUCPetHostShouldHide(TriggerType()==3,claimId,claim,(NSInteger)getpid(),now);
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
        [self petOrderBelowMultitask]; // 不再拉到 guest 之上：多任务层自然遮挡
}
- (void)startPetClaimTimer{
    if(!self.petFrontTimer){
        self.petFrontTimer=[NSTimer timerWithTimeInterval:0.1 repeats:YES
            block:^(NSTimer *t){ [LCUCManager.shared petFrontTick]; }];
        [NSRunLoop.mainRunLoop addTimer:self.petFrontTimer forMode:NSRunLoopCommonModes];
        self.petFrontTimer.tolerance=0.02;
        static dispatch_once_t once; dispatch_once(&once,^{
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),NULL,
                LCUCFrontDarwinCallback,CFSTR("com.lcuc.petFrontChanged"),NULL,
                CFNotificationSuspensionBehaviorDeliverImmediately);
        });
        [self petFrontTick];
    }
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
        NSDate *_petT0=NSDate.date;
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
        LCUC_LOG(@"pet load ms=%.0f style=%ld guest=%d",
                 [NSDate.date timeIntervalSinceDate:_petT0]*1000,(long)FloatStyle(),LCUCIsGuestProcess());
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
    self.floatPeekGeneration++;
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
    self.floatPeekGeneration++;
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
    NSUInteger peekGen=++self.floatPeekGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.8*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(peekGen!=self.floatPeekGeneration)return; // 旧探头回调不提前缩回
        if(!self.floatDocked||!self.floatPeeking||!self.floatBtn)return; // 已点出/拖出就不缩回
        [UIView animateWithDuration:0.45 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.floatBtn.center=CGPointMake(dockX,[self floatClampY:self.floatBtn.center.y]);
            self.floatBtn.alpha=FloatDockAlpha();
        } completion:^(BOOL fin){
            if(peekGen!=self.floatPeekGeneration)return;
            self.floatPeeking=NO; [self scheduleFloatPeek];
        }];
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
    if(fstyle==8)LCUCGuestPetDiag(@"fallback-theme"); // guest 贴边主题加载不到时记原因，本体直接返回

    { CGFloat sz=FloatSize(); CGPoint c=btn.center; // 启动首帧直接按设置大小，不先小后大
      if(fabs(btn.bounds.size.width-sz)>0.5||fabs(btn.bounds.size.height-sz)>0.5){btn.bounds=CGRectMake(0,0,sz,sz); btn.center=c;}
      if(self.petFront)self.petFront.frame=btn.bounds; }
    NSString *stateKey=[NSString stringWithFormat:@"%d-%d-%d-%d-%d-%ld-%d-%@",
        self.floatDocked,gChecking,hasLocal,hasRemote,hasSelf,(long)fstyle,
        self.floatDragging,fstyle==6?SafeString(SharedOrUD(kAnimSelected))?:@"":@""];
    if([stateKey isEqualToString:self.lastFloatState]&&self.petFrames.count&&
       !(fstyle!=5&&fstyle!=6&&gDoraemonFrames&&self.petFrames!=gDoraemonFrames)){
        if(self.petFrames.count>1&&!self.petTimer.isValid)[self startPetTimer];
        return; // 状态未变绝不重设帧序列（旧版反复重设=闪烁/从头播）
    }
    self.lastFloatState=stateKey;
    if(fstyle==5){
        UIImage *custom=FloatCustomImage();
        if(custom)[self setPetFrames:@[custom] interval:0 fade:0];
        else{LCUCGuestPetDiag(@"fallback-custom");
             [self setPetFrames:DoraemonFrames() interval:1.0/24.0 fade:0];}
    }else if(fstyle==6){ // 单选动画：已缓存帧直接播，未解码完先隐藏绝不拿默认形象顶替闪现
        NSTimeInterval iv=0; NSArray *fr=AnimFramesCached(&iv);
        if(fr.count)[self setPetFrames:fr interval:iv>0?iv:0.08 fade:0];
        else{
            [self ensurePetViews]; self.petFront.image=nil;
            __weak typeof(self) weakSelf=self;
            // 先显示首帧再等全帧解码：旧版 petFront=nil 干等整包解完才出现
            AnimFirstFrameAsync(^(UIImage *first){
                __strong typeof(weakSelf) self=weakSelf; if(!self||!first)return;
                if(FloatStyle()==6&&!AnimFramesCached(NULL)&&!self.petFront.image){
                    [self ensurePetViews]; self.petFront.image=first; self.petFront.alpha=1;
                }
            });
            AnimFramesAsync(^(NSArray<UIImage*>*frames,NSTimeInterval interval){
                __strong typeof(weakSelf) self=weakSelf; if(!self)return;
                if(frames.count){self.lastFloatState=nil; [self refreshFloatState];}
                else{LCUCGuestPetDiag(@"fallback-anim");
                     [self setPetFrames:DoraemonFrames() interval:1.0/24.0 fade:0];} // 文件缺失/解码失败回退默认，不无限递归重解码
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
    if(gr.state!=UIGestureRecognizerStateEnded||self.floatDragging){
        LCUC_LOG(@"pet tap ignored reason=%@ dragging=%d",gr.state==UIGestureRecognizerStateEnded?@"dragging":@"state",self.floatDragging);
        return;
    }
    CGPoint p=[gr locationInView:gr.view];
    if(hypot(p.x-self.floatTouchStartPoint.x,p.y-self.floatTouchStartPoint.y)>12){
        LCUC_LOG(@"pet tap ignored reason=movement dist=%.0f",hypot(p.x-self.floatTouchStartPoint.x,p.y-self.floatTouchStartPoint.y));
        return;
    }
    if(NSDate.date.timeIntervalSince1970-self.floatTouchBeganAt>0.8){
        LCUC_LOG(@"pet tap ignored reason=duration %.2fs",NSDate.date.timeIntervalSince1970-self.floatTouchBeganAt);
        return;
    }
    // 短点：立即开设置，零等待（主题靠边时先探头展开，由状态机决定）
    LCUCThemeRuntimeController *controller=LCUCThemeRuntimeController.shared;
    if(controller.isControllingButton){
        BOOL left=p.x<CGRectGetMidX(gr.view.bounds);
        [controller handleTapReaction:left?@"clickLeft":@"clickRight"
                         openSettings:^{ [self openSettings]; }];
        return;
    }
    if(self.floatDocked){
        // 靠边点按展开+开设置一次完成：旧版只展开不开，用户须移动/点第二次（0.9.10 修复）
        LCUC_LOG(@"pet tap docked: undock+openSettings");
        [self undockFloat];
    }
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
        if(gr.state==UIGestureRecognizerStateEnded||gr.state==UIGestureRecognizerStateCancelled||
           gr.state==UIGestureRecognizerStateFailed){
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
    }else if(gr.state==UIGestureRecognizerStateEnded||gr.state==UIGestureRecognizerStateCancelled||
             gr.state==UIGestureRecognizerStateFailed){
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

// ---------- 后台轻量检测（0.9.8 本地测试：与证书刷新兼得） ----------
// 双通道错峰，刷新永远优先：
// 1) BGAppRefreshTask 机会式后台检测（LC 已声明 fetch/processing 后台模式与
//    com.kdt.livecontainer.bgtask.* 通配 identifier，dylib 在 constructor
//    注册 handler，不改宿主 plist；系统调度不保证准时，手动杀 App 后通常不再拉起）。
// 2) RefreshHandler finish: 后顺带检测：刷新结束才跑，updateProgress: 一来
//    立即 abort 后台检测网络。钩子失效时降级为纯 BG + 前台补检，不影响刷新。
// 轻量检测只做：扫已安装 + 并行拉 AltSource 源（8s 超时）+ 已绑定 GitHub
// Release（按检测范围设置）；不做未绑定全网搜索、本地 IPA 解析、本体自检、
// 宠物/UI/扫窗口。完整跑完才一次性合并写缓存+角标+通知；abort/超时/任一
// 渠道失败整轮丢弃、不重试、不动旧缓存。成功只记 LCUC.lastBGCheck，
// 不占用前台全量检测间隔，回前台仍按原逻辑补检。
static NSString *const kBGTaskId=@"com.kdt.livecontainer.bgtask.lcupdatechecker";
static NSString *const kLastBGCheck=@"LCUC.lastBGCheck", *const kLastBGAttempt=@"LCUC.lastBGAttempt";
static BOOL gBGChecking=NO, gBGRefreshInProgress=NO;
static int gBGCheckLockFd=-2;
static BOOL gBGHooksInstalled=NO, gBGSchedulerRegistered=NO, gBGAbortRecordAttempt=NO;
static NSTimeInterval gBGRefreshProgressAt=0;
static BOOL LCUCBGHooksInstalled(void){return gBGHooksInstalled;}
static BOOL LCUCBGSchedulerRegistered(void){return gBGSchedulerRegistered;}
static NSString *gBGRegisterDetail=@"not attempted";
static NSString *LCUCBGRegisterDetail(void){return gBGRegisterDetail;}
static NSURLSession *gBGSession;
// 结果代次与清理所有权分离（P0）：abort 只作废结果，owner finish 必清 checking/flock
static LCUCBGState gBGState={0,0,NO,NO};
static NSObject *LCUCBGLock(void){
    static NSObject *lock; static dispatch_once_t once;
    dispatch_once(&once,^{lock=[NSObject new];});
    return lock;
}
static BOOL LCUCBGIsChecking(void){
    @synchronized(LCUCBGLock()){ return gBGState.checking; }
}
static BOOL LCUCBGResultStale(NSUInteger gen){
    @synchronized(LCUCBGLock()){ return gen!=gBGState.resultGeneration; }
}
static BOOL LCUCBGRefreshActive(void){
    @synchronized(LCUCBGLock()){
        // finish 丢失（SideStore 异常退出走 interruption，不调 finish）时
        // 10 分钟后自动过期，避免刷新标记卡死永久堵住后台检测。
        return gBGRefreshInProgress &&
            NSDate.date.timeIntervalSince1970-gBGRefreshProgressAt<600;
    }
}
static void LCUCBGAbort(NSString *reason,BOOL recordAttempt){
    NSURLSession *session=nil; BOOL wasChecking=NO;
    @synchronized(LCUCBGLock()){
        if(gBGState.checking){
            wasChecking=YES;
            LCUCBGAbortState(&gBGState); // 只作废结果，不夺清理所有权
            gBGAbortRecordAttempt=recordAttempt;
            session=gBGSession; gBGSession=nil;
        }
    }
    if(session)[session invalidateAndCancel];
    if(wasChecking)LCUC_LOG(@"bg check abort: %@",reason);
}
static NSTimeInterval LCUCBGLastFullCheck(void){
    return MAX(MAX(LCUCDetectDouble(kLastCheck),LCUCDetectDouble(kLastAutoCheck)),
               LCUCDetectDouble(kLastAttempt));
}
static LCUCBGDecision LCUCBGCurrentDecisionForced(BOOL forceOnce){
    BOOL safe=gSafeMode||[NSUserDefaults.standardUserDefaults boolForKey:@"LCUC.starting"];
    return LCUCBGDecisionForStateForced(Enabled(),IntervalHours(),safe,
                                  LCUCBGRefreshActive(),
                                  gChecking||LCUCBGIsChecking(),
                                  NSDate.date.timeIntervalSince1970,
                                  LCUCBGLastFullCheck(),
                                  LCUCDetectDouble(kLastBGCheck),
                                  LCUCDetectDouble(kLastBGAttempt),
                                  forceOnce);
}
static LCUCBGDecision LCUCBGCurrentDecision(void){
    return LCUCBGCurrentDecisionForced(NO);
}
static void LCUCBGSubmitRequest(void){
    if(!gBGSchedulerRegistered)return; // 只有宿主进程注册过，guest/扩展不提交
    if(!Enabled()||IntervalHours()<=0){
        [[BGTaskScheduler sharedScheduler] cancelTaskRequestWithIdentifier:kBGTaskId];
        LCUC_LOG(@"bg task request cancelled (enabled=%d interval=%ld)",Enabled(),(long)IntervalHours());
        return;
    }
    BGAppRefreshTaskRequest *req=[[BGAppRefreshTaskRequest alloc] initWithIdentifier:kBGTaskId];
    NSTimeInterval earliest=LCUCBGEarliestBeginWithAttempt(NSDate.date.timeIntervalSince1970,
                                                LCUCBGLastFullCheck(),
                                                LCUCDetectDouble(kLastBGCheck),
                                                LCUCDetectDouble(kLastBGAttempt),
                                                IntervalHours());
    req.earliestBeginDate=[NSDate dateWithTimeIntervalSince1970:earliest];
    NSError *err=nil;
    BOOL ok=[[BGTaskScheduler sharedScheduler] submitTaskRequest:req error:&err];
    gBGRegisterDetail=[NSString stringWithFormat:@"registered, submit ok=%d err=%@",ok,err.localizedDescription?:@"-"];
    LCUC_LOG(@"bg task submit ok=%d earliest=%@ err=%@ code=%ld",ok,req.earliestBeginDate,err.localizedDescription?:@"-",(long)err.code);
}
static void LCUCBGFinish(NSUInteger gen,BOOL success,BOOL recordAttempt,
                         NSString *trigger,NSString *reason,void(^done)(BOOL)){
    BOOL resultValid=NO, owner=NO;
    @synchronized(LCUCBGLock()){
        NSInteger finishBits=LCUCBGFinishState(&gBGState,gen);
        resultValid=(finishBits&1)!=0; owner=(finishBits&2)!=0;
        if(owner){ gBGChecking=NO; gBGSession=nil;
            LCUCReleaseCheckLock(gBGCheckLockFd); gBGCheckLockFd=-2; }
    }
    if(success&&resultValid){
        LCUCDetectSet(kLastBGCheck,@(NSDate.date.timeIntervalSince1970));
    }else if(owner&&!success&&recordAttempt){
        LCUCDetectSet(kLastBGAttempt,@(NSDate.date.timeIntervalSince1970));
    }
    [UD() synchronize];
    LCUC_LOG(@"bg check %@ trigger=%@ reason=%@ owner=%d",(success&&resultValid)?@"done":@"discarded",trigger,reason?:@"-",owner);
    if(owner)LCUCBGSubmitRequest(); // 续上下一轮 BG 请求，链不断；旧轮不清新轮也不重复续链
    if(done)done(success&&resultValid);
}
static void LCUCBGRunLightCheckImpl(NSString *trigger,NSUInteger gen,void(^done)(BOOL)){
    NSArray *apps=InstalledAppsImpl(NO,NO);
    if(LCUCBGResultStale(gen)){
        LCUCBGFinish(gen,NO,gBGAbortRecordAttempt,trigger,@"aborted during scan",done); return; }
    if(!apps.count){
        LCUCBGFinish(gen,NO,YES,trigger,@"installed scan empty",done); return;
    }
    NSDictionary *ignored=IgnoredVersions();
    NSDictionary *bindings=SafeDict(LCUCDetectValue(kBindings));
    NSInteger scope=Scope();
    NSMutableDictionary *byBid=[NSMutableDictionary dictionary];
    for(NSDictionary *a in apps){ byBid[a[@"bundleId"]]=a; byBid[a[@"cfBundleId"]]=a; }
    NSMutableDictionary *found=[NSMutableDictionary dictionary];
    NSMutableDictionary *srcLatest=[NSMutableDictionary dictionary];
    NSMutableDictionary *ghLatest=[NSMutableDictionary dictionary];
    NSMutableSet *okSources=[NSMutableSet set];
    NSMutableSet *okGitHubBids=[NSMutableSet set];
    NSMutableDictionary *coveredByURL=[NSMutableDictionary dictionary];
    NSMutableSet *bgSourceURLs=[NSMutableSet set], *bgFailedSourceURLs=[NSMutableSet set];
    __block NSInteger failures=0, tasks=0;
    NSURLSessionConfiguration *cfg=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForRequest=8;
    cfg.timeoutIntervalForResource=10;
    cfg.waitsForConnectivity=NO;
    cfg.HTTPMaximumConnectionsPerHost=6;
    NSURLSession *session=[NSURLSession sessionWithConfiguration:cfg];
    @synchronized(LCUCBGLock()){
        if(gen!=gBGState.resultGeneration){ [session invalidateAndCancel];
            LCUCBGFinish(gen,NO,gBGAbortRecordAttempt,trigger,@"aborted before network",done); return; }
        gBGSession=session;
    }
    dispatch_group_t group=dispatch_group_create();
    if(scope==0||scope==2){
        for(NSString *urlStr in AllSourceURLsImpl(NO)){
            [bgSourceURLs addObject:urlStr];
            NSURL *url=[NSURL URLWithString:urlStr];
            if(!url){ failures++; [bgFailedSourceURLs addObject:urlStr]; continue; }
            tasks++; dispatch_group_enter(group);
            NSMutableURLRequest *req=[NSMutableURLRequest requestWithURL:url];
            req.timeoutInterval=8;
            [[session dataTaskWithRequest:req completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
                NSInteger code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
                NSDictionary *json=nil;
                if(data&&data.length<=12*1024*1024&&!err&&code<400)
                    json=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if(![json isKindOfClass:NSDictionary.class]||![json[@"apps"] isKindOfClass:NSArray.class]){
                    @synchronized(found){ failures++; [bgFailedSourceURLs addObject:urlStr]; }
                    LCUC_LOG(@"bg source failed %@ HTTP%ld %@",urlStr,(long)code,err.localizedDescription?:@"parse");
                    dispatch_group_leave(group); return;
                }
                NSString *srcName=SafeString(json[@"name"])?:url.host;
                @synchronized(found){ [okSources addObject:urlStr]; }
                for(id app0 in SafeArray(json[@"apps"])){
                    if(![app0 isKindOfClass:NSDictionary.class])continue;
                    NSDictionary *app=app0;
                    NSString *bid=SafeString(app[@"bundleIdentifier"]);
                    NSDictionary *local=bid?byBid[bid]:nil;
                    if(!local)continue;
                    @synchronized(found){
                        NSMutableSet *cov=coveredByURL[urlStr];
                        if(!cov){cov=[NSMutableSet set];coveredByURL[urlStr]=cov;}
                        [cov addObject:local[@"bundleId"]];
                    }
                    if(IsAppIgnored(local[@"bundleId"]))continue;
                    if(!LCUCChannelAllowsSource(LCUCChannelPrefs(),local[@"bundleId"]))continue;
                    NSDictionary *latest=LatestVersionEntry(SafeArray(app[@"versions"]),app);
                    NSString *newVer=SafeString(latest[@"version"])?:SafeString(app[@"version"]);
                    if(!newVer)continue;
                    @synchronized(found){
                        NSString *old=srcLatest[local[@"bundleId"]];
                        if(!old||CompareVersions(newVer,old)==NSOrderedDescending)
                            srcLatest[local[@"bundleId"]]=newVer;
                    }
                    if(IsIgnoredVersion(ignored,local[@"bundleId"],newVer))continue;
                    { NSString *dlName=[SafeString(latest[@"downloadURL"])?:SafeString(app[@"downloadURL"]) lastPathComponent];
                      if(LCUCVMAssetHintSuppresses(newVer,LCUCVMAssetVersionHint(dlName?@[dlName]:nil),local[@"version"]))continue; }
                    if(CompareVersions(newVer,local[@"version"])==NSOrderedDescending){
                        if(IsVersionMappedSuppressed(local[@"bundleId"],newVer,local[@"version"],local[@"build"])){
                            LCUC_LOG(@"bg version map suppressed %@ src %@ installed plist %@",local[@"name"],newVer,local[@"version"]);continue;}
                    }else if(LCUCVMShouldEnterLowSource(newVer,local[@"version"])){
                        if(!LowSourceHasUpdate(local,newVer,
                            ParseReleaseTime(latest[@"date"]?:app[@"date"]),@"bg source",NO))continue;
                    }else continue; // 源与已装相等：不提示、不进低源判定
                    LCUCUpdate *up=[LCUCUpdate new];
                    up.bundleId=local[@"bundleId"]; up.appName=local[@"name"];
                    up.localVersion=local[@"version"]; up.latestVersion=newVer;
                    up.sourceName=srcName; up.sourceURL=urlStr; up.kind=0; up.origin=0;
                    up.downloadURL=SafeString(latest[@"downloadURL"]).length
                        ?SafeString(latest[@"downloadURL"]):SafeString(app[@"downloadURL"]);
                    if(!up.downloadURL.length)up.downloadURL=nil;
                    up.notes=SafeString(latest[@"localizedDescription"])
                        ?:SafeString(app[@"localizedDescription"])
                        ?:SafeString(app[@"versionDescription"]);
                    @synchronized(found){
                        LCUCUpdate *old=found[up.bundleId];
                        NSComparisonResult cmp=old?CompareVersions(newVer,old.latestVersion):NSOrderedDescending;
                        if(!old||cmp==NSOrderedDescending||
                           (cmp==NSOrderedSame&&!old.downloadURL.length&&up.downloadURL.length))
                            found[up.bundleId]=up;
                    }
                }
                dispatch_group_leave(group);
            }] resume];
        }
    }
    if(scope==1||scope==2){
        for(NSDictionary *local in apps){
            NSString *bid=local[@"bundleId"];
            if(IsAppIgnored(bid))continue;
            if(!LCUCChannelAllowsGitHub(LCUCChannelPrefs(),bid))continue; // 用户选只用源
            NSString *repo=SanitizeRepo(SafeString(bindings[bid]));
            if(!repo.length)continue; // 未绑定不搜索，后台只查已绑定
            tasks++; dispatch_group_enter(group);
            NSString *u=[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases?per_page=10",repo];
            [[session dataTaskWithRequest:GitHubRequestTimeout(u,8)
                        completionHandler:^(NSData *data,NSURLResponse *resp,NSError *err){
                NSInteger code=[resp isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse*)resp).statusCode:0;
                id json=nil;
                if(data&&!err&&code==200)
                    json=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if(![json isKindOfClass:NSArray.class]){
                    @synchronized(found){ failures++; }
                    LCUC_LOG(@"bg github failed %@ HTTP%ld %@",repo,(long)code,err.localizedDescription?:@"parse");
                    dispatch_group_leave(group); return;
                }
                @synchronized(found){ [okGitHubBids addObject:bid]; }
                NSDictionary *rel=LCUCSelectRelease((NSArray*)json,NO,NULL,NULL);
                NSString *tag=SafeString(rel[@"tag_name"]);
                if(tag)@synchronized(found){
                    NSString *old=ghLatest[bid];
                    if(!old||CompareVersions(tag,old)==NSOrderedDescending)ghLatest[bid]=tag;
                }
                NSMutableArray *bgAssetNames=[NSMutableArray array];
                for(id a0 in SafeArray(rel[@"assets"])){NSString *an=SafeString(SafeDict(a0)[@"name"]); if(an)[bgAssetNames addObject:an];}
                NSDictionary *bgSelAsset=LCUCSelectAsset(SafeArray(rel[@"assets"]),local[@"name"]);
                NSString *bgHint=LCUCVMIsPureTagVersion(tag)
                    ?LCUCVMAssetVersionHint(SafeString(bgSelAsset[@"name"])?@[SafeString(bgSelAsset[@"name"])]:nil):nil;
                BOOL bgHintUpdate=bgHint&&
                    CompareVersions(bgHint,local[@"version"])==NSOrderedDescending&&
                    !IsVersionMappedSuppressed(bid,tag,local[@"version"],local[@"build"]);
                BOOL bgHasUpdate=tag&&!IsIgnoredVersion(ignored,bid,tag)&&
                    !LCUCVMAssetHintSuppresses(tag,bgHint,local[@"version"])&&
                    (bgHintUpdate||
                    (CompareVersions(tag,local[@"version"])==NSOrderedDescending
                        ? !IsVersionMappedSuppressed(bid,tag,local[@"version"],local[@"build"])
                        : (LCUCVMShouldEnterLowSource(tag,local[@"version"]) &&
                           LowSourceHasUpdate(local,tag,ParseReleaseTime(rel[@"published_at"]),
                                             @"bg github",NO))));
                if(bgHasUpdate){
                    LCUCUpdate *up=[LCUCUpdate new];
                    up.bundleId=bid; up.appName=local[@"name"]; up.localVersion=local[@"version"];
                    up.latestVersion=tag; up.kind=1; up.origin=0;
                    up.sourceName=[@"GitHub " stringByAppendingString:repo];
                    up.sourceURL=SafeString(rel[@"html_url"])
                        ?:[@"https://github.com/" stringByAppendingString:repo];
                    NSDictionary *bestAsset=LCUCSelectAsset(SafeArray(rel[@"assets"]),local[@"name"]);
                    if(bestAsset)up.downloadURL=SafeString(bestAsset[@"browser_download_url"]);
                    if(!up.downloadURL.length)up.downloadURL=nil;
                    up.notes=SafeString(rel[@"body"]);
                    @synchronized(found){
                        LCUCUpdate *old=found[bid];
                        if(LCUCShouldReplaceUpdate(old.latestVersion,old.downloadURL,tag,up.downloadURL))
                            found[bid]=up;
                    }
                }
                dispatch_group_leave(group);
            }] resume];
        }
    }
    if(!tasks){
        [session finishTasksAndInvalidate];
        LCUCBGFinish(gen,NO,NO,trigger,@"no source/bound channel in scope",done);
        return;
    }
    long waitResult=dispatch_group_wait(group,
        dispatch_time(DISPATCH_TIME_NOW,(int64_t)(25*NSEC_PER_SEC)));
    [session finishTasksAndInvalidate];
    BOOL stale=NO, abortRecord=NO;
    @synchronized(LCUCBGLock()){ stale=(gen!=gBGState.resultGeneration); abortRecord=gBGAbortRecordAttempt; }
    if(waitResult!=0){
        LCUCBGAbort(@"bg check overall deadline 25s",YES);
        LCUCBGFinish(gen,NO,YES,trigger,@"overall deadline",done);
        return;
    }
    if(stale){
        LCUCBGFinish(gen,NO,abortRecord,trigger,@"aborted",done);
        return;
    }
    NSInteger failCount; @synchronized(found){ failCount=failures; }
    if(LCUCBGShouldDiscardRound(tasks,tasks-failCount)){ // 全渠道失败才丢弃；部分失败下面按渠道合并
        LCUCBGFinish(gen,NO,YES,trigger,
            [NSString stringWithFormat:@"all %ld channel(s) failed",(long)failCount],done);
        return;
    }
    if(failCount>0)LCUC_LOG(@"bg partial merge: %ld/%ld channel(s) failed, keep their old entries",
                             (long)failCount,(long)tasks);
    // 合并：只替换本轮成功复检过的渠道，本地/未绑定/范围外旧结果保留
    NSDictionary *old=CachedUpdatesFromDefaults(nil);
    NSMutableDictionary *merged=[NSMutableDictionary dictionary];
    NSMutableSet *installedBids=[NSMutableSet set];
    for(NSDictionary *a in apps){
        if(a[@"bundleId"])[installedBids addObject:a[@"bundleId"]];
        if(a[@"cfBundleId"])[installedBids addObject:a[@"cfBundleId"]];
    }
    for(NSString *bid in old){
        LCUCUpdate *oldUp=old[bid];
        BOOL stillInstalled=NO;
        for(NSString *ib in installedBids)if(BidMatches(bid,ib)){stillInstalled=YES;break;}
        BOOL channelOK=oldUp.kind==0
            ? (oldUp.sourceURL.length&&[okSources containsObject:oldUp.sourceURL])
            : (oldUp.kind==1&&[okGitHubBids containsObject:bid]);
        BOOL hasBinding=SanitizeRepo(SafeString(bindings[bid])).length>0;
        NSDictionary *inst=nil;
        for(NSDictionary *a in apps)if(BidMatches(bid,a[@"bundleId"])||BidMatches(bid,a[@"cfBundleId"])){inst=a;break;}
        BOOL mapped=inst&&(IsVersionMappedSuppressed(bid,oldUp.latestVersion,inst[@"version"],inst[@"build"])||
            LCUCVMHashSuppressedByFormalLatest(oldUp.latestVersion,inst[@"version"],ghLatest[bid]));
        if(!mapped&&!IsAppIgnored(bid)&&LCUCBGKeepOldUpdate(oldUp.kind,scope,channelOK,hasBinding,stillInstalled,
                               IsIgnoredVersion(ignored,bid,oldUp.latestVersion)))
            merged[bid]=oldUp;
    }
    for(NSString *bid in found){
        LCUCUpdate *up=found[bid];
        if(IsAppIgnored(bid)||IsIgnoredVersion(ignored,bid,up.latestVersion))continue;
        { NSDictionary *inst2=nil;
          for(NSDictionary *a in apps)if(BidMatches(bid,a[@"bundleId"])||BidMatches(bid,a[@"cfBundleId"])){inst2=a;break;}
          if(inst2&&LCUCVMHashSuppressedByFormalLatest(up.latestVersion,inst2[@"version"],ghLatest[bid])){
              LCUC_LOG(@"bg cross-validate suppress %@ github %@ == installed %@, source hash %@ dropped",
                       up.appName,ghLatest[bid],inst2[@"version"],up.latestVersion);
              continue;
          } }
        NSString *sv=srcLatest[bid], *gv=ghLatest[bid];
        if(sv&&gv&&CompareVersions(sv,up.latestVersion)==NSOrderedSame&&
           CompareVersions(gv,up.latestVersion)==NSOrderedSame)
            up.crossValidated=YES;
        LCUCUpdate *cur=merged[bid];
        if(!cur)merged[bid]=up;
        else{
            NSComparisonResult cmp=CompareVersions(up.latestVersion,cur.latestVersion);
            if(cmp==NSOrderedDescending||
               (cmp==NSOrderedSame&&cur.kind!=2&&LCUCShouldReplaceUpdate(cur.latestVersion,cur.downloadURL,up.latestVersion,up.downloadURL)))
                merged[bid]=up; // 同版本本地 IPA 结果优先保留；有下载地址优先
        }
    }
    __block BOOL wrote=NO;
    dispatch_sync(dispatch_get_main_queue(),^{
        @synchronized(LCUCBGLock()){ if(gen!=gBGState.resultGeneration)return; }
        gUpdates=[merged mutableCopy];
        if(scope==0||scope==2)
            LCUCUpdateSourceCovered(coveredByURL,okSources,bgSourceURLs,NO); // 后台成功合并
        SaveCache(merged);
        [UD() synchronize];
        NotifyNewUpdatesImpl(old,merged,NO,NO); // 角标+通知，不替换 delegate
        if(LCUCAppStateSignal()==0){
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCUpdatesChanged" object:nil];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCFloatStateChanged" object:nil];
        }
        wrote=YES;
    });
    LCUCBGFinish(gen,wrote,wrote?NO:gBGAbortRecordAttempt,trigger,
                 wrote?[NSString stringWithFormat:@"updates=%lu",(unsigned long)merged.count]
                      :@"aborted before write",done);
}
static void LCUCBGRunLightCheckForced(NSString *trigger,BOOL forceOnce,void(^done)(BOOL)){
    LCUCBGDecision decision=LCUCBGCurrentDecisionForced(forceOnce);
    if(decision!=LCUCBGRun){
        LCUC_LOG(@"bg check skipped trigger=%@ decision=%@",trigger,LCUCBGDecisionName(decision));
        if(done)done(YES); // 没活可干对 BGTask 算成功，不招系统惩罚
        return;
    }
    int lockFd=LCUCAcquireCheckLock();
    if(lockFd==-1){ // guest/host 全量检测在跑，后台轻量本轮让路
        LCUC_LOG(@"bg check skipped trigger=%@: check lock held by another process",trigger);
        if(done)done(YES); return;
    }
    NSUInteger gen=0;
    @synchronized(LCUCBGLock()){
        if(gBGState.checking){ LCUCReleaseCheckLock(lockFd); if(done)done(YES); return; }
        gen=LCUCBGBegin(&gBGState); gBGChecking=YES; gBGAbortRecordAttempt=NO; gBGCheckLockFd=lockFd;
    }
    LCUC_LOG(@"bg check start trigger=%@ scope=%ld interval=%ldh forced=%d",trigger,(long)Scope(),(long)IntervalHours(),forceOnce);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        @try{ LCUCBGRunLightCheckImpl(trigger,gen,done); }
        @catch(NSException *e){
            LCUC_LOG(@"bg check exception: %@",e);
            LCUCBGFinish(gen,NO,YES,trigger,@"exception",done);
        }
    });
}
static void LCUCBGRunLightCheck(NSString *trigger,void(^done)(BOOL)){
    LCUCBGRunLightCheckForced(trigger,NO,done); // BG 通道不消费测试标记
}
static void LCUCBGHandleTask(BGAppRefreshTask *task){
    LCUC_LOG(@"bg task handler fired id=%@",task.identifier);
    LCUCBGSubmitRequest(); // 先续下一轮，再跑本轮
    __block BOOL completed=NO;
    void (^completeOnce)(BOOL)=^(BOOL ok){
        @synchronized(task){ if(completed)return; completed=YES; }
        [task setTaskCompletedWithSuccess:ok];
    };
    task.expirationHandler=^{
        LCUCBGAbort(@"bg task expiration",YES);
        completeOnce(NO); // 立即完成防系统强杀/重复完成
    };
    LCUCBGRunLightCheck(@"BGAppRefreshTask",^(BOOL ok){ completeOnce(ok); });
}
// RefreshHandler 观察点：updateProgress: = 刷新进行中，立即让路；
// finish: = 刷新结束，到期则 beginBackgroundTask 顺带轻量检测。
static IMP origRefreshUpdateProgress, origRefreshFinish;
static void LCUCRefreshUpdateProgress(id self,SEL _cmd,double value){
    @synchronized(LCUCBGLock()){
        gBGRefreshInProgress=YES;
        gBGRefreshProgressAt=NSDate.date.timeIntervalSince1970;
    }
    LCUCBGAbort(@"sidestore refresh progress",NO);
    if(origRefreshUpdateProgress)
        ((void(*)(id,SEL,double))origRefreshUpdateProgress)(self,_cmd,value);
}
static void LCUCRefreshFinish(id self,SEL _cmd,NSString *error){
    @synchronized(LCUCBGLock()){ gBGRefreshInProgress=NO; }
    // 先同步决策 + 申请后台时间，再调原实现恢复 intent continuation，
    // 防进程在检测启动前被系统挂起。
    // 仅测试标记：本次 finish 消费，跑完/放弃都清，不留到下下次。
    BOOL forceOnce=LCUCTestForceBGArmed();
    if(forceOnce)LCUCTestForceBGSetArmed(NO);
    LCUCBGDecision decision=LCUCBGCurrentDecisionForced(forceOnce);
    __block UIBackgroundTaskIdentifier bgTask=UIBackgroundTaskInvalid;
    void (^endBGTaskOnce)(void)=^{
        UIBackgroundTaskIdentifier ident=UIBackgroundTaskInvalid;
        @synchronized(NSNumber.class){
            ident=bgTask; bgTask=UIBackgroundTaskInvalid;
        }
        if(ident!=UIBackgroundTaskInvalid)
            [UIApplication.sharedApplication endBackgroundTask:ident];
    };
    if(decision==LCUCBGRun){
        bgTask=[UIApplication.sharedApplication
            beginBackgroundTaskWithName:@"LCUCBGCheck" expirationHandler:^{
                LCUCBGAbort(@"refresh-finish background task expiration",YES);
                endBGTaskOnce();
            }];
    }
    if(origRefreshFinish)
        ((void(*)(id,SEL,NSString*))origRefreshFinish)(self,_cmd,error);
    LCUC_LOG(@"refresh finish error=%@ bgDecision=%@ forced=%d",error?:@"-",LCUCBGDecisionName(decision),forceOnce);
    if(decision!=LCUCBGRun)return;
    if(bgTask==UIBackgroundTaskInvalid){
        LCUC_LOG(@"bg check after refresh skipped: beginBackgroundTask invalid");
        return;
    }
    LCUCBGRunLightCheckForced(@"refresh-finish",forceOnce,^(BOOL ok){
        (void)ok; endBGTaskOnce();
    });
}
static BOOL (*origBGPermissible)(id,SEL,NSString*);
static BOOL LCUCBGPermissible(id self,SEL _cmd,NSString *identifier){
    if([identifier isEqualToString:kBGTaskId]||
       [identifier isEqualToString:kBGBackupTaskId])return YES;
    return origBGPermissible?origBGPermissible(self,_cmd,identifier):NO;
}
static void LCUCBGInstallConstructorHooks(BOOL guest,BOOL sideStore,
                                          BOOL liveProcess,BOOL extension,BOOL lcSignal){
    // 只在 LiveContainer 宿主主进程装：guest/SideStore/LiveProcess/扩展/
    // 未知进程一律不装，0.9.7 后台零启动行为不变。
    if(guest||sideStore||liveProcess||extension||!lcSignal){
        LCUC_LOG(@"bg hooks skipped guest=%d sideStore=%d liveProcess=%d extension=%d lcSignal=%d",
                 guest,sideStore,liveProcess,extension,lcSignal);
        return;
    }
    @try{
        // LC plist 只声明通配 com.kdt.livecontainer.bgtask.*：该通配只对
        // iOS 26 BGContinuedProcessingTask 有效，BGAppRefreshTask 的本地
        // identifier 校验要求精确匹配，concrete id 注册直接返回 NO
        // （真机 0.9.8 调试窗「未注册」实锤）。照 LC TweakLoader
        // BackgroundTasks.m 的做法钩 _BGTaskIdentifierRegistry，只对本
        // 插件 exact id 放行，其余走原校验，不放宽其他 identifier。
        dlopen("/System/Library/Frameworks/BackgroundTasks.framework/BackgroundTasks",RTLD_LAZY);
        Class registry=NSClassFromString(@"_BGTaskIdentifierRegistry");
        Method permissible=registry?class_getInstanceMethod(registry,
            NSSelectorFromString(@"isPermissibleFullyComposedIdentifier:")):NULL;
        BOOL hookOk=NO;
        if(permissible){
            origBGPermissible=(BOOL(*)(id,SEL,NSString*))method_setImplementation(
                permissible,(IMP)LCUCBGPermissible);
            hookOk=origBGPermissible!=NULL;
        }
        id permitted=NSBundle.mainBundle.infoDictionary[@"BGTaskSchedulerPermittedIdentifiers"];
        BOOL ok=[[BGTaskScheduler sharedScheduler]
            registerForTaskWithIdentifier:kBGTaskId
            usingQueue:dispatch_get_global_queue(QOS_CLASS_UTILITY,0)
            launchHandler:^(BGTask *task){ LCUCBGHandleTask((BGAppRefreshTask*)task); }];
        BOOL okBackup=[[BGTaskScheduler sharedScheduler]
            registerForTaskWithIdentifier:kBGBackupTaskId
            usingQueue:dispatch_get_global_queue(QOS_CLASS_UTILITY,0)
            launchHandler:^(BGTask *task){
                LCUC_LOG(@"backup bg processing fired");
                __block BOOL completed=NO;
                void (^completeOnce)(BOOL)=^(BOOL success){
                    @synchronized(task){ if(completed)return; completed=YES; }
                    [task setTaskCompletedWithSuccess:success];
                };
                task.expirationHandler=^{ LCUCBackupSubmitBGTask(); completeOnce(NO); };
                NSDictionary *cp=LCUCBackupLoadCheckpoint();
                if(!cp){ completeOnce(YES); return; }
                LCUCSettingsVC *vc=[LCUCSettingsVC new];
                [vc runBackupTo:cp[@"folder"] scoped:nil scopedOn:NO
                   overwriteOld:cp[@"oldPaths"] resume:cp];
                // runBackup 异步跑；BG 任务保持到 checkpoint 清除或超时
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                    for(int i=0;i<600;i++){
                        if(!LCUCBackupLoadCheckpoint()){ completeOnce(YES); return; }
                        [NSThread sleepForTimeInterval:5];
                    }
                    LCUCBackupSubmitBGTask(); completeOnce(NO);
                });
            }];
        LCUC_LOG(@"backup bg register ok=%d id=%@",okBackup,kBGBackupTaskId);
        if(LCUCBackupLoadCheckpoint())LCUCBackupSubmitBGTask();
        gBGSchedulerRegistered=ok;
        gBGRegisterDetail=[NSString stringWithFormat:@"register ok=%d registryHook=%d permitted=%@",
            ok,hookOk,permitted?:@"(none)"];
        LCUC_LOG(@"bg scheduler register ok=%d id=%@ registryHook=%d permitted=%@",
                 ok,kBGTaskId,hookOk,permitted?:@"(none)");
    }@catch(NSException *e){
        gBGSchedulerRegistered=NO;
        gBGRegisterDetail=[NSString stringWithFormat:@"register exception: %@",e];
        LCUC_LOG(@"bg scheduler register exception: %@ (degrade to refresh-finish + foreground)",e);
    }
    @try{
        Class cls=NSClassFromString(@"SideStoreSupport.RefreshHandler")
               ?:NSClassFromString(@"RefreshHandler");
        if(!cls){ // 类名兜底：后缀扫描（只在直查失败时）
            int n=objc_getClassList(NULL,0);
            if(n>0){
                Class *buf=(__unsafe_unretained Class*)malloc(sizeof(Class)*n);
                if(buf){
                    objc_getClassList(buf,n);
                    const char *suffix=".RefreshHandler"; size_t sl=strlen(suffix);
                    for(int i=0;i<n;i++){
                        const char *cn=class_getName(buf[i]); size_t cl=strlen(cn);
                        if(cl>=sl&&strcmp(cn+cl-sl,suffix)==0){cls=buf[i];break;}
                    }
                    free(buf);
                }
            }
        }
        if(cls){
            Swizzle(cls,@selector(updateProgress:),(IMP)LCUCRefreshUpdateProgress,&origRefreshUpdateProgress);
            Swizzle(cls,@selector(finish:),(IMP)LCUCRefreshFinish,&origRefreshFinish);
            gBGHooksInstalled=origRefreshUpdateProgress&&origRefreshFinish;
        }
        LCUC_LOG(@"refresh hooks installed=%d class=%@",gBGHooksInstalled,
                 cls?NSStringFromClass(cls):@"NOT FOUND (degrade to BG + foreground)");
    }@catch(NSException *e){
        gBGHooksInstalled=NO;
        LCUC_LOG(@"refresh hooks exception: %@ (degrade to BG + foreground)",e);
    }
}


// guest 延迟检测（0.9.16）：打开 App 后 30 秒，若距最新一次检测已过间隔，
// 异步补检一次——一直在 guest 里玩、本体没机会检时不再永远漏检。
// 未到期则按剩余时间再排（封顶 30 分钟醒一次），手动间隔/禁用不排。
static NSTimeInterval LCUCLatestCheckTime(void){
    return MAX(MAX(MAX(LCUCDetectDouble(kLastCheck),LCUCDetectDouble(kLastAutoCheck)),
               LCUCDetectDouble(kLastAttempt)),LCUCDetectDouble(@"LCUC.lastBGCheck"));
}
static void LCUCGuestScheduleDelayedCheck(NSTimeInterval delay){
    static NSUInteger generation=0;
    NSUInteger gen=++generation; // 新排程作废旧排程，防 DidBecomeActive 重复排
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),
                   dispatch_get_main_queue(),^{
        if(gen!=generation)return;
        BOOL active=LCUCAppStateSignal()==0;
        NSTimeInterval last=LCUCLatestCheckTime(), now=NSDate.date.timeIntervalSince1970;
        LCUCGuestCheckDecision d=LCUCGuestCheckDecisionForState(
            LCUCIsGuestProcess(),LCUCIsSideStoreProcess(),LCUCIsLiveProcess(),
            LCUCIsExtensionProcess()&&!LCUCIsLiveProcess(),
            active,Enabled(),IntervalHours(),last,now);
        LCUC_LOG(@"guest delayed check decision=%@ interval=%ldh last=%.0f ago=%.0fmin",
                 LCUCGuestCheckDecisionName(d),(long)IntervalHours(),last,
                 last>0?(now-last)/60:-1);
        if(d==LCUCGuestCheckRun){
            gGuestDelayedCheckAllowed=YES;
            CheckUpdates(NO,@"guest-delayed",^{
                gGuestDelayedCheckAllowed=NO;
                LCUCGuestScheduleDelayedCheck(1800); // 常驻 guest 里下一周期继续守
            });
        }else if(d==LCUCGuestCheckSkipNotDue){
            NSTimeInterval remain=IntervalHours()*3600-(now-last);
            LCUCGuestScheduleDelayedCheck(MIN(MAX(remain+5,30),1800));
        }
        // not-active/manual/disabled/not-guest：不排，回前台 DidBecomeActive 重新排
    });
}
static void LCUCInitGuest(void){
        // 多任务 guest：也显示宠物（自定义形象走共享设置）。
        // 只装宠物+认领心跳，不跑检测/角标/安全模式，防与本体重复。
        // 只在 Active 后调用（见 LCUCInit 策略），后台刷新进程不会走到这里。
        dispatch_async(dispatch_get_main_queue(),^{
            @try{
                [LCUCManager shared].petActiveAt=NSDate.date.timeIntervalSince1970;
                if(TriggerType()==3)[LCUCManager.shared installGesture:NO];
                [LCUCManager.shared startPetClaimTimer];
                [LCUCManager.shared petClaimTick]; // 首开立即接管，不等 1 秒 timer
                [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                        [LCUCManager shared].petActiveAt=NSDate.date.timeIntervalSince1970; // 最新激活者胜
                        [UD() synchronize];
                        if(TriggerType()==3)[LCUCManager.shared installGesture:NO];
                        [LCUCManager.shared petClaimTick]; // 立即接管显示，无空窗
                        LCUCGuestScheduleDelayedCheck(30);
                    }];
                [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                        [LCUCManager.shared petHideForResign:@"resign-active"]; // 立即消失+释放
                    }];
                [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                        [LCUCManager.shared petHideForResign:@"enter-background"];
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
                [NSNotificationCenter.defaultCenter addObserverForName:@"LCUCFloatStateChanged"
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                        @try{[LCUCManager.shared refreshFloatState];}@catch(NSException *e){}
                    }];
                [LCUCManager.shared refreshFloatState]; // guest 首帧即启动帧时钟
                LCUC_LOG(@"guest pet init trigger=%ld",(long)TriggerType());
                LCUCGuestScheduleDelayedCheck(30);
            }@catch(NSException *e){ LCUC_LOG(@"guest pet init exception: %@",e); }
        });
}
static void LCUCInitHost(void){
    // 文件迁移只在宿主真正 Active 后做：旧版 constructor 同步迁移，
    // SideStore 主进程/guest 里也会跑，抢后台刷新预算。
    LCUCMigratePluginFiles();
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
        if(TriggerType()==3&&!LCUCManager.shared.floatBtn){
            __block int _try=0;
            __block void (^_retry)(void);
            __weak void (^_weakRetry)(void);
            _retry=^{
                if(LCUCManager.shared.floatBtn||TriggerType()!=3||++_try>30)return;
                @try{[LCUCManager.shared installGesture:NO];}@catch(NSException *e){}
                if(!LCUCManager.shared.floatBtn)
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),_weakRetry);
            };
            _weakRetry=_retry;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),_retry);
        }
        DiagReset(); // 旧诊断日志不保留：每次启动清空，只记本次
        if(gSafeMode)
            LCUC_LOG(@"SAFE MODE: previous launch did not finish init, auto-check/hooks disabled, manual check still available");
        LCUC_LOG(@"loaded %@ safeMode=%d trigger=%ld",LCUC_VERSION,gSafeMode,(long)TriggerType());
        // 默认形象=哆啦A梦（未选过形象自动用默认，已选形象保留）
        if(![UD() boolForKey:@"LCUC.v036"]){
            [UD() setBool:YES forKey:@"LCUC.v036"];
            // 清掉旧版永久缓存的空候选，下次检测重新搜索
            NSMutableDictionary *cd=[SafeDict(LCUCDetectValue(kCandidates)) mutableCopy];
            for(NSString *k in [cd.allKeys copy]) if(!SafeArray(SafeDict(cd[k])[@"items"]).count)[cd removeObjectForKey:k];
            LCUCDetectSet(kCandidates,cd);
            LCUC_LOG(@"upgraded to 0.3.6: guard+empty candidates cleared");
        }
        if(![UD() boolForKey:@"LCUC.v0910SearchFix"]){
            [UD() setBool:YES forKey:@"LCUC.v0910SearchFix"];
            // 0.9.10 搜索修复一次性生效：清旧空候选缓存（手动1h/自动24h 会挡住重搜）
            // 与已绑定 app 的候选残留；保留有候选、ignored、bindings。
            NSDictionary *pruned=LCUCPruneCandidatesForUpgrade(
                SafeDict(LCUCDetectValue(kCandidates)),
                SafeDict(LCUCDetectValue(kBindings)));
            LCUCDetectSet(kCandidates,pruned);
            LCUC_LOG(@"upgraded to 0.9.10: empty/bound candidates pruned, kept %lu",
                     (unsigned long)pruned.count);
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
            LCUC_LOG(@"lifecycle didEnterBackground"); LCUCFullLogSync();
            [LCUCManager.shared stopFloatAnimations];
            SyncAppBadge(); // 退后台再标记 LC 图标，有更新必有角标
            [UD() synchronize];
            LCUCBGSubmitRequest(); // 退后台续 BG 请求，earliest=上次检测+间隔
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
            [LCUCManager.shared petClaimTick]; // 回主页立即按认领恢复/隐藏，无空窗
            LCUCBGAbort(@"foreground",NO); // 回前台后台轻量让路，前台全量补检
            // 回前台只过间隔门：未到只读缓存红点，不扫描不联网
            MaybeAutoCheck(LCUC_L(@"回前台"),nil);
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            LCUC_LOG(@"lifecycle willResignActive"); LCUCFullLogSync();
            [LCUCManager.shared petHideForResign:@"host-resign"]; // 切去 guest 时主页宠物消失，不双显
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
        LCUCBGSubmitRequest();
      }@catch(NSException *e){
        LCUC_LOG(@"LCUCInit exception: %@",e);
        gSafeMode=YES;
      }
    });
}

static NSUncaughtExceptionHandler *gPrevExceptionHandler;
static void LCUCExceptionHandler(NSException *e){
    if(gFullLogEnabled){
        LCUCFullLogAppendSync([NSString stringWithFormat:@"UNCAUGHT EXCEPTION %@ %@\n%@",
            e.name,e.reason,[e.callStackSymbols componentsJoinedByString:@"\n"]],YES);
        LCUCFullLogSync();
    }
    if(gPrevExceptionHandler)gPrevExceptionHandler(e);
}
__attribute__((constructor)) static void LCUCInit(void){
    gPrevExceptionHandler=NSGetUncaughtExceptionHandler();
    NSSetUncaughtExceptionHandler(LCUCExceptionHandler);
    // 后台零启动（0.9.7 重大修复）：旧版 constructor 无条件全量初始化——
    // 快捷指令/AppIntent 后台拉起 LiveContainer 主进程时，宠物重试、0.5s 认领 timer、
    // LoadCache、banner 类扫描、通知 delegate、6s 后联网检测全在后台跑；
    // LiveProcess 里的 SideStore 刷新进程也起 1s 宠物 timer 同步 defaults，
    // 抢后台执行预算并与证书刷新竞态，表现为必须保持 SideStore 前台才刷得动。
    // 现在：Active 前只注册一个 DidBecomeActive 观察者，其余什么都不做。
    BOOL guest=LCUCIsGuestProcess();
    BOOL sideStore=LCUCIsSideStoreProcess();
    BOOL liveProcess=LCUCIsLiveProcess();
    BOOL extension=LCUCIsExtensionProcess();
    NSInteger state=LCUCAppStateSignal();
    BOOL lcSignal=LCUCHasLCSignal();
    LCUCInitDecision decision=LCUCInitDecisionForSignals(guest,sideStore,liveProcess,extension,lcSignal,state);
    gFullLogEnabled=(decision!=LCUCInitInert);
    LCUC_LOG(@"init policy decision=%@ process=%@ bundle=%@ state=%ld guest=%d sideStore=%d liveProcess=%d extension=%d lcSignal=%d",
             LCUCInitDecisionName(decision),
             NSProcessInfo.processInfo.processName?:@"?",
             NSBundle.mainBundle.bundleIdentifier?:@"?",
             (long)state,guest,sideStore,liveProcess,extension,lcSignal);
    // 0.9.8 后台兼得极小段：只注册 BG handler + RefreshHandler 观察点，
    // 其余仍等 Active 初始化（宿主以外进程在函数内直接跳过）。
    LCUCBGInstallConstructorHooks(guest,sideStore,liveProcess,extension,lcSignal);
    if(decision==LCUCInitInert)return;
    if(decision==LCUCInitNow){
        if(guest)LCUCInitGuest(); else LCUCInitHost();
        return;
    }
    __block id token=nil;
    token=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            if(token){[NSNotificationCenter.defaultCenter removeObserver:token];token=nil;}
            LCUC_LOG(@"init deferred start guest=%d sideStore=%d liveProcess=%d",guest,sideStore,liveProcess);
            if(guest)LCUCInitGuest(); else LCUCInitHost();
        }];
}
