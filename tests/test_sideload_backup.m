#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <sys/stat.h>
#import "../LCUCSideloadBackup.h"
static int fails=0;
#define CHECK(c,n) do{if(!(c)){fails++;NSLog(@"FAIL %@",n);}else NSLog(@"ok %@",n);}while(0)
static NSDictionary *Item(NSString *svc,NSString *acct,NSString *cls){
    return @{@"class":cls?:(id)kSecClassGenericPassword,
             (id)kSecAttrService:svc,(id)kSecAttrAccount:acct,@"data":@"eA=="};
}
int main(){@autoreleasepool{
 NSArray *items=@[
   Item(@"com.SideStore.SideStore",@"appleIDEmail",nil),
   Item(@"com.SideStore.SideStore",@"appleIDPassword",nil),
   Item(@"com.SideStore.SideStore",@"signingCertificate",nil),
   Item(@"com.SideStore.SideStore",@"importedCert_ABC",nil),
   Item(@"com.SideStore.SideStore",@"adiPb",nil),
   Item(@"com.kdt.livecontainer",@"appleIDPassword",nil),       // LC service 下专有键名，须入选
   Item(@"com.example.other",@"unrelatedKey",nil),               // 非 SideStore，永不入选
   Item(@"com.githubdulong.LCUpdateChecker.webdav",@"webdav",nil),
   @{@"class":(id)kSecClassCertificate,(id)kSecAttrService:@"com.SideStore.SideStore",
     (id)kSecAttrAccount:@"x",@"data":@"eA=="},
 ];
 NSDictionary *counts=LCUCSideloadCounts(items);
 CHECK([counts[@"account"] intValue]==3,@"account count incl LC-service known key");
 CHECK([counts[@"cert"] intValue]==3,@"cert count (signing+imported+cert class)");
 CHECK([counts[@"anisette"] intValue]==1,@"anisette count (adiPb)");
 NSArray *all=LCUCSideloadFilterItems(items,@{@"account":@YES,@"cert":@YES,@"anisette":@YES});
 CHECK(all.count==7,@"filter all keeps only SideStore items");
 NSArray *noCert=LCUCSideloadFilterItems(items,@{@"account":@YES,@"cert":@NO,@"anisette":@YES});
 CHECK(noCert.count==4&&[LCUCSideloadCounts(noCert)[@"cert"] intValue]==0,@"uncheck cert excludes certs");
 CHECK(LCUCSideloadFilterItems(items,@{}).count==0,@"keep none -> empty");
 CHECK(LCUCSideloadCategoryForItem(Item(@"com.kdt.livecontainer",@"x",nil))==nil,@"non-SideStore nil category");

 // 旧空包真机结构：账户/证书/Anisette 全 0、配置 1 项（插件自身开关误收）
 // 校验必须判无效，配置项不能救活空包
 NSDictionary *oldEmpty=@{@"format":@"lcuc-sideload-1",
   @"counts":@{@"account":@0,@"cert":@0,@"anisette":@0,@"prefs":@1},
   @"keychain":@{@"items":@[],@"failed":@4},
   @"anisettePrefs":@[@{@"key":@"LCUC.sideloadKeep.anisette",@"value":@YES,
     @"source":@"AppGroup-Shared/Library/Preferences/group.com.SideStore.SideStore.plist"}]};
 NSDictionary *oldCounts=LCUCSideloadCounts(oldEmpty[@"keychain"][@"items"]);
 CHECK([oldEmpty[@"anisettePrefs"] count]==1,@"old empty pkg has 1 pref");
 CHECK(LCUCSideloadCountsAreEmpty(oldCounts),@"old empty pkg invalid despite prefs=1");
 CHECK(LCUCSideloadCountsAreEmpty(LCUCSideloadCounts(
     @[Item(@"com.example.other",@"unrelatedKey",nil)])),
     @"non-SideStore-only pkg invalid");
 CHECK(!LCUCSideloadCountsAreEmpty(counts),@"real pkg not empty");

 // 偏好收集/恢复：临时根模拟 AppGroup-SideStore
 NSString *tmp=[NSTemporaryDirectory() stringByAppendingPathComponent:
     [NSString stringWithFormat:@"lcuc-sideload-test-%@",NSUUID.UUID.UUIDString]];
 NSString *prefDir=[tmp stringByAppendingPathComponent:@"Library/Preferences"];
 [NSFileManager.defaultManager createDirectoryAtPath:prefDir
     withIntermediateDirectories:YES attributes:nil error:nil];
 [@{@"anisetteServerURL":@"https://ani.example.com",@"unrelated":@"keep-out",
    @"customServerName":@"srv"} writeToFile:
     [prefDir stringByAppendingPathComponent:@"group.com.SideStore.SideStore.plist"] atomically:YES];
 [@{@"anisetteServerURL":@"https://other.example.com"} writeToFile:
     [prefDir stringByAppendingPathComponent:@"com.example.plist"] atomically:YES];
 NSArray *roots=@[@[@"AppGroup-SideStore",tmp]];
 NSArray *prefs=LCUCSideloadCollectPrefs(roots);
 CHECK(prefs.count==3,@"collect anisette+server keys, skip unrelated");
 BOOL sawUnrelated=NO; for(NSDictionary *e in prefs) if([e[@"key"] isEqual:@"unrelated"])sawUnrelated=YES;
 CHECK(!sawUnrelated,@"unrelated key not collected");

 // 恢复到新根（模拟重装后容器变化）：按根名映射落回
 NSString *tmp2=[tmp stringByAppendingString:@"-new"];
 NSDictionary *r=LCUCSideloadRestorePrefs(prefs,@[@[@"AppGroup-SideStore",tmp2]]);
 CHECK([r[@"ok"] intValue]==3&&[r[@"failed"] intValue]==0,@"restore prefs ok");
 NSDictionary *back=[NSDictionary dictionaryWithContentsOfFile:
     [tmp2 stringByAppendingPathComponent:
         @"Library/Preferences/group.com.SideStore.SideStore.plist"]];
 CHECK([back[@"anisetteServerURL"] isEqual:@"https://ani.example.com"],@"restored value lands");

 // 构造文件防御：路径穿越/任意键不写文件
 NSArray *evil=@[
   @{@"source":@"AppGroup-SideStore/../../evil.plist",@"key":@"anisetteServerURL",@"value":@"x"},
   @{@"source":@"AppGroup-SideStore/Library/Preferences/group.com.SideStore.SideStore.plist",
     @"key":@"LCUC.hiddenFeatures",@"value":@YES},
   @{@"source":@"defaults",@"key":@"anisetteServerURL",@"value":@"https://d.example.com"},
 ];
 NSDictionary *er=LCUCSideloadRestorePrefs(evil,roots);
 CHECK([er[@"ok"] intValue]==0,@"evil entries write no file");
 CHECK([er[@"failed"] intValue]==1,@"non-anisette key failed");
 CHECK([er[@"fallback"] count]==2,@"traversal+defaults go to defaults fallback only");
 CHECK(![NSFileManager.defaultManager fileExistsAtPath:
     [tmp.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"evil.plist"]],
     @"no traversal file created");

 // JSON 安全往返：NSData/NSDate
 id safe=LCUCSideloadJSONSafeValue(@{@"d":[@"hi" dataUsingEncoding:NSUTF8StringEncoding],
     @"t":[NSDate dateWithTimeIntervalSince1970:1700000000]});
 CHECK([NSJSONSerialization isValidJSONObject:safe],@"json safe serializable");
 NSDictionary *rt=LCUCSideloadValueFromJSONSafe(safe);
 CHECK([[[NSString alloc] initWithData:rt[@"d"] encoding:NSUTF8StringEncoding] isEqual:@"hi"],
     @"data roundtrip");
 CHECK(fabs([rt[@"t"] timeIntervalSince1970]-1700000000)<0.001,@"date roundtrip");

 // 私有文件写：0600 且不覆盖
 NSString *pf=[tmp stringByAppendingPathComponent:@"private.json"];
 CHECK(LCUCSideloadWritePrivateFile(pf,[@"{}" dataUsingEncoding:NSUTF8StringEncoding]),@"write private");
 struct stat st; stat(pf.fileSystemRepresentation,&st);
 CHECK((st.st_mode&0777)==0600,@"private file mode 0600");
 CHECK(!LCUCSideloadWritePrivateFile(pf,[@"x" dataUsingEncoding:NSUTF8StringEncoding]),
     @"private write refuses overwrite");

 // 覆盖/保留两者：同目录已有侧载包识别与安全删除（同本体备份口径）
 NSString *dir=[tmp stringByAppendingPathComponent:@"picked"];
 [NSFileManager.defaultManager createDirectoryAtPath:dir
     withIntermediateDirectories:YES attributes:nil error:nil];
 CHECK(LCUCSideloadExistingInFolder(dir).count==0,@"existing: empty folder no prompt");
 NSData *pkg1=[NSJSONSerialization dataWithJSONObject:
     @{@"format":@"lcuc-sideload-1",@"created":@1700000000} options:0 error:nil];
 NSData *pkg2=[NSJSONSerialization dataWithJSONObject:
     @{@"format":@"lcuc-sideload-1",@"created":@1700001000} options:0 error:nil];
 NSString *old1=[dir stringByAppendingPathComponent:@"SideStoreInfoBackup-20231114-221320.json"];
 NSString *old2=[dir stringByAppendingPathComponent:@"SideStoreInfoBackup-20231114-223000.json"];
 NSString *pre=[dir stringByAppendingPathComponent:@"SideStoreInfo-pre-restore-20231114-223100.json"];
 NSString *bad=[dir stringByAppendingPathComponent:@"SideStoreInfoBackup-bad.json"];
 [pkg1 writeToFile:old1 atomically:YES]; [pkg2 writeToFile:old2 atomically:YES];
 [pkg2 writeToFile:pre atomically:YES];
 [@"not json" writeToFile:bad atomically:YES encoding:NSUTF8StringEncoding error:nil];
 NSArray *existing=LCUCSideloadExistingInFolder(dir);
 CHECK(existing.count==2,@"existing: only valid sideload pkgs, pre-restore/bad excluded");
 CHECK([existing.firstObject[@"name"] isEqual:old2.lastPathComponent],
     @"existing: latest first");
 NSMutableArray *oldPaths=[NSMutableArray array];
 for(NSDictionary *b in existing)[oldPaths addObject:b[@"path"]];
 NSString *newPkg=[dir stringByAppendingPathComponent:@"SideStoreInfoBackup-20231114-224000.json"];
 [pkg2 writeToFile:newPkg atomically:YES];
 // 新包未成功：绝不删旧
 CHECK(LCUCSideloadFinishOverwrite(dir,oldPaths,newPkg,NO).count==0
     &&[NSFileManager.defaultManager fileExistsAtPath:old1]
     &&[NSFileManager.defaultManager fileExistsAtPath:old2],
     @"overwrite fail: old pkgs untouched");
 // 不安全路径（pre-restore/无效包/子目录外）不删、记 failed
 NSArray *unsafe=@[pre,bad,tmp];
 CHECK(LCUCSideloadFinishOverwrite(dir,unsafe,newPkg,YES).count==3
     &&[NSFileManager.defaultManager fileExistsAtPath:pre]
     &&[NSFileManager.defaultManager fileExistsAtPath:bad],
     @"overwrite unsafe paths kept");
 // 成功覆盖：只删旧包，新包与 pre-restore 留下
 CHECK(LCUCSideloadFinishOverwrite(dir,oldPaths,newPkg,YES).count==0
     &&![NSFileManager.defaultManager fileExistsAtPath:old1]
     &&![NSFileManager.defaultManager fileExistsAtPath:old2]
     &&[NSFileManager.defaultManager fileExistsAtPath:newPkg]
     &&[NSFileManager.defaultManager fileExistsAtPath:pre],
     @"overwrite success: only new pkg + pre-restore remain");
 CHECK(LCUCSideloadExistingInFolder(dir).count==1,
     @"overwrite success: one sideload pkg remains");

 [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
 [NSFileManager.defaultManager removeItemAtPath:tmp2 error:nil];
 NSLog(@"sideload_backup %@",fails?@"FAIL":@"ALL PASS");
 return fails?1:0;
}}
