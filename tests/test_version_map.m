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
 // 一致/plist 更高不记录
 CHECK(!LCUCVMShouldRecord(@"1.0.0",@"1.0.0"),"equal no record");
 CHECK(!LCUCVMShouldRecord(@"v1.0.0",@"1.0.0"),"v equal no record");
 CHECK(!LCUCVMShouldRecord(@"1.0.0",@"1.0.1"),"plist higher no record");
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
 printf("version_map: %d passed, %d failed\n",pass,fail);
 return fail?1:0;
}}
