// LCUCFullLog.h — 全量日志纯逻辑：脱敏 / 轮转判定 / 导出名 / 容错解码。
// 记录本身在 LCUpdateChecker.m 同步 append 写盘（杀后台不丢），本头只放可离线测的纯函数。
#pragma once
#import <Foundation/Foundation.h>

// 单文件上限：超限轮转 full.log -> full.1.log（只保留这两份，最新完整记录必在其中）
static inline unsigned long long LCUCFullLogCapBytes(void){ return 1ULL*1024*1024; }
static inline BOOL LCUCFullLogShouldRotate(unsigned long long size, unsigned long long incoming){
    return size>0 && size+incoming>LCUCFullLogCapBytes();
}

// 容错解码：杀进程/崩溃可能把最后一行写一半（多字节字符截断），严格 UTF-8
// 解码会整份返回 nil——导出变空白，最需要的那份记录反而看不到。逐字节校验，
// 非法序列换 U+FFFD，其余原样保留。
static inline NSString *LCUCFullLogDecodeData(NSData *data){
    if(!data.length) return @"";
    NSString *strict=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if(strict) return strict;
    const uint8_t *b=data.bytes; NSUInteger n=data.length;
    NSMutableData *out=[NSMutableData dataWithCapacity:n+3];
    static const uint8_t repl[3]={0xEF,0xBF,0xBD};
    for(NSUInteger i=0;i<n;){
        uint8_t c=b[i];
        NSUInteger len=(c<0x80)?1:(c>=0xC2&&c<=0xDF)?2:(c>=0xE0&&c<=0xEF)?3:(c>=0xF0&&c<=0xF4)?4:0;
        BOOL ok=len&&i+len<=n;
        if(ok) for(NSUInteger j=1;j<len;j++) if((b[i+j]&0xC0)!=0x80){ ok=NO; break; }
        if(ok){ [out appendBytes:b+i length:len]; i+=len; }
        else { [out appendBytes:repl length:3]; i++; }
    }
    return [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding]?:@"";
}

// 脱敏：token/密钥/邮箱/UUID/容器路径/IP/URL 查询参数。bundleId、版本号、仓库名、
// 源域名与路径保留（排查必需且非隐私）。不脱敏导出走原文，不经此函数。
static inline NSString *LCUCFullLogRedact(NSString *text){
    if(!text.length) return text?:@"";
    NSMutableString *s=[text mutableCopy];
    NSArray *rules=@[
        // PEM 私钥块整段打码（跨行）
        @[@"-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z ]*PRIVATE KEY-----", @"<private-key>"],
        // Authorization 头：方案+凭据一起吃掉（只吃第一段会漏 Basic 的 base64）
        @[@"(?i)(Authorization\\s*[:=]\\s*)\\S+(?:\\s+\\S+)?", @"$1<redacted>"],
        // Cookie 头整行（分号后还有后续 cookie，只吃一段会漏）
        @[@"(?i)((?:Set-)?Cookie\\s*[:=]\\s*)[^\\n]+", @"$1<redacted>"],
        // 已知格式 token：GitHub / Bearer / JWT / OpenAI 式 sk- / AWS AKIA
        @[@"gh[pousr]_[A-Za-z0-9_]{20,}", @"<token>"],
        @[@"github_pat_[A-Za-z0-9_]{20,}", @"<token>"],
        @[@"(?i)(Bearer\\s+)[A-Za-z0-9._~+/=-]{8,}", @"$1<token>"],
        @[@"\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{4,}\\b", @"<token>"],
        @[@"\\bsk-[A-Za-z0-9_-]{20,}\\b", @"<token>"],
        @[@"\\bAKIA[0-9A-Z]{16}\\b", @"<token>"],
        // URL：userinfo（user:pass@）先打码，再查询串+片段整体打码，保留 scheme+host+path
        @[@"(https?://)[^\\s\"'<>@/]+(?::[^\\s\"'<>@/]*)?@", @"$1<redacted>@"],
        @[@"(https?://[^\\s\"'<>?#]+)[?#][^\\s\"'<>]+", @"$1?<redacted>"],
        // 键值型密钥：容忍 JSON/引号写法 "token": "x"、'password'='x'、appleIDPassword=x；
        // 键名含 token/password/secret/certificate/credential 等词根即打码
        @[@"(?i)([\"']?[\\w-]*(?:token|password|passwd|secret|api[_-]?key|auth|cookie|session|private[_-]?key|certificate|credential|adi[_-]?pb)[\\w-]*[\"']?\\s*[:=]\\s*[\"']?)[^\\s,;\"']+", @"$1<redacted>"],
        // 邮箱（Apple ID 即邮箱）
        @[@"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", @"<email>"],
        // UUID（含容器路径里的）/ 设备 UDID（8-16 位十六进制）
        @[@"\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\b", @"<uuid>"],
        @[@"\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}\\b", @"<udid>"],
        // 用户名路径
        @[@"/Users/[^/\\s\"']+", @"/Users/<user>"],
        @[@"/var/mobile/Containers/(?:Data|Bundle)/Application/<uuid>", @"/var/mobile/Containers/<app>"],
        // IPv4 / IPv6 / MAC（节点与局域网地址不外泄；版本号 x.y.z、时间 hh:mm:ss 不受影响）
        @[@"\\b(?:\\d{1,3}\\.){3}\\d{1,3}\\b", @"<ip>"],
        @[@"\\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\\b", @"<mac>"],
        @[@"\\b(?:[0-9A-Fa-f]{1,4}:){1,7}:(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?\\b", @"<ip>"],
        @[@"::(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?\\b", @"<ip>"],
        @[@"\\b(?:[0-9A-Fa-f]{1,4}:){4,7}[0-9A-Fa-f]{1,4}\\b", @"<ip>"],
        // 超长 base64 块（证书/私钥/adi.pb 类载荷；SHA256 十六进制 64 位保留供排查）
        @[@"[A-Za-z0-9+/]{88,}={0,2}", @"<blob>"],
    ];
    for(NSArray *r in rules){
        NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:r[0]
            options:0 error:nil];
        if(re)[re replaceMatchesInString:s options:0
            range:NSMakeRange(0,s.length) withTemplate:r[1]];
    }
    return s;
}

// 导出文件名：LCUC-full-log[-redacted]-yyyyMMdd-HHmmss.txt（本地时区，文件名安全字符）
static inline NSString *LCUCFullLogExportName(BOOL redacted, NSDate *when){
    NSDateFormatter *df=[NSDateFormatter new];
    df.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat=@"yyyyMMdd-HHmmss";
    return [NSString stringWithFormat:@"LCUC-full-log%@-%@.txt",
        redacted?@"-redacted":@"", [df stringFromDate:when?:NSDate.date]];
}
