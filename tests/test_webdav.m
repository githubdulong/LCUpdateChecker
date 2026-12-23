#import <Foundation/Foundation.h>
#import "../LCUCWebDAV.h"
static int fails = 0;
#define CHECK(c, n) do { if (!(c)) { fails++; NSLog(@"FAIL %@", n); } else NSLog(@"ok %@", n); } while (0)
static NSData *XML(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }

int main() { @autoreleasepool {
    NSDictionary *cfg = @{@"url": @"https://dav.example.com:8443/remote.php/dav/files/用户 名/",
                          @"username": @"mutu", @"password": @"s3cret-P@ss",
                          @"folder": @"备份 文件夹/子 目录"};
    // ---- URL 构造 ----
    NSURL *folderURL = LCUCWebDAVURL(cfg, nil);
    CHECK([folderURL.absoluteString isEqual:
        @"https://dav.example.com:8443/remote.php/dav/files/"
        @"%E7%94%A8%E6%88%B7%20%E5%90%8D/%E5%A4%87%E4%BB%BD%20%E6%96%87%E4%BB%B6%E5%A4%B9/"
        @"%E5%AD%90%20%E7%9B%AE%E5%BD%95/"], @"folder URL 中文/空格编码+尾斜杠");
    NSURL *fileURL = LCUCWebDAVURL(cfg, @"SideStoreLiveContainerBackup-20261222-120000.zip");
    CHECK([fileURL.absoluteString hasSuffix:@"/SideStoreLiveContainerBackup-20261222-120000.zip"] &&
          ![fileURL.absoluteString hasSuffix:@"/"], @"file URL 无尾斜杠");
    CHECK(![folderURL.absoluteString containsString:@"s3cret"] &&
          ![fileURL.absoluteString containsString:@"s3cret"], @"密码不进 URL");
    NSDictionary *cfg2 = @{@"url": @"dav.example.com/dav", @"username": @"u",
                           @"password": @"p", @"folder": @"/a b//c/"};
    CHECK([LCUCWebDAVURL(cfg2, nil).absoluteString isEqual:@"https://dav.example.com/dav/a%20b/c/"],
          @"无 scheme 补 https、folder 斜杠归一");
    NSDictionary *cfg3 = @{@"url": @"https://user:s3cret-P@ss@dav.example.com/dav/",
                           @"username": @"u", @"password": @"s3cret-P@ss", @"folder": @""};
    CHECK([LCUCWebDAVURL(cfg3, @"f #?.zip").absoluteString isEqual:
        @"https://dav.example.com/dav/f%20%23%3F.zip"], @"userinfo 剥离、文件名特殊字符编码");
    CHECK(LCUCWebDAVURL(@{@"url": @""}, nil) == nil, @"空地址 nil");
    CHECK(LCUCWebDAVURL(@{@"url": @"ftp://dav.example.com/"}, nil) == nil, @"非 http(s) nil");
    CHECK(LCUCWebDAVURL(cfg, @"") == nil, @"空文件名 nil");
    NSDictionary *cfgEnc = @{@"url": @"https://dav.example.com/%E5%A4%87%E4%BB%BD/",
                             @"username": @"u", @"password": @"p", @"folder": @"%E5%AD%90"};
    CHECK([LCUCWebDAVURL(cfgEnc, nil).absoluteString isEqual:
        @"https://dav.example.com/%E5%A4%87%E4%BB%BD/%E5%AD%90/"], @"已编码路径不二次编码");
    CHECK([LCUCWebDAVURL(@{@"url": @"http://127.0.0.1:8080", @"folder": @""}, nil).absoluteString
        isEqual:@"http://127.0.0.1:8080/"], @"根路径文件夹 URL");

    // ---- 请求构造 ----
    NSMutableURLRequest *propfind = LCUCWebDAVRequest(cfg, @"PROPFIND", nil);
    CHECK([propfind.HTTPMethod isEqual:@"PROPFIND"], @"PROPFIND 方法");
    CHECK([[propfind valueForHTTPHeaderField:@"Depth"] isEqual:@"1"], @"PROPFIND Depth:1");
    NSString *body = [[NSString alloc] initWithData:propfind.HTTPBody encoding:NSUTF8StringEncoding];
    CHECK([body containsString:@"propfind"] && [body containsString:@"getcontentlength"], @"PROPFIND XML body");
    CHECK([propfind valueForHTTPHeaderField:@"Authorization"] == nil, @"不预置 Authorization");
    for (NSString *k in propfind.allHTTPHeaderFields)
        CHECK(![propfind.allHTTPHeaderFields[k] containsString:@"s3cret"], @"密码不进请求头");
    CHECK(![body containsString:@"s3cret"], @"密码不进请求 body");
    CHECK([LCUCWebDAVRequest(cfg, @"PUT", @"a.zip").HTTPMethod isEqual:@"PUT"], @"PUT 方法");
    CHECK([LCUCWebDAVRequest(cfg, @"DELETE", @"a.zip").HTTPMethod isEqual:@"DELETE"], @"DELETE 方法");
    CHECK([LCUCWebDAVRequest(cfg, @"MKCOL", nil).HTTPMethod isEqual:@"MKCOL"], @"MKCOL 方法");
    CHECK(LCUCWebDAVRequest(@{@"url": @""}, @"GET", @"a.zip") == nil, @"无效地址请求 nil");

    // ---- PROPFIND 解析：d: 前缀、中文编码 href、目录/文件 ----
    NSString *xml1 = @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        "<d:multistatus xmlns:d=\"DAV:\">"
        "<d:response><d:href>/dav/%E5%A4%87%E4%BB%BD/</d:href><d:propstat><d:prop>"
        "<d:resourcetype><d:collection/></d:resourcetype>"
        "<d:getlastmodified>Wed, 21 Oct 2015 07:28:00 GMT</d:getlastmodified>"
        "</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
        "<d:response><d:href>/dav/%E5%A4%87%E4%BB%BD/SideStoreLiveContainerBackup-20261222-120000.zip</d:href>"
        "<d:propstat><d:prop><d:resourcetype/>"
        "<d:getcontentlength>52428800</d:getcontentlength>"
        "<d:getlastmodified>Wed, 21 Oct 2015 07:28:00 GMT</d:getlastmodified>"
        "</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
        "</d:multistatus>";
    NSArray *e1 = LCUCWebDAVParsePropfind(XML(xml1));
    CHECK(e1.count == 2, @"d: 前缀解析条数");
    CHECK([e1[0][@"name"] isEqual:@"备份"] && [e1[0][@"isDir"] boolValue], @"目录名解码+isDir");
    CHECK([e1[1][@"name"] isEqual:@"SideStoreLiveContainerBackup-20261222-120000.zip"] &&
          ![e1[1][@"isDir"] boolValue], @"文件名+非目录");
    CHECK([e1[1][@"size"] unsignedLongLongValue] == 52428800ULL, @"getcontentlength");
    CHECK([e1[1][@"modified"] longLongValue] == 1445412480LL, @"getlastmodified RFC1123 epoch");

    // ---- D: 前缀 + 缺 size/date + 全 URL href ----
    NSString *xml2 = @"<D:multistatus xmlns:D=\"DAV:\">"
        "<D:response><D:href>https://dav.example.com/dav/a%20b.zip</D:href>"
        "<D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat></D:response>"
        "<D:response><D:href>/dav/sub/</D:href>"
        "<D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat></D:response>"
        "</D:multistatus>";
    NSArray *e2 = LCUCWebDAVParsePropfind(XML(xml2));
    CHECK(e2.count == 2 && [e2[0][@"name"] isEqual:@"a b.zip"], @"D: 前缀+全 URL href 名解码");
    CHECK([e2[0][@"size"] unsignedLongLongValue] == 0 &&
          [e2[0][@"modified"] longLongValue] == 0, @"缺 size/date 容错为 0");
    CHECK([e2[1][@"isDir"] boolValue] && [e2[1][@"name"] isEqual:@"sub"], @"href 尾斜杠判目录");

    // ---- 无前缀 + displayname 兜底 + 空/坏 XML ----
    NSString *xml3 = @"<multistatus xmlns=\"DAV:\"><response><href>/</href>"
        "<propstat><prop><displayname>root</displayname>"
        "<resourcetype><collection/></resourcetype></prop></propstat></response></multistatus>";
    NSArray *e3 = LCUCWebDAVParsePropfind(XML(xml3));
    CHECK(e3.count == 1 && [e3[0][@"name"] isEqual:@"root"] && [e3[0][@"isDir"] boolValue],
          @"无前缀+displayname 兜底");
    // wsgidav 实测用 ns0: 前缀，404 propstat 里 getcontentlength 为空元素
    NSString *xml4 = @"<ns0:multistatus xmlns:ns0=\"DAV:\"><ns0:response>"
        "<ns0:href>/dav/%E5%A4%87%E4%BB%BD/</ns0:href><ns0:propstat><ns0:prop>"
        "<ns0:resourcetype><ns0:collection /></ns0:resourcetype>"
        "<ns0:displayname>备份</ns0:displayname></ns0:prop>"
        "<ns0:status>HTTP/1.1 200 OK</ns0:status></ns0:propstat>"
        "<ns0:propstat><ns0:prop><ns0:getcontentlength /></ns0:prop>"
        "<ns0:status>HTTP/1.1 404 Not Found</ns0:status></ns0:propstat>"
        "</ns0:response></ns0:multistatus>";
    NSArray *e4 = LCUCWebDAVParsePropfind(XML(xml4));
    CHECK(e4.count == 1 && [e4[0][@"name"] isEqual:@"备份"] && [e4[0][@"isDir"] boolValue] &&
          [e4[0][@"size"] unsignedLongLongValue] == 0, @"ns0: 前缀(wsgidav)+空 size 元素");
    CHECK(LCUCWebDAVParsePropfind(nil).count == 0, @"nil XML 空数组");
    CHECK(LCUCWebDAVParsePropfind(XML(@"not xml <<<")).count == 0, @"坏 XML 空数组");
    CHECK(LCUCWebDAVParsePropfind(XML(@"")).count == 0, @"空 XML 空数组");

    // ---- 备份过滤与最新排序 ----
    NSArray *mixed = @[
        @{@"name": @"SideStoreLiveContainerBackup-20261220-100000.zip", @"modified": @300, @"isDir": @NO},
        @{@"name": @"SideStoreLiveContainerBackup-20261222-120000.zip", @"modified": @100, @"isDir": @NO},
        @{@"name": @"SideStoreLiveContainerBackup-20261222-120000-incomplete.zip", @"modified": @999, @"isDir": @NO},
        @{@"name": @"SideStoreLiveContainerBackup-20261223-120000", @"modified": @999, @"isDir": @YES},
        @{@"name": @"other-20261224-120000.zip", @"modified": @999, @"isDir": @NO},
        @{@"name": @"SideStoreLiveContainerBackup-20261221-100000.zip", @"modified": @200, @"isDir": @NO},
        @{@"name": @"SideStoreLiveContainerBackup-20261222-120000.zip", @"modified": @500, @"isDir": @NO},
    ];
    NSArray *sorted = LCUCWebDAVBackupEntries(mixed);
    CHECK(sorted.count == 4, @"过滤 incomplete/目录/非备份");
    CHECK([sorted[0][@"modified"] longLongValue] == 500 &&
          [sorted[1][@"modified"] longLongValue] == 100, @"同时间戳按 modified 新->旧");
    CHECK([sorted[2][@"name"] containsString:@"20261221"] &&
          [sorted[3][@"name"] containsString:@"20261220"], @"文件名时间戳优先于 modified");
    CHECK(LCUCWebDAVBackupEntries(nil).count == 0, @"nil 条目空数组");
    CHECK(LCUCWebDAVBackupEntries(@[@{@"name": @"LiveContainerBackup-20261222-120000.zip", @"modified": @1, @"isDir": @NO}]).count == 1, @"单 LC 备份包也认");
    NSArray *tie = LCUCWebDAVBackupEntries(@[
        @{@"name": @"SideStoreLiveContainerBackup-20261222-120000-a.zip", @"modified": @100, @"isDir": @NO},
        @{@"name": @"SideStoreLiveContainerBackup-20261222-120000-b.zip", @"modified": @100, @"isDir": @NO}]);
    CHECK([tie[0][@"name"] hasSuffix:@"-b.zip"], @"全同按名称降序");
    NSArray *side = LCUCWebDAVSideloadEntries(@[
        @{@"name": @"SideStoreInfoBackup-20261223-120000.json", @"modified": @1, @"isDir": @NO},
        @{@"name": @"SideStoreInfoBackup-20261223-130000.json", @"modified": @2, @"isDir": @NO},
        @{@"name": @"SideStoreInfo-pre-restore-20261223-140000.json", @"modified": @3, @"isDir": @NO},
        @{@"name": @"SideStoreLiveContainerBackup-20261223-120000.zip", @"modified": @4, @"isDir": @NO},
        @{@"name": @"SideStoreInfoBackup-dir.json", @"modified": @5, @"isDir": @YES}]);
    CHECK(side.count == 2, @"账户备份只留 SideStoreInfoBackup json");
    CHECK([side[0][@"name"] containsString:@"130000"], @"账户备份最新在前");

    NSArray *all = LCUCWebDAVAllBackupEntries(@[
        @{@"name": @"SideStoreLiveContainerBackup-20261223-120000.zip", @"modified": @9, @"isDir": @NO},
        @{@"name": @"SideStoreInfoBackup-20261223-130000.json", @"modified": @1, @"isDir": @NO},
        @{@"name": @"other-20261224-120000.zip", @"modified": @9, @"isDir": @NO}]);
    CHECK(all.count == 2, @"校验合并本体与账户包");
    CHECK([all[0][@"name"] hasSuffix:@".json"], @"校验取两类中最新一份");

    NSLog(@"test_webdav: %@", fails ? @"FAILED" : @"ALL PASS");
    return fails ? 1 : 0;
} }
