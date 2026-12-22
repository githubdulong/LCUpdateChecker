#pragma once
#import "LCUCThemeRuntime.h"
#import "LCUCAnimGalleryVC.h"
#import "LCUCDesign.h"

// 下载主题（0.7.4 统一版）：Codex Pets / 鲸鱼娘 / 哈希仙人 / Clawd 官方 / Muse 五来源同一页、同一网格、
// 同一徽标、同一状态栏、同一预览页。旧版 Codex 是列表、另两个是画廊 push 页，排版三套。
@interface LCUCThemeDownloadVC : UIViewController <NSURLSessionDownloadDelegate,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UISearchBarDelegate>
@property (nonatomic, copy) void (^statusChanged)(NSString *, BOOL);
@property (atomic) BOOL cancelled;
@end

@implementation LCUCThemeDownloadVC {
    UISegmentedControl *_source;      // 0 Codex 1 鲸鱼娘 2 哈希仙人 3 Clawd 官方 4 Muse
    UISearchBar *_search;
    NSString *_query;                 // 当前来源生效的搜索词（Codex 为已提交词，其余为实时过滤词）
    NSString *_queries[5];            // 五来源各自记住搜索词，切分组不串
    NSInteger _lastSource;
    UICollectionView *_grid;
    UILabel *_statusLabel;
    UIProgressView *_progress;
    NSUInteger _dlGen; // 下载代次：取消后旧回调不得污染新下载
    UIActivityIndicatorView *_spinner;
    NSArray<NSDictionary *> *_codex;
    NSArray<NSDictionary *> *_clawd;
    NSArray<NSDictionary *> *_anim[3]; // 按 project 索引：0 鲸鱼娘 1 哈希仙人 2 Muse
    NSMutableDictionary<NSString *, UIImage *> *_previews;
    NSMutableArray<NSString *> *_previewOrder; // LRU 顺序，淘汰最旧不全清
    NSMutableSet<NSString *> *_previewLoading;
    NSMutableArray<NSDictionary *> *_previewQueue; // 超并发上限排队，完成一个补发一个
    NSSet<NSString *> *_downloadedKeys; // 已下载集合缓存，cell 不再逐个扫盘
    NSURLSessionDataTask *_catalog;
    NSURLSessionDownloadTask *_task;
    NSDictionary *_selected;
    NSString *_destination;
    NSString *_failure;
    NSInteger _percent;
    NSInteger _page, _totalPages;
    NSUInteger _catalogGeneration;
    NSUInteger _animGeneration[3]; // 动画清单拉取代次：刷新后旧回调不得覆盖新清单/提前停转圈
    BOOL _installing, _busy;
}

- (NSInteger)_src { return _source.selectedSegmentIndex; }
// 分段 -> 单选动画 project：1 鲸鱼娘=0、2 哈希仙人=1、4 Muse=2（3 是 Clawd 主题）
- (NSInteger)_animProjectForSource:(NSInteger)s { return s == 4 ? 2 : s - 1; }
- (NSArray<NSDictionary *> *)_rawItems {
    NSInteger s = [self _src];
    if (s == 0) return _codex ?: @[];
    if (s == 3) return _clawd ?: @[];
    return _anim[[self _animProjectForSource:s]] ?: @[];
}
// 五来源都有搜索：Codex 走服务端 q（已过滤，不再本地筛），其余来源本地实时过滤
// 名称/标题（中英）/id/meta，大小写与音调不敏感
- (NSArray<NSDictionary *> *)_items {
    NSArray<NSDictionary *> *raw = [self _rawItems];
    if ([self _src] == 0 || !_query.length) return raw;
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (NSDictionary *item in raw) {
        for (NSString *field in @[@"name", @"title", @"titleZh", @"titleEn", @"id", @"meta", @"license"]) {
            NSString *value = item[field];
            if ([value isKindOfClass:NSString.class] && value.length &&
                [value rangeOfString:_query
                             options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound) {
                [out addObject:item];
                break;
            }
        }
    }
    return out;
}
- (void)_updateSearchPlaceholder {
    NSArray<NSString *> *names = @[@"Codex Pets", LCUC_L(@"鲸鱼娘"), LCUC_L(@"哈希仙人"),
                                   LCUC_L(@"Clawd 官方"), @"Muse"];
    _search.placeholder = [NSString stringWithFormat:LCUC_L(@"搜索%@"), names[[self _src]]];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCUC_L(@"下载主题");
    self.view.backgroundColor = LCUCGroupedBackground();
    _previews = [NSMutableDictionary dictionary];
    _previewOrder = [NSMutableArray array];
    _previewQueue = [NSMutableArray array];
    _previewLoading = [NSMutableSet set];

    _source = [[UISegmentedControl alloc] initWithItems:@[@"Codex Pets", LCUC_L(@"鲸鱼娘"), LCUC_L(@"哈希仙人"), LCUC_L(@"Clawd 官方"), @"Muse"]];
    _source.apportionsSegmentWidthsByContent = NO; // 五等宽，窄屏也不溢出
    _source.selectedSegmentIndex = 0;
    // 五段时最宽的 Codex Pets 在窄屏每段约 68pt，字号降到 11.5 防截断（其余分段控件不受影响）
    [_source setTitleTextAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:11.5]}
                           forState:UIControlStateNormal];
    [_source setTitleTextAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium]}
                           forState:UIControlStateSelected];
    [_source addTarget:self action:@selector(_sourceChanged) forControlEvents:UIControlEventValueChanged];
    _search = [UISearchBar new];
    _search.searchBarStyle = UISearchBarStyleMinimal;
    _search.delegate = self;
    _search.searchTextField.enablesReturnKeyAutomatically = NO;
    _query = @"";
    _lastSource = 0;
    [self _updateSearchPlaceholder];
    _source.translatesAutoresizingMaskIntoConstraints = NO;
    _search.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_source];
    [self.view addSubview:_search];

    _grid = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:LCUCGridLayout()];
    _grid.backgroundColor = LCUCGroupedBackground();
    _grid.dataSource = self; _grid.delegate = self;
    _grid.alwaysBounceVertical = YES;
    [_grid registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"pet"];
    _grid.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_grid];

    _statusLabel = LCUCStatusBar();
    [self.view addSubview:_statusLabel];
    _progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _progress.translatesAutoresizingMaskIntoConstraints = NO;
    _progress.hidden = YES;
    _progress.layer.cornerRadius = 1.5; _progress.clipsToBounds = YES;
    _progress.trackTintColor = [UIColor.separatorColor colorWithAlphaComponent:0.5];
    [self.view addSubview:_progress];
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.translatesAutoresizingMaskIntoConstraints = NO;
    _spinner.hidesWhenStopped = YES;
    [self.view addSubview:_spinner];

    [NSLayoutConstraint activateConstraints:@[
        [_source.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:16],
        [_source.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-16],
        [_source.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
        [_source.heightAnchor constraintEqualToConstant:40], // 五按钮等宽，窄屏也不越出安全区域
        [_search.leadingAnchor constraintEqualToAnchor:_source.leadingAnchor],
        [_search.trailingAnchor constraintEqualToAnchor:_source.trailingAnchor],
        [_search.topAnchor constraintEqualToAnchor:_source.bottomAnchor constant:8],
        [_grid.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_grid.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_grid.topAnchor constraintEqualToAnchor:_search.bottomAnchor constant:4],
        [_grid.bottomAnchor constraintEqualToAnchor:_statusLabel.topAnchor],
        [_statusLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_statusLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        // 进度线放正在下载文字下面，短而精致：居中 120pt、3pt 高，不再整宽压卡片
        [_statusLabel.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [_statusLabel.heightAnchor constraintEqualToConstant:18],
        [_progress.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_progress.widthAnchor constraintEqualToConstant:120],
        [_progress.topAnchor constraintEqualToAnchor:_statusLabel.bottomAnchor constant:5],
        [_progress.heightAnchor constraintEqualToConstant:3],
        [_spinner.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_spinner.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];
    [self _updateNavButton];
    [self _refreshDownloadedKeys];
    [self _loadCurrent];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self _refreshDownloadedKeys];
    [_grid reloadData];
    [self _refreshStatus];
}

- (void)_updateNavButton {
    _search.userInteractionEnabled = !_task && !_busy;
    // 五来源右上角统一二合一「刷新 | 清理」，点哪头哪头生效；下载中变取消。
    // 扁平一层：透明底双文字按钮，无自带胶囊/边框，只靠导航栏外层玻璃，
    // 避免分段控件与导航栏叠出两层。
    if (_task || _busy) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
            initWithTitle:LCUC_L(@"取消") style:UIBarButtonItemStylePlain target:self action:@selector(_cancel)];
        return;
    }
    UIView *bar = [[UIView alloc] init];
    bar.backgroundColor = UIColor.clearColor;
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    CGFloat x = 0;
    NSArray<NSString *> *titles = @[LCUC_L(@"刷新"), LCUC_L(@"清理")];
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:titles[i] forState:UIControlStateNormal];
        [button setTitleColor:UIColor.labelColor forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15];
        button.backgroundColor = UIColor.clearColor;
        button.tag = (NSInteger)i;
        button.accessibilityLabel = titles[i];
        [button addTarget:self action:@selector(_navButtonTapped:)
         forControlEvents:UIControlEventTouchUpInside];
        [button sizeToFit];
        CGFloat width = ceil(button.bounds.size.width) + 16;
        button.frame = CGRectMake(x, 0, width, 32);
        x += width;
        [bar addSubview:button];
        [buttons addObject:button];
        if (i == 0) {
            UIView *divider = [[UIView alloc] initWithFrame:CGRectMake(x - 0.25, 7, 0.5, 18)];
            divider.backgroundColor = UIColor.separatorColor;
            divider.userInteractionEnabled = NO;
            [bar addSubview:divider];
        }
    }
    bar.frame = CGRectMake(0, 0, x, 32);
    bar.accessibilityLabel = [NSString stringWithFormat:@"%@ / %@",
        LCUC_L(@"刷新"), LCUC_L(@"清理")];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithCustomView:bar];
}
- (void)_navButtonTapped:(UIButton *)button {
    if (button.tag == 0) [self _refreshCatalog];
    else if (button.tag == 1) [self _clearCurrentSource];
}

