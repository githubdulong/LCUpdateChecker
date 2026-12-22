#pragma once
#import <Foundation/Foundation.h>
#include <math.h>
// 进度/ETA 纯函数（备份/恢复/校验共用，离线可测）。
// 完成前封顶 99%：拷贝字节到顶不等于完成（钥匙串/自校验/删旧备份还没走），
// 进度条先到 100% 再卡住比不到更误导。
static double LCUCProgressFraction(unsigned long long done, unsigned long long total, BOOL finished) {
    if (finished) return 1.0;
    if (total == 0) return 0.0;
    double f = (double)done / (double)total;
    if (!(f > 0)) return 0.0;
    return f > 0.99 ? 0.99 : f;
}
// ETA 秒；-1 = 样本不足（显示「计算中…」不乱报）。prevETA>=0 时指数平滑防跳变。
static double LCUCProgressETA(unsigned long long done, unsigned long long total,
                              double elapsed, double prevETA) {
    if (total == 0 || done >= total) return 0;
    if (done == 0 || elapsed < 2.0) return -1;
    if ((double)done / (double)total < 0.01) return -1;
    double rate = (double)done / elapsed; // 字节/秒
    if (!(rate > 0)) return -1;
    double raw = (double)(total - done) / rate;
    if (prevETA < 0) return raw;
    return prevETA * 0.65 + raw * 0.35;
}
// 时长拆分（UI 按语言拼「x 秒 / x 分 y 秒 / x 小时 y 分」）。
static void LCUCProgressDurationParts(double seconds, long long *h, long long *m, long long *s) {
    long long t = seconds > 0 ? (long long)llround(seconds) : 0;
    if (h) *h = t / 3600;
    if (m) *m = (t % 3600) / 60;
    if (s) *s = t % 60;
}
