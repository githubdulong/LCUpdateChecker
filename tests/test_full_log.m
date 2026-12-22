#import <Foundation/Foundation.h>
#import "LCUCFullLog.h"
static int fails=0,total=0;
#define CHECK(cond,msg) do{total++; if(!(cond)){fails++; NSLog(@"FAIL %s",msg);}}while(0)
int main(void){@autoreleasepool{
    // 脱敏：token/邮箱/UUID/IP/URL 查询/容器路径
    NSString *r=LCUCFullLogRedact(@"token=ghp_1234567890abcdefghijklmnopqrst Bearer abcdefgh12345678 mail a.b@example.com");
    CHECK(![r containsString:@"ghp_"]&&![r containsString:@"abcdefgh12345678"]&&![r containsString:@"example.com"],"secrets redacted");
    r=LCUCFullLogRedact(@"src https://example.com/source.json?token=abc123&x=1 bid com.foo.bar v1.98.16");
    CHECK([r containsString:@"https://example.com/source.json?<redacted>"],"url query redacted");
    CHECK([r containsString:@"com.foo.bar"]&&[r containsString:@"1.98.16"],"bundle/version kept");
    r=LCUCFullLogRedact(@"/var/mobile/Containers/Data/Application/123E4567-E89B-12D3-A456-426614174000/Documents ip 192.168.1.21");
    CHECK(![r containsString:@"123E4567"]&&![r containsString:@"192.168"],"uuid/ip redacted");
    r=LCUCFullLogRedact(@"password: hunter2 secret=xyz");
    CHECK(![r containsString:@"hunter2"]&&![r containsString:@"xyz"],"kv secrets redacted");
    CHECK([LCUCFullLogRedact(@"") isEqual:@""],"empty ok");
    // 轮转判定
    CHECK(!LCUCFullLogShouldRotate(0,100),"empty no rotate");
    CHECK(!LCUCFullLogShouldRotate(1024,1024),"small no rotate");
    CHECK(LCUCFullLogShouldRotate(LCUCFullLogCapBytes(),1),"cap rotate");
    CHECK(!LCUCFullLogShouldRotate(LCUCFullLogCapBytes()-10,10),"exact cap no rotate");
    // 导出名
    NSDate *d=[NSDate dateWithTimeIntervalSince1970:1798000000];
    CHECK([LCUCFullLogExportName(YES,d) hasPrefix:@"LCUC-full-log-redacted-"],"redacted name");
    CHECK([LCUCFullLogExportName(NO,d) hasPrefix:@"LCUC-full-log-"]&&
          ![LCUCFullLogExportName(NO,d) containsString:@"redacted"],"raw name");

    // 审计新增脱敏：JSON 引号键值 / Authorization Basic / Cookie 整行 / URL userinfo+片段
    r=LCUCFullLogRedact(@"{\"token\": \"abc123secret\", \"appleIDPassword\":\"hunter2x\"}");
    CHECK(![r containsString:@"abc123secret"]&&![r containsString:@"hunter2x"],"json kv redacted");
    r=LCUCFullLogRedact(@"Authorization: Basic dXNlcjpwYXNz end");
    CHECK(![r containsString:@"dXNlcjpwYXNz"],"authorization basic redacted");
    r=LCUCFullLogRedact(@"Cookie: a=1; session=xyzsecret; b=2");
    CHECK(![r containsString:@"xyzsecret"],"cookie line redacted");
    r=LCUCFullLogRedact(@"https://user:p4ss@host.example/path#access_token=tok123");
    CHECK(![r containsString:@"p4ss"]&&![r containsString:@"tok123"],"url userinfo/fragment redacted");
    r=LCUCFullLogRedact(@"jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signaturepart sk-abcdefghijklmnopqrstuv");
    CHECK(![r containsString:@"eyJhbG"]&&![r containsString:@"sk-abc"],"jwt/sk redacted");
    r=LCUCFullLogRedact(@"v6 2408:8207:1234:5678::1 mac aa:bb:cc:dd:ee:ff udid 00008110-001A2B3C4D5E6F70 time 13:28:04");
    CHECK(![r containsString:@"2408:8207"]&&![r containsString:@"aa:bb"]&&![r containsString:@"00008110"],"ipv6/mac/udid redacted");
    CHECK([r containsString:@"13:28:04"],"time kept");
    r=LCUCFullLogRedact(@"-----BEGIN PRIVATE KEY-----\nMIIsecretmaterial\n-----END PRIVATE KEY-----");
    CHECK(![r containsString:@"MIIsecret"],"pem redacted");
    // 容错解码：尾行多字节截断不整份变空白
    NSMutableData *torn=[NSMutableData dataWithData:[@"line1 中文\nline2 " dataUsingEncoding:NSUTF8StringEncoding]];
    uint8_t partial[2]={0xE4,0xB8}; [torn appendBytes:partial length:2];
    NSString *dec=LCUCFullLogDecodeData(torn);
    CHECK([dec containsString:@"line1"]&&[dec containsString:@"中文"],"torn utf8 decode keeps log");
    CHECK([LCUCFullLogDecodeData(nil) isEqual:@""],"decode nil empty");
    NSLog(@"full_log %d/%d passed",total-fails,total);
    return fails?1:0;
}}
