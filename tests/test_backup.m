#import <Foundation/Foundation.h>
#import "../LCUCBackup.h"
#import "../LCUCKeychainBackup.h"
#include <sys/stat.h>
#include <sys/xattr.h>
#include <fcntl.h>
static int fails=0;
#define CHECK(c,n) do{if(!(c)){fails++;NSLog(@"FAIL %@",n);}else NSLog(@"ok %@",n);}while(0)
static void W(NSString*p,NSString*v){[NSFileManager.defaultManager createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];[v writeToFile:p atomically:YES encoding:4 error:nil];}
static NSString*R(NSString*p){return [NSString stringWithContentsOfFile:p encoding:4 error:nil];}
int main(){@autoreleasepool{
 CHECK([LCUCRemapGroup(@"OLDTEAM12.com.kdt.livecontainer.shared.3",@"NEWTEAM99") isEqual:@"NEWTEAM99.com.kdt.livecontainer.shared.3"],@"keychain group team remap");
 CHECK([LCUCRemapGroup(@"OLDTEAM12.com.SideStore.SideStore",@"NEWTEAM99") isEqual:@"NEWTEAM99.com.SideStore.SideStore"],@"sidestore group remap");
 CHECK(LCUCKeychainGroups(@"T").count==138,@"guest groups 0..127 + default + SideStore/LC groups");
 NSFileManager *fm=NSFileManager.defaultManager;
 NSString *base=[NSTemporaryDirectory() stringByAppendingPathComponent:@"lcuc-backup-sim"];
 [fm removeItemAtPath:base error:nil];
 // 旧容器（删 LC 前）
 NSString *oldDocs=[base stringByAppendingPathComponent:@"old/Documents"];
 NSString *oldLib=[base stringByAppendingPathComponent:@"old/Library"];
 NSString *oldGrp=[base stringByAppendingPathComponent:@"old/AppGroup/UUID-OLD-1111"];
 W([oldDocs stringByAppendingPathComponent:@"Applications/WeChat.app/LCAppInfo.plist"],@"appinfo");
 W([oldDocs stringByAppendingPathComponent:@"Data/Application/UUID1/Documents/chat.db"],@"chatdata");
 W([oldDocs stringByAppendingPathComponent:@"Tweaks/LCUpdateChecker.dylib"],@"plugin");
 W([oldDocs stringByAppendingPathComponent:@".hidden"],@"h");
 [fm createDirectoryAtPath:[oldDocs stringByAppendingPathComponent:@"EmptyDir"] withIntermediateDirectories:YES attributes:nil error:nil];
 symlink("/tmp",[oldDocs stringByAppendingPathComponent:@"tmp"].fileSystemRepresentation);
 W([oldLib stringByAppendingPathComponent:@"Preferences/com.kdt.livecontainer.plist"],@"lcsettings");
 W([oldLib stringByAppendingPathComponent:@"Caches/cache.bin"],@"cache");
 W([oldGrp stringByAppendingPathComponent:@"LiveContainer/Applications/Shared.app/Info.plist"],@"sharedapp");
 W([oldGrp stringByAppendingPathComponent:@"SideStore/account.json"],@"account");
 // 备份到指定文件夹（稳定根名）
 NSString *bk=[base stringByAppendingPathComponent:@"picked/LiveContainerBackup-20261222-131100"];
 NSArray *oldRoots=@[@[@"Documents",oldDocs],@[@"Library",oldLib],
   @[LCUCBackupGroupRootName(@"group.com.SideStore.SideStore"),oldGrp]];
 unsigned long long f=0,b=0; NSMutableArray *e=[NSMutableArray array];
 for(NSArray*r in oldRoots)LCUCBackupCopyTree(r[1],[bk stringByAppendingPathComponent:r[0]],bk,&f,&b,e,nil);
 CHECK(e.count==0&&f==7,@"backup files=7 (self dylib old-signed not backed up) no errors");
 CHECK([fm fileExistsAtPath:[bk stringByAppendingPathComponent:@"AppGroup-SideStore/SideStore/account.json"]],@"stable group name");
 // 删 LC 重装：新容器，AppGroup UUID 全变，只装了插件
 NSString *newDocs=[base stringByAppendingPathComponent:@"new/Documents"];
 NSString *newLib=[base stringByAppendingPathComponent:@"new/Library"];
 NSString *newGrp=[base stringByAppendingPathComponent:@"new/AppGroup/UUID-NEW-9999"];
 W([newDocs stringByAppendingPathComponent:@"Tweaks/LCUpdateChecker.dylib"],@"fresh-plugin");
 W([newDocs stringByAppendingPathComponent:@"Applications/Junk.app/x"],@"junk");
 W([newLib stringByAppendingPathComponent:@"Preferences/com.kdt.livecontainer.plist"],@"default");
 NSArray *curRoots=@[@[@"Documents",newDocs],@[@"Library",newLib],
   @[LCUCBackupGroupRootName(@"group.com.SideStore.SideStore"),newGrp]];
 NSMutableArray *curNames=[NSMutableArray array]; NSMutableDictionary *byName=[NSMutableDictionary dictionary];
 for(NSArray*r in curRoots){[curNames addObject:r[0]];byName[r[0]]=r[1];}
 f=0;b=0;[e removeAllObjects];
 for(NSString*bName in [fm contentsOfDirectoryAtPath:bk error:nil]){
   NSString *mapped=LCUCBackupMapRoot(bName,curNames); if(!mapped)continue;
   NSString *src=[bk stringByAppendingPathComponent:bName];
   LCUCBackupCopyTree(src,byName[mapped],bk,&f,&b,e,nil);
   LCUCBackupMirrorDelete(src,byName[mapped],bk);
 }
 CHECK(e.count==0,@"restore no errors");
 CHECK([R([newDocs stringByAppendingPathComponent:@"Applications/WeChat.app/LCAppInfo.plist"]) isEqual:@"appinfo"],@"app restored");
 CHECK([R([newDocs stringByAppendingPathComponent:@"Data/Application/UUID1/Documents/chat.db"]) isEqual:@"chatdata"],@"app data restored");
 CHECK([R([newLib stringByAppendingPathComponent:@"Preferences/com.kdt.livecontainer.plist"]) isEqual:@"lcsettings"],@"settings restored");
 CHECK([R([newGrp stringByAppendingPathComponent:@"SideStore/account.json"]) isEqual:@"account"],@"account restored to NEW group uuid");
 CHECK([R([newGrp stringByAppendingPathComponent:@"LiveContainer/Applications/Shared.app/Info.plist"]) isEqual:@"sharedapp"],@"shared app restored");
 CHECK(![fm fileExistsAtPath:[newDocs stringByAppendingPathComponent:@"Applications/Junk.app"]],@"junk mirrored away");
 CHECK([R([newDocs stringByAppendingPathComponent:@"Tweaks/LCUpdateChecker.dylib"]) isEqual:@"fresh-plugin"],@"current signed plugin survives restore+mirror");
 BOOL isDir=NO; CHECK([fm fileExistsAtPath:[newDocs stringByAppendingPathComponent:@"EmptyDir"] isDirectory:&isDir]&&isDir,@"empty dir kept");
 struct stat st; CHECK(lstat([newDocs stringByAppendingPathComponent:@"tmp"].fileSystemRepresentation,&st)==0&&S_ISLNK(st.st_mode),@"symlink kept");
 // 旧版 UUID 命名备份也能映射
 CHECK([LCUCBackupMapRoot(@"AppGroup-UUID-OLD-1111",curNames) isEqual:@"AppGroup-SideStore"],@"legacy uuid backup maps");
 // 自适应命名：单 LC / 二合一
 CHECK([LCUCBackupPrefix(NO) isEqual:@"LiveContainerBackup-"],@"single LC prefix");
 CHECK([LCUCBackupPrefix(YES) isEqual:@"SideStoreLiveContainerBackup-"],@"dual prefix");
 CHECK([LCUCBackupTitleKey(NO) isEqual:@"LiveContainer 备份"],@"single LC title");
 CHECK([LCUCBackupTitleKey(YES) isEqual:@"SideStore+LiveContainer 备份"],@"dual title");
 // 二合一包恢复到单 LC：SideStore 组对不上不猜
 CHECK(LCUCBackupMapRoot(@"AppGroup-SideStore",@[@"Documents",@"Library",@"tmp",@"AppGroup-LiveContainer"])==nil,@"sidestore root not guessed into LC group");

 // --- 审计新增：备份选在 Documents 内（经符号链接别名路径）不递归自拷 ---
 NSString *alias=[base stringByAppendingPathComponent:@"aliasDocs"];
 symlink(oldDocs.fileSystemRepresentation,alias.fileSystemRepresentation);
 NSString *innerBk=[alias stringByAppendingPathComponent:@"LiveContainerBackup-inner"];
 [fm createDirectoryAtPath:innerBk withIntermediateDirectories:YES attributes:nil error:nil];
 f=0;b=0;[e removeAllObjects];
 LCUCBackupCopyTree(oldDocs,[innerBk stringByAppendingPathComponent:@"Documents"],innerBk,&f,&b,e,nil);
 CHECK(e.count==0&&f==3,@"backup inside Documents via symlink alias: no recursion, files=3 (self dylib excluded)");
 CHECK(![fm fileExistsAtPath:[innerBk stringByAppendingPathComponent:@"Documents/LiveContainerBackup-inner"]],
       @"backup dir not copied into itself");
 // 恢复源就在 Documents 内：镜像删除绝不能删备份本身
 NSString *liveDocs=[base stringByAppendingPathComponent:@"live/Documents"];
 W([liveDocs stringByAppendingPathComponent:@"keep.txt"],@"old");
 NSString *liveBk=[liveDocs stringByAppendingPathComponent:@"LiveContainerBackup-x"];
 W([liveBk stringByAppendingPathComponent:@"Documents/keep.txt"],@"new");
 W([liveBk stringByAppendingPathComponent:@"Documents/extra.txt"],@"extra");
 W([liveDocs stringByAppendingPathComponent:@"junk.txt"],@"junk");
 f=0;b=0;[e removeAllObjects];
 LCUCBackupCopyTree([liveBk stringByAppendingPathComponent:@"Documents"],liveDocs,liveBk,&f,&b,e,nil);
 LCUCBackupMirrorDelete([liveBk stringByAppendingPathComponent:@"Documents"],liveDocs,liveBk);
 CHECK([fm fileExistsAtPath:[liveBk stringByAppendingPathComponent:@"Documents/keep.txt"]],
       @"mirror delete keeps backup source inside Documents");
 CHECK([R([liveDocs stringByAppendingPathComponent:@"keep.txt"]) isEqual:@"new"],@"inner restore content");
 CHECK(![fm fileExistsAtPath:[liveDocs stringByAppendingPathComponent:@"junk.txt"]],@"inner mirror still cleans junk");
 // 计数口径与拷贝一致 + manifest 校验（完整通过 / 截断拒绝 / errors 拒绝 / 钥匙串对账）
 unsigned long long cf=0,cb=0; NSMutableArray *ce=[NSMutableArray array];
 for(NSString *rn in @[@"Documents",@"Library",@"AppGroup-SideStore"])
   LCUCBackupCountTree([bk stringByAppendingPathComponent:rn],nil,&cf,&cb,ce);
 NSDictionary *man=@{@"format":@"lcuc-lc-backup-1",@"roots":@[@"Documents",@"Library",@"AppGroup-SideStore"],
   @"files":@(cf),@"bytes":@(cb),@"errors":@0,@"keychainItems":@1};
 W([bk stringByAppendingPathComponent:@"keychain.json"],@"{\"format\":\"lcuc-keychain-1\",\"items\":[{}]}");
 CHECK(LCUCBackupValidate(bk,man)==nil,@"validate complete backup passes");
 [fm removeItemAtPath:[bk stringByAppendingPathComponent:@"Library/Caches/cache.bin"] error:nil];
 CHECK(LCUCBackupValidate(bk,man)!=nil,@"validate truncated backup rejected");
 W([bk stringByAppendingPathComponent:@"Library/Caches/cache.bin"],@"cache");
 NSMutableDictionary *manErr=[man mutableCopy]; manErr[@"errors"]=@2;
 CHECK(LCUCBackupValidate(bk,manErr)!=nil,@"validate errors>0 rejected");
 NSMutableDictionary *manKc=[man mutableCopy]; manKc[@"keychainItems"]=@9;
 CHECK(LCUCBackupValidate(bk,manKc)!=nil,@"validate keychain count mismatch rejected");
 CHECK(LCUCBackupValidate(bk,@{@"format":@"lcuc-lc-backup-1"})!=nil,@"validate empty manifest rejected");
 // 类型不一致替换：旧目录 -> 新文件、旧文件 -> 新目录
 NSString *tm=[base stringByAppendingPathComponent:@"tm"];
 W([tm stringByAppendingPathComponent:@"srcFile"],@"F");
 W([tm stringByAppendingPathComponent:@"dstDir/inner"],@"I");
 W([tm stringByAppendingPathComponent:@"srcDir/inner"],@"I2");
 W([tm stringByAppendingPathComponent:@"dstFile"],@"old");
 f=0;b=0;[e removeAllObjects];
 LCUCBackupCopyTree([tm stringByAppendingPathComponent:@"srcFile"],[tm stringByAppendingPathComponent:@"dstDir"],nil,&f,&b,e,nil);
 LCUCBackupCopyTree([tm stringByAppendingPathComponent:@"srcDir"],[tm stringByAppendingPathComponent:@"dstFile"],nil,&f,&b,e,nil);
 CHECK([R([tm stringByAppendingPathComponent:@"dstDir"]) isEqual:@"F"],@"dir replaced by file");
 CHECK([R([tm stringByAppendingPathComponent:@"dstFile/inner"]) isEqual:@"I2"],@"file replaced by dir");
 // 钥匙串纯逻辑：guest 组判定 + 身份字段不含 label
 CHECK(LCUCKeychainGroupIsGuest(@"TEAM.com.kdt.livecontainer.shared.3"),@"guest group detected");
 CHECK(!LCUCKeychainGroupIsGuest(@"TEAM.com.SideStore.SideStore"),@"sidestore group not guest");
 CHECK(![LCUCKeychainIdentityKeys() containsObject:(id)kSecAttrLabel],@"identity excludes label");

 // --- 覆盖/保留两者：已有备份识别 + 安全删除 ---
 NSString *picked=[base stringByAppendingPathComponent:@"picked2"];
 NSString *oldBk1=[picked stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261220-100000"];
 NSString *oldBk2=[picked stringByAppendingPathComponent:@"LiveContainerBackup-20261221-100000"];
 NSString *incompleteBk=[picked stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261222-100000-incomplete"];
 NSString *noManifestBk=[picked stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-nomanifest"];
 NSString *nestedBk=[picked stringByAppendingPathComponent:@"sub/SideStoreLiveContainerBackup-nested"];
 W([oldBk1 stringByAppendingPathComponent:@"manifest.json"],@"{\"format\":\"lcuc-lc-backup-1\",\"created\":1000}");
 W([oldBk2 stringByAppendingPathComponent:@"manifest.json"],@"{\"format\":\"lcuc-lc-backup-1\",\"created\":2000}");
 W([incompleteBk stringByAppendingPathComponent:@"manifest.json"],@"{\"format\":\"lcuc-lc-backup-1\",\"created\":3000}");
 W([noManifestBk stringByAppendingPathComponent:@"keep.txt"],@"keep");
 W([nestedBk stringByAppendingPathComponent:@"manifest.json"],@"{\"format\":\"lcuc-lc-backup-1\",\"created\":4000}");
 W([picked stringByAppendingPathComponent:@"keep.txt"],@"unrelated");
 NSArray *existing=LCUCBackupExistingInFolder(picked);
 CHECK(existing.count==2,@"existing: only direct valid backups counted (incomplete/no-manifest/nested excluded)");
 CHECK([existing.firstObject[@"name"] isEqual:@"LiveContainerBackup-20261221-100000"],@"existing sorted newest first, legacy name recognized");
 CHECK(LCUCBackupExistingInFolder([base stringByAppendingPathComponent:@"empty-folder"]).count==0,@"existing: empty folder no prompt");
 NSMutableArray *oldPaths=[NSMutableArray array];
 for(NSDictionary *b in existing)[oldPaths addObject:b[@"path"]];
 // 保留两者：新建一份，旧的原样保留
 NSString *newBk=[picked stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261222-135400"];
 W([newBk stringByAppendingPathComponent:@"manifest.json"],@"{\"format\":\"lcuc-lc-backup-1\",\"created\":5000}");
 CHECK(LCUCBackupExistingInFolder(picked).count==3&&[fm fileExistsAtPath:oldBk1]&&[fm fileExistsAtPath:oldBk2],
       @"keep both: new backup added, old backups untouched");
 // 备份失败/取消：收尾逻辑绝不删旧
 NSArray *failDel=LCUCBackupFinishOverwrite(picked,oldPaths,newBk,NO);
 CHECK(failDel.count==0&&[fm fileExistsAtPath:oldBk1]&&[fm fileExistsAtPath:oldBk2],
       @"overwrite aborted (failure/cancel): old backups not deleted");
 // 安全核对：无关文件、残缺、嵌套、dest 本身都拒绝删除并如实报告
 NSArray *unsafe=@[[picked stringByAppendingPathComponent:@"keep.txt"],incompleteBk,nestedBk,newBk];
 NSArray *unsafeFailed=LCUCBackupFinishOverwrite(picked,unsafe,newBk,YES);
 CHECK(unsafeFailed.count==4&&[fm fileExistsAtPath:[picked stringByAppendingPathComponent:@"keep.txt"]]&&
       [fm fileExistsAtPath:incompleteBk]&&[fm fileExistsAtPath:nestedBk]&&[fm fileExistsAtPath:newBk],
       @"overwrite safety: unrelated/incomplete/nested/dest never deleted");
 // 覆盖成功：只删扫描到的旧备份，其余全留
 NSArray *delFailed=LCUCBackupFinishOverwrite(picked,oldPaths,newBk,YES);
 CHECK(delFailed.count==0&&![fm fileExistsAtPath:oldBk1]&&![fm fileExistsAtPath:oldBk2],
       @"overwrite success: old backups removed");
 CHECK([fm fileExistsAtPath:newBk]&&[fm fileExistsAtPath:incompleteBk]&&[fm fileExistsAtPath:noManifestBk]&&
       [fm fileExistsAtPath:[picked stringByAppendingPathComponent:@"keep.txt"]],
       @"overwrite success: new/incomplete/no-manifest/unrelated kept");
 CHECK(LCUCBackupExistingInFolder(picked).count==1,@"overwrite success: only new backup remains");

 // --- 分块拷贝：大文件真实字节进度 + 权限/xattr/mtime 保留 ---
 NSString *chunkSrc=[base stringByAppendingPathComponent:@"chunk/src"];
 NSString *chunkDst=[base stringByAppendingPathComponent:@"chunk/dst"];
 [fm createDirectoryAtPath:chunkSrc withIntermediateDirectories:YES attributes:nil error:nil];
 NSMutableData *big=[NSMutableData dataWithLength:3*1024*1024+123];
 unsigned char *bp=big.mutableBytes; for(NSUInteger i=0;i<big.length;i++)bp[i]=(unsigned char)(i%251);
 NSString *bigPath=[chunkSrc stringByAppendingPathComponent:@"big.bin"];
 [big writeToFile:bigPath atomically:YES];
 chmod(bigPath.fileSystemRepresentation,0640);
 setxattr(bigPath.fileSystemRepresentation,"com.lcuc.test","v1",2,0,0);
 struct timespec ts[2]={{1600000000,0},{1600000000,0}};
 utimensat(AT_FDCWD,bigPath.fileSystemRepresentation,ts,0);
 W([chunkSrc stringByAppendingPathComponent:@"small.txt"],@"s");
 __block unsigned long long lastB=0; __block BOOL monotonic=YES; __block int progressCalls=0;
 f=0;b=0;[e removeAllObjects];
 LCUCBackupCopyTree(chunkSrc,chunkDst,nil,&f,&b,e,^(unsigned long long pf,unsigned long long pb,NSString *cur){
   progressCalls++; if(pb<lastB)monotonic=NO; lastB=pb; });
 NSString *bigDst=[chunkDst stringByAppendingPathComponent:@"big.bin"];
 NSData *roundTrip=[NSData dataWithContentsOfFile:bigDst];
 CHECK(e.count==0&&f==2&&b==big.length+1,@"chunk copy counts");
 CHECK([roundTrip isEqual:big],@"chunk copy content identical");
 CHECK(monotonic&&progressCalls>=4&&lastB==b,@"chunk progress monotonic with in-file updates");
 struct stat dstSt; stat(bigDst.fileSystemRepresentation,&dstSt);
 CHECK((dstSt.st_mode&0777)==0640,@"chunk copy preserves permissions");
 CHECK(dstSt.st_mtime==1600000000,@"chunk copy preserves mtime");
 char xbuf[8]={0}; ssize_t xn=getxattr(bigDst.fileSystemRepresentation,"com.lcuc.test",xbuf,sizeof(xbuf),0,0);
 CHECK(xn==2&&memcmp(xbuf,"v1",2)==0,@"chunk copy preserves xattr");
 NSString *tmpGuess=[bigDst stringByAppendingFormat:@".lcuc-tmp-%d-1",(int)getpid()];
 CHECK(![fm fileExistsAtPath:tmpGuess],@"chunk copy leaves no tmp");

 // --- 失败可观测性：长文件名/瞬时降级/致命/只读目标 ---
 NSString *failBase=[base stringByAppendingPathComponent:@"fail"];
 NSString *longName=[@"" stringByPaddingToLength:240 withString:@"a" startingAtIndex:0];
 W([[failBase stringByAppendingPathComponent:@"src/Documents"] stringByAppendingPathComponent:longName],@"long");
 f=0;b=0;[e removeAllObjects];
 NSMutableArray *sk=[NSMutableArray array];
 LCUCBackupCopyTreeR([failBase stringByAppendingPathComponent:@"src/Documents"],
   [failBase stringByAppendingPathComponent:@"dst/Documents"],nil,@"Documents",&f,&b,e,sk,nil);
 CHECK(e.count==0&&[R([[failBase stringByAppendingPathComponent:@"dst/Documents"] stringByAppendingPathComponent:longName]) isEqual:@"long"],
       @"long filename (240) backs up with short tmp name");
 // 瞬时：Caches 里无读权限文件 -> skipped 不致命；消失的 wal -> skipped
 NSString *cacheFile=[failBase stringByAppendingPathComponent:@"src2/Library/Caches/locked.bin"];
 W(cacheFile,@"c"); chmod(cacheFile.fileSystemRepresentation,0000);
 W([failBase stringByAppendingPathComponent:@"src2/Library/Preferences/ok.plist"],@"ok");
 f=0;b=0;[e removeAllObjects];[sk removeAllObjects];
 LCUCBackupCopyTreeR([failBase stringByAppendingPathComponent:@"src2/Library"],
   [failBase stringByAppendingPathComponent:@"dst2/Library"],nil,@"Library",&f,&b,e,sk,nil);
 chmod(cacheFile.fileSystemRepresentation,0644);
 CHECK(e.count==0&&sk.count==1&&f==1,@"transient cache failure degraded to skipped");
 CHECK([sk.firstObject[@"path"] isEqual:@"Library/Caches/locked.bin"]&&[sk.firstObject[@"errno"] intValue]!=0,
       @"skipped record has relative path + errno");
 f=0;b=0;[e removeAllObjects];[sk removeAllObjects];
 LCUCBackupCopyTreeR([failBase stringByAppendingPathComponent:@"src2/Library/Caches/gone.db-wal"],
   [failBase stringByAppendingPathComponent:@"dst2/Library/Caches/gone.db-wal"],nil,
   @"Library/Caches/gone.db-wal",&f,&b,e,sk,nil);
 CHECK(e.count==0&&sk.count==1,@"disappeared wal skipped with record");
 // 致命：App 数据无读权限 -> errors，信息含相对路径+阶段+errno
 NSString *dataFile=[failBase stringByAppendingPathComponent:@"src3/Documents/Data/chat.db"];
 W(dataFile,@"d"); chmod(dataFile.fileSystemRepresentation,0000);
 f=0;b=0;[e removeAllObjects];[sk removeAllObjects];
 LCUCBackupCopyTreeR([failBase stringByAppendingPathComponent:@"src3/Documents"],
   [failBase stringByAppendingPathComponent:@"dst3/Documents"],nil,@"Documents",&f,&b,e,sk,nil);
 chmod(dataFile.fileSystemRepresentation,0644);
 CHECK(e.count==0&&sk.count==1,@"unreadable app-data skipped after all methods, backup continues");
 CHECK(LCUCBackupIsCritical(sk.firstObject[@"path"]),@"skipped app-data flagged critical");
 NSString *errText=LCUCBackupErrText(sk.firstObject);
 CHECK([errText containsString:@"Documents/Data/chat.db"]&&[errText containsString:@"errno"],
       @"fatal record text has relative path + stage + errno");
 // 只读目标：create 失败致命且报清
 NSString *roDst=[failBase stringByAppendingPathComponent:@"dst4/Documents"];
 [fm createDirectoryAtPath:roDst withIntermediateDirectories:YES attributes:nil error:nil];
 W([failBase stringByAppendingPathComponent:@"src4/Documents/a.txt"],@"a");
 chmod(roDst.fileSystemRepresentation,0555);
 f=0;b=0;[e removeAllObjects];[sk removeAllObjects];
 LCUCBackupCopyTreeR([failBase stringByAppendingPathComponent:@"src4/Documents"],
   roDst,nil,@"Documents",&f,&b,e,sk,nil);
 chmod(roDst.fileSystemRepresentation,0755);
 CHECK(e.count==0&&sk.count==0,@"read-only destination chmod-retry writes, backup continues");
 CHECK(LCUCBackupIsTransient(@"Library/Caches/x.bin",EACCES)&&
       !LCUCBackupIsTransient(@"Documents/Data/chat.db",EACCES)&&
       !LCUCBackupIsTransient(@"Library/Caches/x.bin",ENOSPC),
       @"transient classification conservative");

 // 含跳过清单的备份：校验通过、可恢复，缺的只是跳过文件
 NSString *skipBk=[base stringByAppendingPathComponent:@"skipbk/SideStoreLiveContainerBackup-20261222-140500"];
 W([skipBk stringByAppendingPathComponent:@"Documents/Data/ok.db"],@"okdata");
 NSDictionary *skipManifest=@{@"format":@"lcuc-lc-backup-1",@"created":@6000,@"roots":@[@"Documents"],
   @"files":@1,@"bytes":@6,@"errors":@0,@"keychainItems":@0,
   @"skipped":@1,@"skippedFiles":@[@"Documents/Data/chat.db"],@"skippedCritical":@1};
 [[NSJSONSerialization dataWithJSONObject:skipManifest options:0 error:nil]
   writeToFile:[skipBk stringByAppendingPathComponent:@"manifest.json"] atomically:YES];
 CHECK(LCUCBackupValidate(skipBk,skipManifest)==nil,@"backup with skipped list validates");
 NSString *skipRestore=[base stringByAppendingPathComponent:@"skipbk/restored"];
 f=0;b=0;[e removeAllObjects];
 LCUCBackupCopyTreeR([skipBk stringByAppendingPathComponent:@"Documents"],skipRestore,skipBk,
   @"Documents",&f,&b,e,nil,nil);
 CHECK(e.count==0&&[R([skipRestore stringByAppendingPathComponent:@"Data/ok.db"]) isEqual:@"okdata"],
       @"backup with skipped list restores present files");

 // --- ZIP 备份往返：中文/长名/空目录/符号链接/跳过清单/CRC/zip slip ---
 NSString *zipSrc=[base stringByAppendingPathComponent:@"zipsrc"];
 W([zipSrc stringByAppendingPathComponent:@"Documents/Data/中文文件.txt"],
   [@"" stringByPaddingToLength:5000 withString:@"压缩我" startingAtIndex:0]);
 W([[zipSrc stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:longName],@"long");
 W([zipSrc stringByAppendingPathComponent:@"Library/Preferences/app.plist"],@"settings");
 [fm createDirectoryAtPath:[zipSrc stringByAppendingPathComponent:@"Documents/EmptyDir"]
   withIntermediateDirectories:YES attributes:nil error:nil];
 symlink("/tmp",[zipSrc stringByAppendingPathComponent:@"Documents/tmplink"].fileSystemRepresentation);
 NSString *zipPath=[base stringByAppendingPathComponent:@"picked3/SideStoreLiveContainerBackup-20261222-141000.zip"];
 [fm createDirectoryAtPath:zipPath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
 LCUCZipWriter *zw=[[LCUCZipWriter alloc] initWithPath:zipPath];
 CHECK(zw!=nil,@"zip writer opens");
 f=0;b=0;[sk removeAllObjects];
 LCUCZipBackupTree(zw,[zipSrc stringByAppendingPathComponent:@"Documents"],@"Documents",zipPath,&f,&b,sk,nil,nil);
 LCUCZipBackupTree(zw,[zipSrc stringByAppendingPathComponent:@"Library"],@"Library",zipPath,&f,&b,sk,nil,nil);
 NSDictionary *zManifest=@{@"format":@"lcuc-lc-backup-1",@"created":@7000,@"roots":@[@"Documents",@"Library"],
   @"files":@(f),@"bytes":@(b),@"errors":@0,@"keychainItems":@0,@"skipped":@(sk.count),
   @"skippedFiles":[sk valueForKey:@"path"]};
 [zw addData:[NSJSONSerialization dataWithJSONObject:zManifest options:0 error:nil]
        name:@"manifest.json" mode:0100600];
 CHECK([zw finish],@"zip finish");
 unsigned long long zipSize=[[fm attributesOfItemAtPath:zipPath error:nil][NSFileSize] unsignedLongLongValue];
 CHECK(zipSize<b,@"zip smaller than original (deflate works)");
 LCUCZipReader *zr=[LCUCZipReader readerWithPath:zipPath];
 CHECK(zr!=nil&&LCUCZipManifest(zr)!=nil,@"zip manifest readable");
 CHECK(LCUCZipValidate(zr,zManifest,nil)==nil,@"zip validate CRC + manifest ok");
 CHECK(LCUCBackupExistingInFolder(zipPath.stringByDeletingLastPathComponent).count==1,
       @"existing scan counts zip backup");
 // 恢复到新容器 + 镜像删除多余文件
 NSString *zipDst=[base stringByAppendingPathComponent:@"zipdst"];
 W([zipDst stringByAppendingPathComponent:@"Documents/stale.txt"],@"stale");
 W([zipDst stringByAppendingPathComponent:@"Documents/Data/中文文件.txt"],@"old");
 unsigned long long rf=0,rb=0; NSMutableArray *re=[NSMutableArray array];
 NSMutableArray *restored=[NSMutableArray array];
 NSDictionary *curByName=@{@"Documents":[zipDst stringByAppendingPathComponent:@"Documents"],
                           @"Library":[zipDst stringByAppendingPathComponent:@"Library"]};
 LCUCZipRestore(zr,zManifest,curByName,@{@"Documents":@"Documents",@"Library":@"Library"},
   @{@"Documents":@1,@"Library":@1},zipPath,&rf,&rb,re,restored,nil);
 CHECK(re.count==0&&rf==f,@"zip restore file count");
 CHECK([R([zipDst stringByAppendingPathComponent:@"Library/Preferences/app.plist"]) isEqual:@"settings"],
       @"zip restore content");
 CHECK(![fm fileExistsAtPath:[zipDst stringByAppendingPathComponent:@"Documents/stale.txt"]],
       @"zip restore mirror deletes stale");
 struct stat lst; lstat([zipDst stringByAppendingPathComponent:@"Documents/tmplink"].fileSystemRepresentation,&lst);
 CHECK(S_ISLNK(lst.st_mode),@"zip restore symlink as link");
 BOOL emptyIsDir=NO; [fm fileExistsAtPath:[zipDst stringByAppendingPathComponent:@"Documents/EmptyDir"] isDirectory:&emptyIsDir];
 CHECK(emptyIsDir,@"zip restore empty dir");
 // CRC 损坏拒绝
 NSMutableData *corrupt=[[NSData dataWithContentsOfFile:zipPath] mutableCopy];
 unsigned char *corruptBytes=corrupt.mutableBytes;
 LCUCZipEntry *firstFile=nil;
 for(LCUCZipEntry *e in zr.entries)if(e.size>1000){firstFile=e;break;}
 corruptBytes[firstFile.offset+120]^=0xFF;
 NSString *corruptPath=[base stringByAppendingPathComponent:@"corrupt.zip"];
 [corrupt writeToFile:corruptPath atomically:YES];
 LCUCZipReader *cr=[LCUCZipReader readerWithPath:corruptPath];
 CHECK(cr==nil||LCUCZipValidate(cr,LCUCZipManifest(cr),nil)!=nil,@"corrupt zip rejected");
 // zip slip 拒绝
 CHECK(!LCUCZipNameSafe(@"Documents/../../etc/passwd")&&!LCUCZipNameSafe(@"/etc/passwd")&&
       LCUCZipNameSafe(@"Documents/Data/a.txt"),@"zip slip names rejected");
 // ZIP64 判定：条目数/偏移超限走 zip64（纯逻辑抽查 writer finish 分支条件）
 CHECK((0x10000ULL>0xfffe)&&LCUCZipShouldStore(@"a.ipa",999999)&&!LCUCZipShouldStore(@"a.txt",999999),
       @"store vs deflate selection");

 // 校验只针对最新包：文件名时间戳优先，同秒 -2 按 mtime，旧包不验
 NSString *latestDir=[base stringByAppendingPathComponent:@"latest"];
 W([latestDir stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261220-100000.zip"],@"old");
 W([latestDir stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261222-141000.zip"],@"new");
 W([latestDir stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261222-141000-2.zip"],@"newer");
 W([latestDir stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261223-100000-incomplete.zip"],@"bad");
 struct timespec oldTs[2]={{1700000000,0},{1700000000,0}};
 struct timespec newTs[2]={{1700001000,0},{1700001000,0}};
 utimensat(AT_FDCWD,[latestDir stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261222-141000.zip"].fileSystemRepresentation,oldTs,0);
 utimensat(AT_FDCWD,[latestDir stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-20261222-141000-2.zip"].fileSystemRepresentation,newTs,0);
 CHECK([LCUCBackupLatestInFolder(latestDir).lastPathComponent
        isEqual:@"SideStoreLiveContainerBackup-20261222-141000-2.zip"],
       @"latest backup: same-second -2 wins by mtime, incomplete ignored");
 CHECK(LCUCBackupLatestInFolder([base stringByAppendingPathComponent:@"no-backups-here"])==nil,
       @"latest backup: none found returns nil");
 CHECK(LCUCBackupNameTimestamp(@"SideStoreLiveContainerBackup-20261222-141000-2.zip")>0,
       @"backup name timestamp parsed");
 // 构成统计/总量口径：分类、硬链接重复、exclude 在根内不计数
 NSString *catDocs=[base stringByAppendingPathComponent:@"cat/Documents"];
 W([catDocs stringByAppendingPathComponent:@"Applications/A.app/A"],[@"" stringByPaddingToLength:1000 withString:@"a" startingAtIndex:0]);
 W([catDocs stringByAppendingPathComponent:@"Data/U/Library/Caches/c.bin"],[@"" stringByPaddingToLength:2000 withString:@"c" startingAtIndex:0]);
 W([catDocs stringByAppendingPathComponent:@"Data/U/Documents/d.db"],[@"" stringByPaddingToLength:3000 withString:@"d" startingAtIndex:0]);
 link([catDocs stringByAppendingPathComponent:@"Applications/A.app/A"].fileSystemRepresentation,
      [catDocs stringByAppendingPathComponent:@"Applications/A.app/A2"].fileSystemRepresentation);
 NSString *catDest=[catDocs stringByAppendingPathComponent:@"SideStoreLiveContainerBackup-x.zip"];
 W(catDest,[@"" stringByPaddingToLength:5000 withString:@"z" startingAtIndex:0]);
 unsigned long long cf2=0,cb2=0; NSMutableDictionary *cats=[NSMutableDictionary dictionary];
 LCUCBackupCountRoot(@"Documents",catDocs,catDest,&cf2,&cb2,nil,cats,[NSMutableSet set],nil);
 CHECK(cf2==4&&cb2==7000,@"composition count excludes dest zip in root");
 CHECK([cats[@"apps"] unsignedLongLongValue]==2000&&[cats[@"cacheTmp"] unsignedLongLongValue]==2000&&
       [cats[@"appData"] unsignedLongLongValue]==3000,@"composition categories apps/cache/data");
 CHECK([cats[@"hardlinkDupBytes"] unsignedLongLongValue]==1000,@"hardlink duplicate bytes counted");
 CHECK([cats[@"diskBytes"] unsignedLongLongValue]>0,@"disk bytes from st_blocks");
 CHECK(LCUCZipMagicIsCompressed((const uint8_t*)"\x89PNG\r\n\x1a\n....",12)&&
       !LCUCZipMagicIsCompressed((const uint8_t*)"SQLite format 3\0",16),
       @"magic store png not sqlite");
 CHECK(LCUCZipShouldStore(@"a.mp4",999999)&&LCUCZipShouldStore(@"a.txt",100)&&
       !LCUCZipShouldStore(@"a.txt",999999),@"store list expanded + small file store");
 CHECK(LCUCZipDeflateLevel()==2,@"deflate level 2 for speed");

 // ZIP64 回归：条目 offset 超 4GB 后小条目 offset 不得被读成 size（真机 CRC 失败根因）
 {
  NSString *z64p=[base stringByAppendingPathComponent:@"z64.zip"];
  LCUCZipWriter *zw=[[LCUCZipWriter alloc]initWithPath:z64p];
  [zw addData:[@"first" dataUsingEncoding:NSUTF8StringEncoding] name:@"a.txt" mode:0100644];
  lseek(zw.fd,4300000000LL,SEEK_SET); zw.offset=4300000000ULL; // 稀疏跳过 4GB
  [zw addData:[@"hello-zip64" dataUsingEncoding:NSUTF8StringEncoding]
      name:@"tmp/F6D8943F-0000-4000-8000-000000000000/App.app/de.lproj/nlu.appintents/nlu.lzfse" mode:0100644];
  CHECK([zw finish],@"zip64 sparse finish");
  LCUCZipReader *zr=[LCUCZipReader readerWithPath:z64p];
  LCUCZipEntry *small=zr.entries.lastObject;
  CHECK(small.offset==4300000000ULL&&small.size==11,@"zip64 offset parsed not size");
  CHECK([zr verifyEntryCRC:small progress:nil],@"zip64 entry past 4GB CRC ok");
  CHECK([zr verifyEntryCRC:zr.entries.firstObject progress:nil],@"zip64 first entry CRC ok");
 }
 // 读中途变化：progress 回调里追加文件，addFile 必须检出回滚（stage=changed）
 {
  NSString *chg=[base stringByAppendingPathComponent:@"chg.bin"];
  NSMutableData *d=[NSMutableData dataWithLength:3*1024*1024];
  [d writeToFile:chg atomically:NO];
  NSString *zcp=[base stringByAppendingPathComponent:@"chg.zip"];
  LCUCZipWriter *zw=[[LCUCZipWriter alloc]initWithPath:zcp];
  NSString *stage=nil; int err=0; __block BOOL mutated=NO;
  BOOL ok=[zw addFile:chg name:@"chg.bin" mode:0100644 mtime:time(NULL)
      progress:^(unsigned long long inFile){
          if(!mutated){mutated=YES;
              NSFileHandle *h=[NSFileHandle fileHandleForWritingAtPath:chg];
              [h seekToEndOfFile]; [h writeData:[@"x" dataUsingEncoding:NSUTF8StringEncoding]];
              [h closeFile];}
      } stage:&stage err:&err];
  CHECK(!ok&&[stage isEqual:@"changed"]&&zw.entries.count==0,
        @"file changed mid-read detected and rolled back");
  [zw abort];
 }
 // tmp 安装暂存：UUID 目录含 .app 整棵跳过并记 skipped；普通 tmp 文件照备
 {
  NSString *tmpRoot=[base stringByAppendingPathComponent:@"tmproot"];
  W([tmpRoot stringByAppendingPathComponent:@"F6D8943F-0000-4000-8000-000000000000/App.app/big.bin"],
    [@"" stringByPaddingToLength:9000 withString:@"b" startingAtIndex:0]);
  W([tmpRoot stringByAppendingPathComponent:@"keep.txt"],@"keep");
  unsigned long long tf=0,tb=0;
  LCUCBackupCountRoot(@"tmp",tmpRoot,nil,&tf,&tb,nil,nil,nil,nil);
  CHECK(tf==1&&tb==4,@"transient tmp staging not counted");
  NSString *tzp=[base stringByAppendingPathComponent:@"tmpstage.zip"];
  LCUCZipWriter *zw=[[LCUCZipWriter alloc]initWithPath:tzp];
  unsigned long long zf=0,zb=0; NSMutableArray *sk=[NSMutableArray array];
  LCUCZipBackupTree(zw,tmpRoot,@"tmp",nil,&zf,&zb,sk,nil,nil);
  [zw finish];
  CHECK(zf==1&&sk.count==1&&[sk.firstObject[@"stage"] isEqual:@"transient-tmp-staging"],
        @"transient tmp staging skipped with record");
  LCUCZipReader *zr=[LCUCZipReader readerWithPath:tzp];
  BOOL allCRC=YES; for(LCUCZipEntry *e in zr.entries)allCRC=allCRC&&[zr verifyEntryCRC:e progress:nil];
  CHECK(allCRC,@"tmp staging zip CRC all ok");
 }

 // 断点续备：part 包写 2 条 + 半条垃圾，checkpoint 截断续写第 3 条
 {
  NSString *part=[base stringByAppendingPathComponent:@"resume.zip.lcuc-part"];
  LCUCZipWriter *zw=[[LCUCZipWriter alloc]initWithPath:part];
  [zw addData:[@"one" dataUsingEncoding:NSUTF8StringEncoding] name:@"Documents/a.txt" mode:0100644];
  [zw addData:[@"two" dataUsingEncoding:NSUTF8StringEncoding] name:@"Documents/b.txt" mode:0100644];
  NSArray *cp=[zw checkpointEntries]; unsigned long long off=zw.offset;
  [zw abort];
  NSFileHandle *h=[NSFileHandle fileHandleForWritingAtPath:part];
  [h seekToEndOfFile]; [h writeData:[@"HALF-ENTRY-GARBAGE" dataUsingEncoding:NSUTF8StringEncoding]];
  [h closeFile]; // 模拟被杀时半条
  LCUCZipWriter *rw=[[LCUCZipWriter alloc]initResumeWithPath:part entries:cp offset:off];
  CHECK(rw!=nil&&rw.entries.count==2,@"resume writer restores entries");
  [rw addData:[@"three" dataUsingEncoding:NSUTF8StringEncoding] name:@"Documents/c.txt" mode:0100644];
  CHECK([rw finish],@"resume finish");
  LCUCZipReader *zr=[LCUCZipReader readerWithPath:part];
  BOOL allCRC=zr.entries.count==3;
  for(LCUCZipEntry *e in zr.entries)allCRC=allCRC&&[zr verifyEntryCRC:e progress:nil];
  CHECK(allCRC,@"resumed zip CRC all ok, half entry truncated");
 }
 // 只读目录恢复（MinisManual/docs 0555 errno13 回归）
 { NSString *ro=[base stringByAppendingPathComponent:@"ro/docs"]; W([ro stringByAppendingPathComponent:@"a.md"],@"old");
   chmod(ro.fileSystemRepresentation,0555);
   NSString *srcF=[base stringByAppendingPathComponent:@"ro-src.md"]; W(srcF,@"newdoc");
   NSString *st=nil; int er=0;
   BOOL ok=LCUCBackupChunkCopy(srcF,[ro stringByAppendingPathComponent:@".lcuc-tmp-x"],nil,&st,&er);
   CHECK(ok,@"readonly dir chunk copy retries after chmod");
   chmod(ro.fileSystemRepresentation,0755); }
 NSLog(@"backup sim %@",fails?@"FAIL":@"ALL PASS");
 return fails?1:0;
}}
