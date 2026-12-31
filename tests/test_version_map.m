#import <Foundation/Foundation.h>
#import "LCUCVersionMapPolicy.h"
#include <stdio.h>
static int pass=0,fail=0;
#define CHECK(c,m) do{if(c)pass++;else{fail++;fprintf(stderr,"[FAIL] %s\n",m);}}while(0)
int main(void){@autoreleasepool{
 // iCTRL 场景：源 1.98.16，IPA plist 1.0.0 build 1
 CHECK(LCUCVMShouldRecord(@"1.98.16",@"1.0.0"),"ictrl mismatch records");
 CHECK(LCUCVMShouldRecord(@"v1.98.16",@"1.0.0"),"v prefix records");
 NSDictionary *e=@{@"src":@"1.98.16",@"plist":@"1.0.0",@"build":@"1"};
 CHECK(LCUCVMIsSuppressed(e,@"1.98.16",@"1.0.0",@"1"),"ictrl same src suppressed");
 CHECK(LCUCVMIsSuppressed(e,@"v1.98.16",@"1.0.0",@"1"),"ictrl v tag suppressed");
 CHECK(LCUCVMIsSuppressed(e,@"1.98.16",@"1.0.0",nil),"unknown build suppressed");
 // 源再升版 -> 再提示
 CHECK(!LCUCVMIsSuppressed(e,@"1.98.17",@"1.0.0",@"1"),"source bump prompts again");
 CHECK(!LCUCVMIsSuppressed(e,@"2.0.0",@"1.0.0",@"1"),"source major prompts again");
 // 真更新：已安装 plist/build 变了 -> 不吞
 CHECK(!LCUCVMIsSuppressed(e,@"1.98.16",@"0.9.0",@"1"),"older plist prompts");
 CHECK(!LCUCVMIsSuppressed(e,@"1.98.16",@"1.0.0",@"2"),"build changed prompts");
 CHECK(!LCUCVMIsSuppressed(e,@"1.98.16",@"1.0.1",@"1"),"newer plist not suppressed by map");
 // 一致不记录；plist 更高（Filza 类）也要记录
 CHECK(!LCUCVMShouldRecord(@"1.0.0",@"1.0.0"),"equal no record");
 CHECK(!LCUCVMShouldRecord(@"v1.0.0",@"1.0.0"),"v equal no record");
 CHECK(LCUCVMShouldRecord(@"1.0.0",@"1.0.1"),"plist higher records");
 CHECK(!LCUCVMShouldRecord(nil,@"1.0.0"),"nil src no record");
 CHECK(!LCUCVMShouldRecord(@"1.98.16",nil),"nil plist no record");
 CHECK(!LCUCVMShouldRecord(@"",@"1.0.0"),"empty src no record");
 // 无/坏记录不抑制
 CHECK(!LCUCVMIsSuppressed(nil,@"1.98.16",@"1.0.0",@"1"),"no entry prompts");
 CHECK(!LCUCVMIsSuppressed(@{},@"1.98.16",@"1.0.0",@"1"),"empty entry prompts");
 CHECK(!LCUCVMIsSuppressed(e,nil,@"1.0.0",@"1"),"nil src prompts");
 CHECK(!LCUCVMIsSuppressed(e,@"1.98.16",nil,@"1"),"nil installed prompts");
 // 存储决策
 CHECK(LCUCVMShouldStore(nil,@"1.98.16",@"1.0.0",@"1"),"store first");
 CHECK(!LCUCVMShouldStore(e,@"1.98.16",@"1.0.0",@"1"),"same mapping no rewrite");
 CHECK(LCUCVMShouldStore(e,@"1.98.17",@"1.0.0",@"1"),"higher src overwrites");
 CHECK(!LCUCVMShouldStore(e,@"1.98.15",@"1.0.0",@"1"),"lower src keeps old");
 CHECK(LCUCVMShouldStore(e,@"1.98.16",@"1.0.0",@"2"),"build change overwrites");
 CHECK(LCUCVMShouldStore(e,@"1.98.16",@"1.0.1",@"1"),"plist change overwrites");
 CHECK(!LCUCVMShouldStore(nil,@"1.0.0",@"1.0.0",@"1"),"equal never stores");
 // 版本比较基础
 CHECK(LCUCVMCompareVersions(@"1.98.16",@"1.0.0")==NSOrderedDescending,"cmp desc");
 CHECK(LCUCVMCompareVersions(@"v1.2",@"1.2.0")==NSOrderedSame,"cmp pad same");
 CHECK(LCUCVMCompareVersions(@"1.0.0-beta",@"1.0.0")==NSOrderedAscending,"prerelease lower");
 // ryP0 hash 源版本（3uFPSync 1.0.6 / e559e7cc...）：必须记录并抑制
 NSString *hash=@"e559e7cc16c766d70fa6f715526c0123456789abcdef";
 CHECK(LCUCVMIsHashLikeVersion(hash),"hash detected");
 CHECK(!LCUCVMIsHashLikeVersion(@"1.0.6"),"numeric not hash");
 CHECK(LCUCVMShouldRecord(hash,@"1.0.6"),"hash mapping records");
 NSDictionary *he=@{@"src":hash,@"plist":@"1.0.6",@"build":@"6"};
 CHECK(LCUCVMIsSuppressed(he,hash,@"1.0.6",@"6"),"same hash suppressed");
 CHECK(LCUCVMIsSuppressed(he,hash.uppercaseString,@"1.0.6",@"6"),"hash case suppressed");
 CHECK(!LCUCVMIsSuppressed(he,@"a559e7cc16c766d70fa6f715526c0123456789abcdef",@"1.0.6",@"6"),"new hash prompts");
 CHECK(!LCUCVMIsSuppressed(he,hash,@"1.0.7",@"7"),"plist changed prompts");
 CHECK(LCUCVMShouldStore(he,@"a559e7cc16c766d70fa6f715526c0123456789abcdef",@"1.0.6",@"6"),"new hash overwrites");
 CHECK(!LCUCVMShouldStore(he,hash,@"1.0.6",@"6"),"same hash no rewrite");
 // Facet hash 同理
 CHECK(LCUCVMShouldRecord(@"b60a95af6e7863d75d34d907f88201d7f5b44da4",@"0.2.6"),"facet hash records");
 // 通用矩阵：多 App × 多来源（源/GitHub/本地）× 非标准版本，不写死任何 App
 NSArray *matrix=@[
  // bid, 来源, 源版本, 包内/已装 plist, build
  @[@"com.example.alpha",@"source",@"0123456789abcdef0123456789abcdef01234567",@"2.0.0",@"20"],
  @[@"com.example.beta",@"github",@"deadbeefcafe",@"0.9.1",@"91"],
  @[@"org.sample.gamma",@"local-source",@"nightly-20261222",@"3.2.1",@"321"],
  @[@"io.test.delta",@"source",@"v9.9.9",@"1.0.0",@"1"],
  @[@"net.demo.epsilon",@"github",@"release-42",@"4.0.0",@"400"],
 ];
 for(NSArray *row in matrix){
   NSString *src=row[2],*plist=row[3],*build=row[4];
   CHECK(LCUCVMShouldRecord(src,plist),"matrix records nonstandard/mismatched");
   NSDictionary *entry=@{@"src":src,@"plist":plist,@"build":build};
   CHECK(LCUCVMIsSuppressed(entry,src,plist,build),"matrix same handled suppressed");
   CHECK(!LCUCVMIsSuppressed(entry,@"ffffffffffffffffffffffffffffffffffffffff",plist,build),
         "matrix different hash prompts");
   CHECK(!LCUCVMIsSuppressed(entry,src,@"99.0.0",@"9900"),"matrix installed changed prompts");
 }
 // 真高版本仍提醒：数字源版本高于记录不抑制；包内高于已装放行在 audit 测试覆盖
 NSDictionary *numEntry=@{@"src":@"1.2.0",@"plist":@"1.0.0",@"build":@"1"};
 CHECK(!LCUCVMIsSuppressed(numEntry,@"1.3.0",@"1.0.0",@"1"),"real newer prompts");
 CHECK(LCUCVMIsSuppressed(numEntry,@"1.2.0",@"1.0.0",@"1"),"same numeric suppressed");
 // ---- Filza 类：源 tag 3.8 < 包内恒 5.0.1 build 8 ----
 CHECK(LCUCVMShouldRecord(@"3.8",@"5.0.1"),"filza mismatch records");
 NSDictionary *fe=@{@"src":@"3.8",@"plist":@"5.0.1",@"build":@"8"};
 CHECK(LCUCVMUpdateDecision(fe,@"3.9",@"5.0.1",@"8",0,0)==1,"filza mapped bump prompts");
 CHECK(LCUCVMUpdateDecision(fe,@"3.8",@"5.0.1",@"8",0,0)==0,"filza same src no prompt");
 CHECK(LCUCVMUpdateDecision(fe,@"3.7.3",@"5.0.1",@"8",0,0)==0,"filza lower src no prompt");
 CHECK(LCUCVMIsSuppressed(fe,@"3.8",@"5.0.1",@"8"),"filza same suppressed");
 CHECK(!LCUCVMIsSuppressed(fe,@"3.9",@"5.0.1",@"8"),"filza bump not suppressed");
 CHECK(LCUCVMShouldStore(nil,@"3.8",@"5.0.1",@"8"),"filza store first");
 CHECK(!LCUCVMShouldStore(fe,@"3.8",@"5.0.1",@"8"),"filza same no rewrite");
 CHECK(LCUCVMShouldStore(fe,@"3.9",@"5.0.1",@"8"),"filza bump overwrites");
 CHECK(!LCUCVMShouldStore(fe,@"3.7",@"5.0.1",@"8"),"filza lag keeps old");
 // 无映射时间证据：mtime 早于 release -> 更新；晚于 -> 基线；无证据 -> 无法判定
 CHECK(LCUCVMUpdateDecision(nil,@"3.8",@"5.0.1",@"8",1000,2000)==1,"filza mtime before release prompts");
 CHECK(LCUCVMUpdateDecision(nil,@"3.8",@"5.0.1",@"8",3000,2000)==2,"filza mtime after release baseline");
 CHECK(LCUCVMUpdateDecision(nil,@"3.8",@"5.0.1",@"8",0,2000)==3,"filza no mtime undecidable");
 CHECK(LCUCVMUpdateDecision(nil,@"3.8",@"5.0.1",@"8",1000,0)==3,"filza no release time undecidable");
 CHECK(LCUCVMUpdateDecision(nil,@"3.8",@"5.0.1",@"8",2000,2000)==3,"filza equal times undecidable");
 // 基线映射：源升版仍须时间证据，源滞后追赶不误报
 NSDictionary *fb=@{@"src":@"3.8",@"plist":@"5.0.1",@"build":@"8",@"base":@YES};
 CHECK(LCUCVMUpdateDecision(fb,@"3.9",@"5.0.1",@"8",1000,2000)==1,"baseline bump after mtime prompts");
 CHECK(LCUCVMUpdateDecision(fb,@"3.9",@"5.0.1",@"8",3000,2000)==2,"baseline lag catchup re-baseline no prompt");
 CHECK(LCUCVMUpdateDecision(fb,@"3.9",@"5.0.1",@"8",0,0)==3,"baseline bump no time undecidable");
 CHECK(LCUCVMUpdateDecision(fb,@"3.8",@"5.0.1",@"8",1000,2000)==0,"baseline same src no prompt");
 // 映射与已装对不上（换包）：回落时间证据
 CHECK(LCUCVMUpdateDecision(fe,@"3.9",@"5.0.2",@"9",1000,2000)==1,"stale map time prompts");
 CHECK(LCUCVMUpdateDecision(fe,@"3.9",@"5.0.2",@"9",0,0)==3,"stale map no time undecidable");
 // ---- 正常 App：同体系源高/相等/源低 ----
 CHECK(LCUCVMUpdateDecision(nil,@"2.1",@"2.0",@"20",1000,2000)==0,"normal higher uses main path");
 CHECK(LCUCVMUpdateDecision(nil,@"2.0",@"2.0",@"20",1000,2000)==0,"normal equal no prompt");
 CHECK(LCUCVMUpdateDecision(nil,@"1.9",@"2.0",@"20",3000,2000)==2,"normal lag baseline no prompt");
 NSDictionary *nb=@{@"src":@"1.9",@"plist":@"2.0",@"build":@"20",@"base":@YES};
 CHECK(LCUCVMUpdateDecision(nb,@"1.95",@"2.0",@"20",3000,2500)==2,"normal lag catchup no false downgrade");
 CHECK(LCUCVMUpdateDecision(nil,@"1.9",@"2.0",@"20",0,0)==3,"normal lag no evidence undecidable");
 // ---- hash 类判定：同 hash 不提示、换 hash 提示、无映射无法判定 ----
 CHECK(LCUCVMUpdateDecision(he,hash,@"1.0.6",@"6",0,0)==0,"hash same decision none");
 CHECK(LCUCVMUpdateDecision(he,@"a559e7cc16c766d70fa6f715526c0123456789abcdef",@"1.0.6",@"6",1000,2000)==1,"hash changed newer release prompts");
 CHECK(LCUCVMUpdateDecision(he,@"a559e7cc16c766d70fa6f715526c0123456789abcdef",@"1.0.6",@"6",3000,2000)==2,"hash changed older release baseline no prompt");
 CHECK(LCUCVMUpdateDecision(he,@"a559e7cc16c766d70fa6f715526c0123456789abcdef",@"1.0.6",@"6",0,0)==3,"hash changed no time evidence undecidable");
 CHECK(LCUCVMUpdateDecision(nil,hash,@"1.0.6",@"6",1000,2000)==1,"hash no map newer release prompts");
 CHECK(LCUCVMUpdateDecision(nil,hash,@"1.0.9",@"5",3000,2000)==2,"hash no map older release baseline");
 CHECK(LCUCVMUpdateDecision(nil,hash,@"1.0.6",@"6",0,0)==3,"hash no map no time undecidable");
 CHECK(LCUCVMUpdateDecision(nil,hash,@"1.0.6",@"6",2000,2000)==3,"hash equal times undecidable");
 // ---- iCTRL 类判定不回归：源高于已装走主路径，抑制口径不变 ----
 CHECK(LCUCVMUpdateDecision(e,@"1.98.17",@"1.0.0",@"1",0,0)==0,"ictrl higher uses main path");
 // ---- 下载映射放行：三类真更新放行，无映射/同源拒绝 ----
 CHECK(LCUCVMDownloadAllowedByMap(fe,@"3.9",@"5.0.1",@"5.0.1"),"filza download allowed");
 CHECK(!LCUCVMDownloadAllowedByMap(fe,@"3.8",@"5.0.1",@"5.0.1"),"filza same download rejected");
 CHECK(!LCUCVMDownloadAllowedByMap(nil,@"3.9",@"5.0.1",@"5.0.1"),"no map download rejected");
 CHECK(LCUCVMDownloadAllowedByMap(e,@"1.98.17",@"1.0.0",@"1.0.0"),"ictrl download allowed");
 CHECK(!LCUCVMDownloadAllowedByMap(e,@"1.98.16",@"1.0.0",@"1.0.0"),"ictrl same download rejected");
 CHECK(LCUCVMDownloadAllowedByMap(he,@"a559e7cc16c766d70fa6f715526c0123456789abcdef",@"1.0.6",@"1.0.6"),"hash download allowed");
 CHECK(!LCUCVMDownloadAllowedByMap(he,hash,@"1.0.6",@"1.0.6"),"hash same download rejected");
 CHECK(!LCUCVMDownloadAllowedByMap(fe,@"3.9",@"5.0.2",@"5.0.1"),"plist mismatch download rejected");
 // ---- 毛病1：相等不进低源判定（不提示、不记基线、不写低源日志）----
 CHECK(!LCUCVMShouldEnterLowSource(@"1.0.19",@"1.0.19"),"equal does not enter low source");
 CHECK(!LCUCVMShouldEnterLowSource(@"v1.0.19",@"1.0.19"),"v equal does not enter low source");
 CHECK(!LCUCVMShouldEnterLowSource(@"5.0.1",@"5.0.1"),"filza source equal does not enter");
 CHECK(LCUCVMShouldEnterLowSource(@"3.8",@"5.0.1"),"strictly lower enters low source");
 CHECK(!LCUCVMShouldEnterLowSource(@"2.1",@"2.0"),"higher does not enter low source");
 CHECK(LCUCVMShouldEnterLowSource(hash,@"1.0.6"),"hash still enters low source");
 CHECK(LCUCVMUpdateDecision(fe,@"5.0.1",@"5.0.1",@"8",1000,2000)==0,"equal decision none");
 CHECK(!LCUCVMShouldRecord(@"1.0.19",@"1.0.19"),"equal records no baseline");
 // ---- 毛病2：同主版本源滞后基线不误报，异主版本/实测映射照常提示 ----
 CHECK(LCUCVMSameMajorVersion(@"1.5.2",@"1.5.6"),"same major detected");
 CHECK(LCUCVMSameMajorVersion(@"v1.5.3",@"1.5.6"),"v same major detected");
 CHECK(!LCUCVMSameMajorVersion(@"3.8",@"5.0.1"),"different major detected");
 NSDictionary *gb=@{@"src":@"1.5.2",@"plist":@"1.5.6",@"build":@"156",@"base":@YES};
 CHECK(LCUCVMUpdateDecision(gb,@"1.5.3",@"1.5.6",@"156",1000,2000)==4,"same-major baseline bump lag no prompt");
 CHECK(LCUCVMUpdateDecision(gb,@"1.5.3",@"1.5.6",@"156",0,0)==4,"same-major baseline bump no time lag");
 CHECK(LCUCVMUpdateDecision(gb,@"1.5.2",@"1.5.6",@"156",1000,2000)==0,"same-major baseline same no prompt");
 CHECK(LCUCVMUpdateDecision(gb,@"1.5.1",@"1.5.6",@"156",1000,2000)==0,"same-major baseline lower no prompt");
 CHECK(LCUCVMUpdateDecision(nil,@"1.5.3",@"1.5.6",@"156",1000,2000)==4,"same-major no map time evidence lag");
 CHECK(LCUCVMUpdateDecision(nil,@"1.5.3",@"1.5.6",@"156",3000,2000)==4,"same-major no map installed later lag");
 CHECK(LCUCVMUpdateDecision(nil,@"1.5.3",@"1.5.6",@"156",0,0)==3,"same-major no map no evidence undecidable");
 CHECK(LCUCVMUpdateDecision(fb,@"v3.9",@"5.0.1",@"8",1000,2000)==1,"diff-major baseline bump prompts");
 NSDictionary *ge=@{@"src":@"1.5.2",@"plist":@"1.5.6",@"build":@"156"};
 CHECK(LCUCVMUpdateDecision(ge,@"1.5.3",@"1.5.6",@"156",0,0)==1,"same-major verified bump prompts");
 CHECK(LCUCVMUpdateDecision(ge,@"1.5.2",@"1.5.6",@"156",0,0)==0,"same-major verified same no prompt");
 // 基线静默前进守卫：只前进、不覆盖实测、相等不记
 CHECK(LCUCVMShouldAdvanceBaseline(gb,@"1.5.3",@"1.5.6"),"baseline advance forward");
 CHECK(!LCUCVMShouldAdvanceBaseline(gb,@"1.5.2",@"1.5.6"),"baseline advance equal rejected");
 CHECK(!LCUCVMShouldAdvanceBaseline(gb,@"1.5.1",@"1.5.6"),"baseline advance backward rejected");
 CHECK(!LCUCVMShouldAdvanceBaseline(ge,@"1.5.3",@"1.5.6"),"baseline never overwrites verified");
 CHECK(LCUCVMShouldAdvanceBaseline(nil,@"1.5.3",@"1.5.6"),"baseline advance first record");
 CHECK(!LCUCVMShouldAdvanceBaseline(nil,@"1.5.6",@"1.5.6"),"baseline advance equal version rejected");
 CHECK(!LCUCVMShouldAdvanceBaseline(gb,hash,@"1.5.6"),"baseline advance hash rejected");
 // 纯 beta/nightly/hash 标签不推定记基线，实测映射保留，数字版不变
 CHECK(!LCUCVMShouldRecordBaseline(@"beta-9",@"2.0.9"),"pure beta baseline not recorded");
 CHECK(!LCUCVMShouldRecordBaseline(@"nightly",@"2.0.9"),"nightly baseline not recorded");
 CHECK(!LCUCVMShouldRecordBaseline(hash,@"1.0.6"),"hash baseline not recorded");
 CHECK(LCUCVMShouldRecord(@"beta-9",@"2.0.11"),"verified beta map still recorded");
 CHECK(LCUCVMShouldRecordBaseline(@"v1.43.0-test1",@"2.0.9"),"low numeric test baseline unchanged");
 CHECK(LCUCVMShouldRecordBaseline(@"3.9.1",@"5.0.1"),"filza baseline unchanged");
 NSDictionary *bb=@{@"src":@"beta-9",@"plist":@"2.0.9",@"build":@"",@"base":@YES};
 NSDictionary *bv=@{@"src":@"beta-9",@"plist":@"2.0.11",@"build":@""};
 CHECK(!LCUCVMIsSuppressed(bb,@"beta-9",@"2.0.9",@""),"poisoned beta baseline does not suppress");
 CHECK(LCUCVMIsSuppressed(bv,@"beta-9",@"2.0.11",@""),"verified beta map suppresses");
 CHECK(LCUCVMUpdateDecision(bb,@"beta-9",@"2.0.9",@"",1000,2000)==1,"beta baseline ignored time evidence prompts");
 CHECK(LCUCVMUpdateDecision(bv,@"beta-9",@"2.0.11",@"",1000,2000)==0,"verified beta same no prompt");

 // ---- ryP0 混排回归：正式版 v1.0.9 与旧 Actions hash 混排重复提示 ----
 NSString *ffHash=@"ff3aa2a66a032d2e7e26528b16dde3ed03d8a2a9";
 CHECK(LCUCVMCompareVersions(ffHash,@"1.0.9")==NSOrderedAscending,"old hash below formal installed");
 CHECK(LCUCVMCompareVersions(@"1.0.9",ffHash)==NSOrderedDescending,"formal above hash");
 CHECK(LCUCVMCompareVersions(@"47f7efabd25cb9346eeb606c38c5dc859b184fd3",@"1.0.9")==NSOrderedAscending,"digit-leading hash below formal");
 CHECK(LCUCVMCompareVersions(@"v1.0.9",@"1.0.9")==NSOrderedSame,"formal compare unchanged");
 NSArray *mixed=@[
  @{@"version":@"v1.0.9",@"date":@"2026-12-28T17:03:33Z",@"buildVersion":@"5",@"downloadURL":@"https://example.com/109.ipa"},
  @{@"version":@"47f7efabd25cb9346eeb606c38c5dc859b184fd3",@"date":@"2026-12-28T16:43:05Z",@"buildVersion":@"5",@"downloadURL":@"https://example.com/a.ipa"},
  @{@"version":ffHash,@"date":@"2026-12-27T15:55:48Z",@"buildVersion":@"1",@"downloadURL":@"https://example.com/ff.ipa"},
  @{@"version":@"v1.0.8",@"date":@"2026-12-28T06:36:44Z",@"buildVersion":@"5",@"downloadURL":@"https://example.com/108.ipa"}];
 CHECK([LCUCVMSelectLatestEntry(mixed)[@"version"] isEqualToString:@"v1.0.9"],"mixed list selects formal by date not ff hash");
 // hash-only 列表按日期选最新，不取字典序最大
 NSArray *hashOnly=@[
  @{@"version":@"47f7efabd25cb9346eeb606c38c5dc859b184fd3",@"date":@"2026-12-28T16:43:05Z",@"downloadURL":@"https://example.com/a.ipa"},
  @{@"version":ffHash,@"date":@"2026-12-27T15:55:48Z",@"downloadURL":@"https://example.com/ff.ipa"}];
 CHECK([LCUCVMSelectLatestEntry(hashOnly)[@"version"] hasPrefix:@"47f7"],"hash-only selects newest date");
 // 无日期：正式版最高胜出，hash 不参与；纯 hash 取首条
 NSArray *undated=@[@{@"version":ffHash},@{@"version":@"1.0.8"},@{@"version":@"v1.0.9"}];
 CHECK([LCUCVMSelectLatestEntry(undated)[@"version"] isEqualToString:@"v1.0.9"],"undated formal highest wins");
 NSArray *undatedHash=@[@{@"version":@"47f7efabd25cb9346eeb606c38c5dc859b184fd3"},@{@"version":ffHash}];
 CHECK([LCUCVMSelectLatestEntry(undatedHash)[@"version"] hasPrefix:@"47f7"],"undated hash-only first entry");
 // 同日正式版优先于 hash；新 hash 日期晚于正式版则选 hash（nightly 通道保留）
 NSArray *sameDay=@[
  @{@"version":ffHash,@"date":@"2026-12-28T17:03:33Z",@"downloadURL":@"https://example.com/ff.ipa"},
  @{@"version":@"v1.0.9",@"date":@"2026-12-28T17:03:33Z",@"downloadURL":@"https://example.com/109.ipa"}];
 CHECK([LCUCVMSelectLatestEntry(sameDay)[@"version"] isEqualToString:@"v1.0.9"],"same date formal wins");
 NSArray *nightly=@[
  @{@"version":@"47f7efabd25cb9346eeb606c38c5dc859b184fd3",@"date":@"2026-12-29T10:00:00Z",@"downloadURL":@"https://example.com/a.ipa"},
  @{@"version":@"v1.0.9",@"date":@"2026-12-28T17:03:33Z",@"downloadURL":@"https://example.com/109.ipa"}];
 CHECK([LCUCVMSelectLatestEntry(nightly)[@"version"] hasPrefix:@"47f7"],"newer hash nightly selected");
 // 旧 hash 即使被选中：已装晚于其发布时间记基线不提示，同 hash 抑制
 CHECK(LCUCVMUpdateDecision(nil,ffHash,@"1.0.9",@"5",3000,2000)==2,"old ff hash baseline no prompt");
 NSDictionary *ffb=@{@"src":ffHash,@"plist":@"1.0.9",@"build":@"5",@"base":@YES};
 CHECK(!LCUCVMIsSuppressed(ffb,ffHash,@"1.0.9",@"5"),"ff baseline not suppress evidence");
 CHECK(LCUCVMUpdateDecision(ffb,ffHash,@"1.0.9",@"5",3000,2000)==2,"ff baseline ignored installed later no prompt");
 CHECK(LCUCVMSelectLatestEntry(@[])==nil,"empty versions nil");
 CHECK(LCUCVMSelectLatestEntry(nil)==nil,"nil versions nil");
 // ---- Facet 型回归：已装正式版=GitHub 最新，源旧 hash 不提示 ----
 NSString *facetHash=@"06df506083e6c19c325e63f5a86cee6836b86a6d";
 NSDictionary *facetMap=@{@"src":@"b60a95af6e7863d75d34d907f88201d7f5b44da4",@"plist":@"0.4.0",@"build":@"2"};
 CHECK(LCUCVMHashSuppressedByFormalLatest(facetHash,@"0.4.0",@"v0.4.0"),"facet github equal suppresses source hash");
 CHECK(LCUCVMHashSuppressedByFormalLatest(facetHash,@"0.4.0",@"0.4.0"),"facet github equal no-v suppresses");
 CHECK(!LCUCVMHashSuppressedByFormalLatest(facetHash,@"0.4.0",@"v0.4.1"),"github newer does not suppress hash");
 CHECK(!LCUCVMHashSuppressedByFormalLatest(facetHash,@"0.4.0",@"v0.3.9"),"github lagging does not suppress nightly hash");
 CHECK(!LCUCVMHashSuppressedByFormalLatest(facetHash,@"0.4.0",nil),"no github evidence no suppress");
 CHECK(!LCUCVMHashSuppressedByFormalLatest(@"0.4.1",@"0.4.0",@"v0.4.0"),"formal update never suppressed by hash rule");
 CHECK(LCUCVMUpdateDecision(facetMap,facetHash,@"0.4.0",@"2",3000,2000)==2,"facet old hash older than install baseline");
 CHECK(LCUCVMUpdateDecision(facetMap,facetHash,@"0.4.0",@"2",0,0)==3,"facet hash no time undecidable not prompt");
 CHECK(LCUCVMUpdateDecision(facetMap,facetHash,@"0.4.0",@"2",1000,2000)==1,"facet hash genuinely newer prompts");
 // 列表与徽标同源：hash 更新不被正式版已装误清，正式版达标照常清
 CHECK(!LCUCVMShouldClearCachedUpdate(@"0.4.0",facetHash),"hash update not cleared by formal installed");
 CHECK(!LCUCVMShouldClearCachedUpdate(@"1.0.9",ffHash),"ff hash update not cleared by formal");
 CHECK(LCUCVMShouldClearCachedUpdate(@"1.0.9",@"1.0.9"),"formal reached clears");
 CHECK(LCUCVMShouldClearCachedUpdate(@"1.1.0",@"1.0.9"),"formal exceeded clears");
 CHECK(!LCUCVMShouldClearCachedUpdate(@"1.0.8",@"1.0.9"),"formal not reached keeps");
 CHECK(!LCUCVMShouldClearCachedUpdate(@"0.4.0",nil),"clear nil latest keeps");
 // Filza 型回归：已装5.0.1、源/GitHub最新3.9，时间证据判定有更新，
 // 复检不得因 5.0.1>=3.9 清缓存藏角标（2026-12-30 实测日志）
 CHECK(!LCUCVMShouldClearCachedUpdateForLocal(@"5.0.1",@"3.9",@"5.0.1"),"filza time-evidence update keeps badge");
 CHECK(!LCUCVMShouldClearCachedUpdateForLocal(@"5.0.1",@"v3.9",@"5.0.1"),"filza v-prefix latest keeps badge");
 CHECK(LCUCVMShouldClearCachedUpdateForLocal(@"5.0.2",@"3.9",@"5.0.1"),"filza installed changed clears");
 CHECK(LCUCVMShouldClearCachedUpdateForLocal(@"1.1.0",@"1.1.0",@"1.0.0"),"normal reached clears forlocal");
 CHECK(LCUCVMShouldClearCachedUpdateForLocal(@"1.2.0",@"1.1.0",@"1.0.0"),"normal exceeded clears forlocal");
 CHECK(!LCUCVMShouldClearCachedUpdateForLocal(@"1.0.0",@"1.1.0",@"1.0.0"),"normal not reached keeps forlocal");
 CHECK(LCUCVMShouldClearCachedUpdateForLocal(@"5.0.1",@"5.0.1",@"5.0.1"),"equal latest stale cache clears");
 CHECK(LCUCVMShouldClearCachedUpdateForLocal(@"5.0.1",@"3.9",nil),"no cached local keeps old rule");
 CHECK(!LCUCVMShouldClearCachedUpdateForLocal(@"0.4.0",facetHash,@"0.4.0"),"hash keeps forlocal");

 // 全量审计矩阵：低版本test不误报、beta资产取证、14App回放基线
 CHECK(LCUCVMUpdateDecision(nil,@"v1.43.0-test1",@"2.0.9",@"",1000,2000)==0,"low test newer date no prompt");
 CHECK(LCUCVMUpdateDecision(nil,@"1.9-beta",@"2.0.9",@"",1000,2000)==0,"low beta no prompt");
 CHECK(LCUCVMUpdateDecision(nil,@"3.9.1",@"5.0.1",@"",1000,2000)==1,"filza formal low time prompts");
 CHECK([LCUCVMAssetVersionHint(@[@"Cyanide-2.0.11-beta9.ipa",@"x-A13-redirect.ipa"]) isEqualToString:@"2.0.11"],"asset hint beta9");
 CHECK(LCUCVMAssetVersionHint(@[@"a.zip"])==nil,"asset hint non-ipa nil");
 CHECK(LCUCVMUpdateDecision(nil,@"beta-9",@"2.0.9",@"",3000,2000)==2,"beta late install time alone baseline");
 // 14App基线：相等不提示/低同主滞后不提示
 for(NSString *v in @[@"0.4.8",@"1.0.0",@"1.2.4",@"1.0.19",@"1.0.7",@"1.0.1",@"2.0.9",@"0.1.0",@"2.0.4",@"2.6.2",@"1.1.0",@"2.0.5",@"3.4.0"])
   CHECK(!LCUCVMShouldEnterLowSource(v,v),"14app equal no low source");
 CHECK(LCUCVMUpdateDecision(nil,@"1.2.3",@"1.2.4",@"",1000,2000)==4,"gestaltx same-major lag");
 CHECK(LCUCVMUpdateDecision(nil,@"2.0.0",@"2.0.9",@"",1000,2000)==4,"cyanide source lag same major");
 // 已装2.0.11+实测beta-9映射后，源低版本test永不提示（2026-12-31实测）
 NSDictionary *cbv=@{@"src":@"beta-9",@"plist":@"2.0.11",@"build":@""};
 CHECK(LCUCVMUpdateDecision(cbv,@"v1.43.0-test1",@"2.0.11",@"",1000,2000)==0,"verified beta map low test no prompt");
 CHECK(LCUCVMUpdateDecision(cbv,@"v1.43.0-test1",@"2.0.11",@"",3000,2000)==0,"verified beta map low test late install no prompt");
 NSDictionary *cfv=@{@"src":@"2.0.0",@"plist":@"2.0.11",@"build":@""};
 CHECK(LCUCVMUpdateDecision(cfv,@"v1.43.0-test1",@"2.0.11",@"",1000,2000)==0,"verified formal map low test no prompt");
 CHECK(LCUCVMUpdateDecision(nil,@"2.0.10-beta",@"2.0.11",@"",1000,2000)==0,"low same-major beta no prompt");
 CHECK(LCUCVMUpdateDecision(nil,@"1.0rc1",@"2.0.11",@"",1000,2000)==0,"low rc no prompt");
 CHECK(LCUCVMShouldClearCachedUpdateForLocal(@"2.0.11",@"v1.43.0-test1",@"2.0.11"),"low test stale cache clears badge");
 CHECK(!LCUCVMDownloadAllowedByMap(cbv,@"v1.43.0-test1",@"2.0.11",@"2.0.11"),"low test download not allowed by map");
 CHECK(LCUCVMUpdateDecision(nil,@"3.9.1",@"5.0.1",@"",1000,2000)==1,"filza formal low still prompts after prerelease guard");
 CHECK(LCUCVMUpdateDecision(bv,@"beta-9",@"2.0.11",@"",1000,2000)==0,"beta9 installed no prompt preserved");
 // 已装越过beta包内版（2.0.12>beta-9的2.0.11）不得再提示降级（2026-12-31实测）
 CHECK(LCUCVMUpdateDecision(bv,@"beta-9",@"2.0.12",@"",1000,2000)==0,"beta9 surpassed by installed no prompt");
 CHECK(LCUCVMIsSuppressed(bv,@"beta-9",@"2.0.12",@""),"beta9 surpassed suppressed");
 CHECK(!LCUCVMIsSuppressed(bv,@"beta-9",@"2.0.10",@""),"beta9 not reached prompts");
 CHECK(LCUCVMUpdateDecision(bv,@"beta-10",@"2.0.12",@"",1000,2000)==1,"beta10 newer tag still prompts");
 CHECK(LCUCVMAssetHintSuppresses(@"beta-9",@"2.0.11",@"2.0.12"),"asset hint below installed suppresses");
 CHECK(LCUCVMAssetHintSuppresses(@"beta-9",@"2.0.11",@"2.0.11"),"asset hint equal suppresses");
 CHECK(!LCUCVMAssetHintSuppresses(@"beta-9",@"2.0.11",@"2.0.9"),"asset hint above installed prompts");
 CHECK(!LCUCVMAssetHintSuppresses(@"beta-9",nil,@"2.0.12"),"no asset hint no suppress");
 CHECK(!LCUCVMAssetHintSuppresses(@"3.9",@"2.0.11",@"2.0.12"),"numeric tag asset hint no suppress");
 CHECK(LCUCVMShouldClearCachedUpdateForLocal(@"2.0.12",@"beta-9",@"2.0.11"),"beta stale cache clears after surpass");
 CHECK(!LCUCVMShouldClearCachedUpdateForLocal(@"2.0.11",@"beta-9",@"2.0.11"),"beta cache same installed keeps");
 CHECK(LCUCVMCompareVersions(@"beta-9",@"2.0.12")==NSOrderedAscending,"short pure tag below numeric");
 CHECK(!LCUCVMIsHashLikeVersion(@"20261231"),"pure numeric long not hash");
 CHECK(LCUCVMIsHashLikeVersion(@"b60a95af44da"),"hex hash still hash");
 CHECK(!LCUCVMIsPrereleaseVersion(@"3.8-terminus"),"channel suffix not prerelease");
 CHECK(LCUCVMIsPrereleaseVersion(@"3.8-beta1"),"beta suffix prerelease");
 CHECK(!LCUCVMShouldRecordPendingMap(@"3.2",@"3.1"),"intermediate download no pending map");
 CHECK(LCUCVMShouldRecordPendingMap(@"3.8",@"5.0.2"),"filza two-system pending map");
 CHECK(LCUCVMShouldRecordPendingMap(@"beta-10",@"2.0.13"),"pure tag pending map");
 CHECK(LCUCVMShouldRecordPendingMap(@"3.0",@"3.0"),"exact pending map");
 printf("version_map: %d passed, %d failed\n",pass,fail);
 return fail?1:0;
}}