- (void)_sourceChanged {
    [_search resignFirstResponder];
    NSInteger s = [self _src];
    _queries[_lastSource] = _query; // 各来源记住自己的搜索词
    _lastSource = s;
    _query = _queries[s] ?: @"";
    _search.text = _query;
    [self _updateSearchPlaceholder];
    if (_catalog) { // 目录任务属于旧来源，切换即取消防串话/占位挡新来源加载
        [_catalog cancel];
        _catalog = nil;
        _catalogGeneration++;
    }
    [_spinner stopAnimating];
    _failure = nil;
    [self _updateNavButton];
    [_grid setContentOffset:CGPointMake(0, -_grid.adjustedContentInset.top) animated:NO];
    [_grid reloadData];
    [self _loadCurrent];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    if ([self _src] == 0) [self _refreshCatalog]; // Codex 服务端搜索，其余已实时过滤
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)text {
    if ([self _src] == 0) {
        if (!text.length && _query.length) [self _refreshCatalog];
        return;
    }
    _query = [text stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    _queries[[self _src]] = _query;
    [_grid reloadData];
    [self _refreshStatus];
}

    // 已下载口径统一：Codex/Clawd 主题（指定文件夹+默认 pets）+ 鲸鱼/哈希/Muse 单选动画，一次扫描全页共用
- (void)_refreshDownloadedKeys {
    NSMutableSet *keys = [NSMutableSet set];
    LCUCThemeCacheStore *store = LCUCSharedThemeStore();
    for (NSString *dir in @[LCUCThemeDirectory() ?: LCUCDefaultPetsRelative(), LCUCDefaultPetsRelative(), @"pets"]) {
        NSString *path = [store directoryPath:dir];
        if (!path.length) continue;
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil]) {
            // 残缺不算已下载：pet.json 存在且 spritesheet 大小合理（与 entryForFolder 轻校验一致，
            // 旧版只查 pet.json，残缺包标已下载且点选不重下、无法自愈）
            // entryForFolder 轻校验（含 RIFF 截断检查）：残缺副本不算已下载，可点下载自愈
            NSDictionary *entry = [store entryForFolder:[dir stringByAppendingPathComponent:name]];
            if (entry) {
                NSString *prefix = [entry[@"codex"] boolValue] ? @"codex:" : @"clawd:";
                [keys addObject:[prefix stringByAppendingString:name]];
            }
        }
    }
    for (NSDictionary *it in AnimDownloadedItems())
        [keys addObject:[NSString stringWithFormat:@"%@:%@",
            AnimProjectKey([it[@"project"] integerValue]), it[@"id"]]];
    _downloadedKeys = keys;
}
- (BOOL)_isDownloaded:(NSDictionary *)item {
    NSInteger s = [self _src];
    NSString *key;
    if (s == 0) key = [@"codex:" stringByAppendingString:item[@"id"] ?: @""];
    else if (s == 3) key = [@"clawd:" stringByAppendingString:item[@"id"] ?: @""];
    else key = [NSString stringWithFormat:@"%@:%@", AnimProjectKey([self _animProjectForSource:s]), item[@"id"]];
    return [_downloadedKeys containsObject:key];
}
- (BOOL)_isUsing:(NSDictionary *)item {
    // 共享表优先：guest 进程本进程 UD 可能是旧值，使用中对勾会不显示
    NSInteger s = [self _src];
    id styleV = LCUCSharedOrUDValue(@"LCUC.floatStyle");
    NSInteger style = [styleV isKindOfClass:NSNumber.class] ? [styleV integerValue] : 9;
    if (s == 0 || s == 3) return style == 8 &&
        [LCUCSelectedPermittedThemeId() isEqual:item[@"id"]];
    id selV = LCUCSharedOrUDValue(@"LCUC.animSelected");
    NSString *sel = [selV isKindOfClass:NSString.class] ? selV : nil;
    return style == 6 &&
        [sel isEqual:[NSString stringWithFormat:@"%@:%@", AnimProjectKey([self _animProjectForSource:s]), item[@"id"]]];
}

