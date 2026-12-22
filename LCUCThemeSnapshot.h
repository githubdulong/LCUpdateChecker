#pragma once
#import "LCUCThemeTypes.h"

@interface LCUCThemeSnapshot ()
@property (nonatomic) BOOL miniUsesExpandedScale;
@end

@implementation LCUCThemeSnapshot

+ (instancetype)snapshotWithThemeId:(NSString *)themeId
                           jsonData:(NSData *)data
                              error:(NSString **)outError {
    if (!LCUCThemeIsPermitted(themeId)) {
        if (outError) *outError = LCUC_L(@"主题 ID 不安全");
        return nil;
    }
    if (!data.length) {
        if (outError) *outError = LCUC_L(@"主题清单为空");
        return nil;
    }
    NSError *jsonErr = nil;
    id rootObj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
    if (![rootObj isKindOfClass:NSDictionary.class]) {
        if (outError) *outError = jsonErr.localizedDescription ?: LCUC_L(@"主题清单 JSON 解析失败");
        return nil;
    }
    return [self _snapshotWithThemeId:themeId manifest:rootObj error:outError];
}

+ (instancetype)localSnapshotWithData:(NSData *)data folderName:(NSString *)folderName {
    if (!data.length) return nil;
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![root isKindOfClass:NSDictionary.class]) return nil;
    NSString *folderId = [folderName isKindOfClass:NSString.class] ? folderName.lowercaseString : nil;
    if (!folderId || !LCUCThemeIsPermitted(folderId)) return nil;
    BOOL hasId = [root.allKeys containsObject:@"id"];
    BOOL hasThemeId = [root.allKeys containsObject:@"themeId"];
    NSString *themeId = folderId;
    if (hasId || hasThemeId) {
        id rawId = hasId ? root[@"id"] : root[@"themeId"];
        id rawThemeId = root[@"themeId"];
        if (![rawId isKindOfClass:NSString.class] || (hasThemeId && ![rawThemeId isKindOfClass:NSString.class])) return nil;
        themeId = [rawId lowercaseString];
        if (!LCUCThemeIsPermitted(themeId) || ![themeId isEqualToString:folderId] ||
            (hasId && hasThemeId && ![themeId isEqualToString:[rawThemeId lowercaseString]])) return nil;
    }
    return [self _snapshotWithThemeId:themeId manifest:root error:NULL];
}

