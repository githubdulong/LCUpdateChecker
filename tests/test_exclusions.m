#import <Foundation/Foundation.h>
#import "../LCUCBackup.h"
static int fails=0;
#define CHECK(c,n) do{if(!(c)){fails++;NSLog(@"FAIL %@",n);}else NSLog(@"ok %@",n);}while(0)
static void W(NSString*p,NSUInteger len){
  [NSFileManager.defaultManager createDirectoryAtPath:p.stringByDeletingLastPathComponent
    withIntermediateDirectories:YES attributes:nil error:nil];
  [[@"" stringByPaddingToLength:len withString:@"x" startingAtIndex:0]
    writeToFile:p atomically:YES encoding:4 error:nil];
}
static NSString*R(NSString*p){return [NSString stringWithContentsOfFile:p encoding:4 error:nil];}
static BOOL HasEntry(LCUCZipReader*r,NSString*prefix){
  for(LCUCZipEntry*e in r.entries)if([e.name hasPrefix:prefix])return YES;
  return NO;
}
int main(){@autoreleasepool{
 NSFileManager *fm=NSFileManager.defaultManager;
 NSString *base=[NSTemporaryDirectory() stringByAppendingPathComponent:@"lcuc-exclusions-sim"];
 [fm removeItemAtPath:base error:nil];
 NSDictionary *excl=@{@"cache":@YES,@"tmp":@YES,
   @"prefixes":@[@"Documents/Applications/Drop.app",
                 @"Documents/Data/Application/UUID-DROP",
                 @"Documents/OnlyExcluded/UUID-X"],
   @"apps":@[@{@"bundleId":@"com.example.drop",@"name":@"Drop"}]};

 // --- 判定口径 ---
 CHECK(!LCUCBackupIsExcluded(@"Library",@"Caches/a.bin",nil),@"nil excl excludes nothing");
 CHECK(!LCUCBackupIsExcluded(@"Library",@"Caches/a.bin",@{}),@"empty excl excludes nothing");
 CHECK(LCUCBackupIsExcluded(@"Library",@"Caches/a.bin",excl),@"Library/Caches excluded");
 CHECK(LCUCBackupIsExcluded(@"Library",@"cache/a.bin",excl),@"lowercase cache excluded");
 CHECK(LCUCBackupIsExcluded(@"Documents",@"Data/U/Library/Caches/a.bin",excl),@"app-data Caches excluded");
 CHECK(!LCUCBackupIsExcluded(@"Documents",@"Applications/Keep.app/Caches/res.bin",excl),
       @".app inner Caches NOT excluded");
 CHECK(!LCUCBackupIsExcluded(@"Documents",@"Applications/Keep.app/tmp/res.bin",excl),
       @".app inner tmp NOT excluded");
 CHECK(!LCUCBackupIsExcluded(@"Library",@"Preferences/app.plist",excl),@"Preferences never excluded");
 CHECK(LCUCBackupIsExcluded(@"tmp",@"",excl)&&LCUCBackupIsExcluded(@"tmp",@"a/b",excl),
       @"tmp root wholly excluded");
 CHECK(LCUCBackupIsExcluded(@"Documents",@"tmp/junk.txt",excl),@"tmp component excluded");
 CHECK(LCUCBackupIsExcluded(@"Documents",@"Applications/Drop.app",excl)&&
       LCUCBackupIsExcluded(@"Documents",@"Applications/Drop.app/Info.plist",excl),
       @"prefix app + subtree excluded");
 CHECK(!LCUCBackupIsExcluded(@"Documents",@"Applications/Drop.app2/Info.plist",excl),
       @"prefix sibling Drop.app2 not excluded");
 CHECK(!LCUCBackupIsExcluded(@"Documents",@"Applications/Keep.app/Info.plist",excl),
       @"kept app not excluded");
 CHECK(!LCUCBackupIsExcluded(@"Library",@"Caches/a.bin",@{@"cache":@NO,@"tmp":@NO}),
       @"cache/tmp off excludes nothing");
 // 恢复保护 + AppGroup 根名映射
 NSDictionary *grpExcl=@{@"cache":@YES,@"prefixes":@[@"AppGroup-SideStore/SideStore/secret"]};
 NSDictionary *grpMap=@{@"AppGroup-SideStore":@"AppGroup-Shared"};
 CHECK(LCUCBackupRestoreProtected(@"AppGroup-Shared",@"SideStore/secret/a",grpExcl,grpMap),
       @"restore protected via mapped root");
 CHECK(!LCUCBackupRestoreProtected(@"AppGroup-SideStore",@"SideStore/secret/a",grpExcl,grpMap),
       @"restore not protected under unmapped root name");
 CHECK(LCUCBackupRestoreProtected(@"Library",@"Caches/a.bin",excl,@{@"Library":@"Library"}),
       @"restore cache protected");
 CHECK(LCUCBackupRestoreProtected(@"tmp",@"anything",excl,@{@"tmp":@"tmp"}),
       @"restore tmp root protected");
 CHECK(!LCUCBackupRestoreProtected(@"Documents",@"OnlyExcluded",excl,@{@"Documents":@"Documents"}),
       @"prefix ancestor itself not protected (kept via non-empty)");

 // --- 源树 + 计数/构成（排除后口径） ---
 NSString *src=[base stringByAppendingPathComponent:@"src"];
 W([src stringByAppendingPathComponent:@"Documents/Applications/Keep.app/Info.plist"],10);
 W([src stringByAppendingPathComponent:@"Documents/Applications/Keep.app/Caches/res.bin"],20);
 W([src stringByAppendingPathComponent:@"Documents/Applications/Drop.app/Info.plist"],100);
 W([src stringByAppendingPathComponent:@"Documents/Data/Application/UUID-DROP/Documents/chat.db"],200);
 W([src stringByAppendingPathComponent:@"Documents/Data/Application/UUID-KEEP/Documents/chat.db"],30);
 W([src stringByAppendingPathComponent:@"Documents/Data/Application/UUID-KEEP/Library/Caches/c.bin"],300);
 W([src stringByAppendingPathComponent:@"Documents/Tweaks/p.dylib"],40);
 W([src stringByAppendingPathComponent:@"Documents/keep.txt"],5);
 W([src stringByAppendingPathComponent:@"Documents/tmp/junk.txt"],400);
 W([src stringByAppendingPathComponent:@"Library/Preferences/app.plist"],7);
 W([src stringByAppendingPathComponent:@"Library/Caches/big.bin"],500);
 W([src stringByAppendingPathComponent:@"Library/cache/small.bin"],600);
 W([src stringByAppendingPathComponent:@"tmp/t.txt"],700);
 unsigned long long f=0,b=0; NSMutableDictionary *cats=[NSMutableDictionary dictionary];
 NSMutableSet *seen=[NSMutableSet set];
 for(NSString *root in @[@"Documents",@"Library",@"tmp"])
   LCUCBackupCountRoot(root,[src stringByAppendingPathComponent:root],nil,&f,&b,nil,cats,seen,excl);
 CHECK(f==6&&b==112,@"count after exclusions files=6 bytes=112");
 CHECK([cats[@"apps"] unsignedLongLongValue]==10&&[cats[@"appData"] unsignedLongLongValue]==30&&
       [cats[@"tweaks"] unsignedLongLongValue]==40&&[cats[@"settings"] unsignedLongLongValue]==7&&
       [cats[@"other"] unsignedLongLongValue]==5,@"composition after exclusions");
 // .app 内 Caches 按既有分类口径计 cacheTmp（20），被排缓存不计
 CHECK([cats[@"cacheTmp"] unsignedLongLongValue]==20,@"composition cacheTmp only .app inner Caches");

 // --- ZIP 备份不含被排内容 ---
 NSString *zipPath=[base stringByAppendingPathComponent:@"bk.zip"];
 LCUCZipWriter *zw=[[LCUCZipWriter alloc] initWithPath:zipPath];
 CHECK(zw!=nil,@"zip writer opens");
 unsigned long long zf=0,zb=0; NSMutableArray *sk=[NSMutableArray array];
 for(NSString *root in @[@"Documents",@"Library",@"tmp"])
   LCUCZipBackupTree(zw,[src stringByAppendingPathComponent:root],root,zipPath,&zf,&zb,sk,nil,excl);
 CHECK(zf==6&&zb==112&&sk.count==0,@"zip backup counts match count, no skipped for exclusions");
 NSDictionary *manifest=@{@"format":@"lcuc-lc-backup-1",@"created":@1,
   @"roots":@[@"Documents",@"Library",@"tmp"],@"files":@(zf),@"bytes":@(zb),
   @"errors":@0,@"keychainItems":@0,@"exclusions":excl};
 [zw addData:[NSJSONSerialization dataWithJSONObject:manifest options:0 error:nil]
        name:@"manifest.json" mode:0100600];
 CHECK([zw finish],@"zip finish");
 LCUCZipReader *zr=[LCUCZipReader readerWithPath:zipPath];
 CHECK(zr!=nil&&LCUCZipValidate(zr,manifest,nil)==nil,@"zip with exclusions validates");
 CHECK(!HasEntry(zr,@"Documents/Applications/Drop.app"),@"zip has no dropped app");
 CHECK(!HasEntry(zr,@"Documents/Data/Application/UUID-DROP"),@"zip has no dropped app data");
 CHECK(!HasEntry(zr,@"Library/Caches")&&!HasEntry(zr,@"Library/cache"),@"zip has no Library caches");
 CHECK(!HasEntry(zr,@"tmp/")&&!HasEntry(zr,@"Documents/tmp"),@"zip has no tmp");
 CHECK(!HasEntry(zr,@"Documents/Data/Application/UUID-KEEP/Library/Caches"),
       @"zip has no app-data caches");
 CHECK(HasEntry(zr,@"Documents/Applications/Keep.app/Caches/res.bin"),
       @"zip keeps .app inner Caches");
 CHECK(HasEntry(zr,@"Library/Preferences/app.plist"),@"zip keeps Preferences");

 // --- ZIP 恢复镜像不删被排现有文件、删陈旧 ---
 NSString *dst=[base stringByAppendingPathComponent:@"dst"];
 W([dst stringByAppendingPathComponent:@"Documents/Applications/Drop.app/Info.plist"],11);
 W([dst stringByAppendingPathComponent:@"Documents/Data/Application/UUID-DROP/Documents/chat.db"],12);
 W([dst stringByAppendingPathComponent:@"Documents/Data/Application/UUID-KEEP/Library/Caches/c.bin"],13);
 W([dst stringByAppendingPathComponent:@"Documents/OnlyExcluded/UUID-X/f.txt"],14);
 W([dst stringByAppendingPathComponent:@"Documents/OnlyExcluded/stale.txt"],15);
 W([dst stringByAppendingPathComponent:@"Documents/tmp/junk.txt"],16);
 W([dst stringByAppendingPathComponent:@"Documents/stale.txt"],17);
 W([dst stringByAppendingPathComponent:@"Documents/Applications/Junk.app/x"],18);
 W([dst stringByAppendingPathComponent:@"Library/Caches/big.bin"],19);
 W([dst stringByAppendingPathComponent:@"Library/stale.txt"],20);
 W([dst stringByAppendingPathComponent:@"tmp/t.txt"],21);
 W([dst stringByAppendingPathComponent:@"tmp/stale.txt"],22);
 unsigned long long rf=0,rb=0; NSMutableArray *re=[NSMutableArray array];
 NSMutableArray *restored=[NSMutableArray array];
 NSDictionary *curByName=@{@"Documents":[dst stringByAppendingPathComponent:@"Documents"],
   @"Library":[dst stringByAppendingPathComponent:@"Library"],
   @"tmp":[dst stringByAppendingPathComponent:@"tmp"]};
 LCUCZipRestore(zr,manifest,curByName,
   @{@"Documents":@"Documents",@"Library":@"Library",@"tmp":@"tmp"},
   @{@"Documents":@1,@"Library":@1,@"tmp":@1},zipPath,&rf,&rb,re,restored,nil);
 CHECK(re.count==0&&rf==6,@"zip restore counts");
 CHECK([fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/Applications/Drop.app/Info.plist"]],
       @"restore keeps excluded app");
 CHECK([fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/Data/Application/UUID-DROP/Documents/chat.db"]],
       @"restore keeps excluded app data");
 CHECK([fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/Data/Application/UUID-KEEP/Library/Caches/c.bin"]],
       @"restore keeps existing cache file");
 CHECK([fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Library/Caches/big.bin"]],
       @"restore keeps Library cache");
 CHECK([fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/OnlyExcluded/UUID-X/f.txt"]]&&
       [fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/OnlyExcluded"]],
       @"restore keeps protected subtree + ancestor dir");
 CHECK(![fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/OnlyExcluded/stale.txt"]],
       @"restore deletes stale sibling of protected");
 CHECK([fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/tmp/junk.txt"]],
       @"restore keeps tmp component");
 CHECK([fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"tmp/t.txt"]]&&
       [fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"tmp/stale.txt"]],
       @"restore leaves excluded tmp root untouched");
 CHECK(![fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/stale.txt"]]&&
       ![fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Documents/Applications/Junk.app"]]&&
       ![fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Library/stale.txt"]],
       @"restore mirror deletes non-excluded stale");
 CHECK(R([dst stringByAppendingPathComponent:@"Documents/Applications/Keep.app/Caches/res.bin"]).length==20,
       @"restore brings .app inner Caches");

 // --- 文件夹恢复镜像（Excl + 旧签名兼容） ---
 NSString *fsrc=[base stringByAppendingPathComponent:@"fsrc"];
 NSString *fdst=[base stringByAppendingPathComponent:@"fdst"];
 W([fsrc stringByAppendingPathComponent:@"Documents/keep.txt"],5);
 W([fsrc stringByAppendingPathComponent:@"Library/Preferences/app.plist"],7);
 W([fdst stringByAppendingPathComponent:@"Documents/keep.txt"],5);
 W([fdst stringByAppendingPathComponent:@"Documents/Data/Application/UUID-DROP/chat.db"],12);
 W([fdst stringByAppendingPathComponent:@"Documents/OnlyExcluded/UUID-X/f.txt"],14);
 W([fdst stringByAppendingPathComponent:@"Documents/OnlyExcluded/stale.txt"],15);
 W([fdst stringByAppendingPathComponent:@"Documents/Library/Caches/c.bin"],13);
 W([fdst stringByAppendingPathComponent:@"Documents/Library/stale.txt"],16);
 W([fdst stringByAppendingPathComponent:@"Documents/stale.txt"],17);
 W([fdst stringByAppendingPathComponent:@"Library/Caches/big.bin"],19);
 W([fdst stringByAppendingPathComponent:@"Library/stale.txt"],20);
 W([fdst stringByAppendingPathComponent:@"tmp/t.txt"],21);
 LCUCBackupMirrorDeleteExcl([fsrc stringByAppendingPathComponent:@"Documents"],
   [fdst stringByAppendingPathComponent:@"Documents"],nil,@"Documents",excl,
   @{@"Documents":@"Documents"});
 LCUCBackupMirrorDeleteExcl([fsrc stringByAppendingPathComponent:@"Library"],
   [fdst stringByAppendingPathComponent:@"Library"],nil,@"Library",excl,
   @{@"Library":@"Library"});
 LCUCBackupMirrorDeleteExcl([base stringByAppendingPathComponent:@"fsrc/tmp"],
   [fdst stringByAppendingPathComponent:@"tmp"],nil,@"tmp",excl,@{@"tmp":@"tmp"});
 CHECK([fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"Documents/Data/Application/UUID-DROP/chat.db"]],
       @"folder mirror keeps excluded app data (ancestor Data absent in src)");
 CHECK([fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"Documents/OnlyExcluded/UUID-X/f.txt"]]&&
       ![fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"Documents/OnlyExcluded/stale.txt"]],
       @"folder mirror keeps protected, deletes stale sibling");
 CHECK([fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"Documents/Library/Caches/c.bin"]]&&
       ![fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"Documents/Library/stale.txt"]],
       @"folder mirror keeps cache under src-absent ancestor, deletes its stale");
 CHECK([fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"Library/Caches/big.bin"]]&&
       ![fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"Library/stale.txt"]]&&
       ![fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"Documents/stale.txt"]],
       @"folder mirror cache kept, stale deleted");
 CHECK([fm fileExistsAtPath:[fdst stringByAppendingPathComponent:@"tmp/t.txt"]],
       @"folder mirror excluded tmp root untouched");
 // 旧签名仍按无排除镜像
 NSString *osrc=[base stringByAppendingPathComponent:@"osrc"];
 NSString *odst=[base stringByAppendingPathComponent:@"odst"];
 W([osrc stringByAppendingPathComponent:@"keep.txt"],3);
 W([odst stringByAppendingPathComponent:@"keep.txt"],3);
 W([odst stringByAppendingPathComponent:@"stale.txt"],3);
 LCUCBackupMirrorDelete(osrc,odst,nil);
 CHECK([fm fileExistsAtPath:[odst stringByAppendingPathComponent:@"keep.txt"]]&&
       ![fm fileExistsAtPath:[odst stringByAppendingPathComponent:@"stale.txt"]],
       @"legacy MirrorDelete still mirrors");
 // --- 插件本体旧签名：不入新备份、恢复不覆盖、镜像不删当前本体 ---
 CHECK(LCUCBackupIsSelfDylibRel(@"Tweaks/LCUpdateChecker.dylib")&&
       LCUCBackupIsSelfDylibRel(@"Documents/Tweaks/LCUpdateChecker-0.9.7.dylib")&&
       !LCUCBackupIsSelfDylibRel(@"Tweaks/Other.dylib")&&
       !LCUCBackupIsSelfDylibRel(@"Documents/LCUpdateChecker.dylib"),
       @"self dylib predicate");
 CHECK(LCUCBackupIsExcluded(@"Documents",@"Tweaks/LCUpdateChecker.dylib",excl)&&
       !LCUCBackupIsExcluded(@"Documents",@"Tweaks/LCUpdateChecker.dylib",nil),
       @"self dylib excluded from new backup, old validation counts it");
 CHECK(LCUCBackupRestoreProtected(@"Documents",@"Tweaks/LCUpdateChecker.dylib",nil,nil),
       @"self dylib mirror-protected even without excl");
 NSString *ssrc=[base stringByAppendingPathComponent:@"ssrc/Documents"];
 NSString *sdst=[base stringByAppendingPathComponent:@"sdst/Documents"];
 W([ssrc stringByAppendingPathComponent:@"Tweaks/LCUpdateChecker.dylib"],11); // 旧签名
 W([ssrc stringByAppendingPathComponent:@"keep.txt"],5);
 W([sdst stringByAppendingPathComponent:@"Tweaks/LCUpdateChecker.dylib"],22); // 当前签名
 unsigned long long sf=0,sb=0; NSMutableArray *se=[NSMutableArray array];
 LCUCBackupCopyTreeR(ssrc,sdst,nil,@"Documents",&sf,&sb,se,nil,nil);
 CHECK(R([sdst stringByAppendingPathComponent:@"Tweaks/LCUpdateChecker.dylib"]).length==22&&
       [fm fileExistsAtPath:[sdst stringByAppendingPathComponent:@"keep.txt"]],
       @"folder restore keeps current signed self dylib");
 // 备份里没有 Tweaks 时镜像也不删当前本体
 NSString *msrc=[base stringByAppendingPathComponent:@"msrc/Documents"];
 W([msrc stringByAppendingPathComponent:@"keep.txt"],5);
 LCUCBackupMirrorDeleteExcl(msrc,sdst,nil,@"Documents",nil,@{@"Documents":@"Documents"});
 CHECK([fm fileExistsAtPath:[sdst stringByAppendingPathComponent:@"Tweaks/LCUpdateChecker.dylib"]],
       @"mirror without Tweaks in backup keeps current self dylib");
 // --- SideStore 本体排除：开关控制备份，旧包恢复跳过，镜像不删 ---
 CHECK(LCUCBackupIsSideStoreAppRel(@"Applications/SideStore.app/Info.plist")&&
       LCUCBackupIsSideStoreAppRel(@"LiveContainer/Applications/sidestore.app/x")&&
       !LCUCBackupIsSideStoreAppRel(@"Applications/SideStoreHelper.app/x")&&
       !LCUCBackupIsSideStoreAppRel(@"Data/Application/UUID/Documents/a"),
       @"sidestore app predicate");
 NSDictionary *ssOn=@{@"sidestore":@YES},*ssOff=@{@"sidestore":@NO};
 CHECK(LCUCBackupIsExcluded(@"Documents",@"Applications/SideStore.app/Info.plist",ssOn)&&
       !LCUCBackupIsExcluded(@"Documents",@"Applications/SideStore.app/Info.plist",ssOff)&&
       !LCUCBackupIsExcluded(@"Documents",@"Applications/SideStore.app/Info.plist",nil),
       @"sidestore excluded only when switch on (old validation counts it)");
 CHECK(LCUCBackupSkipSideStoreOnRestore(nil)&&LCUCBackupSkipSideStoreOnRestore(@{})&&
       LCUCBackupSkipSideStoreOnRestore(ssOn)&&!LCUCBackupSkipSideStoreOnRestore(ssOff),
       @"restore skips sidestore unless explicitly off in manifest");
 CHECK(LCUCBackupRestoreProtected(@"Documents",@"Applications/SideStore.app/Info.plist",nil,nil)&&
       !LCUCBackupRestoreProtected(@"Documents",@"Applications/SideStore.app/Info.plist",ssOff,nil),
       @"sidestore mirror-protected for old packages");
 // 文件夹恢复旧包：不覆盖当前 SideStore 本体
 NSString *qsrc=[base stringByAppendingPathComponent:@"qsrc/Documents"];
 NSString *qdst=[base stringByAppendingPathComponent:@"qdst/Documents"];
 W([qsrc stringByAppendingPathComponent:@"Applications/SideStore.app/Info.plist"],11);
 W([qsrc stringByAppendingPathComponent:@"keep.txt"],5);
 W([qdst stringByAppendingPathComponent:@"Applications/SideStore.app/Info.plist"],22);
 gLCUCRestoreSkipSideStore=YES;
 unsigned long long qf=0,qb=0; NSMutableArray *qe=[NSMutableArray array];
 LCUCBackupCopyTreeR(qsrc,qdst,nil,@"Documents",&qf,&qb,qe,nil,nil);
 CHECK(R([qdst stringByAppendingPathComponent:@"Applications/SideStore.app/Info.plist"]).length==22&&
       [fm fileExistsAtPath:[qdst stringByAppendingPathComponent:@"keep.txt"]],
       @"folder restore of old package keeps current SideStore");
 // ZIP 旧包（manifest 无 sidestore 键）：恢复跳过 SideStore、镜像不删
 NSString *zsrc=[base stringByAppendingPathComponent:@"zsrc"];
 W([zsrc stringByAppendingPathComponent:@"Documents/Applications/SideStore.app/Info.plist"],11);
 W([zsrc stringByAppendingPathComponent:@"Documents/keep.txt"],5);
 NSString *zip2=[base stringByAppendingPathComponent:@"old.zip"];
 LCUCZipWriter *zw2=[[LCUCZipWriter alloc] initWithPath:zip2];
 unsigned long long zf2=0,zb2=0; NSMutableArray *sk2=[NSMutableArray array];
 LCUCZipBackupTree(zw2,[zsrc stringByAppendingPathComponent:@"Documents"],@"Documents",
                   zip2,&zf2,&zb2,sk2,nil,@{@"cache":@NO});
 NSDictionary *man2=@{@"format":@"lcuc-lc-backup-1",@"created":@1,
   @"roots":@[@"Documents"],@"files":@(zf2),@"bytes":@(zb2),@"errors":@0,
   @"keychainItems":@0,@"exclusions":@{@"cache":@NO}};
 [zw2 addData:[NSJSONSerialization dataWithJSONObject:man2 options:0 error:nil]
        name:@"manifest.json" mode:0100600];
 CHECK([zw2 finish]&&zf2==2,@"old zip with SideStore built");
 NSString *zdst=[base stringByAppendingPathComponent:@"zdst"];
 W([zdst stringByAppendingPathComponent:@"Documents/Applications/SideStore.app/Info.plist"],22);
 W([zdst stringByAppendingPathComponent:@"Documents/stale.txt"],9);
 LCUCZipReader *zr2=[LCUCZipReader readerWithPath:zip2];
 unsigned long long rf2=0,rb2=0; NSMutableArray *re2=[NSMutableArray array],*rest2=[NSMutableArray array];
 LCUCZipRestore(zr2,man2,@{@"Documents":[zdst stringByAppendingPathComponent:@"Documents"]},
   @{@"Documents":@"Documents"},@{@"Documents":@1},zip2,&rf2,&rb2,re2,rest2,nil);
 CHECK(R([zdst stringByAppendingPathComponent:@"Documents/Applications/SideStore.app/Info.plist"]).length==22&&
       [fm fileExistsAtPath:[zdst stringByAppendingPathComponent:@"Documents/keep.txt"]]&&
       ![fm fileExistsAtPath:[zdst stringByAppendingPathComponent:@"Documents/stale.txt"]],
       @"zip restore of old package keeps current SideStore, mirrors stale");
 // --- 已删除 App 残留孤儿判定矩阵：不确定一律保留 ---
 NSSet *inst=[NSSet setWithObjects:@"com.example.keep",@"com.example.keep.cf",nil];
 NSSet *refs=[NSSet setWithObjects:@"UUID-REF",nil];
 CHECK(LCUCBackupIsOrphanDataContainer(@"com.example.deleted",@"UUID-DEL",inst,refs,YES,NO),
       @"orphan: deleted app container excluded");
 CHECK(!LCUCBackupIsOrphanDataContainer(@"com.example.keep",@"UUID-K",inst,refs,YES,NO),
       @"orphan: installed app data kept");
 CHECK(!LCUCBackupIsOrphanDataContainer(@"com.example.keep.cf",@"UUID-K2",inst,refs,YES,NO),
       @"orphan: installed CFBundleIdentifier data kept");
 CHECK(!LCUCBackupIsOrphanDataContainer(@"com.example.deleted",@"UUID-REF",inst,refs,YES,NO),
       @"orphan: UUID referenced by installed app kept");
 CHECK(!LCUCBackupIsOrphanDataContainer(@"com.example.deleted",@"UUID-S",inst,refs,YES,YES),
       @"orphan: shared container kept");
 CHECK(!LCUCBackupIsOrphanDataContainer(@"com.SideStore.SideStore",@"UUID-SS",inst,refs,YES,NO)&&
       !LCUCBackupIsOrphanDataContainer(@"com.kdt.livecontainer",@"UUID-LC",inst,refs,YES,NO),
       @"orphan: SideStore/LiveContainer kept (account/cert/shared)");
 CHECK(!LCUCBackupIsOrphanDataContainer(@"",@"UUID-NOID",inst,refs,YES,NO)&&
       !LCUCBackupIsOrphanDataContainer(nil,@"UUID-NOID2",inst,refs,YES,NO)&&
       !LCUCBackupIsOrphanDataContainer(@"com.example.deleted",@"",inst,refs,YES,NO),
       @"orphan: missing identifier/uuid kept");
 CHECK(!LCUCBackupIsOrphanDataContainer(@"com.example.deleted",@"UUID-DEL",inst,refs,NO,NO),
       @"orphan: unreliable scan keeps everything");
 // 孤儿 prefix 走现有排除/恢复保护通道：备份不入包、恢复不镜像删现有残留
 NSDictionary *orphanExcl=@{@"prefixes":@[@"Documents/Data/Application/UUID-DEL"],
   @"orphans":@[@{@"bundleId":@"com.example.deleted",
                  @"prefix":@"Documents/Data/Application/UUID-DEL"}]};
 CHECK(LCUCBackupIsExcluded(@"Documents",@"Data/Application/UUID-DEL/Documents/chat.db",orphanExcl)&&
       !LCUCBackupIsExcluded(@"Documents",@"Data/Application/UUID-KEEP/Documents/chat.db",orphanExcl)&&
       !LCUCBackupIsExcluded(@"Documents",@"Tweaks/LCUpdateChecker.plist",orphanExcl)&&
       !LCUCBackupIsExcluded(@"Library",@"Preferences/com.example.deleted.plist",orphanExcl),
       @"orphan prefix excludes only that container, plugin/prefs kept");
 CHECK(LCUCBackupRestoreProtected(@"Documents",@"Data/Application/UUID-DEL/Documents/chat.db",
       orphanExcl,@{@"Documents":@"Documents"}),
       @"orphan restore mirror-protected");
 NSLog(@"exclusions sim %@",fails?@"FAIL":@"ALL PASS");
 return fails?1:0;
}}