- (void)_refreshStatus {
    NSArray *items = [self _items];
    NSInteger s = [self _src];
    if (_busy || _task) return; // 下载进度文案优先
    if (!items.count) {
        BOOL loaded = s == 0 ? _codex != nil : (s == 3 ? _clawd != nil : [self _rawItems].count > 0);
        _statusLabel.text = _failure ?: (loaded && !_catalog ?
            LCUC_L(@"没有匹配的宠物") : LCUC_L(@"正在拉取清单…"));
        return;
    }
    NSUInteger downloaded = 0;
    for (NSDictionary *it in items) if ([self _isDownloaded:it]) downloaded++;
    NSString *credit = s == 0 ? @"codex-pets.net" : (s == 1 ? LCUC_L(@"© ZipZipPipe、上善无形、鹿鹿") :
        (s == 2 ? LCUC_L(@"© 鹿鹿") : (s == 4 ? LCUC_L(@"© Mutu / githubdulong · 由 MuTu 利用 Muse app 制作")
                                              : LCUC_L(@"Clawd 官方目录"))));
    _statusLabel.text = [NSString stringWithFormat:LCUC_L(@"共 %lu 个 · 已下载 %lu 个 · %@"),
        (unsigned long)items.count, (unsigned long)downloaded, credit];
}
- (void)_setStatus:(NSString *)status {
    _statusLabel.text = status; // 进度不回调形象页整表刷新，只在下载/启用完成时回调
}

- (void)_loadCurrent {
    NSInteger s = [self _src];
    if (s == 0 || s == 3) {
        if ((s == 0 && !_codex) || (s == 3 && !_clawd)) [self _loadCatalog];
        else { [_grid reloadData]; [self _refreshStatus]; }
        return;
    }
    NSInteger p = [self _animProjectForSource:s];
    if (_anim[p].count) { [_grid reloadData]; [self _refreshStatus]; return; }
    _failure = nil;
    [self _refreshStatus];
    [_spinner startAnimating];
    NSUInteger generation = ++_animGeneration[p];
    __weak typeof(self) weakSelf = self;
    AnimFetchCatalog(p, ^(NSArray<NSDictionary *> *items) {
        __strong typeof(weakSelf) self = weakSelf; if (!self) return;
        if (generation != self->_animGeneration[p]) return; // 已被更新一轮刷新取代
        if (items.count) self->_anim[p] = items;
        if ([self _src] != s) return;
        [self->_spinner stopAnimating];
        if (!items.count) self->_failure = LCUC_L(@"清单拉取失败，检查网络后点刷新重试");
        [self->_grid reloadData];
        [self _refreshStatus];
    });
}