+ (instancetype)_snapshotWithThemeId:(NSString *)themeId manifest:(NSDictionary *)root error:(NSString **)outError {
    double schemaVer = 0;
    if (!LCUCThemeParseFiniteNumber(root[@"schemaVersion"], &schemaVer) || (NSInteger)schemaVer != 1 || schemaVer != 1.0) {
        if (outError) *outError = LCUC_L(@"未知 schemaVersion，仅支持 1");
        return nil;
    }
    NSString *ver = [root[@"version"] isKindOfClass:NSString.class] ? root[@"version"] : nil;
    NSString *author = [root[@"author"] isKindOfClass:NSString.class] ? root[@"author"] : nil;
    NSString *license = [root[@"license"] isKindOfClass:NSString.class] ? root[@"license"] : nil;
    if (!ver.length || !author.length) {
        if (outError) *outError = LCUC_L(@"缺少 version / author");
        return nil;
    }
    NSString *dispName = themeId;
    if ([root[@"name"] isKindOfClass:NSString.class]) dispName = root[@"name"];
    else if ([root[@"name"] isKindOfClass:NSDictionary.class]) {
        NSDictionary *nd = root[@"name"];
        dispName = [nd[@"zh"] isKindOfClass:NSString.class] ? nd[@"zh"] :
                   ([nd[@"en"] isKindOfClass:NSString.class] ? nd[@"en"] : themeId);
    }

    CGRect rootVB = CGRectZero;
    if (!LCUCThemeParseBox(root[@"viewBox"], &rootVB)) {
        if (outError) *outError = LCUC_L(@"根 viewBox 缺失或尺寸无效");
        return nil;
    }
    NSDictionary *miniDict = [root[@"miniMode"] isKindOfClass:NSDictionary.class] ? root[@"miniMode"] : nil;
    BOOL miniSupported = miniDict[@"supported"] != (__bridge id)kCFBooleanFalse;
    if (!miniSupported) miniDict = nil;
    double miniOff = 0.5;
    if (miniDict[@"offsetRatio"] && (!LCUCThemeParseFiniteNumber(miniDict[@"offsetRatio"], &miniOff) || miniOff < 0.0 || miniOff >= 0.95))
        miniOff = 0.5;
    CGRect miniVB = rootVB;
    if (miniDict[@"viewBox"] && miniDict[@"viewBox"] != NSNull.null) {
        if (!LCUCThemeParseBox(miniDict[@"viewBox"], &miniVB)) {
            if (outError) *outError = LCUC_L(@"miniMode.viewBox 尺寸无效");
            return nil;
        }
    }

    NSString *ext = nil;
    NSDictionary *statesMap = nil, *miniStatesMap = nil;
    if (!LCUCThemeParseStateFilesMap(root[@"states"], ext, &statesMap, outError)) return nil;
    if (!LCUCThemeParseStateFilesMap(miniDict[@"states"] ?: @{}, ext, &miniStatesMap, outError)) return nil;
    if (![statesMap[@"idle"] count]) {
        if (outError) *outError = LCUC_L(@"主题缺少 idle 状态");
        return nil;
    }
    if (miniSupported && !miniStatesMap[@"mini-idle"]) {
        NSMutableDictionary *fallback = [miniStatesMap mutableCopy];
        fallback[@"mini-idle"] = statesMap[@"idle"];
        miniStatesMap = [fallback copy];
    }

    NSMutableDictionary *reactionLists = [NSMutableDictionary dictionary];
    NSMutableDictionary *durations = [NSMutableDictionary dictionary];
    if ([root[@"reactions"] isKindOfClass:NSDictionary.class]) {
        for (NSString *name in @[@"drag", @"clickLeft", @"clickRight", @"double"]) {
            NSDictionary *entry = root[@"reactions"][name];
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            id file = entry[@"file"];
            if (file && file != NSNull.null && !LCUCThemeIsSafeAssetFileName(file, ext)) {
                if (outError) *outError = [NSString stringWithFormat:LCUC_L(@"reactions.%@.file 文件名非法"), name];
                return nil;
            }
            if (entry[@"files"]) reactionLists[name] = entry[@"files"];
            else if (file && file != NSNull.null) reactionLists[name] = @[file];
            double duration = 0;
            if (entry[@"duration"] && (!LCUCThemeParseFiniteNumber(entry[@"duration"], &duration) || duration < 0)) {
                if (outError) *outError = [NSString stringWithFormat:LCUC_L(@"reactions.%@.duration 非法"), name];
                return nil;
            }
            if (duration > 0) durations[name] = @(duration);
        }
    }
    NSDictionary *reactionFiles = nil;
    if (!LCUCThemeParseStateFilesMap(reactionLists, ext, &reactionFiles, outError)) return nil;

    NSArray *excluded = @[@"idle", @"roam", @"sleeping", @"waking", @"yawning", @"dozing",
                          @"collapsing", @"error", @"notification", @"dizzy", @"alert"];
    NSMutableArray *activities = [NSMutableArray array];
    for (NSString *state in statesMap) {
        if (![state hasPrefix:@"mini-"] && ![excluded containsObject:state]) [activities addObject:state];
    }
    NSMutableArray *miniActivities = [NSMutableArray array];
    for (NSString *state in miniStatesMap) {
        if (![state hasPrefix:@"mini-"]) continue;
        NSString *action = [state substringFromIndex:5];
        if ([excluded containsObject:action] || [action hasPrefix:@"enter"] || [action hasPrefix:@"peek"] ||
            [action hasPrefix:@"sleep"] || [action isEqualToString:@"crabwalk"]) continue;
        [miniActivities addObject:state];
    }

    NSString *sleepMode = @"full";
    if ([root[@"sleepSequence"] isKindOfClass:NSDictionary.class]) {
        id m = root[@"sleepSequence"][@"mode"];
        if ([m isKindOfClass:NSString.class] && [(NSString *)m length]) sleepMode = m;
    }

    NSMutableArray *idleAnims = [NSMutableArray array];
    if ([root[@"idleAnimations"] isKindOfClass:NSArray.class]) {
        for (id e in (NSArray *)root[@"idleAnimations"]) {
            if (![e isKindOfClass:NSDictionary.class]) continue;
            NSString *f = e[@"file"];
            double dur = 0;
            if (!LCUCThemeIsSafeAssetFileName(f, ext)) {
                if (outError) *outError = LCUC_L(@"idleAnimations 含非法文件名");
                return nil;
            }
            if (e[@"duration"] && (!LCUCThemeParseFiniteNumber(e[@"duration"], &dur) || dur < 0)) {
                if (outError) *outError = LCUC_L(@"idleAnimations.duration 非法");
                return nil;
            }
            [idleAnims addObject:@{@"file": f, @"duration": @(dur)}];
        }
    }

    // fileViewBoxes / hitBoxes / fileHitBoxes
    NSMutableDictionary *fvb = [NSMutableDictionary dictionary];
    if (root[@"fileViewBoxes"] && root[@"fileViewBoxes"] != NSNull.null) {
        if (![root[@"fileViewBoxes"] isKindOfClass:NSDictionary.class]) {
            if (outError) *outError = LCUC_L(@"fileViewBoxes 结构无效");
            return nil;
        }
        NSDictionary *rawFVB = root[@"fileViewBoxes"];
        for (id k in rawFVB) {
            if (![k isKindOfClass:NSString.class] || !LCUCThemeIsSafeAssetFileName(k, ext)) {
                if (outError) *outError = LCUC_L(@"fileViewBoxes 含非法文件名");
                return nil;
            }
            CGRect r = CGRectZero;
            if (!LCUCThemeParseBox(rawFVB[k], &r)) {
                if (outError) *outError = [NSString stringWithFormat:LCUC_L(@"fileViewBoxes[%@] 尺寸无效"), k];
                return nil;
            }
            fvb[k] = [NSValue valueWithBytes:&r objCType:@encode(CGRect)];
        }
    }

    NSMutableDictionary *hb = [NSMutableDictionary dictionary];
    if (root[@"hitBoxes"] && root[@"hitBoxes"] != NSNull.null) {
        if (![root[@"hitBoxes"] isKindOfClass:NSDictionary.class]) {
            if (outError) *outError = LCUC_L(@"hitBoxes 结构无效");
            return nil;
        }
        NSDictionary *rawHB = root[@"hitBoxes"];
        for (id k in rawHB) {
            if (![k isKindOfClass:NSString.class]) continue;
            CGRect r = CGRectZero;
            if (!LCUCThemeParseBox(rawHB[k], &r)) {
                if (outError) *outError = [NSString stringWithFormat:LCUC_L(@"hitBoxes[%@] 尺寸无效"), k];
                return nil;
            }
            hb[k] = [NSValue valueWithBytes:&r objCType:@encode(CGRect)];
        }
    }

    NSMutableDictionary *fhb = [NSMutableDictionary dictionary];
    if (root[@"fileHitBoxes"] && root[@"fileHitBoxes"] != NSNull.null) {
        if (![root[@"fileHitBoxes"] isKindOfClass:NSDictionary.class]) {
            if (outError) *outError = LCUC_L(@"fileHitBoxes 结构无效");
            return nil;
        }
        NSDictionary *rawFHB = root[@"fileHitBoxes"];
        for (id k in rawFHB) {
            if (![k isKindOfClass:NSString.class] || !LCUCThemeIsSafeAssetFileName(k, ext)) {
                if (outError) *outError = LCUC_L(@"fileHitBoxes 含非法文件名");
                return nil;
            }
            CGRect r = CGRectZero;
            if (!LCUCThemeParseBox(rawFHB[k], &r)) {
                if (outError) *outError = [NSString stringWithFormat:LCUC_L(@"fileHitBoxes[%@] 尺寸无效"), k];
                return nil;
            }
            fhb[k] = [NSValue valueWithBytes:&r objCType:@encode(CGRect)];
        }
    }

    NSMutableSet *sleepHBSet = [NSMutableSet set];
    if ([root[@"sleepingHitboxFiles"] isKindOfClass:NSArray.class]) {
        for (id f in (NSArray *)root[@"sleepingHitboxFiles"])
            if ([f isKindOfClass:NSString.class] && LCUCThemeIsSafeAssetFileName(f, ext)) [sleepHBSet addObject:f];
    }
    NSMutableSet *wideHBSet = [NSMutableSet set];
    if ([root[@"wideHitboxFiles"] isKindOfClass:NSArray.class]) {
        for (id f in (NSArray *)root[@"wideHitboxFiles"])
            if ([f isKindOfClass:NSString.class] && LCUCThemeIsSafeAssetFileName(f, ext)) [wideHBSet addObject:f];
    }

    NSMutableDictionary *mirrors = [NSMutableDictionary dictionary];
    if (root[@"mirroredFiles"] && root[@"mirroredFiles"] != NSNull.null) {
        if (![root[@"mirroredFiles"] isKindOfClass:NSDictionary.class]) {
            if (outError) *outError = LCUC_L(@"mirroredFiles 结构无效");
            return nil;
        }
        NSDictionary *rawM = root[@"mirroredFiles"];
        for (id k in rawM) {
            id v = rawM[k];
            if (![k isKindOfClass:NSString.class] || ![v isKindOfClass:NSString.class] ||
                !LCUCThemeIsSafeAssetFileName(k, ext) || !LCUCThemeIsSafeAssetFileName(v, ext)) {
                if (outError) *outError = LCUC_L(@"mirroredFiles 含非法文件名");
                return nil;
            }
            mirrors[k] = v;
        }
    }

    // layout
    LCUCThemeLayoutSpec lay = {.centerXRatio = 0.5};
    if (root[@"layout"] && root[@"layout"] != NSNull.null) {
        if (![root[@"layout"] isKindOfClass:NSDictionary.class]) {
            if (outError) *outError = LCUC_L(@"layout 结构无效");
            return nil;
        }
        NSDictionary *ld = root[@"layout"];
        if (ld[@"centerXRatio"] && ld[@"centerXRatio"] != NSNull.null &&
            (!LCUCThemeParseFiniteNumber(ld[@"centerXRatio"], &lay.centerXRatio) ||
             lay.centerXRatio < 0 || lay.centerXRatio > 1)) {
            if (outError) *outError = LCUC_L(@"layout.centerXRatio 越界");
            return nil;
        }
        if (ld[@"contentBox"] && ld[@"contentBox"] != NSNull.null) {
            if (!LCUCThemeParseBox(ld[@"contentBox"], &lay.contentBox)) {
                if (outError) *outError = LCUC_L(@"layout.contentBox 尺寸无效");
                return nil;
            }
            lay.hasContentBox = YES;
        }
        if (ld[@"centerX"] && ld[@"centerX"] != NSNull.null) {
            if (!LCUCThemeParseFiniteNumber(ld[@"centerX"], &lay.centerX)) {
                if (outError) *outError = LCUC_L(@"layout.centerX 无效");
                return nil;
            }
            lay.hasCenterX = YES;
        }
        if (ld[@"baselineY"] && ld[@"baselineY"] != NSNull.null) {
            if (!LCUCThemeParseFiniteNumber(ld[@"baselineY"], &lay.baselineY)) {
                if (outError) *outError = LCUC_L(@"layout.baselineY 无效");
                return nil;
            }
            lay.hasBaselineY = YES;
        }
        if (ld[@"visibleHeightRatio"] && ld[@"visibleHeightRatio"] != NSNull.null) {
            if (!LCUCThemeParseFiniteNumber(ld[@"visibleHeightRatio"], &lay.visibleHeightRatio) ||
                lay.visibleHeightRatio <= 0.0 || lay.visibleHeightRatio > 2.0) {
                if (outError) *outError = LCUC_L(@"layout.visibleHeightRatio 越界");
                return nil;
            }
            lay.hasVisibleHeightRatio = YES;
        }
        if (ld[@"baselineBottomRatio"] && ld[@"baselineBottomRatio"] != NSNull.null) {
            if (!LCUCThemeParseFiniteNumber(ld[@"baselineBottomRatio"], &lay.baselineBottomRatio) ||
                lay.baselineBottomRatio < 0.0 || lay.baselineBottomRatio >= 1.0) {
                if (outError) *outError = LCUC_L(@"layout.baselineBottomRatio 越界");
                return nil;
            }
            lay.hasBaselineBottomRatio = YES;
        }
    }

    NSDictionary *objectScale = [root[@"objectScale"] isKindOfClass:NSDictionary.class] ? root[@"objectScale"] : nil;
    NSDictionary *fileScales = objectScale[@"fileScales"];
    if (![fileScales isKindOfClass:NSDictionary.class]) fileScales = nil;
    for (NSString *file in fileScales) {
        double scale = 0;
        if (!LCUCThemeParseFiniteNumber(fileScales[file], &scale) || scale <= 0) {
            if (outError) *outError = LCUC_L(@"objectScale.fileScales 比例无效");
            return nil;
        }
    }

    // timings
    NSDictionary *timings = [root[@"timings"] isKindOfClass:NSDictionary.class] ? root[@"timings"] : @{};
    NSDictionary *miniTimings = [miniDict[@"timings"] isKindOfClass:NSDictionary.class] ? miniDict[@"timings"] : @{};
    NSDictionary *minDisp = nil, *autoRet = nil, *miniMinDisp = nil, *miniAutoRet = nil;
    if (!LCUCThemeParseTimingMap(timings[@"minDisplay"], &minDisp, outError)) return nil;
    if (!LCUCThemeParseTimingMap(timings[@"autoReturn"], &autoRet, outError)) return nil;
    if (!LCUCThemeParseTimingMap(miniTimings[@"minDisplay"], &miniMinDisp, outError)) return nil;
    if (!LCUCThemeParseTimingMap(miniTimings[@"autoReturn"], &miniAutoRet, outError)) return nil;

    double yawnMs = 5000, collapseMs = 5000, wakeMs = 5000, dndMs = 5000;
    double idleTimeoutMs = 20000, sleepTimeoutMs = 60000, deepTimeoutMs = 600000;
    #define LCUC_READ_OPT_MS(dict, key, dst) do { \
        if (dict[key] && dict[key] != NSNull.null) { \
            if (!LCUCThemeParseFiniteNumber(dict[key], &(dst)) || (dst) < 0.0) { \
                if (outError) *outError = [NSString stringWithFormat:@"timings.%@%@", key, LCUC_L(@" 为负或无效")]; \
                return nil; \
            } \
        } \
    } while(0)
    LCUC_READ_OPT_MS(timings, @"yawnDuration", yawnMs);
    LCUC_READ_OPT_MS(timings, @"collapseDuration", collapseMs);
    LCUC_READ_OPT_MS(timings, @"wakeDuration", wakeMs);
    LCUC_READ_OPT_MS(timings, @"dndSleepTransitionDuration", dndMs);
    LCUC_READ_OPT_MS(timings, @"mouseIdleTimeout", idleTimeoutMs);
    LCUC_READ_OPT_MS(timings, @"mouseSleepTimeout", sleepTimeoutMs);
    LCUC_READ_OPT_MS(timings, @"deepSleepTimeout", deepTimeoutMs);
    #undef LCUC_READ_OPT_MS

    NSString *dndFile = nil;
    if (timings[@"dndSleepTransitionSvg"] && timings[@"dndSleepTransitionSvg"] != NSNull.null) {
        if (!LCUCThemeIsSafeAssetFileName(timings[@"dndSleepTransitionSvg"], ext)) {
            if (outError) *outError = LCUC_L(@"dndSleepTransitionSvg 文件名非法");
            return nil;
        }
        dndFile = timings[@"dndSleepTransitionSvg"];
    }

    LCUCThemePeekSpec peek = {0}, sleepPeek = {0};
    if (!LCUCThemeParsePeekSpec(miniDict[@"peek"], &peek, outError)) return nil;
    if (!LCUCThemeParsePeekSpec(miniDict[@"sleepPeek"], &sleepPeek, outError)) return nil;

    LCUCThemeSnapshot *snap = [LCUCThemeSnapshot new];
    snap->_themeId = [themeId copy];
    snap->_version = [ver copy];
    snap->_displayName = [dispName copy];
    snap->_author = [author copy];
    snap->_license = [license copy] ?: @"";
    NSString *defaultFile = [statesMap[@"idle"] firstObject] ?: [miniStatesMap[@"mini-idle"] firstObject];
    snap->_expectedExtension = [LCUCThemeExpectedExtension(defaultFile) copy];
    snap->_viewBox = rootVB;
    snap->_miniViewBox = miniVB;
    snap->_miniSupported = miniSupported;
    snap->_miniOffsetRatio = miniOff;
    snap->_layout = lay;
    snap->_fileScales = [fileScales copy];
    snap->_states = statesMap;
    snap->_miniStates = miniStatesMap;
    snap->_reactionFiles = reactionFiles;
    snap->_reactionDurationsMs = [durations copy];
    snap->_dragReactionFile = [reactionFiles[@"drag"] firstObject];
    snap->_activityStates = [activities copy];
    snap->_miniActivityStates = [miniActivities copy];
    snap->_dndSleepTransitionFile = [dndFile copy];
    snap->_sleepSequenceMode = [sleepMode copy];
    snap->_idleAnimations = [idleAnims copy];
    snap->_fileViewBoxes = [fvb copy];
    snap->_hitBoxes = [hb copy];
    snap->_fileHitBoxes = [fhb copy];
    snap->_sleepingHitboxFiles = [sleepHBSet copy];
    snap->_wideHitboxFiles = [wideHBSet copy];
    snap->_mirroredFiles = [mirrors copy];
    snap->_minDisplayMs = minDisp;
    snap->_autoReturnMs = autoRet;
    snap->_miniMinDisplayMs = miniMinDisp;
    snap->_miniAutoReturnMs = miniAutoRet;
    snap->_yawnDurationMs = yawnMs;
    snap->_collapseDurationMs = collapseMs;
    snap->_wakeDurationMs = wakeMs;
    snap->_dndSleepTransitionDurationMs = dndMs;
    snap->_mouseIdleTimeoutMs = idleTimeoutMs;
    snap->_mouseSleepTimeoutMs = sleepTimeoutMs;
    snap->_deepSleepTimeoutMs = deepTimeoutMs;
    snap->_peekSpec = peek;
    snap->_sleepPeekSpec = sleepPeek;
    return snap;
}

