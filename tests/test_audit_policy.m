#import <Foundation/Foundation.h>
#import "LCUCAuditPolicy.h"
#include <stdio.h>
static int pass=0,fail=0;
#define CHECK(c,m) do{if(c)pass++;else{fail++;fprintf(stderr,"[FAIL] %s\n",m);}}while(0)
int main(void){@autoreleasepool{
 // P0 BG abort 死锁回归：abort->finish 后 checking 清、锁可再获
 LCUCBGState s={0,0,NO,NO};
 NSUInteger g1=LCUCBGBegin(&s);
 CHECK(g1&&s.checking,"bg begin checking");
 CHECK(LCUCBGBegin(&s)==0,"bg second begin blocked while checking");
 CHECK(LCUCBGAbortState(&s),"bg abort accepted");
 NSInteger r=LCUCBGFinishState(&s,g1);
 CHECK(!(r&1),"bg aborted result discarded");
 CHECK((r&2)&&!s.checking&&s.ownerGeneration==0,"bg abort finish clears checking owner");
 NSUInteger g2=LCUCBGBegin(&s);
 CHECK(g2&&s.checking,"bg lock reacquirable after abort finish");
 // 旧轮 finish 不清新轮
 NSInteger rOld=LCUCBGFinishState(&s,g1);
 CHECK(rOld==0&&s.checking&&s.ownerGeneration==g2,"bg stale finish does not clear new round");
 NSInteger r2=LCUCBGFinishState(&s,g2);
 CHECK((r2&1)&&(r2&2)&&!s.checking,"bg normal finish current+cleanup");
 // abort 后无 finish 前不能开新轮（清理所有权未释放）
 NSUInteger g3=LCUCBGBegin(&s); LCUCBGAbortState(&s);
 CHECK(LCUCBGBegin(&s)==0,"bg no new round before abort cleanup");
 LCUCBGFinishState(&s,g3);
 CHECK(LCUCBGBegin(&s)!=0,"bg new round after cleanup");

 // 源覆盖：前台成功替换、失败保留、停用剔除、legacy 全成功退场
 NSDictionary *old=@{@"https://a":@[@"com.a",@"com.old"],@"https://b":@[@"com.b"],
                     @"https://off":@[@"com.off"],@"__legacy__":@[@"com.legacy"]};
 NSDictionary *round=@{@"https://a":@[@"com.a2"]};
 NSDictionary *m=LCUCMergeSourceCovered(old,round,[NSSet setWithObject:@"https://a"],
     [NSSet setWithObjects:@"https://a",@"https://b",nil],YES);
 NSSet *u=LCUCSourceCoveredUnion(m);
 CHECK([u containsObject:@"com.a2"]&&![u containsObject:@"com.old"],"fg success source replaces coverage");
 CHECK([u containsObject:@"com.b"],"fg failed source keeps coverage");
 CHECK(![u containsObject:@"com.off"],"disabled source coverage removed");
 CHECK([u containsObject:@"com.legacy"],"legacy kept while a source failed");
 NSDictionary *m2=LCUCMergeSourceCovered(old,@{@"https://a":@[@"com.a2"],@"https://b":@[]},
     [NSSet setWithObjects:@"https://a",@"https://b",nil],
     [NSSet setWithObjects:@"https://a",@"https://b",nil],YES);
 NSSet *u2=LCUCSourceCoveredUnion(m2);
 CHECK(![u2 containsObject:@"com.b"]&&![u2 containsObject:@"com.legacy"],
       "fg all success recomputes, empty source and legacy drop");
 // 后台合并写入：成功源并集，其余保留
 NSDictionary *m3=LCUCMergeSourceCovered(old,round,[NSSet setWithObject:@"https://a"],
     [NSSet setWithObjects:@"https://a",@"https://b",nil],NO);
 NSSet *u3=LCUCSourceCoveredUnion(m3);
 CHECK([u3 containsObject:@"com.old"]&&[u3 containsObject:@"com.a2"]&&[u3 containsObject:@"com.b"],
       "bg success merges without dropping old");
 CHECK(![u3 containsObject:@"com.off"],"bg disabled removed");

 // App 忽略统一判定
 NSDictionary *cands=@{@"com.x":@{@"ignored":@YES},@"com.y":@{@"handled":@YES}};
 CHECK(LCUCIsAppIgnoredIn(cands,@"com.x"),"app ignored yes");
 CHECK(!LCUCIsAppIgnoredIn(cands,@"com.y"),"handled not app ignored");
 CHECK(!LCUCIsAppIgnoredIn(cands,nil),"app ignored nil bid");

 // 版本忽略：只匹配被忽略的那个版本，新版本/hash 必须重新提醒
 // Facet 实测形态：源版本是 commit hash，旧版按字符串比大小会永久吞新版
 NSDictionary *igHash=@{@"com.facet":@"b60a95af1234567890abcdef1234567890ab44da4"};
 CHECK(LCUCIsVersionIgnoredIn(igHash,@"com.facet",@"b60a95af1234567890abcdef1234567890ab44da4"),
       "version ignore same hash suppressed");
 CHECK(LCUCIsVersionIgnoredIn(igHash,@"com.facet",@"B60A95AF1234567890ABCDEF1234567890AB44DA4"),
       "version ignore hash case-insensitive");
 CHECK(!LCUCIsVersionIgnoredIn(igHash,@"com.facet",@"a111111111111111111111111111111111111111"),
       "version ignore new hash alphabetically lower reminds again");
 CHECK(!LCUCIsVersionIgnoredIn(igHash,@"com.facet",@"f222222222222222222222222222222222222222"),
       "version ignore new hash alphabetically higher reminds again");
 CHECK(!LCUCIsVersionIgnoredIn(igHash,@"com.facet",@"0.2.7"),
       "version ignore hash then real version reminds again");
 CHECK(!LCUCIsVersionIgnoredIn(@{@"com.x":@"0.2.6"},@"com.x",@"b60a95af1234567890abcdef1234567890ab44da4"),
       "version ignore real then hash reminds again");
 CHECK(LCUCIsVersionIgnoredIn(@{@"com.x":@"1.98.16"},@"com.x",@"v1.98.16"),
       "version ignore v-prefix same version");
 CHECK(LCUCIsVersionIgnoredIn(@{@"com.x":@"v1.98.16"},@"com.x",@"1.98.16"),
       "version ignore stored v-prefix same version");
 CHECK(LCUCIsVersionIgnoredIn(@{@"com.x":@"1.0"},@"com.x",@"1.0.0"),
       "version ignore 1.0 equals 1.0.0");
 CHECK(!LCUCIsVersionIgnoredIn(@{@"com.x":@"1.98.16"},@"com.x",@"1.98.17"),
       "version ignore higher version reminds again");
 CHECK(!LCUCIsVersionIgnoredIn(@{@"com.x":@"1.98.16"},@"com.x",@"1.98.15"),
       "version ignore different lower version not matched");
 CHECK(LCUCIsVersionIgnoredIn(@{@"com.x":@"1.0-beta"},@"com.x",@"1.0-beta"),
       "version ignore same prerelease");
 CHECK(!LCUCIsVersionIgnoredIn(@{@"com.x":@"1.0-beta"},@"com.x",@"1.0"),
       "version ignore prerelease then release reminds");
 CHECK(!LCUCIsVersionIgnoredIn(@{@"com.x":@"1.0-beta"},@"com.x",@"1.0-beta2"),
       "version ignore different prerelease reminds");
 CHECK(LCUCIsVersionIgnoredIn(@{@"com.x":@"v2.0.4-terminus"},@"com.x",@"2.0.4"),
       "version ignore channel suffix tag vs plain source version");
 CHECK(LCUCIsVersionIgnoredIn(@{@"com.x":@"2.0.4"},@"com.x",@"v2.0.4-terminus"),
       "version ignore plain vs channel suffix tag");
 CHECK(!LCUCIsVersionIgnoredIn(@{@"com.x":@"v2.0.4-terminus"},@"com.x",@"2.0.5"),
       "version ignore channel suffix higher core reminds");
 CHECK(!LCUCIsVersionIgnoredIn(@{@"com.x":@"1.0-rc1"},@"com.x",@"1.0"),
       "version ignore rc then release reminds");
 CHECK(!LCUCIsVersionIgnoredIn(igHash,@"com.other",@"b60a95af1234567890abcdef1234567890ab44da4"),
       "version ignore other bid not suppressed");
 CHECK(!LCUCIsVersionIgnoredIn(igHash,@"com.facet",nil),"version ignore nil version");
 CHECK(!LCUCIsVersionIgnoredIn(nil,@"com.facet",@"1.0"),"version ignore nil table");
 // App 忽略与版本忽略独立：App 忽略不看版本，一直抑制直到取消
 CHECK(LCUCIsAppIgnoredIn(cands,@"com.x")&&
       !LCUCIsVersionIgnoredIn(@{@"com.x":@"1.0"},@"com.x",@"2.0"),
       "app ignore persists across versions, version ignore does not");
 // 忽略列表短显示
 CHECK([LCUCShortVersionForDisplay(@"b60a95af1234567890abcdef1234567890ab44da4")
        isEqualToString:@"b60a95af…44da4"],"short display hash truncated");
 CHECK([LCUCShortVersionForDisplay(@"1.98.16") isEqualToString:@"1.98.16"],
       "short display normal version unchanged");
 CHECK([LCUCShortVersionForDisplay(nil) isEqualToString:@""],"short display nil empty");

 // 桌宠跟随当前页面：最新激活者胜，旧页立即消失
 // 打开第一个：无认领 -> 写并显示
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,0,0,0,111,1000,1000)==LCUCPetClaimWrite,
       "follow first app claims");
 // 打开第二个（activeAt 更新），第一个心跳还新鲜 -> 立即接管不等过期
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,111,1000,1000,222,1001,1001)==LCUCPetClaimWrite,
       "follow second app takeover immediately despite fresh heartbeat");
 // 第一个还在 tick（activeAt 旧）-> 隐藏停写
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,222,1001,1001,111,1000,1001)==LCUCPetClaimHideOther,
       "follow old app hides after takeover");
 // 打开第三个同理接管，第二个隐藏
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,222,1002,1001,333,1002,1002)==LCUCPetClaimWrite,
       "follow third app takeover");
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,333,1002,1002,222,1001,1002)==LCUCPetClaimHideOther,
       "follow second hides when third opens");
 // 快速切回第一个：重新激活 activeAt 最新 -> 再次接管
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,333,1003,1002,111,1003,1003)==LCUCPetClaimWrite,
       "follow switch back retakes");
 // 自己续期
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,111,1003,1003,111,1003,1004)==LCUCPetClaimWrite,
       "follow own claim renews");
 // 非 Active 立即隐藏+释放（Resign/后台）
 CHECK(LCUCPetFollowDecision(YES,NO,YES,NO,111,1003,1003,111,1003,1003)==LCUCPetClaimHideSelf,
       "follow resign hides self");
 // 被杀/挂起心跳过期：即使对方 activeAt 更新也可接管
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,222,1000,1005,111,1001,1003)==LCUCPetClaimWrite,
       "follow expired heartbeat takeover");
 // 旧版认领无 activeAt：新前台立即接管
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,222,1001,0,111,1001,1001)==LCUCPetClaimWrite,
       "follow legacy claim takeover");
 // 同毫秒激活 pid 大者胜防抢
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,222,1001,1001,111,1001,1001)==LCUCPetClaimHideOther,
       "follow same-ms larger pid wins");
 CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,111,1001,1001,222,1001,1001)==LCUCPetClaimWrite,
       "follow same-ms larger pid writes");
 // 设置打开/非宠物/无宠物释放
 CHECK(LCUCPetFollowDecision(YES,YES,YES,YES,0,0,0,111,1001,1001)==LCUCPetClaimRelease,
       "follow settings open releases");
 CHECK(LCUCPetFollowDecision(NO,NO,YES,YES,0,0,0,111,1001,1001)==LCUCPetClaimRelease,
       "follow non-pet trigger releases");
 CHECK(LCUCPetFollowDecision(YES,NO,NO,YES,0,0,0,111,1001,1001)==LCUCPetClaimRelease,
       "follow no float releases");
 // host 主页：新鲜 guest 认领藏，释放/过期恢复
 CHECK(LCUCPetHostShouldHide(YES,222,1001,999,1002),"host hides while guest claims");
 CHECK(!LCUCPetHostShouldHide(YES,0,0,999,1002),"host shows after release");
 CHECK(!LCUCPetHostShouldHide(YES,222,1000,999,1003),"host shows after claim expiry");
 CHECK(!LCUCPetHostShouldHide(NO,222,1001,999,1002),"host non-pet never hides by claim");

 // 前台 owner：切换到第二个，第一个藏第二个显；回主页 guest 全藏 host 显
 CHECK(LCUCPetFrontDecisionFor(222,1000,111,NO,1000.1)==LCUCPetFrontHide,"front other guest hides");
 CHECK(LCUCPetFrontDecisionFor(222,1000,222,NO,1000.1)==LCUCPetFrontShow,"front current guest shows");
 CHECK(LCUCPetFrontDecisionFor(999,1000,999,NO,1000.1)==LCUCPetFrontShow,"front home host shows");
 CHECK(LCUCPetFrontDecisionFor(999,1000,111,NO,1000.1)==LCUCPetFrontHide,"front home guest hides");
 CHECK(LCUCPetFrontDecisionFor(0,1000,111,YES,1000.1)==LCUCPetFrontShow,"front uuid match shows");
 CHECK(LCUCPetFrontDecisionFor(222,1000,111,NO,1003)==LCUCPetFrontUnknown,"front stale owner fallback");
 CHECK(LCUCPetFrontDecisionFor(0,0,111,NO,1000)==LCUCPetFrontUnknown,"front no owner fallback");
 // 6 guest 轮切 owner 序列：每步恰一只显
 { NSInteger pids[6]={101,102,103,104,105,106};
   for(int step=0;step<6;step++){ int vis=0;
     for(int i=0;i<6;i++) if(LCUCPetFrontDecisionFor(pids[step],2000+step,pids[i],NO,2000+step)==LCUCPetFrontShow) vis++;
     CHECK(vis==1,"front rotation exactly one visible"); }
   int vis=0; for(int i=0;i<6;i++) if(LCUCPetFrontDecisionFor(999,2010,pids[i],NO,2010)==LCUCPetFrontShow) vis++;
   CHECK(vis==0,"front home no guest visible"); }

 // 验收矩阵：6 个 guest 轮切 + 回主页，每次只有当前页一只
 {
  NSInteger pids[6]={101,102,103,104,105,106};
  NSTimeInterval activeAt[6]={0,0,0,0,0,0};
  NSInteger claimId=0; NSTimeInterval claimAt=0, claimActiveAt=0;
  // 依次打开 6 个 App：第 k 个激活，其余 Resign；每步全员 tick 判定可见数
  for(int step=0;step<6;step++){
   NSTimeInterval t=2000+step;
   activeAt[step]=t; // 最新激活
   // 当前页先 tick 接管（DidBecomeActive 立即 tick）
   LCUCPetClaimDecision d=LCUCPetFollowDecision(YES,NO,YES,YES,claimId,claimAt,claimActiveAt,pids[step],activeAt[step],t);
   CHECK(d==LCUCPetClaimWrite,"matrix current guest takes over");
   claimId=pids[step]; claimAt=t; claimActiveAt=activeAt[step];
   int visible=0;
   for(int i=0;i<6;i++){
    BOOL isActive=(i==step);
    LCUCPetClaimDecision di=LCUCPetFollowDecision(YES,NO,YES,isActive,claimId,claimAt,claimActiveAt,pids[i],activeAt[i],t);
    if(di==LCUCPetClaimWrite)visible++;
    if(i!=step)CHECK(di==LCUCPetClaimHideSelf,"matrix non-current guest hidden");
   }
   CHECK(visible==1,"matrix exactly one pet among 6 guests");
   CHECK(LCUCPetHostShouldHide(YES,claimId,claimAt,999,t),"matrix host hidden while guest open");
  }
  // 切回 LC 主页：当前 guest Resign 释放，主页恢复，6 guest 全隐藏
  claimId=0; claimAt=0; claimActiveAt=0;
  int visible=0;
  for(int i=0;i<6;i++){
   LCUCPetClaimDecision di=LCUCPetFollowDecision(YES,NO,YES,NO,claimId,claimAt,claimActiveAt,pids[i],activeAt[i],2010);
   if(di==LCUCPetClaimWrite)visible++;
  }
  CHECK(visible==0,"matrix all guests hidden back home");
  CHECK(!LCUCPetHostShouldHide(YES,claimId,claimAt,999,2010),"matrix host pet back home");
  // 快速来回切 1->6->1：每次最新激活接管
  activeAt[0]=2020;
  CHECK(LCUCPetFollowDecision(YES,NO,YES,YES,106,2005,2005,101,2020,2020)==LCUCPetClaimWrite,
        "matrix rapid switch back to first retakes");
 }

 // 同版本 downloadURL 优先
 CHECK(LCUCShouldReplaceUpdate(@"1.0",nil,@"1.0",@"https://x/a.ipa"),"same ver dl wins");
 CHECK(!LCUCShouldReplaceUpdate(@"1.0",@"https://x/a.ipa",@"1.0",nil),"same ver no-dl does not replace");
 CHECK(LCUCShouldReplaceUpdate(@"1.0",@"https://x/a.ipa",@"1.1",nil),"newer wins");
 CHECK(!LCUCShouldReplaceUpdate(@"1.1",nil,@"1.0",@"https://x/a.ipa"),"older never replaces");

 // 前台范围外保留与后台一致 / 后台部分合并
 CHECK(LCUCForegroundKeepOldUpdate(0,1,YES,YES,NO,YES,NO),"fg source out of scope keep");
 CHECK(LCUCForegroundKeepOldUpdate(1,0,NO,YES,NO,YES,NO),"fg github out of scope keep");
 CHECK(LCUCForegroundKeepOldUpdate(2,2,YES,NO,NO,YES,NO),"fg local unchecked keep");
 CHECK(!LCUCForegroundKeepOldUpdate(0,2,YES,YES,NO,YES,NO),"fg source rechecked drop");
 CHECK(LCUCForegroundKeepOldUpdate(1,2,YES,YES,YES,YES,NO),"fg channel failed keep");
 CHECK(!LCUCForegroundKeepOldUpdate(2,2,YES,NO,NO,YES,YES),"fg ignored drop");
 CHECK(LCUCBGShouldDiscardRound(3,0),"bg all channels failed discard");
 CHECK(!LCUCBGShouldDiscardRound(3,1),"bg partial success merges");
 CHECK(LCUCBGShouldDiscardRound(0,0),"bg no tasks discard");

 // 手动锁重试上限+代次
 CHECK(LCUCManualLockShouldRetry(0,5,5),"manual retry first");
 CHECK(!LCUCManualLockShouldRetry(6,5,5),"manual retry cap");
 CHECK(!LCUCManualLockShouldRetry(0,4,5),"manual retry stale generation");

 // 候选 prerelease 与已绑定同口径 + zip 不自动绑
 NSArray *rels=@[
   @{@"tag_name":@"v2.0-beta",@"prerelease":@YES,@"assets":@[@{@"name":@"a.ipa",@"browser_download_url":@"https://x/a.ipa"}]},
   @{@"tag_name":@"v1.5",@"prerelease":@NO,@"assets":@[@{@"name":@"a.zip"}]},
   @{@"tag_name":@"v1.4",@"prerelease":@NO,@"assets":@[@{@"name":@"a.ipa",@"browser_download_url":@"https://x/old.ipa"}]}];
 NSString *kind=nil,*dl=nil;
 NSDictionary *sel=LCUCSelectRelease(rels,YES,&kind,&dl);
 CHECK([sel[@"tag_name"] isEqual:@"v1.5"],"candidate prefers stable over newer prerelease");
 CHECK([kind isEqual:@"zip"]&&dl==nil,"zip kind no direct dl");
 CHECK(!LCUCCandidateAutoBindAllowed(kind,dl),"zip not auto-bound");
 NSArray *preOnly=@[rels[0]];
 sel=LCUCSelectRelease(preOnly,YES,&kind,&dl);
 CHECK([sel[@"tag_name"] isEqual:@"v2.0-beta"]&&LCUCCandidateAutoBindAllowed(kind,dl),
       "prerelease fallback like bound, ipa auto-bind allowed");
 NSArray *noAsset=@[@{@"tag_name":@"v3.0",@"assets":@[@{@"name":@"notes.txt"}]}];
 CHECK(LCUCSelectRelease(noAsset,YES,&kind,&dl)==nil,"candidate requires installable asset");
 CHECK(LCUCSelectRelease(noAsset,NO,&kind,&dl)!=nil,"bound selection no asset still picks release");

 // 下载包内版本关系
 CHECK(LCUCDownloadVersionDecision(@"1.1",@"1.1",@"1.0")==0,"download newer ok");
 CHECK(LCUCDownloadVersionDecision(@"1.0",@"1.1",@"1.0")==1,"download not above installed reject");
 CHECK(LCUCDownloadVersionDecision(@"0.9",@"1.1",@"1.0")==1,"download downgrade reject");
 CHECK(LCUCDownloadVersionDecision(nil,@"1.1",@"1.0")==2,"download missing version reject");
 CHECK(LCUCDownloadVersionDecision(@"1.0.1",@"1.1",@"1.0")==0,"plist below target but above installed ok pending map");

 // 版本映射待确认：取消安装不确认，装后痕迹才确认
 NSDictionary *pend=@{@"src":@"1.98.16",@"plist":@"1.0.0",@"build":@"1",
                      @"preVer":@"1.0.0",@"preBuild":@"1",@"handedAt":@1000};
 CHECK(!LCUCVMPendingConfirmed(pend,@"1.0.0",@"1",900),"cancelled install not confirmed");
 CHECK(LCUCVMPendingConfirmed(pend,@"1.0.0",@"1",1100),"post-install mtime confirms");
 NSDictionary *notHanded=@{@"src":@"1.98.16",@"plist":@"1.0.0",@"build":@"1"};
 CHECK(!LCUCVMPendingConfirmed(notHanded,@"1.0.0",@"1",1100),"not handed never confirms");
 CHECK(!LCUCVMPendingConfirmed(pend,@"0.9.0",@"1",1100),"installed mismatch not confirmed");

 // 自更新 https+digest 门
 NSString *digest=[@"sha256:" stringByAppendingString:
   [@"" stringByPaddingToLength:64 withString:@"a" startingAtIndex:0]];
 CHECK(LCUCSelfUpdateAutoReplaceAllowed(@"https://github.com/x/y.dylib",digest),
       "self https+digest auto replace");
 CHECK(!LCUCSelfUpdateAutoReplaceAllowed(@"http://github.com/x/y.dylib",digest),
       "self http never auto replace");
 CHECK(!LCUCSelfUpdateAutoReplaceAllowed(@"https://github.com/x/y.dylib",nil),
       "self missing digest no auto replace");
 CHECK(!LCUCSelfUpdateAutoReplaceAllowed(@"https://github.com/x/y.dylib",@"sha256:xyz"),
       "self bad digest no auto replace");


 // 资产选择：正式包胜变体
 NSDictionary *ba=LCUCSelectAsset(@[
   @{@"name":@"Cyanide-A13-redirect.ipa",@"browser_download_url":@"u1"},
   @{@"name":@"Cyanide-2.0.11-beta9.ipa",@"browser_download_url":@"u2"},
   @{@"name":@"Cyanide-simulator.ipa",@"browser_download_url":@"u3"}],@"Cyanide Terminus");
 CHECK([ba[@"browser_download_url"] isEqualToString:@"u2"],"asset formal beats redirect");
 // 预发布更新于正式版选预发布
 NSArray *mix=@[
   @{@"tag_name":@"2.0.0",@"prerelease":@NO,@"published_at":@"2026-01-01T00:00:00Z",
     @"assets":@[@{@"name":@"a-2.0.0.ipa",@"browser_download_url":@"s"}]},
   @{@"tag_name":@"beta-9",@"prerelease":@YES,@"published_at":@"2026-02-01T00:00:00Z",
     @"assets":@[@{@"name":@"a-2.0.11-beta9.ipa",@"browser_download_url":@"b"}]}];
 NSString *k2=nil,*d2=nil;
 NSDictionary *sel2=LCUCSelectRelease(mix,NO,&k2,&d2);
 CHECK([sel2[@"tag_name"] isEqualToString:@"beta-9"],"newer prerelease wins");
 CHECK([d2 isEqualToString:@"b"],"prerelease asset dl");
 printf("audit_policy: %d passed, %d failed\n",pass,fail);
 return fail?1:0;
}}