// ---------- Codex 目录（分页） ----------
- (void)_loadCatalog {
    if (_catalog || _task) return;
    if ([self _src] == 3) { [self _loadClawdCatalog]; return; }
    _failure = nil;
    NSInteger page = _page + 1;
    NSUInteger generation = ++_catalogGeneration;
    NSURLComponents *parts = [NSURLComponents componentsWithString:[kLCUCCodexPetsURL stringByAppendingString:@"/api/pets"]];
    parts.queryItems = @[[NSURLQueryItem queryItemWithName:@"page" value:[@(page) stringValue]],
        [NSURLQueryItem queryItemWithName:@"pageSize" value:@"24"], [NSURLQueryItem queryItemWithName:@"sort" value:@"new"],
        [NSURLQueryItem queryItemWithName:@"q" value:_query]];
    if (!parts.URL) { _failure = LCUC_L(@"目录地址无效"); [self _refreshStatus]; return; }
    __weak typeof(self) weakSelf = self;
    _catalog = [NSURLSession.sharedSession dataTaskWithURL:parts.URL
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        BOOL ok = [response isKindOfClass:NSHTTPURLResponse.class] && [(NSHTTPURLResponse *)response statusCode] == 200;
        NSDictionary *parsed = ok ? LCUCParseCodexPage(data) : nil;
        NSArray *themes = parsed[@"entries"];
        if ([parsed[@"page"] integerValue] != page) themes = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_catalogGeneration) return;
            self->_catalog = nil;
            [self->_spinner stopAnimating];
            if (themes) {
                NSMutableArray *merged = [self->_codex mutableCopy] ?: [NSMutableArray array];
                NSSet *have = [NSSet setWithArray:[merged valueForKey:@"id"]];
                for (NSDictionary *e in themes) if (![have containsObject:e[@"id"]]) [merged addObject:e];
                self->_codex = merged;
                self->_page = page;
                self->_totalPages = [parsed[@"totalPages"] integerValue];
            } else self->_failure = error.localizedDescription ?: LCUC_L(@"目录不可用，点刷新重试");
            if ([self _src] == 0) { [self->_grid reloadData]; [self _refreshStatus]; }
        });
    }];
    [_spinner startAnimating];
    [self _refreshStatus];
    [_catalog resume];
}
- (void)_loadClawdCatalog {
    if (_catalog || _task) return;
    _failure = nil;
    NSUInteger generation = ++_catalogGeneration;
    NSURL *url = [NSURL URLWithString:kLCUCThemeCatalogURL];
    if (!url) { _failure = LCUC_L(@"目录地址无效"); [self _refreshStatus]; return; }
    __weak typeof(self) weakSelf = self;
    _catalog = [NSURLSession.sharedSession dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        BOOL ok = [response isKindOfClass:NSHTTPURLResponse.class] && [(NSHTTPURLResponse *)response statusCode] == 200;
        NSArray *themes = ok ? LCUCParseThemeCatalog(data) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_catalogGeneration) return;
            self->_catalog = nil;
            [self->_spinner stopAnimating];
            if (themes) self->_clawd = themes;
            else self->_failure = error.localizedDescription ?: LCUC_L(@"目录不可用，点刷新重试");
            if ([self _src] == 3) { [self->_grid reloadData]; [self _refreshStatus]; }
        });
    }];
    [_spinner startAnimating];
    [self _refreshStatus];
    [_catalog resume];
}
- (void)_refreshCatalog {
    if (_task || _busy) return;
    NSInteger s = [self _src];
    if (s != 0 && s != 3) {
        // 动画来源（鲸鱼娘/哈希仙人/Muse）：清本来源清单与预览缓存，重新拉取
        // （Muse catalog / 鲸鱼 clips 走网络且绕本地缓存，哈希为内置清单重载），
        // 已下载徽标同步重扫；旧清单先清掉，拉取失败显示失败提示不留过期数据冒充新清单
        NSInteger p = [self _animProjectForSource:s];
        _anim[p] = nil;
        _failure = nil;
        NSString *prefix = [NSString stringWithFormat:@"%ld:", (long)s];
        for (NSString *key in [_previews.allKeys copy])
            if ([key hasPrefix:prefix]) { [_previews removeObjectForKey:key]; [_previewOrder removeObject:key]; }
        [_previewQueue removeAllObjects]; [_previewLoading removeAllObjects];
        [self _refreshDownloadedKeys];
        [_grid setContentOffset:CGPointMake(0, -_grid.adjustedContentInset.top) animated:NO];
        [_grid reloadData]; // 先清旧 item count，否则滚动 cell/didSelect 越界崩
        [self _loadCurrent];
        return;
    }
    [_catalog cancel];
    _catalog = nil;
    _catalogGeneration++;
    _query = [_search.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    _queries[s] = _query;
    _search.text = _query;
    [_previews removeAllObjects]; [_previewOrder removeAllObjects];
    [_previewQueue removeAllObjects]; [_previewLoading removeAllObjects];
    if ([self _src] == 0) _codex = nil;
    else _clawd = nil;
    _page = _totalPages = 0;
    [_grid setContentOffset:CGPointMake(0, -_grid.adjustedContentInset.top) animated:NO];
    [_grid reloadData]; // 先清旧 item count，否则滚动 cell/didSelect 越界崩
    [self _loadCatalog];
}

// ---------- 网格 ----------
- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)s {
    return [self _items].count;
}
- (CGSize)collectionView:(UICollectionView *)cv layout:(UICollectionViewLayout *)l
    sizeForItemAtIndexPath:(NSIndexPath *)ip {
    return LCUCGridItemSize(cv.bounds.size.width);
}
- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip {
    UICollectionViewCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"pet" forIndexPath:ip];
    NSArray *items = [self _items];
    if (ip.row < 0 || ip.row >= (NSInteger)items.count) return cell; // 数据源已刷新时防越界
    NSDictionary *item = items[ip.row];
    NSInteger s = [self _src];
    NSString *key = [NSString stringWithFormat:@"%ld:%@", (long)s, item[@"id"]];
    objc_setAssociatedObject(cell, @"lcucKey", key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIImageView *iv; UILabel *name, *meta; UIButton *badge;
    LCUCGridCellViews(cell, &iv, &name, &badge, &meta);
    name.text = (s == 0 || s == 3) ? item[@"name"] : item[@"title"];
    if (s == 0 || s == 3) {
        long long bytes = [item[@"bytes"] longLongValue];
        NSString *size = bytes > 0 ? [NSByteCountFormatter stringFromByteCount:bytes
            countStyle:NSByteCountFormatterCountStyleFile] : nil;
        meta.text = size ? ([item[@"license"] length] ? [NSString stringWithFormat:@"%@ · %@", size, item[@"license"]] : size)
                         : (item[@"license"] ?: @"");
    } else {
        meta.text = item[@"meta"];
    }
    LCUCApplyBadge(badge, [self _isUsing:item] ? LCUCBadgeUsing
        : ([self _isDownloaded:item] ? LCUCBadgeDownloaded : LCUCBadgeDownload));
    // 点「下载」徽标直接下载/启用不进预览；点卡片其余区域才预览
    objc_setAssociatedObject(badge, @"lcucItem", item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(badge, @"lcucSource", @(s), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [badge removeTarget:nil action:NULL forControlEvents:UIControlEventTouchUpInside];
    [badge addTarget:self action:@selector(_badgeTapped:) forControlEvents:UIControlEventTouchUpInside];
    iv.image = _previews[key];
    if (!iv.image) {
        iv.image = [UIImage systemImageNamed:@"pawprint.fill"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightLight]];
        iv.tintColor = UIColor.tertiaryLabelColor;
        [self _loadPreview:item key:key cell:cell];
    } else iv.tintColor = nil;
    // Codex 滚到底自动加载下一页
    if (s == 0 && ip.row == (NSInteger)[self _items].count - 6 && _page < _totalPages && !_failure) [self _loadCatalog]; // 失败后不自动重试循环，点刷新再试
    return cell;
}
- (void)_pumpPreviewQueue {
    while (_previewLoading.count < 12 && _previewQueue.count) {
        NSDictionary *next = _previewQueue.firstObject;
        [_previewQueue removeObjectAtIndex:0];
        if (_previews[next[@"key"]] || [_previewLoading containsObject:next[@"key"]]) continue;
        NSInteger saved = _source.selectedSegmentIndex;
        _source.selectedSegmentIndex = [next[@"src"] integerValue];
        [self _loadPreview:next[@"item"] key:next[@"key"] cell:nil];
        _source.selectedSegmentIndex = saved;
    }
}
- (void)_loadPreview:(NSDictionary *)item key:(NSString *)key cell:(UICollectionViewCell *)cell {
    NSString *raw = ([self _src] == 0 || [self _src] == 3) ? item[@"preview"] : item[@"poster"];
    NSURL *previewURL = [raw length] ? [NSURL URLWithString:raw] : nil;
    if (!previewURL || [_previewLoading containsObject:key] || _previews[key]) return;
    if (_previewLoading.count >= 12) { // 超限排队不丢弃，完成一个补发一个（旧版直接 return 永不加载）
        for (NSDictionary *q in _previewQueue) if ([q[@"key"] isEqual:key]) return;
        [_previewQueue addObject:@{@"item":item, @"key":key, @"src":@([self _src])}];
        return;
    }
    [_previewLoading addObject:key];
    __weak typeof(self) weakSelf = self;
    [[NSURLSession.sharedSession dataTaskWithURL:previewURL
        completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        UIImage *img = (!e && data.length && data.length <= 2*1024*1024)
            ? AnimDownscaledImage(data, 384) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf; if (!self) return;
            [self->_previewLoading removeObject:key];
            [self _pumpPreviewQueue];
            if (!img) return;
            [self->_previewOrder removeObject:key];
            [self->_previewOrder addObject:key];
            while (self->_previewOrder.count > 36) { // LRU 淘汰最旧，绝不全清闪白
                NSString *oldest = self->_previewOrder.firstObject;
                [self->_previewOrder removeObjectAtIndex:0];
                [self->_previews removeObjectForKey:oldest];
            }
            self->_previews[key] = img;
            for (UICollectionViewCell *vis in self->_grid.visibleCells)
                if ([objc_getAssociatedObject(vis, @"lcucKey") isEqual:key]) {
                    UIImageView *iv; LCUCGridCellViews(vis, &iv, nil, nil, nil);
                    iv.image = img; iv.tintColor = nil;
                }
        });
    }] resume];
}
- (void)_badgeTapped:(UIButton *)badge {
    if (_busy || _task) return;
    NSDictionary *item = objc_getAssociatedObject(badge, @"lcucItem");
    NSInteger s = [objc_getAssociatedObject(badge, @"lcucSource") integerValue];
    if (![item isKindOfClass:NSDictionary.class] || ![item[@"id"] length]) return;
    // 已下载/使用中判断按徽标所属来源算，不受当前分段影响
    NSInteger saved = _source.selectedSegmentIndex;
    _source.selectedSegmentIndex = s;
    BOOL downloaded = [self _isDownloaded:item];
    BOOL using = [self _isUsing:item];
    _source.selectedSegmentIndex = saved;
    if (using) return;
    if (downloaded) [self _enableItem:item source:s];
    else if (s == 0 || s == 3) [self _downloadTheme:item source:s];
    else [self _downloadAnim:item source:s];
}
- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip {
    if (_busy || _task) return;
    NSArray *items = [self _items];
    if (ip.row < 0 || ip.row >= (NSInteger)items.count) return;
    [self _showPreview:items[ip.row]];
}