- (NSString *)primaryFileForState:(NSString *)state mini:(BOOL)mini {
    if (!state.length) return nil;
    NSArray<NSString *> *arr = mini ? self.miniStates[state] : self.states[state];
    return arr.firstObject;
}

- (NSArray<NSString *> *)allReferencedFiles {
    NSMutableOrderedSet<NSString *> *set = [NSMutableOrderedSet orderedSet];
    for (NSArray<NSString *> *arr in self.states.allValues) [set addObjectsFromArray:arr];
    for (NSArray<NSString *> *arr in self.miniStates.allValues) [set addObjectsFromArray:arr];
    for (NSArray *files in self.reactionFiles.allValues) [set addObjectsFromArray:files];
    if (self.dndSleepTransitionFile.length) [set addObject:self.dndSleepTransitionFile];
    for (NSDictionary *ia in self.idleAnimations) if (ia[@"file"]) [set addObject:ia[@"file"]];
    for (NSString *orig in [set.array copy]) {
        NSString *m = self.mirroredFiles[orig];
        if (m.length) [set addObject:m];
    }
    return set.array;
}

// 首批核心资源：idle、mini-enter、mini-idle、mini-peek（文档 2.5 第 4 条）
- (NSArray<NSString *> *)coreBootstrapFiles {
    NSMutableOrderedSet<NSString *> *set = [NSMutableOrderedSet orderedSet];
    NSString *idle = [self primaryFileForState:@"idle" mini:NO];
    NSString *mEnter = [self primaryFileForState:@"mini-enter" mini:YES];
    NSString *mIdle = [self primaryFileForState:@"mini-idle" mini:YES];
    NSString *mPeek = [self primaryFileForState:@"mini-peek" mini:YES];
    if (idle) [set addObject:idle];
    if (mEnter) [set addObject:mEnter];
    if (mIdle) [set addObject:mIdle];
    if (mPeek) [set addObject:mPeek];
    return set.array;
}

