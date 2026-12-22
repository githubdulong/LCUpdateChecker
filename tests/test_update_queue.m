#import <Foundation/Foundation.h>
#import "LCUCUpdateQueuePolicy.h"
static int fails=0;
#define CHECK(c,m) do{ if(!(c)){fails++; NSLog(@"FAIL %@",m);} else NSLog(@"ok %@",m);}while(0)
int main(void){ @autoreleasepool{
    // 顺序推进
    CHECK(LCUCQueueNextIndex(-1,3,NO)==0,@"start at 0");
    CHECK(LCUCQueueNextIndex(0,3,NO)==1,@"0->1");
    CHECK(LCUCQueueNextIndex(2,3,NO)==-1,@"end stops");
    // 失败跳过：失败也推进到下一个（调用方记录失败后同样 NextIndex）
    NSInteger idx=0,succ=0,fail=0;
    BOOL outcomes[3]={YES,NO,YES};
    while(idx>=0){ if(outcomes[idx])succ++; else fail++; idx=LCUCQueueNextIndex(idx,3,NO); }
    CHECK(succ==2&&fail==1,@"failure skipped, rest done");
    // 取消即停
    CHECK(LCUCQueueNextIndex(0,3,YES)==-1,@"cancel stops");
    NSDictionary *s=LCUCQueueSummary(5,2,1,YES);
    CHECK([s[@"remaining"] integerValue]==2&&[s[@"cancelled"] boolValue],@"summary remaining");
    NSLog(fails?@"update_queue FAIL %d":@"update_queue ALL PASS",fails);
    return fails?1:0;
}}