// ---------- 统一预览页：点开先看清，按钮下载/启用直接生效 ----------
- (void)_showPreview:(NSDictionary *)item {
    NSInteger s = [self _src];
    NSString *key = [NSString stringWithFormat:@"%ld:%@", (long)s, item[@"id"]];
    BOOL downloaded = [self _isDownloaded:item];
    BOOL using = [self _isUsing:item];
    UIViewController *page = [UIViewController new];
    page.title = (s == 0 || s == 3) ? item[@"name"] : item[@"title"];
    page.view.backgroundColor = LCUCGroupedBackground();
    UIView *card = [UIView new];
    card.backgroundColor = LCUCCardBackground();
    card.layer.cornerRadius = 16;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [page.view addSubview:card];
    UIImageView *image = [UIImageView new];
    image.contentMode = UIViewContentModeScaleAspectFit;
    image.translatesAutoresizingMaskIntoConstraints = NO;
    image.image = _previews[key] ?: [UIImage systemImageNamed:@"pawprint.fill"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightLight]];
    NSString *raw = (s == 0 || s == 3) ? item[@"preview"] : item[@"poster"];
    NSURL *rawURL = [raw length] ? [NSURL URLWithString:raw] : nil;
    if (rawURL) {
        [[NSURLSession.sharedSession dataTaskWithURL:rawURL
            completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
                UIImage *img = (!e && data.length && data.length <= 4*1024*1024) ? AnimDownscaledImage(data, 720) : nil;
                if (img) dispatch_async(dispatch_get_main_queue(), ^{ image.image = img; });
            }] resume];
    }
    // APNG 来源（哈希/Muse）预览也动：已下载读本地文件，未下载拉直链，逐帧解码播放；
    // 失败保留 poster 静态图。鲸鱼娘 mp4 / 主题来源维持 poster。
    if (s == 2 || s == 4) {
        NSInteger p = [self _animProjectForSource:s];
        NSString *localPath = nil;
        for (NSDictionary *it in AnimDownloadedItems())
            if ([it[@"project"] integerValue] == p && [it[@"id"] isEqual:item[@"id"]]) localPath = it[@"path"];
        NSString *animURL = item[@"url"];
        void (^showAnim)(NSData *) = ^(NSData *data) {
            if (!data.length || data.length > 24*1024*1024) return;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                UIImage *anim = AnimAnimatedImageFromData(data, 360);
                if (anim) dispatch_async(dispatch_get_main_queue(), ^{ image.image = anim; });
            });
        };
        if (localPath) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                showAnim([NSData dataWithContentsOfFile:localPath]);
            });
        } else if ([animURL length]) {
            NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:animURL]];
            rq.timeoutInterval = 30;
            [[NSURLSession.sharedSession dataTaskWithRequest:rq
                completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
                    NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class]
                        ? ((NSHTTPURLResponse *)resp).statusCode : 0;
                    if (!err && code == 200) showAnim(data);
                }] resume];
        }
    }
    UILabel *name = [UILabel new];
    name.text = page.title;
    name.font = LCUCFontPreviewName();
    name.textAlignment = NSTextAlignmentCenter;
    name.numberOfLines = 2;
    UILabel *info = [UILabel new];
    info.font = LCUCFontRowDetail();
    info.textColor = LCUCColorRowDetail();
    info.textAlignment = NSTextAlignmentCenter;
    info.numberOfLines = 2;
    NSString *sourceName = @[@"Codex Pets", LCUC_L(@"鲸鱼娘动画"), LCUC_L(@"哈希仙人动画"), LCUC_L(@"Clawd 官方"), LCUC_L(@"Muse动画")][s];
    info.text = [NSString stringWithFormat:@"%@ · %@", sourceName,
        using ? LCUC_L(@"使用中") : (downloaded ? LCUC_L(@"已下载") : LCUC_L(@"未下载"))];
    if (s == 4) info.text = [info.text stringByAppendingFormat:@"\n%@",
        LCUC_L(@"Mutu / githubdulong · 由 MuTu 利用 Muse app 制作")];
    UIButton *action = [UIButton buttonWithType:UIButtonTypeSystem];
    [action setTitle:using ? LCUC_L(@"使用中") : (downloaded ? LCUC_L(@"启用") : LCUC_L(@"下载")) forState:UIControlStateNormal];
    action.titleLabel.font = LCUCFontButton();
    action.backgroundColor = using ? UIColor.systemGrayColor
        : (downloaded ? UIColor.systemGreenColor : UIColor.systemBlueColor);
    [action setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    action.layer.cornerRadius = 14;
    action.enabled = !using;
    action.translatesAutoresizingMaskIntoConstraints = NO;
    __weak typeof(self) weakSelf = self;
    [action addAction:[UIAction actionWithHandler:^(__kindof UIAction *a) {
        [weakSelf.navigationController popViewControllerAnimated:YES];
        if (downloaded) [weakSelf _enableItem:item source:s];
        else if (s == 0 || s == 3) [weakSelf _downloadTheme:item source:s];
        else [weakSelf _downloadAnim:item source:s];
    }] forControlEvents:UIControlEventTouchUpInside];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[image, name, info]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];
    [page.view addSubview:action];
    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:page.view.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:page.view.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:page.view.safeAreaLayoutGuide.topAnchor constant:20],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-24],
        [image.widthAnchor constraintEqualToConstant:180],
        [image.heightAnchor constraintEqualToConstant:180],
        [action.leadingAnchor constraintEqualToAnchor:page.view.leadingAnchor constant:20],
        [action.trailingAnchor constraintEqualToAnchor:page.view.trailingAnchor constant:-20],
        [action.topAnchor constraintEqualToAnchor:card.bottomAnchor constant:16],
        [action.heightAnchor constraintEqualToConstant:50],
    ]];
    [UIView animateWithDuration:1.2 delay:0
        options:UIViewAnimationOptionAutoreverse | UIViewAnimationOptionRepeat |
                UIViewAnimationOptionAllowUserInteraction
        animations:^{ image.transform = CGAffineTransformMakeTranslation(0, -8); } completion:nil];
    page.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever;
    [self.navigationController pushViewController:page animated:YES];
}

