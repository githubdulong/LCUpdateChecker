// 一键更新队列纯逻辑（可离线测）：顺序推进、失败跳过、取消即停。
#import <Foundation/Foundation.h>
// 下一个要处理的下标；cancelled 或越界返回 -1
static inline NSInteger LCUCQueueNextIndex(NSInteger current, NSInteger total, BOOL cancelled){
    if(cancelled) return -1;
    NSInteger next=current+1;
    return next<total?next:-1;
}
// 汇总文案数据：成功/失败/取消计数
static inline NSDictionary *LCUCQueueSummary(NSInteger total, NSInteger succeeded,
                                             NSInteger failed, BOOL cancelled){
    NSInteger done=succeeded+failed;
    return @{@"total":@(total),@"succeeded":@(succeeded),@"failed":@(failed),
             @"cancelled":@(cancelled),@"remaining":@(MAX(0,total-done))};
}
