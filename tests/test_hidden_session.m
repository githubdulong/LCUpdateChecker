#import <Foundation/Foundation.h>
#import "../LCUCSharedStorage.h"
static int fails=0;
#define CHECK(c,n) do{if(!(c)){fails++;NSLog(@"FAIL %@",n);}else NSLog(@"ok %@",n);}while(0)
int main(){@autoreleasepool{
 // 模拟旧版持久化开启 + 新进程启动：默认关且旧值被清
 [UD() setBool:YES forKey:@"LCUC.hiddenFeatures"]; [UD() synchronize];
 CHECK(!LCUCHiddenOn(),@"startup default off despite legacy persisted on");
 CHECK([UD() objectForKey:@"LCUC.hiddenFeatures"]==nil,@"legacy persisted hidden cleared");
 LCUCHiddenSetOn(YES);
 CHECK(LCUCHiddenOn(),@"session on after enable (entry appears)");
 CHECK([UD() objectForKey:@"LCUC.hiddenFeatures"]==nil,@"enable does not persist");
 LCUCHiddenSetOn(NO);
 CHECK(!LCUCHiddenOn(),@"session off after disable");
 NSLog(@"hidden_session %@",fails?@"FAIL":@"ALL PASS");
 return fails?1:0;
}}