// ---------- 启用（已下载直接生效，不再跳页手动找） ----------
- (void)_enableItem:(NSDictionary *)item { [self _enableItem:item source:[self _src]]; }
- (void)_enableItem:(NSDictionary *)item source:(NSInteger)s {
    if (s == 0 || s == 3) {
        LCUCThemeCacheStore *store = LCUCSharedThemeStore();
        NSString *folder = nil;
        // 只认校验通过的副本：坏副本在前不遮后面根里的好副本
        for (NSString *dir in @[LCUCThemeDirectory() ?: LCUCDefaultPetsRelative(), LCUCDefaultPetsRelative(), @"pets"]) {
            NSDictionary *candidate = item[@"id"] ? [store entryForFolder:
                [dir stringByAppendingPathComponent:item[@"id"]]] : nil;
            if (candidate && [candidate[@"codex"] boolValue] == (s == 0)) {
                folder = dir; break;
            }
        }
        // 异根（默认 pets 而当前是指定文件夹，或反之）：先整目录复制到当前目录再启用。
        // 旧版直接写异根 folder，LCUCSelectedPermittedThemeId 判父目录不符返回 nil，
        // 贴边主题不接管、回退哆啦A梦——点选看似成功实际无效。
        NSString *curDir = LCUCThemeDirectory();
        if (folder && ![folder isEqual:curDir]) {
            NSString *srcPath = [[store directoryPath:folder] stringByAppendingPathComponent:item[@"id"]];
            NSString *dstRoot = [store directoryPath:curDir];
            if (!dstRoot && LCUCIsDefaultPetsDir(curDir)) {
                dstRoot = [store.documentsDirectory stringByAppendingPathComponent:curDir];
                [NSFileManager.defaultManager createDirectoryAtPath:dstRoot
                    withIntermediateDirectories:YES attributes:nil error:NULL];
            }
            NSString *dstPath = dstRoot ? [dstRoot stringByAppendingPathComponent:item[@"id"]] : nil;
            NSDictionary *dstEntry = dstPath ? [store entryForFolder:
                [curDir stringByAppendingPathComponent:item[@"id"]]] : nil;
            BOOL dstValid = dstEntry && [dstEntry[@"codex"] boolValue] == (s == 0);
            if (dstValid) folder = curDir; // 当前目录已有可用副本
            else if (srcPath && dstPath && ![NSFileManager.defaultManager fileExistsAtPath:dstPath]) {
                NSError *copyErr = nil;
                BOOL copied = [NSFileManager.defaultManager copyItemAtPath:srcPath toPath:dstPath error:&copyErr];
                NSDictionary *copiedEntry = copied ? [store entryForFolder:
                    [curDir stringByAppendingPathComponent:item[@"id"]]] : nil;
                if (copiedEntry && [copiedEntry[@"codex"] boolValue] == (s == 0)) folder = curDir;
                else { // 复制失败/校验不过不假成功：清半成品、保留原选择
                    if (copied) [NSFileManager.defaultManager removeItemAtPath:dstPath error:NULL];
                    [self _alert:LCUC_L(@"启用失败") message:LCUC_L(@"复制到当前下载文件夹失败，请检查文件夹可写后重试。")];
                    return;
                }
            } else if (dstPath && [NSFileManager.defaultManager fileExistsAtPath:dstPath]) {
                [self _alert:LCUC_L(@"启用失败") message:LCUC_L(@"当前文件夹已有同名残缺主题，请先移走该文件夹后重试。")];
                return;
            }
        }
        NSDictionary *validated = folder ? [store entryForFolder:
            [folder stringByAppendingPathComponent:item[@"id"]]] : nil;
        LCUCThemeSnapshot *snap = validated[@"snapshot"];
        if (!snap) { [self _alert:LCUC_L(@"主题不可用") message:LCUC_L(@"请检查清单和素材后重试。")]; return; }
        if (validated) store.localEntry = validated;
        [UD() setObject:validated ? [folder stringByAppendingPathComponent:item[@"id"]] : @""
                 forKey:kLCUCThemeFolder];
        [UD() removeObjectForKey:@"LCUC.theme.selectedFolder"];
        [UD() setObject:snap.themeId forKey:kLCUCSelectedThemeId];
        [UD() setObject:@"theme" forKey:kLCUCStyle8Mode];
        [UD() setInteger:8 forKey:@"LCUC.floatStyle"];
    } else {
        NSInteger p = [self _animProjectForSource:s];
        // 文件在默认目录时先复制到当前指定文件夹再启用，复制结果必须校验
        NSString *dst = AnimFilePath(p, item[@"id"]);
        BOOL haveFile = dst && [NSFileManager.defaultManager fileExistsAtPath:dst];
        for (NSDictionary *it in AnimDownloadedItems()) {
            if ([it[@"project"] integerValue] == p && [it[@"id"] isEqual:item[@"id"]] &&
                dst && ![dst isEqual:it[@"path"]] && !haveFile) {
                NSError *copyErr = nil;
                BOOL copied = [NSFileManager.defaultManager copyItemAtPath:it[@"path"] toPath:dst error:&copyErr];
                unsigned long long srcSize = [[NSFileManager.defaultManager attributesOfItemAtPath:it[@"path"] error:NULL][NSFileSize] unsignedLongLongValue];
                unsigned long long dstSize = [[NSFileManager.defaultManager attributesOfItemAtPath:dst error:NULL][NSFileSize] unsignedLongLongValue];
                if (!copied || dstSize != srcSize) {
                    if (copied) [NSFileManager.defaultManager removeItemAtPath:dst error:NULL];
                    [self _alert:LCUC_L(@"启用失败") message:LCUC_L(@"复制到当前下载文件夹失败，请检查文件夹可写后重试。")];
                    return;
                }
                haveFile = YES;
            }
        }
        if (!haveFile) { [self _alert:LCUC_L(@"主题不可用") message:LCUC_L(@"已下载文件不存在，请重新下载。")]; return; }
        AnimTouch(p, item[@"id"]);
        [UD() setObject:[NSString stringWithFormat:@"%@:%@", AnimProjectKey(p), item[@"id"]]
                 forKey:@"LCUC.animSelected"];
        [UD() setObject:item[@"title"] ?: @"" forKey:@"LCUC.animSelectedTitle"];
        [UD() setInteger:6 forKey:@"LCUC.floatStyle"];
        AnimInvalidateFrames();
    }
    [UD() synchronize];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
    if (self.statusChanged) self.statusChanged(LCUC_L(@"已启用"), YES);
    [self _refreshDownloadedKeys];
    [_grid reloadData];
    [self _refreshStatus];
}