- (NSArray<NSString *> *)prefetchFilesForLeftSide:(BOOL)onLeft {
    NSArray *core = self.coreBootstrapFiles;
    if (!onLeft) return core;
    NSMutableOrderedSet *files = [NSMutableOrderedSet orderedSetWithArray:core];
    for (NSString *file in core) {
        if (self.mirroredFiles[file]) [files addObject:self.mirroredFiles[file]];
    }
    return files.array;
}

static inline BOOL LCUCUnboxRect(NSValue *val, CGRect *outR) {
    if (!val) return NO;
    CGRect r = CGRectZero;
    [val getValue:&r];
    if (r.size.width <= 0 || r.size.height <= 0) return NO;
    if (outR) *outR = r;
    return YES;
}

// 优先实际文件的 fileViewBoxes -> 原文件 fileViewBoxes -> 当前模式 viewBox
- (CGRect)resolvedViewBoxForOriginalFile:(NSString *)origFile
                              actualFile:(NSString *)actualFile
                                    mini:(BOOL)mini {
    CGRect r = CGRectZero;
    if (actualFile.length && LCUCUnboxRect(self.fileViewBoxes[actualFile], &r)) return r;
    if (origFile.length && LCUCUnboxRect(self.fileViewBoxes[origFile], &r)) return r;
    return mini ? self.miniViewBox : self.viewBox;
}

// 热区优先 fileHitBoxes[actual] -> fileHitBoxes[orig] -> hitBoxes.sleeping / wide / default -> viewBox
- (CGRect)resolvedHitBoxForOriginalFile:(NSString *)origFile
                             actualFile:(NSString *)actualFile
                             isSleeping:(BOOL)isSleeping {
    CGRect r = CGRectZero;
    if (actualFile.length && LCUCUnboxRect(self.fileHitBoxes[actualFile], &r)) return r;
    if (origFile.length && LCUCUnboxRect(self.fileHitBoxes[origFile], &r)) return r;
    if ((isSleeping || (actualFile && [self.sleepingHitboxFiles containsObject:actualFile]) ||
         (origFile && [self.sleepingHitboxFiles containsObject:origFile])) &&
        LCUCUnboxRect(self.hitBoxes[@"sleeping"], &r)) return r;
    if (((actualFile && [self.wideHitboxFiles containsObject:actualFile]) ||
         (origFile && [self.wideHitboxFiles containsObject:origFile])) &&
        LCUCUnboxRect(self.hitBoxes[@"wide"], &r)) return r;
    if (LCUCUnboxRect(self.hitBoxes[@"default"], &r)) return r;
    return self.miniViewBox;
}

@end
