#pragma once
#import <Foundation/Foundation.h>
#include <zlib.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <stdlib.h>
// 精简 ZIP 读写（系统 zlib）：ZIP64、UTF-8 名、store/deflate、符号链接、
// 目录条目、权限/mtime。写用 data descriptor 流式（大文件不落地两遍），
// 读用中央目录 + 流式 CRC 校验/解压。条目失败可回滚截断，不毁整包。
typedef void (^LCUCZipProgress)(unsigned long long doneBytes, NSString *current);

static void LCUCZipPut16(NSMutableData *d, uint16_t v) { uint8_t b[2] = {v, v >> 8}; [d appendBytes:b length:2]; }
static void LCUCZipPut32(NSMutableData *d, uint32_t v) { uint8_t b[4] = {v, v >> 8, v >> 16, v >> 24}; [d appendBytes:b length:4]; }
static void LCUCZipPut64(NSMutableData *d, uint64_t v) { for (int i = 0; i < 8; i++) { uint8_t b = v >> (8 * i); [d appendBytes:&b length:1]; } }
static uint16_t LCUCZipGet16(const uint8_t *p) { return p[0] | (p[1] << 8); }
static uint32_t LCUCZipGet32(const uint8_t *p) { return p[0] | (p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static uint64_t LCUCZipGet64(const uint8_t *p) { uint64_t v = 0; for (int i = 7; i >= 0; i--) v = (v << 8) | p[i]; return v; }
static uint16_t LCUCZipDosTime(time_t t) { struct tm tmv; localtime_r(&t, &tmv);
    return (uint16_t)((tmv.tm_hour << 11) | (tmv.tm_min << 5) | (tmv.tm_sec / 2)); }
static uint16_t LCUCZipDosDate(time_t t) { struct tm tmv; localtime_r(&t, &tmv);
    int y = tmv.tm_year + 1900; if (y < 1980) y = 1980; if (y > 2107) y = 2107;
    return (uint16_t)(((y - 1980) << 9) | ((tmv.tm_mon + 1) << 5) | tmv.tm_mday); }
// 已压缩格式 store 不重复压（省 CPU 也省体积），其余 deflate。
// 小文件 store：deflateInit 逐文件开销比省下的字节贵（2.5 万文件时明显）。
static BOOL LCUCZipShouldStore(NSString *name, unsigned long long size) {
    if (size < 4096) return YES;
    static NSSet *exts; static dispatch_once_t once;
    dispatch_once(&once, ^{ exts = [NSSet setWithArray:@[@"ipa",@"zip",@"png",@"jpg",@"jpeg",@"webp",
        @"mp4",@"m4v",@"mov",@"webm",@"mkv",@"avi",@"flv",@"wmv",@"m4a",@"mp3",@"aac",@"ogg",@"opus",@"flac",
        @"gz",@"tgz",@"bz2",@"xz",@"7z",@"rar",@"heic",@"heif",@"avif",@"gif",@"dylib",@"a",@"car",@"mom",
        @"nib",@"stringsdict",@"woff",@"woff2",@"pdf",@"epub",@"docx",@"xlsx",@"pptx",@"odt",@"apk",@"deb",
        @"dmg",@"iso",@"metallib",@"ktx",@"pvr",@"astc"]]; });
    return [exts containsObject:name.pathExtension.lowercaseString];
}
// 无扩展名缓存文件常是已压缩图片/视频：看文件头魔数 store，免白压。
// Mach-O/SQLite 不在此列（可压性好，继续 deflate）。
static BOOL LCUCZipMagicIsCompressed(const uint8_t *b, size_t n) {
    if (n < 12) return NO;
    if (!memcmp(b, "\x89PNG\r\n\x1a\n", 8)) return YES;
    if (!memcmp(b, "\xff\xd8\xff", 3)) return YES;
    if (!memcmp(b, "GIF8", 4)) return YES;
    if (!memcmp(b, "RIFF", 4) && !memcmp(b + 8, "WEBP", 4)) return YES;
    if (!memcmp(b + 4, "ftyp", 4)) return YES; // mp4/mov/m4a/heic
    if (!memcmp(b, "PK\x03\x04", 4)) return YES;
    if (!memcmp(b, "\x1f\x8b", 2)) return YES;
    if (!memcmp(b, "%PDF", 4)) return YES;
    if (!memcmp(b, "ID3", 3) || !memcmp(b, "fLaC", 4) || !memcmp(b, "OggS", 4)) return YES;
    if (!memcmp(b, "7z\xbc\xaf\x27\x1c", 6)) return YES;
    if (!memcmp(b, "Rar!", 4)) return YES;
    if (!memcmp(b, "\xfd" "7zXZ", 5)) return YES;
    if (!memcmp(b, "BZh", 3)) return YES;
    return NO;
}
// deflate 等级：6 级压 Mach-O 约 10MB/s 是备份慢的主因；2 级约 3 倍速、
// 压缩后仅大 ~5-7%（本机实测），速度/体积权衡取 2。
static int LCUCZipDeflateLevel(void) { return 2; }

@interface LCUCZipEntry : NSObject
@property NSString *name; @property uint16_t method; @property uint32_t crc;
@property unsigned long long compSize, size, offset; @property uint32_t mode; @property time_t mtime;
@end
@implementation LCUCZipEntry @end

@interface LCUCZipWriter : NSObject
@property int fd; @property unsigned long long offset;
@property NSMutableArray<LCUCZipEntry *> *entries;
- (instancetype)initWithPath:(NSString*)path;
- (instancetype)initResumeWithPath:(NSString*)path entries:(NSArray<NSDictionary*>*)entries
                            offset:(unsigned long long)offset;
- (NSArray<NSDictionary*>*)checkpointEntries;
- (BOOL)writeData:(NSData*)data;
- (BOOL)beginEntry:(NSString*)name method:(uint16_t)method mode:(uint32_t)mode mtime:(time_t)mtime;
- (BOOL)endEntry:(LCUCZipEntry*)e crc:(uint32_t)crc comp:(unsigned long long)comp size:(unsigned long long)size;
- (BOOL)addDir:(NSString*)name mode:(uint32_t)mode mtime:(time_t)mtime;
- (BOOL)addSymlink:(NSString*)name target:(NSString*)target mtime:(time_t)mtime;
- (BOOL)addData:(NSData*)data name:(NSString*)name mode:(uint32_t)mode;
- (BOOL)addFile:(NSString*)src name:(NSString*)name mode:(uint32_t)mode mtime:(time_t)mtime
        progress:(void(^)(unsigned long long inFile))progress stage:(NSString**)stageOut err:(int*)errOut;
- (BOOL)finish;
- (void)abort;
@end
@implementation LCUCZipWriter
- (instancetype)initWithPath:(NSString*)path {
    if ((self = [super init])) {
        _fd = open(path.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
        _entries = [NSMutableArray array];
        if (_fd < 0) return nil;
    }
    return self;
}
- (instancetype)initResumeWithPath:(NSString*)path entries:(NSArray<NSDictionary*>*)entries
                            offset:(unsigned long long)offset {
    if ((self = [super init])) {
        _fd = open(path.fileSystemRepresentation, O_RDWR);
        if (_fd < 0) return nil;
        // 截掉 checkpoint 之后可能写了一半的条目，从对账偏移续写
        if (ftruncate(_fd, (off_t)offset) != 0 || lseek(_fd, (off_t)offset, SEEK_SET) < 0) {
            close(_fd); return nil;
        }
        _offset = offset;
        _entries = [NSMutableArray array];
        for (NSDictionary *d in entries) {
            LCUCZipEntry *e = [LCUCZipEntry new];
            e.name = d[@"name"]; e.method = [d[@"method"] unsignedShortValue];
            e.crc = [d[@"crc"] unsignedIntValue];
            e.compSize = [d[@"comp"] unsignedLongLongValue];
            e.size = [d[@"size"] unsignedLongLongValue];
            e.offset = [d[@"offset"] unsignedLongLongValue];
            e.mode = [d[@"mode"] unsignedIntValue];
            e.mtime = [d[@"mtime"] longLongValue];
            [_entries addObject:e];
        }
    }
    return self;
}
- (NSArray<NSDictionary*>*)checkpointEntries {
    NSMutableArray *out = [NSMutableArray array];
    for (LCUCZipEntry *e in _entries)
        [out addObject:@{@"name": e.name, @"method": @(e.method), @"crc": @(e.crc),
            @"comp": @(e.compSize), @"size": @(e.size), @"offset": @(e.offset),
            @"mode": @(e.mode), @"mtime": @(e.mtime)}];
    return out;
}
- (BOOL)writeData:(NSData*)data {
    const uint8_t *b = data.bytes; NSUInteger left = data.length;
    while (left) { ssize_t w = write(_fd, b, left);
        if (w < 0) { if (errno == EINTR) continue; return NO; }
        b += w; left -= (NSUInteger)w; _offset += (unsigned long long)w; }
    return YES;
}
- (BOOL)beginEntry:(NSString*)name method:(uint16_t)method mode:(uint32_t)mode mtime:(time_t)mtime {
    LCUCZipEntry *e = [LCUCZipEntry new];
    e.name = name; e.method = method; e.mode = mode; e.mtime = mtime; e.offset = _offset;
    NSData *nb = [name dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *h = [NSMutableData data];
    LCUCZipPut32(h, 0x04034b50); LCUCZipPut16(h, 45); // version 4.5 (ZIP64)
    LCUCZipPut16(h, 0x0808); // UTF-8 + data descriptor
    LCUCZipPut16(h, method);
    LCUCZipPut16(h, LCUCZipDosTime(mtime)); LCUCZipPut16(h, LCUCZipDosDate(mtime));
    LCUCZipPut32(h, 0); LCUCZipPut32(h, 0xffffffff); LCUCZipPut32(h, 0xffffffff);
    LCUCZipPut16(h, (uint16_t)nb.length); LCUCZipPut16(h, 20); // zip64 extra
    [h appendData:nb];
    LCUCZipPut16(h, 0x0001); LCUCZipPut16(h, 16); LCUCZipPut64(h, 0); LCUCZipPut64(h, 0);
    if (![self writeData:h]) return NO;
    [_entries addObject:e];
    return YES;
}
- (BOOL)endEntry:(LCUCZipEntry*)e crc:(uint32_t)crc comp:(unsigned long long)comp size:(unsigned long long)size {
    e.crc = crc; e.compSize = comp; e.size = size;
    NSMutableData *d = [NSMutableData data];
    LCUCZipPut32(d, 0x08074b50); LCUCZipPut32(d, crc);
    LCUCZipPut64(d, comp); LCUCZipPut64(d, size);
    return [self writeData:d];
}
- (BOOL)rollbackEntry:(LCUCZipEntry*)e {
    if (ftruncate(_fd, (off_t)e.offset) != 0) return NO;
    lseek(_fd, (off_t)e.offset, SEEK_SET);
    _offset = e.offset;
    [_entries removeObject:e];
    return YES;
}
- (BOOL)addDir:(NSString*)name mode:(uint32_t)mode mtime:(time_t)mtime {
    if (![name hasSuffix:@"/"]) name = [name stringByAppendingString:@"/"];
    if (![self beginEntry:name method:0 mode:mode | 0040000 mtime:mtime]) return NO;
    return [self endEntry:_entries.lastObject crc:0 comp:0 size:0];
}
- (BOOL)addSymlink:(NSString*)name target:(NSString*)target mtime:(time_t)mtime {
    NSData *d = [target dataUsingEncoding:NSUTF8StringEncoding];
    if (![self beginEntry:name method:0 mode:0120777 mtime:mtime]) return NO;
    LCUCZipEntry *e = _entries.lastObject;
    if (![self writeData:d]) { [self rollbackEntry:e]; return NO; }
    return [self endEntry:e crc:(uint32_t)crc32(crc32(0, NULL, 0), d.bytes, (uInt)d.length)
                     comp:d.length size:d.length];
}
- (BOOL)addData:(NSData*)data name:(NSString*)name mode:(uint32_t)mode {
    uint16_t method = LCUCZipShouldStore(name, data.length) ? 0 : 8;
    if (![self beginEntry:name method:method mode:mode mtime:time(NULL)]) return NO;
    LCUCZipEntry *e = _entries.lastObject;
    unsigned long long comp = 0;
    uint32_t crc = (uint32_t)crc32(crc32(0, NULL, 0), data.bytes, (uInt)data.length);
    if (method == 0) {
        if (![self writeData:data]) { [self rollbackEntry:e]; return NO; }
        comp = data.length;
    } else {
        z_stream zs = {0};
        if (deflateInit2(&zs, LCUCZipDeflateLevel(), Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) { [self rollbackEntry:e]; return NO; }
        zs.next_in = (Bytef*)data.bytes; zs.avail_in = (uInt)data.length;
        uint8_t out[65536]; int rc;
        do { zs.next_out = out; zs.avail_out = sizeof(out);
            rc = deflate(&zs, Z_FINISH);
            NSUInteger have = sizeof(out) - zs.avail_out;
            if (have && ![self writeData:[NSData dataWithBytesNoCopy:out length:have freeWhenDone:NO]]) rc = Z_STREAM_ERROR;
            comp += have;
        } while (rc == Z_OK);
        deflateEnd(&zs);
        if (rc != Z_STREAM_END) { [self rollbackEntry:e]; return NO; }
    }
    return [self endEntry:e crc:crc comp:comp size:data.length];
}
- (BOOL)addFile:(NSString*)src name:(NSString*)name mode:(uint32_t)mode mtime:(time_t)mtime
        progress:(void(^)(unsigned long long))progress stage:(NSString**)stageOut err:(int*)errOut {
    int in = open(src.fileSystemRepresentation, O_RDONLY);
    if (in < 0) { if (stageOut) *stageOut = @"open"; if (errOut) *errOut = errno; return NO; }
    struct stat st; fstat(in, &st);
    struct stat stBefore = st;
    uint8_t *buf = malloc(1024 * 1024);
    // 先读首块看魔数再定 method（无扩展名已压缩缓存免白压），首块随后入包
    ssize_t first;
    do { first = read(in, buf, 1024 * 1024); } while (first < 0 && errno == EINTR);
    if (first < 0) {
        if (stageOut) *stageOut = @"read"; if (errOut) *errOut = errno;
        free(buf); close(in); return NO;
    }
    uint16_t method = (LCUCZipShouldStore(name, (unsigned long long)st.st_size) ||
        LCUCZipMagicIsCompressed(buf, (size_t)first)) ? 0 : 8;
    if (![self beginEntry:name method:method mode:mode mtime:mtime]) {
        if (stageOut) *stageOut = @"zip-write"; if (errOut) *errOut = errno ?: EIO;
        free(buf); close(in); return NO;
    }
    LCUCZipEntry *e = _entries.lastObject;
    unsigned long long comp = 0, size = 0;
    uint32_t crc = (uint32_t)crc32(0, NULL, 0);
    BOOL ok = YES; NSString *stage = nil; int err = 0;
    z_stream zs = {0};
    if (method == 8 && deflateInit2(&zs, LCUCZipDeflateLevel(), Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) ok = NO, stage = @"deflate", err = ENOMEM;
    ssize_t pending = first;
    while (ok) {
        ssize_t n = pending;
        if (n < 0) {
            n = read(in, buf, 1024 * 1024);
            if (n < 0) { if (errno == EINTR) continue; ok = NO; stage = @"read"; err = errno; break; }
        }
        pending = -1;
        if (n == 0) break;
        crc = (uint32_t)crc32(crc, buf, (uInt)n);
        size += (unsigned long long)n;
        if (method == 0) {
            if (![self writeData:[NSData dataWithBytesNoCopy:buf length:(NSUInteger)n freeWhenDone:NO]])
                { ok = NO; stage = @"zip-write"; err = errno ?: EIO; break; }
            comp += (unsigned long long)n;
        } else {
            zs.next_in = buf; zs.avail_in = (uInt)n;
            while (zs.avail_in > 0) {
                uint8_t out[262144]; zs.next_out = out; zs.avail_out = sizeof(out);
                if (deflate(&zs, Z_NO_FLUSH) != Z_OK) { ok = NO; stage = @"deflate"; err = EIO; break; }
                NSUInteger have = sizeof(out) - zs.avail_out;
                if (have && ![self writeData:[NSData dataWithBytesNoCopy:out length:have freeWhenDone:NO]])
                    { ok = NO; stage = @"zip-write"; err = errno ?: EIO; break; }
                comp += have;
            }
            if (!ok) break;
        }
        if (progress) progress(size);
    }
    if (ok && method == 8) {
        int rc;
        do { uint8_t out[262144]; zs.next_out = out; zs.avail_out = sizeof(out);
            rc = deflate(&zs, Z_FINISH);
            NSUInteger have = sizeof(out) - zs.avail_out;
            if (have && ![self writeData:[NSData dataWithBytesNoCopy:out length:have freeWhenDone:NO]]) rc = Z_STREAM_ERROR;
            comp += have;
        } while (rc == Z_OK);
        if (rc != Z_STREAM_END) { ok = NO; stage = @"deflate"; err = err ?: EIO; }
    }
    if (method == 8) deflateEnd(&zs);
    // 读中途文件变化当场检出：大小/mtime/inode 任一变或读到字节与初始大小
    // 不符，整条回滚让上层重读/跳过，绝不写出口径不一致的条目。
    if (ok) {
        struct stat stAfter, stPath;
        BOOL changed = fstat(in, &stAfter) != 0 ||
            stAfter.st_size != stBefore.st_size ||
            stAfter.st_mtimespec.tv_sec != stBefore.st_mtimespec.tv_sec ||
            stAfter.st_mtimespec.tv_nsec != stBefore.st_mtimespec.tv_nsec ||
            size != (unsigned long long)stBefore.st_size ||
            lstat(src.fileSystemRepresentation, &stPath) != 0 ||
            stPath.st_ino != stBefore.st_ino || stPath.st_dev != stBefore.st_dev;
        if (changed) { ok = NO; stage = @"changed"; err = EAGAIN; }
    }
    free(buf); close(in);
    if (!ok) {
        [self rollbackEntry:e];
        if (stageOut) *stageOut = stage; if (errOut) *errOut = err;
        return NO;
    }
    if (![self endEntry:e crc:crc comp:comp size:size]) {
        [self rollbackEntry:e];
        if (stageOut) *stageOut = @"zip-write"; if (errOut) *errOut = errno ?: EIO;
        return NO;
    }
    return YES;
}
- (BOOL)finish {
    unsigned long long cdStart = _offset;
    for (LCUCZipEntry *e in _entries) {
        NSData *nb = [e.name dataUsingEncoding:NSUTF8StringEncoding];
        NSMutableData *h = [NSMutableData data];
        LCUCZipPut32(h, 0x02014b50); LCUCZipPut16(h, (3 << 8) | 45); LCUCZipPut16(h, 45);
        LCUCZipPut16(h, 0x0808); LCUCZipPut16(h, e.method);
        LCUCZipPut16(h, LCUCZipDosTime(e.mtime)); LCUCZipPut16(h, LCUCZipDosDate(e.mtime));
        LCUCZipPut32(h, e.crc);
        LCUCZipPut32(h, e.compSize > 0xfffffffe ? 0xffffffff : (uint32_t)e.compSize);
        LCUCZipPut32(h, e.size > 0xfffffffe ? 0xffffffff : (uint32_t)e.size);
        LCUCZipPut16(h, (uint16_t)nb.length);
        // ZIP64 extra 只写 32 位字段为 0xffffffff 的项（顺序 size/comp/offset）；
        // 全写会让标准读取器把 offset 读成 size——包超 4GB 后条目全错位。
        int n64 = (e.size > 0xfffffffe) + (e.compSize > 0xfffffffe) + (e.offset > 0xfffffffe);
        LCUCZipPut16(h, n64 ? (uint16_t)(4 + 8 * n64) : 0);
        LCUCZipPut16(h, 0); LCUCZipPut16(h, 0); LCUCZipPut16(h, 0);
        LCUCZipPut32(h, e.mode << 16);
        LCUCZipPut32(h, e.offset > 0xfffffffe ? 0xffffffff : (uint32_t)e.offset);
        [h appendData:nb];
        if (n64) { LCUCZipPut16(h, 0x0001); LCUCZipPut16(h, (uint16_t)(8 * n64));
            if (e.size > 0xfffffffe) LCUCZipPut64(h, e.size);
            if (e.compSize > 0xfffffffe) LCUCZipPut64(h, e.compSize);
            if (e.offset > 0xfffffffe) LCUCZipPut64(h, e.offset); }
        if (![self writeData:h]) return NO;
    }
    unsigned long long cdSize = _offset - cdStart;
    unsigned long long count = _entries.count;
    BOOL need64 = count > 0xfffe || cdStart > 0xfffffffe || cdSize > 0xfffffffe;
    if (need64) {
        unsigned long long z64 = _offset;
        NSMutableData *h = [NSMutableData data];
        LCUCZipPut32(h, 0x06064b50); LCUCZipPut64(h, 44);
        LCUCZipPut16(h, (3 << 8) | 45); LCUCZipPut16(h, 45);
        LCUCZipPut32(h, 0); LCUCZipPut32(h, 0);
        LCUCZipPut64(h, count); LCUCZipPut64(h, count);
        LCUCZipPut64(h, cdSize); LCUCZipPut64(h, cdStart);
        if (![self writeData:h]) return NO;
        NSMutableData *loc = [NSMutableData data];
        LCUCZipPut32(loc, 0x07064b50); LCUCZipPut32(loc, 0);
        LCUCZipPut64(loc, z64); LCUCZipPut32(loc, 1);
        if (![self writeData:loc]) return NO;
    }
    NSMutableData *h = [NSMutableData data];
    LCUCZipPut32(h, 0x06054b50); LCUCZipPut16(h, 0); LCUCZipPut16(h, 0);
    LCUCZipPut16(h, count > 0xfffe ? 0xffff : (uint16_t)count);
    LCUCZipPut16(h, count > 0xfffe ? 0xffff : (uint16_t)count);
    LCUCZipPut32(h, cdSize > 0xfffffffe ? 0xffffffff : (uint32_t)cdSize);
    LCUCZipPut32(h, cdStart > 0xfffffffe ? 0xffffffff : (uint32_t)cdStart);
    LCUCZipPut16(h, 0);
    if (![self writeData:h]) return NO;
    BOOL ok = close(_fd) == 0; _fd = -1;
    return ok;
}
- (void)abort { if (_fd >= 0) close(_fd); _fd = -1; }
@end

@interface LCUCZipReader : NSObject
@property NSString *path; @property NSArray<LCUCZipEntry *> *entries;
+ (instancetype)readerWithPath:(NSString*)path;
- (LCUCZipEntry*)entryNamed:(NSString*)name;
- (NSData*)dataForEntry:(LCUCZipEntry*)e maxSize:(unsigned long long)max;
- (BOOL)streamEntry:(LCUCZipEntry*)e toFd:(int)outFd crcOut:(uint32_t*)crcOut
           progress:(void(^)(unsigned long long inEntry))progress;
- (BOOL)verifyEntryCRC:(LCUCZipEntry*)e progress:(void(^)(unsigned long long))progress;
@end
@implementation LCUCZipReader
+ (instancetype)readerWithPath:(NSString*)path {
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return nil;
    struct stat st; if (fstat(fd, &st) != 0 || st.st_size < 22) { close(fd); return nil; }
    unsigned long long fsize = (unsigned long long)st.st_size;
    unsigned long long tailLen = MIN(fsize, 65557ULL);
    uint8_t *tail = malloc((size_t)tailLen);
    pread(fd, tail, (size_t)tailLen, (off_t)(fsize - tailLen));
    long long eocd = -1;
    for (long long i = (long long)tailLen - 22; i >= 0; i--)
        if (LCUCZipGet32(tail + i) == 0x06054b50) { eocd = i; break; }
    if (eocd < 0) { free(tail); close(fd); return nil; }
    const uint8_t *e = tail + eocd;
    unsigned long long count = LCUCZipGet16(e + 10);
    unsigned long long cdSize = LCUCZipGet32(e + 12);
    unsigned long long cdOff = LCUCZipGet32(e + 16);
    if (count == 0xffff || cdSize == 0xffffffff || cdOff == 0xffffffff) {
        // zip64 locator 在 EOCD 前 20 字节
        unsigned long long eocdAbs = fsize - tailLen + (unsigned long long)eocd;
        if (eocdAbs < 20) { free(tail); close(fd); return nil; }
        uint8_t loc[20]; pread(fd, loc, 20, (off_t)(eocdAbs - 20));
        if (LCUCZipGet32(loc) != 0x07064b50) { free(tail); close(fd); return nil; }
        unsigned long long z64off = LCUCZipGet64(loc + 8);
        uint8_t z[56]; pread(fd, z, 56, (off_t)z64off);
        if (LCUCZipGet32(z) != 0x06064b50) { free(tail); close(fd); return nil; }
        count = LCUCZipGet64(z + 32); cdSize = LCUCZipGet64(z + 40); cdOff = LCUCZipGet64(z + 48);
    }
    free(tail);
    if (count > 2000000 || cdOff + cdSize > fsize) { close(fd); return nil; }
    uint8_t *cd = malloc((size_t)MAX(cdSize, 1));
    if (pread(fd, cd, (size_t)cdSize, (off_t)cdOff) != (ssize_t)cdSize) { free(cd); close(fd); return nil; }
    close(fd);
    NSMutableArray *entries = [NSMutableArray array];
    unsigned long long pos = 0;
    for (unsigned long long i = 0; i < count; i++) {
        if (pos + 46 > cdSize || LCUCZipGet32(cd + pos) != 0x02014b50) { free(cd); return nil; }
        const uint8_t *c = cd + pos;
        LCUCZipEntry *en = [LCUCZipEntry new];
        en.method = LCUCZipGet16(c + 10);
        en.crc = LCUCZipGet32(c + 16);
        en.compSize = LCUCZipGet32(c + 20);
        en.size = LCUCZipGet32(c + 24);
        uint16_t nlen = LCUCZipGet16(c + 28), xlen = LCUCZipGet16(c + 30), clen = LCUCZipGet16(c + 32);
        en.mode = LCUCZipGet32(c + 38) >> 16;
        en.offset = LCUCZipGet32(c + 42);
        if (pos + 46 + nlen + xlen + clen > cdSize) { free(cd); return nil; }
        en.name = [[NSString alloc] initWithBytes:c + 46 length:nlen encoding:NSUTF8StringEncoding];
        if (!en.name) { free(cd); return nil; }
        // zip64 extra 顺序：size, compSize, offset（仅值为 0xffffffff 的字段出现）
        const uint8_t *x = c + 46 + nlen; unsigned long long xpos = 0;
        while (xpos + 4 <= xlen) {
            uint16_t tag = LCUCZipGet16(x + xpos), len = LCUCZipGet16(x + xpos + 2);
            if (tag == 0x0001) {
                const uint8_t *v = x + xpos + 4; unsigned long long vp = 0;
                if (len == 24) { // 旧版 writer 三字段全写（标准全 max 时布局相同）
                    en.size = LCUCZipGet64(v); en.compSize = LCUCZipGet64(v + 8);
                    en.offset = LCUCZipGet64(v + 16);
                } else {
                    if (en.size == 0xffffffff) { en.size = LCUCZipGet64(v + vp); vp += 8; }
                    if (en.compSize == 0xffffffff) { en.compSize = LCUCZipGet64(v + vp); vp += 8; }
                    if (en.offset == 0xffffffff) { en.offset = LCUCZipGet64(v + vp); vp += 8; }
                }
            }
            xpos += 4 + len;
        }
        struct tm tmv = {0};
        uint16_t dt = LCUCZipGet16(c + 14), dtime = LCUCZipGet16(c + 12);
        tmv.tm_year = ((dt >> 9) & 0x7f) + 80; tmv.tm_mon = ((dt >> 5) & 0xf) - 1; tmv.tm_mday = dt & 0x1f;
        tmv.tm_hour = dtime >> 11; tmv.tm_min = (dtime >> 5) & 0x3f; tmv.tm_sec = (dtime & 0x1f) * 2;
        en.mtime = mktime(&tmv);
        [entries addObject:en];
        pos += 46 + nlen + xlen + clen;
    }
    free(cd);
    LCUCZipReader *r = [LCUCZipReader new];
    r.path = path; r.entries = entries;
    return r;
}
- (LCUCZipEntry*)entryNamed:(NSString*)name {
    for (LCUCZipEntry *e in _entries) if ([e.name isEqual:name]) return e;
    return nil;
}
- (BOOL)streamEntry:(LCUCZipEntry*)e toFd:(int)outFd crcOut:(uint32_t*)crcOut
           progress:(void(^)(unsigned long long))progress {
    int fd = open(_path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    uint8_t lh[30];
    if (pread(fd, lh, 30, (off_t)e.offset) != 30 || LCUCZipGet32(lh) != 0x04034b50) { close(fd); return NO; }
    unsigned long long dataOff = e.offset + 30 + LCUCZipGet16(lh + 26) + LCUCZipGet16(lh + 28);
    if (lseek(fd, (off_t)dataOff, SEEK_SET) < 0) { close(fd); return NO; }
    unsigned long long left = e.compSize, produced = 0;
    uint32_t crc = (uint32_t)crc32(0, NULL, 0);
    uint8_t *buf = malloc(262144);
    BOOL ok = YES;
    z_stream zs = {0};
    if (e.method == 8 && inflateInit2(&zs, -15) != Z_OK) ok = NO;
    if (e.method != 0 && e.method != 8) ok = NO;
    while (ok && left > 0) {
        ssize_t n = read(fd, buf, (size_t)MIN(left, 262144ULL));
        if (n <= 0) { ok = NO; break; }
        left -= (unsigned long long)n;
        if (e.method == 0) {
            crc = (uint32_t)crc32(crc, buf, (uInt)n); produced += (unsigned long long)n;
            if (outFd >= 0) { ssize_t off = 0;
                while (off < n) { ssize_t w = write(outFd, buf + off, (size_t)(n - off));
                    if (w < 0) { if (errno == EINTR) continue; ok = NO; break; } off += w; } }
            if (progress) progress(produced);
        } else {
            zs.next_in = buf; zs.avail_in = (uInt)n;
            while (zs.avail_in > 0) {
                uint8_t out[262144]; zs.next_out = out; zs.avail_out = sizeof(out);
                int rc = inflate(&zs, Z_NO_FLUSH);
                if (rc != Z_OK && rc != Z_STREAM_END) { ok = NO; break; }
                NSUInteger have = sizeof(out) - zs.avail_out;
                if (have) {
                    crc = (uint32_t)crc32(crc, out, (uInt)have); produced += have;
                    if (outFd >= 0) { NSUInteger off = 0;
                        while (off < have) { ssize_t w = write(outFd, out + off, have - off);
                            if (w < 0) { if (errno == EINTR) continue; ok = NO; break; } off += (NSUInteger)w; } }
                    if (progress) progress(produced);
                }
                if (rc == Z_STREAM_END) break;
            }
        }
    }
    if (e.method == 8) inflateEnd(&zs);
    free(buf); close(fd);
    if (crcOut) *crcOut = crc;
    return ok && produced == e.size;
}
- (BOOL)verifyEntryCRC:(LCUCZipEntry*)e progress:(void(^)(unsigned long long))progress {
    uint32_t crc = 0;
    return [self streamEntry:e toFd:-1 crcOut:&crc progress:progress] && crc == e.crc;
}
- (NSData*)dataForEntry:(LCUCZipEntry*)e maxSize:(unsigned long long)max {
    if (!e || e.size > max) return nil;
    int fds[2]; if (pipe(fds) != 0) return nil;
    // 小条目（manifest/keychain）走临时文件流式读回，避免管道死锁
    close(fds[0]); close(fds[1]);
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@".lcuc-zip-%d-%@", (int)getpid(), NSUUID.UUID.UUIDString]];
    int out = open(tmp.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
    if (out < 0) return nil;
    uint32_t crc = 0;
    BOOL ok = [self streamEntry:e toFd:out crcOut:&crc progress:nil];
    close(out);
    NSData *d = ok && crc == e.crc ? [NSData dataWithContentsOfFile:tmp] : nil;
    unlink(tmp.fileSystemRepresentation);
    return d;
}
@end