// ---------- 鲸鱼/哈希/Muse 下载 ----------
- (void)_downloadAnim:(NSDictionary *)item source:(NSInteger)s {
    if (_busy || _task || ![item[@"id"] length]) return;
    NSInteger p = [self _animProjectForSource:s];
    if (p < 0 || p > 2) return;
    self.cancelled = NO;
    _busy = YES;
    NSUInteger gen = ++_dlGen;
    [self _updateNavButton];
    _progress.hidden = NO; _progress.progress = 0;
    [self _setStatus:[NSString stringWithFormat:LCUC_L(@"正在下载 %@ … 0%%"), item[@"title"]]];
    __weak typeof(self) weakSelf = self;
    DownloadAnim(p, item, ^(double frac, long long dn, long long tot) {
        __strong typeof(weakSelf) self = weakSelf; if (!self || !self->_busy || gen != self->_dlGen) return;
        self->_progress.hidden = NO;
        if (tot > 0) {
            self->_progress.progress = (float)frac;
            [self _setStatus:[NSString stringWithFormat:LCUC_L(@"正在下载 %@ … %.1f/%.1f MB（%d%%）"),
                item[@"title"], dn/1048576.0, tot/1048576.0, (int)(frac*100)]];
        } else [self _setStatus:[NSString stringWithFormat:LCUC_L(@"正在下载 %@ … %.1f MB"),
            item[@"title"], dn/1048576.0]];
    }, ^(BOOL ok, NSString *msg) {
        __strong typeof(weakSelf) self = weakSelf; if (!self || gen != self->_dlGen) return;
        self->_busy = NO;
        self->_progress.hidden = YES;
        [self _updateNavButton];
        [self _refreshDownloadedKeys];
        if (self.cancelled) { // 取消后完成回调不得启用/弹窗（旧版取消无效）
            [self->_grid reloadData]; [self _refreshStatus];
        } else if (ok) {
            [self _enableItem:item source:s];
            [self _alert:LCUC_L(@"桌面宠物已生效") message:item[@"title"]];
        } else {
            [self->_grid reloadData]; [self _refreshStatus];
            [self _alert:LCUC_L(@"下载失败") message:msg ?: LCUC_L(@"请检查网络后重试")];
        }
    });
}
// ---------- 清理当前来源已下载（右上角二合一的「清理」头） ----------
// Codex/Clawd：只删校验通过的已下载主题目录（指定文件夹+默认 pets 各根副本），
// 用户自己的同名文件夹 entryForFolder 校验不过、绝不碰
- (NSDictionary *)_downloadedThemesForSource:(NSInteger)s {
    LCUCThemeCacheStore *store = LCUCSharedThemeStore();
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    NSMutableSet<NSString *> *ids = [NSMutableSet set];
    for (NSString *dir in @[LCUCThemeDirectory() ?: LCUCDefaultPetsRelative(), LCUCDefaultPetsRelative(), @"pets"]) {
        NSString *root = [store directoryPath:dir];
        if (!root.length) continue;
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil]) {
            NSDictionary *entry = [store entryForFolder:[dir stringByAppendingPathComponent:name]];
            if (entry && [entry[@"codex"] boolValue] == (s == 0)) {
                [paths addObject:[[root stringByAppendingPathComponent:name] stringByStandardizingPath]];
                [ids addObject:name];
            }
        }
    }
    unsigned long long bytes = 0;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *path in paths) {
        NSDirectoryEnumerator *en = [fm enumeratorAtPath:path];
        for (NSString *rel in en) {
            NSDictionary *attrs = [fm attributesOfItemAtPath:
                [path stringByAppendingPathComponent:rel] error:NULL];
            if ([attrs.fileType isEqual:NSFileTypeRegular]) bytes += attrs.fileSize;
        }
    }
    return @{@"paths":paths.allObjects, @"ids":ids, @"bytes":@(bytes)};
}
- (void)_clearCurrentSource {
    if (_task || _busy) return;
    NSInteger s = [self _src];
    NSArray<NSString *> *names = @[@"Codex Pets", LCUC_L(@"鲸鱼娘"), LCUC_L(@"哈希仙人"),
                                   LCUC_L(@"Clawd 官方"), @"Muse"];
    NSString *name = names[s];
    if (s != 0 && s != 3) {
        NSInteger p = [self _animProjectForSource:s];
        unsigned long long size = AnimProjectDownloadedBytes(p);
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:
            [NSString stringWithFormat:LCUC_L(@"清理已下载%@？"), name]
            message:[NSString stringWithFormat:LCUC_L(@"将删除全部已下载%@动画，共约 %.1f MB，清理后需重新下载。"), name, size/1048576.0]
            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"全部清理") style:UIAlertActionStyleDestructive
            handler:^(UIAlertAction *a) {
                AnimClearProject(p); // 指定+默认+缓存根全清，不留副本
                [UD() removeObjectForKey:[@"LCUC.animLRU." stringByAppendingString:AnimProjectKey(p)]];
                NSString *sel = [UD() stringForKey:@"LCUC.animSelected"];
                if ([sel hasPrefix:[AnimProjectKey(p) stringByAppendingString:@":"]]) {
                    [UD() removeObjectForKey:@"LCUC.animSelected"];
                    [UD() removeObjectForKey:@"LCUC.animSelectedTitle"];
                    if ([UD() integerForKey:@"LCUC.floatStyle"] == 6)
                        [UD() setInteger:9 forKey:@"LCUC.floatStyle"];
                    AnimInvalidateFrames();
                }
                [UD() synchronize];
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
                if (self.statusChanged) self.statusChanged(LCUC_L(@"已清理"), YES);
                [self _refreshDownloadedKeys];
                [self->_grid reloadData];
                [self _refreshStatus];
            }]];
        [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
        return;
    }
    NSDictionary *found = [self _downloadedThemesForSource:s];
    NSArray<NSString *> *paths = found[@"paths"];
    NSSet<NSString *> *ids = found[@"ids"];
    if (!paths.count) {
        [self _alert:LCUC_L(@"清理") message:[NSString stringWithFormat:
            LCUC_L(@"没有已下载的%@，无需清理。"), name]];
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:
        [NSString stringWithFormat:LCUC_L(@"清理已下载%@？"), name]
        message:[NSString stringWithFormat:
            LCUC_L(@"将删除全部已下载%@主题，共 %lu 个、约 %.1f MB，清理后需重新下载。"),
            name, (unsigned long)ids.count, [found[@"bytes"] unsignedLongLongValue]/1048576.0]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"全部清理") style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *a) {
            NSFileManager *fm = NSFileManager.defaultManager;
            for (NSString *path in paths)
                if ([fm fileExistsAtPath:path]) [fm removeItemAtPath:path error:NULL];
            // 删后复查：还有残留就不报清理成功
            NSDictionary *remain = [self _downloadedThemesForSource:s];
            [self _refreshDownloadedKeys];
            [self->_grid reloadData];
            [self _refreshStatus];
            if ([remain[@"paths"] count]) {
                [self _alert:LCUC_L(@"未能清理全部") message:[NSString stringWithFormat:
                    LCUC_L(@"还有 %lu 处没删掉，请稍后重试。"),
                    (unsigned long)[remain[@"paths"] count]]];
                return;
            }
            // 正在用的主题被清掉：形象回哆啦A梦，不留失效选择
            if ([UD() integerForKey:@"LCUC.floatStyle"] == 8 &&
                [ids containsObject:[UD() stringForKey:kLCUCSelectedThemeId] ?: @""]) {
                for (NSString *key in @[kLCUCSelectedThemeId, kLCUCThemeFolder,
                                        @"LCUC.theme.selectedFolder", kLCUCStyle8Mode])
                    [UD() removeObjectForKey:key];
                [UD() setInteger:9 forKey:@"LCUC.floatStyle"];
                LCUCSharedThemeStore().localEntry = nil;
            }
            [UD() synchronize];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCUCTriggerChanged" object:nil];
            if (self.statusChanged) self.statusChanged(LCUC_L(@"已清理"), YES);
        }]];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

