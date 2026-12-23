#import <Foundation/Foundation.h>
#import "../LCUCSharedStorage.h"
static int fails=0;
#define CHECK(c,n) do{if(!(c)){fails++;NSLog(@"FAIL %@",n);}else NSLog(@"ok %@",n);}while(0)
int main(){@autoreleasepool{
 // 持久化：默认关；上次进程写入的开启值重开后仍在、不被清除；手动关闭才关
 [UD() removeObjectForKey:@"LCUC.hiddenFeatures"]; [UD() synchronize];
 CHECK(!LCUCHiddenOn(),@"default off when never enabled");
 [UD() setBool:YES forKey:@"LCUC.hiddenFeatures"]; [UD() synchronize]; // 模拟上次开启后杀后台
 CHECK(LCUCHiddenOn(),@"persisted on survives relaunch (not cleared)");
 CHECK([UD() boolForKey:@"LCUC.hiddenFeatures"],@"persisted value kept");
 LCUCHiddenSetOn(NO);
 CHECK(!LCUCHiddenOn(),@"manual off");
 CHECK(![UD() boolForKey:@"LCUC.hiddenFeatures"],@"manual off persisted");
 LCUCHiddenSetOn(YES);
 CHECK(LCUCHiddenOn(),@"on after enable (entry appears)");
 CHECK([UD() boolForKey:@"LCUC.hiddenFeatures"],@"enable persists");
 [UD() removeObjectForKey:@"LCUC.hiddenFeatures"]; [UD() synchronize]; // 清理，不污染本机 defaults
 NSLog(@"hidden_persist %@",fails?@"FAIL":@"ALL PASS");
 return fails?1:0;
}}