// ---------- Codex / Clawd 官方下载 ----------
- (void)_downloadTheme:(NSDictionary *)entry source:(NSInteger)s {
    if (_task || _busy || ![entry[@"id"] length]) return;
    NSURL *entryURL = [NSURL URLWithString:entry[@"url"] ?: @""];
    if (!entryURL) { [self _alert:LCUC_L(@"下载失败") message:LCUC_L(@"主题地址无效，请刷新目录后重试。")]; return; }
    LCUCThemeCacheStore *store = LCUCSharedThemeStore();
    NSString *folder = LCUCThemeDirectory();
    NSFileManager *manager = NSFileManager.defaultManager;
    if (LCUCIsDefaultPetsDir(folder) && ![store directoryPath:folder])
        [manager createDirectoryAtPath:[store.documentsDirectory stringByAppendingPathComponent:folder]
           withIntermediateDirectories:YES attributes:nil error:NULL];
    _destination = [store directoryPath:folder];
    if (!_destination || ![manager isWritableFileAtPath:_destination]) {
        [self _alert:LCUC_L(@"下载失败") message:LCUC_L(@"下载文件夹不可写，请在宠物形象页的存储里重新指定。")];
        return;
    }
    NSString *existing=[_destination stringByAppendingPathComponent:entry[@"id"]];
    NSDictionary *existingEntry = [manager fileExistsAtPath:existing]
        ? [store entryForFolder:[folder stringByAppendingPathComponent:entry[@"id"]]] : nil;
    if (existingEntry && [existingEntry[@"codex"] boolValue] == (s == 0)) {
        [self _refreshDownloadedKeys];
        [self _enableItem:entry source:s];
        return;
    }
    // 同名残缺目录绝不无确认删除（可能是用户自己的文件夹）：下载校验通过后
    // 安装前改名避让（.lcuc-incomplete-<uuid>），安装失败改回原名。
    self.cancelled = NO;
    _selected = entry;
    _percent = 0;
    _failure = nil;
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 45;
    config.timeoutIntervalForResource = 1800;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:self
        delegateQueue:NSOperationQueue.mainQueue];
    _task = [session downloadTaskWithURL:entryURL];
    [self _updateNavButton];
    _progress.hidden = NO; _progress.progress = 0;
    [self _setStatus:[NSString stringWithFormat:LCUC_L(@"正在下载 %@ … 0%%"), entry[@"name"]]];
    [_task resume];
    [session finishTasksAndInvalidate];
}
- (void)_cancel {
    self.cancelled = YES;
    AnimCancelDownload(); // 真取消动画下载/探活任务，不只是作废回调
    _dlGen++; // 旧下载完成回调作废，不启用/不弹窗/不清新下载状态
    if (_task) [_task cancel];
    if (_busy) { // 动画下载取消立即解锁页面，后台完成回调见 cancelled 不启用
        _busy = NO; _progress.hidden = YES;
        [self _updateNavButton]; [_grid reloadData]; [self _refreshStatus];
    }
}
- (void)_finishCodex:(NSString *)failure installed:(BOOL)installed {
    _failure = failure;
    _task = nil; _selected = nil; _installing = NO;
    _progress.hidden = YES;
    [self _updateNavButton];
    [self _refreshDownloadedKeys];
    if (installed && _selected) { /* unreachable, enable below */ }
    [_grid reloadData];
    [self _refreshStatus];
    if (self.statusChanged) self.statusChanged(installed ? LCUC_L(@"下载完成") : LCUC_L(@"下载失败"), installed);
    if (failure && self.viewIfLoaded.window && !self.presentedViewController)
        [self _alert:LCUC_L(@"下载失败") message:failure];
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
    didWriteData:(int64_t)delta totalBytesWritten:(int64_t)total totalBytesExpectedToWrite:(int64_t)expected {
    if (task != _task || self.cancelled) return;
    int64_t limit = LCUCThemeDownloadLimit(_selected);
    if (!limit || total > limit || expected > limit) {
        [task cancel];
        [self _finishCodex:LCUC_L(@"文件大小异常，请刷新目录后重试。") installed:NO];
        return;
    }
    NSInteger percent = total * 100 / limit;
    if (expected > 0 && percent == _percent) return;
    _percent = percent;
    _progress.progress = percent / 100.0;
    [self _setStatus:expected > 0
        ? [NSString stringWithFormat:LCUC_L(@"正在下载 %@ … %ld%%"), _selected[@"name"], (long)percent]
        : [NSString stringWithFormat:LCUC_L(@"正在下载 %@ … %.1f MB"), _selected[@"name"], total/1048576.0]];
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
    didFinishDownloadingToURL:(NSURL *)location {
    if (task != _task) return;
    if (self.cancelled) { [self _finishCodex:nil installed:NO]; return; }
    NSInteger code = [task.response isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)task.response statusCode] : 0;
    if (code != 200) {
        [self _finishCodex:[NSString stringWithFormat:LCUC_L(@"下载服务器返回 HTTP %ld。"), (long)code] installed:NO];
        return;
    }
    NSURL *zip = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    NSError *moveError = nil;
    if (![NSFileManager.defaultManager moveItemAtURL:location toURL:zip error:&moveError]) {
        [self _finishCodex:moveError.localizedDescription installed:NO];
        return;
    }
    _installing = YES;
    [self _setStatus:LCUC_L(@"校验并解压中…")];
    NSString *directory = _destination;
    NSDictionary *entry = _selected;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        // 同名残缺目录改名避让（不删除）；安装失败改回原名，数据不丢
        NSString *target = [directory stringByAppendingPathComponent:entry[@"id"] ?: @""];
        NSString *aside = nil;
        if ([NSFileManager.defaultManager fileExistsAtPath:target]) {
            aside = [target stringByAppendingFormat:@".lcuc-incomplete-%@", NSUUID.UUID.UUIDString];
            if (![NSFileManager.defaultManager moveItemAtPath:target toPath:aside error:&error]) aside = nil;
        }
        BOOL ok = LCUCInstallThemeArchive(zip, directory, entry, ^BOOL{ return self.cancelled; }, &error);
        BOOL committed = ok && !self.cancelled;
        if (committed) {
            if (aside.length) [NSFileManager.defaultManager removeItemAtPath:aside error:NULL];
        } else {
            if (ok) [NSFileManager.defaultManager removeItemAtPath:target error:NULL];
            if (aside.length && ![NSFileManager.defaultManager fileExistsAtPath:target])
                [NSFileManager.defaultManager moveItemAtPath:aside toPath:target error:NULL];
        }
        [NSFileManager.defaultManager removeItemAtURL:zip error:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDictionary *doneEntry = entry;
            [self _finishCodex:committed || self.cancelled ? nil
                : (error.localizedDescription ?: LCUC_L(@"主题解压失败。")) installed:committed];
            if (committed) {
                [self _enableItem:doneEntry source:[doneEntry[@"codex"] boolValue] ? 0 : 3];
                [self _alert:LCUC_L(@"桌面宠物已生效") message:doneEntry[@"name"]];
            }
        });
    });
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    if (task != _task || _installing) return;
    [self _finishCodex:self.cancelled ? nil : (error.localizedDescription ?: LCUC_L(@"下载中断，请重试。"))
        installed:NO];
}
- (void)_alert:(NSString *)title message:(NSString *)message {
    if (!self.viewIfLoaded.window || self.presentedViewController) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:LCUC_L(@"好") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
@end
