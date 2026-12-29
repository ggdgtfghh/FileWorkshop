#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <MobileCoreServices/MobileCoreServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <Security/Security.h>
#import <ImageIO/ImageIO.h>
#import <sys/stat.h>
#import <errno.h>
#import <unistd.h>
#import "fw_zip.h"
#import "fw_archive.h"
#import "fw_arsc.h"
#import "fw_dex.h"
#import "fw_apksign.h"
#import "fw_axml.h"
#import "fw_crypto.h"

#import "FWCommon.h"

#pragma mark - Root File Browser

@class FWRootViewController;


@interface FWRootViewController (EarlyDecl)
- (void)compressItems:(NSArray<NSDictionary *> *)items;
- (void)doCompressItems:(NSArray<NSDictionary *> *)items password:(NSString *)pwd;
- (void)extractItem:(NSDictionary *)it;
- (void)doExtractPath:(NSString *)path password:(NSString *)pwd;
- (void)sharePaths:(NSArray<NSString *> *)paths;
- (void)confirmDeleteItems:(NSArray<NSDictionary *> *)items;
- (void)enterFolder:(NSDictionary *)it;
- (void)applyFilter;
- (void)refreshTabStyle;
- (void)retryIconForPath:(NSString *)pid;
- (void)scheduleIconRefresh;
@end

@implementation FWRootViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = FWThemeBackground();
    self.topTabs = @[@"文件", @"APK", @"压缩包", @"文本", @"图片", @"媒体"];
    self.bottomTitles = @[@"文件", @"压缩", @"编辑", @"工具", @"设置"];
    self.bottomIcons = @[@"folder", @"archivebox", @"square.and.pencil", @"wrench.and.screwdriver", @"gearshape"];
    self.tabLabels = [NSMutableArray array]; self.tabDots = [NSMutableArray array];
    self.bottomButtons = [NSMutableArray array]; self.thumbCache = [NSMutableDictionary dictionary];
    self.thumbDates = [NSMutableDictionary dictionary];
    self.thumbLoading = [NSMutableSet set];
    self.thumbRetries = [NSMutableDictionary dictionary];
    self.pathStack = [NSMutableArray array]; self.selectedPaths = [NSMutableSet set];
    self.filterIndex = 0; self.bottomIndex = 0;
    self.currentPath = [self documentsPath];
    [self buildHeader];
    [self buildTable];
    [self buildBottomBar];
    [self buildFab];
    [self updateHeaderForPath];
    [self reloadData];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadData) name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (UIStatusBarStyle)preferredStatusBarStyle { return FWCurrentTheme() == FWUIThemeOUI ? UIStatusBarStyleDarkContent : UIStatusBarStyleLightContent; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    /* 每次主界面回到前台都按缓存里的最新图标刷新一遍可见行，避免首次布局期间完成的图标没有刷上去 */
    [self scheduleIconRefresh];
}
- (void)scheduleIconRefresh {
    if (self.iconReloadScheduled) return;
    self.iconReloadScheduled = YES;
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        FWRootViewController *ss = ws;
        if (!ss) return;
        ss.iconReloadScheduled = NO;
        [ss.tableView reloadData];
    });
}
- (NSString *)documentsPath {
    NSString *d = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (![[NSFileManager defaultManager] fileExistsAtPath:d]) [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d ?: NSHomeDirectory();
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bottom = self.view.safeAreaInsets.bottom;
    self.headerView.frame = CGRectMake(0, 0, w, top + 144);
    self.gradLayer.frame = self.headerView.bounds;
    self.backBtn.frame = CGRectMake(8, top + 8, 44, 34);
    self.titleLabel.frame = CGRectMake(self.backBtn.hidden ? 20 : 50, top + 8, w - (self.backBtn.hidden ? 100 : 130), 34);
    self.selectBtn.frame = CGRectMake(w - 78, top + 10, 62, 32);
    UIButton *imp = [self.headerView viewWithTag:9001];
    if (imp) imp.frame = CGRectMake(w - 112, top + 10, 32, 32);
    self.tabScroll.frame = CGRectMake(0, top + 50, w, 36);
    self.searchBox.frame = CGRectMake(16, top + 94, w - 32, 40);
    self.searchBox.layer.cornerRadius = 14;
    self.searchField.frame = CGRectMake(38, 0, w - 32 - 54, 40);
    [self layoutTabs];
    self.tableView.frame = CGRectMake(0, top + 144, w, h - top - 144);
    CGFloat barH = 64;
    CGFloat barY = h - bottom - barH - 8;
    self.bottomBar.frame = CGRectMake(14, barY, w - 28, barH);
    self.bottomBar.layer.cornerRadius = barH / 2;
    CGFloat bw = (w - 28) / self.bottomButtons.count;
    for (NSUInteger i = 0; i < self.bottomButtons.count; i++) {
        self.bottomButtons[i].frame = CGRectMake(i * bw, 0, bw, barH - 4);
    }
    self.fab.frame = CGRectMake(w - 16 - 58, barY - 16 - 58, 58, 58);
    self.fab.layer.cornerRadius = 29;
    self.emptyLabel.frame = CGRectMake(24, top + 230, w - 48, 100);
    self.tableView.contentInset = UIEdgeInsetsMake(8, 0, barH + bottom + 30, 0);
}
- (void)buildHeader {
    self.headerView = [UIView new]; self.headerView.clipsToBounds = YES; [self.view addSubview:self.headerView];
    self.gradLayer = [CAGradientLayer layer];
    self.gradLayer.colors = @[(__bridge id)FWThemeHeaderBgA().CGColor, (__bridge id)FWThemeHeaderBgB().CGColor];
    self.gradLayer.startPoint = CGPointMake(0, 0); self.gradLayer.endPoint = CGPointMake(1, 1);
    [self.headerView.layer addSublayer:self.gradLayer];
    self.backBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.backBtn setImage:[UIImage systemImageNamed:@"chevron.left"] forState:UIControlStateNormal];
    self.backBtn.tintColor = FWThemeHeaderTextColor(); self.backBtn.hidden = YES;
    [self.backBtn addTarget:self action:@selector(goBack) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.backBtn];
    self.titleLabel = [UILabel new]; self.titleLabel.textColor = FWThemeHeaderTextColor(); self.titleLabel.font = FWThemeTitleFont();
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle; [self.headerView addSubview:self.titleLabel];
    self.selectBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.selectBtn setTitle:@"选择" forState:UIControlStateNormal]; [self.selectBtn setTitleColor:FWCurrentTheme() == FWUIThemeDefault ? UIColor.whiteColor : FWThemeAccentColor() forState:UIControlStateNormal];
    self.selectBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.selectBtn.backgroundColor = FWCurrentTheme() == FWUIThemeDefault ? [UIColor colorWithWhite:1 alpha:0.20] : [FWThemeAccentColor() colorWithAlphaComponent:0.14]; self.selectBtn.layer.cornerRadius = 16;
    [self.selectBtn addTarget:self action:@selector(toggleSelecting) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.selectBtn];
    self.tabScroll = [UIScrollView new]; self.tabScroll.showsHorizontalScrollIndicator = NO; [self.headerView addSubview:self.tabScroll];
    for (NSUInteger i = 0; i < self.topTabs.count; i++) {
        UILabel *l = [UILabel new]; l.text = self.topTabs[i]; l.textColor = [FWThemeHeaderTextColor() colorWithAlphaComponent:0.78];
        l.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]; l.textAlignment = NSTextAlignmentCenter;
        l.userInteractionEnabled = YES; l.tag = 100 + i;
        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(topTabTapped:)];
        [l addGestureRecognizer:t];
        UIView *dot = [UIView new]; dot.backgroundColor = FWCurrentTheme() == FWUIThemeDefault ? FWColor(0xFF453A, 1) : FWThemeAccentColor(); dot.layer.cornerRadius = 1.5; dot.hidden = YES;
        [self.tabScroll addSubview:l]; [self.tabScroll addSubview:dot];
        [self.tabLabels addObject:l]; [self.tabDots addObject:dot];
    }
    self.searchBox = [UIView new]; self.searchBox.backgroundColor = FWThemeCardColor(); [self.headerView addSubview:self.searchBox];
    if (FWCurrentTheme() == FWUIThemeJSON) { self.searchBox.layer.borderWidth = 1; self.searchBox.layer.borderColor = FWColor(0x30363D, 1).CGColor; }
    else if (FWCurrentTheme() == FWUIThemeOUI) { self.searchBox.layer.borderWidth = 1; self.searchBox.layer.borderColor = FWColor(0xE4E7EC, 1).CGColor; }
    UIImageView *si = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"]];
    si.tintColor = FWThemeSubTextColor(); si.frame = CGRectMake(12, 9, 22, 22); [self.searchBox addSubview:si];
    self.searchField = [UITextField new];
    self.searchField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"搜索当前文件夹" attributes:@{NSForegroundColorAttributeName: FWThemeSubTextColor()}];
    self.searchField.font = FWCurrentTheme() == FWUIThemeJSON ? [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular] : [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    self.searchField.textColor = FWThemeTextColor();
    self.searchField.clearButtonMode = UITextFieldViewModeWhileEditing; self.searchField.returnKeyType = UIReturnKeySearch;
    self.searchField.delegate = self; [self.searchField addTarget:self action:@selector(searchChanged) forControlEvents:UIControlEventEditingChanged];
    [self.searchBox addSubview:self.searchField];
}
- (void)layoutTabs {
    CGFloat x = 16, h = 36;
    for (NSUInteger i = 0; i < self.tabLabels.count; i++) {
        UILabel *l = self.tabLabels[i];
        CGFloat width = [l.text sizeWithAttributes:@{NSFontAttributeName: l.font}].width + 22;
        l.frame = CGRectMake(x, 0, width, h - 4);
        self.tabDots[i].frame = CGRectMake(x + width / 2 - 9, h - 5, 18, 3);
        x += width + 2;
    }
    self.tabScroll.contentSize = CGSizeMake(x + 10, h);
}
- (void)topTabTapped:(UITapGestureRecognizer *)g {
    NSInteger idx = g.view.tag - 100;
    if (idx < 0 || idx >= (NSInteger)self.topTabs.count) return;
    self.filterIndex = idx; self.bottomIndex = 0; [self refreshBottomSelection];
    [self applyFilter]; [self refreshTabStyle];
}
- (void)refreshTabStyle {
    for (NSUInteger i = 0; i < self.tabLabels.count; i++) {
        BOOL sel = (NSInteger)i == self.filterIndex;
        self.tabLabels[i].textColor = sel ? (FWCurrentTheme() == FWUIThemeDefault ? UIColor.whiteColor : FWThemeAccentColor()) : [FWThemeHeaderTextColor() colorWithAlphaComponent:0.68];
        self.tabLabels[i].font = [UIFont systemFontOfSize:15 weight:sel ? UIFontWeightHeavy : UIFontWeightSemibold];
        self.tabDots[i].hidden = !sel;
    }
}
- (void)buildTable {
    UITableViewStyle tstyle = FWCurrentTheme() == FWUIThemeJSON ? UITableViewStylePlain : UITableViewStyleInsetGrouped;
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:tstyle];
    self.tableView.backgroundColor = FWCurrentTheme() == FWUIThemeJSON ? FWThemeBackground() : UIColor.clearColor; self.tableView.dataSource = self; self.tableView.delegate = self;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 72, 0, 16); self.tableView.separatorColor = FWThemeSeparatorColor();
    self.tableView.rowHeight = 72; self.tableView.estimatedRowHeight = 72; self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.sectionHeaderHeight = 0; self.tableView.sectionFooterHeight = 0;
    [self.tableView registerClass:[FWFileCell class] forCellReuseIdentifier:@"cell"];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(rootLongPressed:)];
    lp.minimumPressDuration = 0.45; lp.delegate = self;
    [self.tableView addGestureRecognizer:lp];
    [self.view addSubview:self.tableView];
    self.emptyLabel = [UILabel new]; self.emptyLabel.textColor = FWThemeSubTextColor(); self.emptyLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter; self.emptyLabel.numberOfLines = 0; self.emptyLabel.hidden = YES;
    [self.view addSubview:self.emptyLabel];
}
- (void)buildBottomBar {
    self.bottomBar = [UIView new];
    self.bottomBar.backgroundColor = FWCurrentTheme() == FWUIThemeJSON ? FWColor(0x161B22, 0.98) : (FWCurrentTheme() == FWUIThemeOUI ? UIColor.whiteColor : [UIColor colorWithWhite:1 alpha:0.96]);
    if (FWCurrentTheme() != FWUIThemeDefault) { self.bottomBar.layer.borderWidth = 1; self.bottomBar.layer.borderColor = (FWCurrentTheme() == FWUIThemeJSON ? FWColor(0x30363D, 1) : FWColor(0xE4E7EC, 1)).CGColor; }
    self.bottomBar.layer.shadowColor = UIColor.blackColor.CGColor; self.bottomBar.layer.shadowOpacity = FWCurrentTheme() == FWUIThemeJSON ? 0.4 : 0.12; self.bottomBar.layer.shadowRadius = 16; self.bottomBar.layer.shadowOffset = CGSizeMake(0, 5);
    [self.view addSubview:self.bottomBar];
    for (NSUInteger i = 0; i < self.bottomTitles.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom]; b.tag = i;
        UIImageConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightMedium];
        [b setImage:[UIImage systemImageNamed:self.bottomIcons[i] withConfiguration:cfg] forState:UIControlStateNormal];
        [b setTitle:self.bottomTitles[i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
        b.imageEdgeInsets = UIEdgeInsetsMake(-8, 0, 0, 0); b.titleEdgeInsets = UIEdgeInsetsMake(20, -28, 0, 0);
        b.tintColor = FWThemeSubTextColor(); [b setTitleColor:FWThemeSubTextColor() forState:UIControlStateNormal];
        [b addTarget:self action:@selector(bottomTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.bottomBar addSubview:b]; [self.bottomButtons addObject:b];
    }
    [self refreshBottomSelection];
}
- (void)refreshBottomSelection {
    for (NSUInteger i = 0; i < self.bottomButtons.count; i++) {
        BOOL sel = (NSInteger)i == self.bottomIndex;
        self.bottomButtons[i].tintColor = sel ? FWThemeAccentColor() : FWThemeSubTextColor();
        [self.bottomButtons[i] setTitleColor:sel ? FWThemeAccentColor() : FWThemeSubTextColor() forState:UIControlStateNormal];
    }
}
- (void)buildFab {
    self.fab = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fab.backgroundColor = FWCurrentTheme() == FWUIThemeJSON ? FWColor(0x238636, 1) : FWThemeAccentColor(); [self.fab setTitle:@"选择" forState:UIControlStateNormal];
    [self.fab setTitleColor:UIColor.whiteColor forState:UIControlStateNormal]; self.fab.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
    self.fab.layer.shadowColor = FWThemeAccentColor().CGColor; self.fab.layer.shadowOpacity = 0.32; self.fab.layer.shadowRadius = 12; self.fab.layer.shadowOffset = CGSizeMake(0, 5);
    [self.fab addTarget:self action:@selector(fabTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.fab];
}
- (void)updateHeaderForPath {
    BOOL root = self.pathStack.count == 0;
    self.backBtn.hidden = root;
    self.titleLabel.text = root ? @"文件工坊" : self.currentPath.lastPathComponent;
    self.titleLabel.frame = CGRectMake(root ? 20 : 50, self.view.safeAreaInsets.top + 8, self.view.bounds.size.width - (root ? 100 : 130), 34);
    // small plus-like import button next to select
    if (![self.headerView viewWithTag:9001]) {
        UIButton *imp = [UIButton buttonWithType:UIButtonTypeSystem];
        [imp setImage:[UIImage systemImageNamed:@"plus"] forState:UIControlStateNormal];
        imp.tag = 9001;
        imp.tintColor = FWThemeHeaderTextColor();
        imp.backgroundColor = FWCurrentTheme() == FWUIThemeDefault ? [UIColor colorWithWhite:1 alpha:0.20] : [FWThemeAccentColor() colorWithAlphaComponent:0.14];
        imp.layer.cornerRadius = 16; [imp addTarget:self action:@selector(plusTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.headerView addSubview:imp];
    }
    UIButton *imp = [self.headerView viewWithTag:9001];
    imp.frame = CGRectMake(self.view.bounds.size.width - 110, self.view.safeAreaInsets.top + 10, 32, 32);
    [self refreshTabStyle];
}
- (NSInteger)filterCount {
    return self.items.count;
}
- (void)reloadData {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:self.currentPath error:nil] ?: @[];
    NSMutableArray *arr = [NSMutableArray array];
    for (NSString *name in names) {
        if ([name hasPrefix:@"."]) continue;
        NSString *p = [self.currentPath stringByAppendingPathComponent:name];
        NSDictionary *at = [fm attributesOfItemAtPath:p error:nil];
        BOOL isDir = [at[NSFileType] isEqualToString:NSFileTypeDirectory];
        FWFileKind kind = FWDetectKind(p, isDir);
        NSNumber *size = at[NSFileSize] ?: @0;
        NSDate *date = at[NSFileModificationDate] ?: [NSDate date];
        [arr addObject:@{@"name": name, @"path": p, @"isDir": @(isDir), @"size": size,
                         @"date": date, @"kind": @(kind), @"kindLabel": FWKindLabel(kind),
                         @"ext": FWExtLower(p)}];
    }
    [arr sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL da = [a[@"isDir"] boolValue], db = [b[@"isDir"] boolValue];
        if (da != db) return da ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
    /* 文件被修改后（比如换了 APK 图标、改了图片字节）让缩略图缓存失效，避免一直显示旧图标 */
    for (NSString *cp in self.thumbCache.allKeys) {
        NSDictionary *at = [fm attributesOfItemAtPath:cp error:nil];
        NSDate *nowDate = at[NSFileModificationDate];
        NSDate *cachedDate = self.thumbDates[cp];
        if (!nowDate || !cachedDate || fabs([nowDate timeIntervalSinceDate:cachedDate]) > 0.5) {
            [self.thumbCache removeObjectForKey:cp]; [self.thumbDates removeObjectForKey:cp]; [self.thumbLoading removeObject:cp];
        }
    }
    self.allItems = arr;
    [self applyFilter];
}
- (void)applyFilter {
    NSString *q = [self.searchText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *filtered = [NSMutableArray array];
    for (NSDictionary *it in self.allItems) {
        FWFileKind k = [it[@"kind"] integerValue];
        BOOL ok = YES;
        switch (self.filterIndex) {
            case 0: ok = YES; break;
            case 1: ok = (k == FWFileKindAPK); break;
            case 2: ok = (k == FWFileKindArchive || k == FWFileKindIPA); break;
            case 3: ok = (k == FWFileKindText || k == FWFileKindDEX || k == FWFileKindARSC || k == FWFileKindXML); break;
            case 4: ok = (k == FWFileKindImage); break;
            case 5: ok = (k == FWFileKindAudio || k == FWFileKindVideo); break;
            default: ok = YES; break;
        }
        if (ok && q.length) ok = [it[@"name"] localizedCaseInsensitiveContainsString:q];
        if (ok) [filtered addObject:it];
    }
    self.items = filtered;
    [self.tableView reloadData];
    self.emptyLabel.hidden = (filtered.count > 0);
    if (filtered.count == 0) {
        if (q.length) self.emptyLabel.text = @"没有找到匹配的文件";
        else self.emptyLabel.text = [NSString stringWithFormat:@"当前目录没有「%@」\n点右上角 + 新建文件/文件夹或导入，或返回上级目录", self.topTabs[self.filterIndex]];
    }
}
- (void)searchChanged { self.searchText = self.searchField.text ?: @""; [self applyFilter]; }
- (BOOL)textFieldShouldReturn:(UITextField *)textField { [textField resignFirstResponder]; return YES; }
- (void)goBack {
    if (!self.pathStack.count) return;
    [self.pathStack removeLastObject];
    self.currentPath = self.pathStack.lastObject ?: [self documentsPath];
    self.selecting = NO; [self.selectedPaths removeAllObjects]; self.searchField.text = @""; self.searchText = @"";
    [self updateHeaderForPath]; [self refreshSelectButton]; [self reloadData];
}
- (void)enterFolder:(NSDictionary *)it {
    [self.pathStack addObject:self.currentPath];
    self.currentPath = it[@"path"];
    self.searchField.text = @""; self.searchText = @""; self.selecting = NO; [self.selectedPaths removeAllObjects];
    [self updateHeaderForPath]; [self refreshSelectButton]; [self reloadData];
    [self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top) animated:NO];
}
- (void)plusTapped {
    [self.view endEditing:YES];
    __weak typeof(self) ws = self;
    [FWActionPanel showTitle:@"新建 / 导入到当前文件夹" subtitle:self.currentPath.lastPathComponent actions:@[
        @{@"title": @"导入文件", @"handler": ^{ [ws importFiles]; }},
        @{@"title": @"导入文件夹", @"handler": ^{ [ws importFolder]; }},
        @{@"title": @"新建文件夹", @"handler": ^{ [ws createFolder]; }},
        @{@"title": @"新建文件", @"handler": ^{ [ws createFile]; }},
        @{@"title": @"取消", @"handler": ^{}}
    ]];
}
- (void)resetFilterForNewItem {
    self.filterIndex = 0; self.bottomIndex = 0;
    self.searchField.text = @""; self.searchText = @"";
    [self refreshBottomSelection]; [self refreshTabStyle];
}
- (void)importFiles {
    UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.data"] inMode:UIDocumentPickerModeImport];
    dp.delegate = self; dp.allowsMultipleSelection = YES;
    [self presentViewController:dp animated:YES completion:nil];
}
- (void)importFolder {
    UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.folder"] inMode:UIDocumentPickerModeOpen];
    dp.delegate = self; dp.allowsMultipleSelection = YES;
    [self presentViewController:dp animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSInteger ok = 0, folderCount = 0; NSString *lastErr = nil;
    for (NSURL *u in urls) {
        [u startAccessingSecurityScopedResource];
        NSNumber *isDirNum = nil;
        [u getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
        BOOL isDir = isDirNum.boolValue || u.hasDirectoryPath;
        NSString *name = u.lastPathComponent;
        if (!name.length) name = isDir ? @"导入的文件夹" : @"导入的文件";
        NSString *dest = FWUniquePath([self.currentPath stringByAppendingPathComponent:name]);
        NSError *err = nil;
        if ([fm copyItemAtPath:u.path toPath:dest error:&err]) { ok++; if (isDir) folderCount++; }
        else lastErr = err.localizedDescription ?: @"复制失败";
        [u stopAccessingSecurityScopedResource];
    }
    if (ok > 0) [self resetFilterForNewItem];
    [self reloadData];
    if (lastErr) [self alertTitle:@"导入失败" message:lastErr ?: @""];
    else if (ok > 0) {
        if (folderCount > 0) [FWHud toast:[NSString stringWithFormat:@"已导入 %ld 个项目（含文件夹）", (long)ok]];
        else [FWHud toast:[NSString stringWithFormat:@"已导入 %ld 个文件", (long)ok]];
    }
}
- (void)createFile {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"新建文件" message:@"输入文件名（例如 note.txt）" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.placeholder = @"文件名"; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"创建" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *name = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!name.length) return;
        if ([name isEqualToString:@"."] || [name isEqualToString:@".."] || [name containsString:@"/"] || [name containsString:@":"]) { [ws alertTitle:@"名称无效" message:@"文件名不能包含 / 或 :，也不能是 . 或 .."]; return; }
        NSString *dest = [ws.currentPath stringByAppendingPathComponent:name];
        if ([[NSFileManager defaultManager] fileExistsAtPath:dest]) { [ws alertTitle:@"创建失败" message:@"当前文件夹已存在同名文件或文件夹"]; return; }
        NSError *err = nil;
        if (![[NSData data] writeToFile:dest options:NSDataWritingAtomic error:&err]) { [ws alertTitle:@"创建失败" message:err.localizedDescription ?: @""]; return; }
        [ws resetFilterForNewItem]; [ws reloadData]; [FWHud toast:@"文件已创建，点按/ⓘ 可重命名、删除、编辑"];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)createFolder {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"新建文件夹" message:@"输入文件夹名称" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.placeholder = @"文件夹名称"; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"创建" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *name = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!name.length) return;
        if ([name isEqualToString:@"."] || [name isEqualToString:@".."] || [name containsString:@"/"] || [name containsString:@":"]) { [ws alertTitle:@"名称无效" message:@"文件夹名称不能包含 / 或 :，也不能是 . 或 .."]; return; }
        NSString *dest = [ws.currentPath stringByAppendingPathComponent:name];
        if ([[NSFileManager defaultManager] fileExistsAtPath:dest]) { [ws alertTitle:@"创建失败" message:@"当前文件夹已存在同名文件或文件夹"]; return; }
        NSError *err = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:dest withIntermediateDirectories:NO attributes:nil error:&err]) {
            [ws alertTitle:@"创建失败" message:err.localizedDescription ?: @""];
        } else { [ws resetFilterForNewItem]; [ws reloadData]; [FWHud toast:@"文件夹已创建，点右侧 ⓘ 或长按可重命名、压缩、删除"]; }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)alertTitle:(NSString *)title message:(NSString *)msg {
    FWShowAlertOn(self, title, msg, 0);
}
- (void)refreshSelectButton {
    [self.selectBtn setTitle:self.selecting ? @"完成" : @"选择" forState:UIControlStateNormal];
    [self.fab setTitle:self.selecting ? @"操作" : @"选择" forState:UIControlStateNormal];
}
- (void)toggleSelecting {
    self.selecting = !self.selecting; [self.selectedPaths removeAllObjects];
    [self refreshSelectButton]; [self.tableView reloadData];
}
- (void)fabTapped {
    if (!self.selecting) { [self toggleSelecting]; return; }
    if (self.selectedPaths.count == 0) { [self toggleSelecting]; return; }
    NSMutableArray *selected = [NSMutableArray array];
    for (NSDictionary *it in self.allItems) if ([self.selectedPaths containsObject:it[@"path"]]) [selected addObject:it];
    __weak typeof(self) ws = self;
    [FWActionPanel showTitle:@"批量操作" subtitle:[NSString stringWithFormat:@"已选择 %lu 个文件", (unsigned long)selected.count] actions:@[
        @{@"title": @"压缩为 ZIP", @"handler": ^{ [ws compressItems:selected]; }},
        @{@"title": @"分享", @"handler": ^{ [ws sharePaths:[selected valueForKey:@"path"]]; }},
        @{@"title": @"删除", @"destructive": @YES, @"handler": ^{ [ws confirmDeleteItems:selected]; }},
        @{@"title": @"取消选择", @"handler": ^{ [ws toggleSelecting]; }}
    ]];
}
@end


@interface FWRootViewController (Private)
- (void)bottomTapped:(UIButton *)sender;
- (void)showActionsForItem:(NSDictionary *)it;
- (void)compressItems:(NSArray<NSDictionary *> *)items;
- (void)extractItem:(NSDictionary *)it;
- (void)openHex:(NSString *)path;
- (void)openText:(NSString *)path;
- (void)openARSCItem:(NSDictionary *)it;
- (void)openDEXItem:(NSDictionary *)it;
- (void)openAPKBrowserForItem:(NSDictionary *)it;
- (void)signAPKItem:(NSDictionary *)it;
- (void)openXMLItem:(NSDictionary *)it;
- (void)previewItem:(NSDictionary *)it;
- (void)playMediaItem:(NSDictionary *)it;
- (void)packAPKItem:(NSDictionary *)it;
- (void)packIPAItem:(NSDictionary *)it;
- (void)renameItem:(NSDictionary *)it;
- (void)confirmDeleteItems:(NSArray<NSDictionary *> *)items;
- (void)sharePaths:(NSArray<NSString *> *)paths;
- (void)showTools;
- (void)showSettings;
@end

@implementation FWRootViewController (Private)

- (void)bottomTapped:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx == 3) { [self showTools]; return; }
    if (idx == 4) { [self showSettings]; return; }
    self.bottomIndex = idx;
    if (idx == 0) self.filterIndex = 0;
    else if (idx == 1) self.filterIndex = 2;
    else if (idx == 2) self.filterIndex = 3;
    [self refreshBottomSelection];
    [self refreshTabStyle];
    [self applyFilter];
    [self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top) animated:YES];
}

- (void)showTools {
    [self.view endEditing:YES];
    FWToolsViewController *t = [FWToolsViewController new];
    t.rootVC = self;
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:t];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)showSettings {
    [self.view endEditing:YES];
    FWSettingsViewController *s = [FWSettingsViewController new];
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:s];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)showActionsForItem:(NSDictionary *)it {
    [self.view endEditing:YES];
    NSString *path = it[@"path"], *name = it[@"name"];
    BOOL isDir = [it[@"isDir"] boolValue];
    FWFileKind kind = [it[@"kind"] integerValue];
    __weak typeof(self) ws = self;
    NSMutableArray *acts = [NSMutableArray array];
    if (isDir) {
        BOOL apkProj = [[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingPathComponent:@"AndroidManifest.xml"]];
        BOOL ipaProj = [[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingPathComponent:@"Payload"]];
        [acts addObject:@{@"title": @"打开文件夹", @"handler": ^{ [ws enterFolder:it]; }}];
        if (apkProj) [acts addObject:@{@"title": @"打包 APK", @"handler": ^{ [ws packAPKItem:it]; }}];
        if (ipaProj) [acts addObject:@{@"title": @"打包 IPA", @"handler": ^{ [ws packIPAItem:it]; }}];
        [acts addObject:@{@"title": @"压缩为 ZIP", @"handler": ^{ [ws compressItems:@[it]]; }}];
        [acts addObject:@{@"title": @"分享", @"handler": ^{ [ws sharePaths:@[path]]; }}];
        [acts addObject:@{@"title": @"重命名", @"handler": ^{ [ws renameItem:it]; }}];
        [acts addObject:@{@"title": @"删除", @"destructive": @YES, @"handler": ^{ [ws confirmDeleteItems:@[it]]; }}];
        [acts addObject:@{@"title": @"取消", @"handler": ^{}}];
    } else {
        if (kind == FWFileKindAPK) {
            [acts addObject:@{@"title": @"进入 APK 目录（直接修改）", @"handler": ^{ [ws openAPKBrowserForItem:it]; }}];
            [acts addObject:@{@"title": @"签名 APK（V1/V2/V3/V4）", @"handler": ^{ [ws signAPKItem:it]; }}];
            [acts addObject:@{@"title": @"打包 APK", @"handler": ^{ [ws packAPKItem:it]; }}];
            [acts addObject:@{@"title": @"ARSC 编辑器", @"handler": ^{ [ws openARSCItem:it]; }}];
            [acts addObject:@{@"title": @"DEX 编辑器", @"handler": ^{ [ws openDEXItem:it]; }}];
            [acts addObject:@{@"title": @"XML 编辑器（AndroidManifest）", @"handler": ^{ [ws openXMLItem:it]; }}];
            [acts addObject:@{@"title": @"解压到文件夹", @"handler": ^{ [ws extractItem:it]; }}];
        } else if (kind == FWFileKindArchive || kind == FWFileKindIPA) {
            if (kind == FWFileKindIPA) [acts addObject:@{@"title": @"进入 IPA 目录（直接修改）", @"handler": ^{ [ws openAPKBrowserForItem:it]; }}];
            [acts addObject:@{@"title": @"解压（可输入密码）", @"handler": ^{ [ws extractItem:it]; }}];
        } else if (kind == FWFileKindARSC) {
            [acts addObject:@{@"title": @"ARSC 编辑器", @"handler": ^{ [ws openARSCItem:it]; }}];
        } else if (kind == FWFileKindDEX) {
            [acts addObject:@{@"title": @"DEX 编辑器", @"handler": ^{ [ws openDEXItem:it]; }}];
        } else if (kind == FWFileKindXML) {
            static const uint8_t axmlMagic[4] = {0x03, 0x00, 0x08, 0x00};
            if (FWFHeadIs(path, axmlMagic, 4)) [acts addObject:@{@"title": @"XML 编辑器（二进制 AXML）", @"handler": ^{ [ws openXMLItem:it]; }}];
            /* 普通文本 XML 直接用下面的「文本编辑器」打开，不再误进二进制 AXML 解析器 */
        } else if (kind == FWFileKindImage) {
            [acts addObject:@{@"title": @"图片预览", @"handler": ^{ [ws previewItem:it]; }}];
        } else if (kind == FWFileKindAudio) {
            [acts addObject:@{@"title": @"音乐预览", @"handler": ^{ [ws playMediaItem:it]; }}];
        } else if (kind == FWFileKindVideo) {
            [acts addObject:@{@"title": @"视频预览", @"handler": ^{ [ws playMediaItem:it]; }}];
        }
        [acts addObject:@{@"title": @"压缩为 ZIP", @"handler": ^{ [ws compressItems:@[it]]; }}];
        [acts addObject:@{@"title": @"十六进制编辑", @"handler": ^{ [ws openHex:path]; }}];
        [acts addObject:@{@"title": @"文本编辑器", @"handler": ^{ [ws openText:path]; }}];
        [acts addObject:@{@"title": @"分享", @"handler": ^{ [ws sharePaths:@[path]]; }}];
        [acts addObject:@{@"title": @"重命名", @"handler": ^{ [ws renameItem:it]; }}];
        [acts addObject:@{@"title": @"删除", @"destructive": @YES, @"handler": ^{ [ws confirmDeleteItems:@[it]]; }}];
        [acts addObject:@{@"title": @"取消", @"handler": ^{}}];
    }
    NSString *sub = [NSString stringWithFormat:@"%@ · %@", it[@"kindLabel"], isDir ? @"文件夹" : FWHumanSize([it[@"size"] unsignedLongLongValue])];
    [FWActionPanel showTitle:name subtitle:sub actions:acts];
}

- (void)compressItems:(NSArray<NSDictionary *> *)items {
    if (!items.count) return;
    NSString *title = items.count > 1 ? [NSString stringWithFormat:@"压缩 %lu 个文件", (unsigned long)items.count] : @"压缩为 ZIP";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:@"输入压缩密码（留空则不加密）" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
        tf.placeholder = @"此处输入密码空则没有";
        tf.autocorrectionType = UITextAutocorrectionTypeNo; tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确认" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *pwd = ac.textFields.firstObject.text ?: @"";
        [ws doCompressItems:items password:pwd];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)doCompressItems:(NSArray<NSDictionary *> *)items password:(NSString *)pwd {
    NSString *dest;
    NSArray *diskPaths = [items valueForKey:@"path"];
    NSArray *zipNames = [items valueForKey:@"name"];
    if (items.count == 1) {
        NSDictionary *it = items.firstObject;
        NSString *base = FWZipBaseName(it[@"name"], [it[@"isDir"] boolValue]);
        dest = FWUniquePath([self.currentPath stringByAppendingPathComponent:[base stringByAppendingString:@".zip"]]);
    } else {
        NSDateFormatter *df = [NSDateFormatter new]; df.dateFormat = @"yyyyMMdd_HHmmss";
        dest = FWUniquePath([self.currentPath stringByAppendingPathComponent:[NSString stringWithFormat:@"压缩包_%@.zip", [df stringFromDate:[NSDate date]]]]);
    }
    /* 必须先复制成 C 字符串：fileSystemRepresentation 返回的缓冲区是自动释放的，不能带到后台线程里用 */
    char **dp = (char **)malloc(sizeof(char *) * (diskPaths.count ? diskPaths.count : 1));
    char **zn = (char **)malloc(sizeof(char *) * (zipNames.count ? zipNames.count : 1));
    for (NSUInteger i = 0; i < diskPaths.count; i++) {
        dp[i] = strdup([diskPaths[i] fileSystemRepresentation]);
        zn[i] = strdup([zipNames[i] fileSystemRepresentation]);
    }
    NSUInteger itemCount = diskPaths.count;
    [FWHud show:@"正在压缩…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char err[512] = {0};
        int r = fw_zip_create(dest.fileSystemRepresentation, (const char *const *)dp, (const char *const *)zn, (int)itemCount, pwd.UTF8String ?: "", err, sizeof(err));
        for (NSUInteger k = 0; k < itemCount; k++) { free(dp[k]); free(zn[k]); }
        free(dp); free(zn);
        NSString *errMsg = [NSString stringWithUTF8String:err] ?: @"未知错误";
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            if (r == 0) {
                [FWHud toast:[NSString stringWithFormat:@"已生成 %@%@", dest.lastPathComponent, pwd.length ? @"（AES-256 加密）" : @""]];
                [self reloadData];
            } else {
                [self alertTitle:@"压缩失败" message:errMsg];
            }
        });
    });
}
- (void)extractItem:(NSDictionary *)it {
    NSString *path = it[@"path"], *name = it[@"name"];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"解压压缩包" message:@"若压缩包已加密，请输入密码；未加密留空即可" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.placeholder = @"此处输入密码空则没有"; tf.autocorrectionType = UITextAutocorrectionTypeNo; tf.autocapitalizationType = UITextAutocapitalizationTypeNone; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确认解压" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *pwd = ac.textFields.firstObject.text ?: @"";
        [ws doExtractPath:path password:pwd];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
    (void)name;
}
- (void)doExtractPath:(NSString *)path password:(NSString *)pwd {
    NSString *base = path.lastPathComponent;
    NSArray *exts = @[@".zip", @".7z", @".rar", @".tar", @".gz", @".tgz", @".bz2", @".xz", @".apk"];
    NSString *stem = base;
    for (int k = 0; k < 3; k++) {
        for (NSString *e in exts) if ([[stem lowercaseString] hasSuffix:e]) { stem = [stem substringToIndex:stem.length - e.length]; break; }
    }
    NSString *dest = FWUniquePath([self.currentPath stringByAppendingPathComponent:stem.length ? stem : @"解压文件"]);
    [FWHud show:@"正在解压…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char err[512] = {0}; int count = 0, r = 0;
        if (FWIsZipMagic(path)) r = fw_zip_extract_all(path.fileSystemRepresentation, dest.fileSystemRepresentation, pwd.UTF8String ?: "", &count, err, sizeof(err));
        else r = fw_archive_extract(path.fileSystemRepresentation, dest.fileSystemRepresentation, pwd.UTF8String ?: "", &count, err, sizeof(err));
        if (r != 0) [[NSFileManager defaultManager] removeItemAtPath:dest error:nil]; /* 解压失败不留下半成品目录 */
        NSString *errMsg = [NSString stringWithUTF8String:err] ?: @"密码错误或格式不支持";
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            if (r == 0) {
                [FWHud toast:[NSString stringWithFormat:@"已解压 %d 个文件到 %@", count, dest.lastPathComponent]];
                [self reloadData];
            } else {
                [self alertTitle:@"解压失败" message:errMsg];
            }
        });
    });
}

- (NSString *)tempDir {
    NSString *d = [NSTemporaryDirectory() stringByAppendingPathComponent:@"FileLabTmp"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
- (BOOL)extractEntry:(NSString *)entry fromZip:(NSString *)zipPath to:(NSString *)outPath error:(NSString **)errOut {
    FWZipList *list = NULL; char err[512] = {0};
    if (fw_zip_list(zipPath.fileSystemRepresentation, &list, err, sizeof(err)) != 0) { if (errOut) *errOut = [NSString stringWithUTF8String:err]; return NO; }
    int idx = fw_zip_find(list, entry.UTF8String);
    if (idx < 0) { fw_zip_list_free(list); if (errOut) *errOut = [NSString stringWithFormat:@"压缩包内未找到 %@", entry]; return NO; }
    uint8_t *data = NULL; size_t len = 0;
    int r = fw_zip_extract_entry_data(zipPath.fileSystemRepresentation, list, idx, "", &data, &len, err, sizeof(err));
    fw_zip_list_free(list);
    if (r != 0) { free(data); if (errOut) *errOut = [NSString stringWithUTF8String:err]; return NO; }
    NSData *d = data ? [NSData dataWithBytes:data length:len] : [NSData data];
    free(data);
    NSError *e = nil;
    if (![d writeToFile:outPath options:NSDataWritingAtomic error:&e]) { if (errOut) *errOut = e.localizedDescription ?: @"写入临时文件失败"; return NO; }
    return YES;
}
- (void)openARSCItem:(NSDictionary *)it {
    NSString *path = it[@"path"]; FWFileKind kind = [it[@"kind"] integerValue];
    NSString *tmp = [[self tempDir] stringByAppendingPathComponent:[NSString stringWithFormat:@"arsc_%u.arsc", arc4random()]];
    if (kind == FWFileKindAPK) {
        NSString *err = nil;
        if (![self extractEntry:@"resources.arsc" fromZip:path to:tmp error:&err]) { [self alertTitle:@"无法打开 ARSC" message:err ?: @"APK 内没有 resources.arsc"]; return; }
        FWARSCViewController *vc = [[FWARSCViewController alloc] initWithSourcePath:path entryName:@"resources.arsc" dataPath:tmp];
        FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
        [self presentViewController:nav animated:YES completion:nil];
    } else {
        NSData *d = [NSData dataWithContentsOfFile:path];
        if (!d) { [self alertTitle:@"无法打开" message:@"读取文件失败"]; return; }
        FWARSCViewController *vc = [[FWARSCViewController alloc] initWithSourcePath:path entryName:nil data:d];
        FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
        [self presentViewController:nav animated:YES completion:nil];
    }
}
- (void)openDEXItem:(NSDictionary *)it {
    NSString *path = it[@"path"]; FWFileKind kind = [it[@"kind"] integerValue];
    NSData *d = nil; NSString *sourcePath = nil, *entryName = nil;
    if (kind == FWFileKindAPK) {
        NSArray *names = FWZipEntryNames(path);
        NSString *entry = nil;
        for (NSString *n in names) if ([n isEqualToString:@"classes.dex"]) { entry = n; break; }
        if (!entry) for (NSString *n in names) if ([n hasPrefix:@"classes"] && [n hasSuffix:@".dex"]) { entry = n; break; }
        if (!entry) { [self alertTitle:@"DEX 编辑器" message:@"APK 内没有找到 classes.dex"]; return; }
        NSString *tmp = [[self tempDir] stringByAppendingPathComponent:[NSString stringWithFormat:@"dex_%u.dex", arc4random()]];
        NSString *err = nil;
        if (![self extractEntry:entry fromZip:path to:tmp error:&err]) { [self alertTitle:@"无法读取 DEX" message:err ?: @""]; return; }
        d = [NSData dataWithContentsOfFile:tmp]; sourcePath = path; entryName = entry;
    } else {
        d = [NSData dataWithContentsOfFile:path];
        if (kind == FWFileKindDEX) sourcePath = path;
    }
    if (!d.length) { [self alertTitle:@"无法打开 DEX" message:@"读取文件失败"]; return; }
    FWDexViewController *vc = [[FWDexViewController alloc] initWithSourcePath:sourcePath entryName:entryName data:d];
    vc.fileTitle = it[@"name"];
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)openXMLItem:(NSDictionary *)it {
    NSString *path = it[@"path"]; FWFileKind kind = [it[@"kind"] integerValue];
    if (kind == FWFileKindAPK) {
        NSString *tmp = [[self tempDir] stringByAppendingPathComponent:[NSString stringWithFormat:@"axml_%u.xml", arc4random()]];
        NSString *err = nil;
        if (![self extractEntry:@"AndroidManifest.xml" fromZip:path to:tmp error:&err]) { [self alertTitle:@"无法打开 XML" message:err ?: @"APK 内没有 AndroidManifest.xml"]; return; }
        FWAxmlViewController *vc = [[FWAxmlViewController alloc] initWithSourcePath:path entryName:@"AndroidManifest.xml" dataPath:tmp];
        FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:nav animated:YES completion:nil];
    } else {
        NSData *d = [NSData dataWithContentsOfFile:path];
        if (!d.length) { [self alertTitle:@"无法打开 XML" message:@"读取文件失败"]; return; }
        const uint8_t *hb = d.bytes;
        BOOL isBinary = d.length >= 4 && hb[0] == 0x03 && hb[1] == 0x00 && hb[2] == 0x08 && hb[3] == 0x00;
        if (!isBinary) { [self openText:path]; return; }
        FWAxmlViewController *vc = [[FWAxmlViewController alloc] initWithSourcePath:path entryName:nil data:d];
        FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:nav animated:YES completion:nil];
    }
}
- (void)openAPKBrowserForItem:(NSDictionary *)it {
    FWAPKBrowserViewController *vc = [[FWAPKBrowserViewController alloc] initWithAPKPath:it[@"path"] dirPrefix:@""];
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)signAPKItem:(NSDictionary *)it {
    FWSignViewController *vc = [[FWSignViewController alloc] initWithAPKPath:it[@"path"]];
    __weak typeof(self) ws = self;
    vc.onSigned = ^{ [ws reloadData]; };
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)openHex:(NSString *)path {
    FWHexViewController *vc = [[FWHexViewController alloc] initWithPath:path];
    __weak typeof(self) ws = self;
    vc.onSaved = ^{ [ws reloadData]; };
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)openText:(NSString *)path {
    FWTextViewController *vc = [[FWTextViewController alloc] initWithPath:path];
    __weak typeof(self) ws = self;
    vc.onSaved = ^{ [ws reloadData]; };
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)previewItem:(NSDictionary *)it {
    UIImage *img = [UIImage imageWithContentsOfFile:it[@"path"]];
    if (!img) { [self alertTitle:@"无法预览" message:@"无法解码这张图片"]; return; }
    FWImagePreviewVC *vc = [FWImagePreviewVC new]; vc.image = img;
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)playMediaItem:(NSDictionary *)it {
    NSString *path = it[@"path"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [self alertTitle:@"无法预览" message:@"文件不存在或已被删除"]; return;
    }
    BOOL isVideo = ([it[@"kind"] integerValue] == FWFileKindVideo);
    FWMediaPlayerVC *vc = [[FWMediaPlayerVC alloc] initWithPath:path isVideo:isVideo];
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)packAPKItem:(NSDictionary *)it {
    NSString *path = it[@"path"]; BOOL isDir = [it[@"isDir"] boolValue];
    NSString *outPath;
    if (isDir) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingPathComponent:@"AndroidManifest.xml"]]) {
            [self alertTitle:@"无法打包 APK" message:@"文件夹内没有 AndroidManifest.xml，不是解包后的 APK 目录结构"]; return;
        }
        outPath = FWUniquePath([self.currentPath stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.apk", it[@"name"]]]);
    } else {
        NSString *name = it[@"name"];
        NSString *stem = name.pathExtension.length ? [name stringByDeletingPathExtension] : name;
        outPath = FWUniquePath([self.currentPath stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_打包.apk", stem]]);
    }
    [FWHud show:@"正在打包 APK…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char err[512] = {0}; int r;
        if (isDir) r = fw_zip_pack_folder(path.fileSystemRepresentation, outPath.fileSystemRepresentation, 1, err, sizeof(err));
        else r = fw_zip_copy_rebuild(path.fileSystemRepresentation, outPath.fileSystemRepresentation, err, sizeof(err));
        NSString *errMsg = [NSString stringWithUTF8String:err] ?: @"未知错误";
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            if (r == 0) { [self alertTitle:@"打包完成" message:[NSString stringWithFormat:@"已生成：%@", outPath.lastPathComponent]]; [self reloadData]; }
            else [self alertTitle:@"打包失败" message:errMsg];
        });
    });
}
- (void)packIPAItem:(NSDictionary *)it {
    NSString *path = it[@"path"];
    NSString *payload = [path stringByAppendingPathComponent:@"Payload"];
    NSArray *apps = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:payload error:nil];
    BOOL hasApp = NO;
    for (NSString *n in apps) if ([n.pathExtension.lowercaseString isEqualToString:@"app"]) hasApp = YES;
    if (!hasApp) { [self alertTitle:@"无法打包 IPA" message:@"Payload 目录内没有 .app"]; return; }
    NSString *outPath = FWUniquePath([self.currentPath stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.ipa", it[@"name"]]]);
    [FWHud show:@"正在打包 IPA…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char err[512] = {0}; int r = fw_zip_pack_folder(path.fileSystemRepresentation, outPath.fileSystemRepresentation, 0, err, sizeof(err));
        NSString *errMsg = [NSString stringWithUTF8String:err] ?: @"未知错误";
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            if (r == 0) { [self alertTitle:@"打包完成" message:[NSString stringWithFormat:@"已生成：%@", outPath.lastPathComponent]]; [self reloadData]; }
            else [self alertTitle:@"打包失败" message:errMsg];
        });
    });
}
- (void)renameItem:(NSDictionary *)it {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"重命名" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.text = it[@"name"]; tf.clearButtonMode = UITextFieldViewModeWhileEditing; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *nn = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!nn.length || [nn isEqualToString:@"."] || [nn isEqualToString:@".."] || [nn containsString:@"/"] || [nn containsString:@"\\"] || [nn containsString:@":"]) { [ws alertTitle:@"名称无效" message:@"名称不能为空，不能包含 /、\\ 或 :，也不能是 . 或 .."]; return; }
        if ([nn isEqualToString:it[@"name"]]) return;
        NSString *dest = [ws.currentPath stringByAppendingPathComponent:nn];
        if ([[NSFileManager defaultManager] fileExistsAtPath:dest]) { [ws alertTitle:@"重命名失败" message:@"当前文件夹已存在同名文件或文件夹"]; return; }
        NSError *err = nil;
        if (![[NSFileManager defaultManager] moveItemAtPath:it[@"path"] toPath:dest error:&err]) [ws alertTitle:@"重命名失败" message:err.localizedDescription ?: @""];
        else { [ws reloadData]; [FWHud toast:@"已重命名"]; }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)confirmDeleteItems:(NSArray<NSDictionary *> *)items {
    if (!items.count) return;
    NSString *msg = items.count == 1 ? [NSString stringWithFormat:@"确定永久删除「%@」吗？此操作无法撤销。", items.firstObject[@"name"]]
                                     : [NSString stringWithFormat:@"确定永久删除这 %lu 个项目吗？此操作无法撤销。", (unsigned long)items.count];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"删除确认" message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        NSFileManager *fm = [NSFileManager defaultManager]; NSError *lastErr = nil; NSInteger n = 0;
        for (NSDictionary *it in items) {
            NSError *err = nil;
            if ([fm removeItemAtPath:it[@"path"] error:&err]) { n++; [ws.selectedPaths removeObject:it[@"path"]]; }
            else lastErr = err;
        }
        [ws reloadData];
        if (lastErr) [ws alertTitle:@"部分删除失败" message:lastErr.localizedDescription ?: @""];
        else [FWHud toast:[NSString stringWithFormat:@"已删除 %ld 个项目", (long)n]];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)sharePaths:(NSArray<NSString *> *)paths {
    if (!paths.count) return;
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *p in paths) [urls addObject:[NSURL fileURLWithPath:p]];
    UIActivityViewController *av = [[UIActivityViewController alloc] initWithActivityItems:urls applicationActivities:nil];
    if (av.popoverPresentationController) {
        av.popoverPresentationController.sourceView = self.view;
        av.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2, 1, 1);
    }
    [self presentViewController:av animated:YES completion:nil];
}
@end

@implementation FWRootViewController (Table)
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.items.count; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section { return nil; }
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section { return 0.01; }
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section { return 0.01; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    FWFileCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell" forIndexPath:indexPath];
    NSDictionary *it = self.items[indexPath.row];
    FWFileKind kind = [it[@"kind"] integerValue];
    cell.backgroundColor = FWThemeCellBackground();
    cell.nameLabel.textColor = FWThemeTextColor();
    cell.nameLabel.font = FWThemeNameFont();
    cell.detailLabel.textColor = FWThemeSubTextColor();
    cell.infoBtn.tintColor = FWThemeAccentColor();
    cell.nameLabel.text = it[@"name"];
    BOOL isDir = [it[@"isDir"] boolValue];
    NSString *detail;
    if (isDir) detail = [NSString stringWithFormat:@"文件夹 · 修改于 %@ · ⓘ/长按可重命名、压缩、删除", FWDateString(it[@"date"])];
    else detail = [NSString stringWithFormat:@"%@ · %@ · %@", it[@"kindLabel"], FWHumanSize([it[@"size"] unsignedLongLongValue]), FWDateString(it[@"date"])];
    cell.detailLabel.text = detail;
    cell.iconBg.hidden = YES;
    cell.iconView.image = FWFileIconImage(kind, it[@"name"], 46);
    cell.thumbView.hidden = YES; cell.iconView.hidden = NO;
    if (kind == FWFileKindImage || kind == FWFileKindAPK || kind == FWFileKindIPA) {
        NSString *p = it[@"path"];
        UIImage *cached = self.thumbCache[p];
        if (!cached && (kind == FWFileKindAPK || kind == FWFileKindIPA)) {
            /* 先看磁盘里有没有上次提取好的图标：有就直接显示，不用每次启动重新解析 APK/IPA */
            cached = FWLoadCachedAppIcon(p);
            if (cached) {
                self.thumbCache[p] = cached;
                NSDate *mt = [[NSFileManager defaultManager] attributesOfItemAtPath:p error:nil][NSFileModificationDate];
                self.thumbDates[p] = mt ?: [NSDate date];
            }
        }
        if (cached) { cell.thumbView.image = cached; cell.thumbView.hidden = NO; cell.iconBg.hidden = YES; cell.iconView.hidden = YES; }
        else {
            cell.thumbView.image = nil;
            if (![self.thumbLoading containsObject:p]) {
                [self.thumbLoading addObject:p];
                FWFileKind fk = kind;
                __weak typeof(self) ws = self;
                /* 图片缩略图用并发队列；APK/IPA 图标解析比较吃内存，用串行队列逐个来，避免多个大包同时解压内存飙高导致失败 */
                dispatch_queue_t q = (fk == FWFileKindImage) ? dispatch_get_global_queue(QOS_CLASS_UTILITY, 0) : FWAppIconQueue();
                dispatch_async(q, ^{
                    @autoreleasepool {
                        UIImage *th = nil;
                        if (fk == FWFileKindImage) th = FWImageFileThumbnail(p, 92);
                        else {
                            UIImage *img = (fk == FWFileKindAPK) ? FWExtractAPKIcon(p) : FWExtractIPAIcon(p);
                            if (img) th = FWMakeThumbnail(img, 138, YES);
                            if (th) FWSaveCachedAppIcon(p, th);
                        }
                        dispatch_async(dispatch_get_main_queue(), ^{
                            __strong typeof(ws) ss = ws;
                            if (!ss) return;
                            [ss.thumbLoading removeObject:p];
                            if (!th) {
                                /* 少数情况下后台解码会偶发失败：自动重试一次，而不是让这个图标永远停留在默认图标 */
                                NSInteger tries = [ss.thumbRetries[p] integerValue];
                                if (tries < 1) {
                                    ss.thumbRetries[p] = @(tries + 1);
                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                        [ss retryIconForPath:p];
                                    });
                                }
                                return;
                            }
                            [ss.thumbRetries removeObjectForKey:p];
                            ss.thumbCache[p] = th;
                            NSDate *mt = [[NSFileManager defaultManager] attributesOfItemAtPath:p error:nil][NSFileModificationDate];
                            ss.thumbDates[p] = mt ?: [NSDate date];
                            /* 不依赖 visibleCells / indexPathForCell 去猜哪个 cell 对应这个图标：
                               统一合并到下一次主循环 reloadData，让所有可见行都从缓存重新取图，首次布局/切换风格/过滤时都不会漏刷 */
                            [ss scheduleIconRefresh];
                        });
                    }
                });
            }
        }
    } else cell.thumbView.image = nil;
    BOOL sel = [self.selectedPaths containsObject:it[@"path"]];
    cell.accessoryType = (self.selecting && sel) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.tintColor = FWColor(0x2B98EA, 1);
    __weak typeof(self) ws = self;
    cell.onInfo = ^{ [ws showActionsForItem:it]; };
    return cell;
}
- (void)retryIconForPath:(NSString *)pid {
    NSArray<NSIndexPath *> *vis = self.tableView.indexPathsForVisibleRows;
    NSMutableArray<NSIndexPath *> *rows = [NSMutableArray array];
    for (NSIndexPath *ip in vis) {
        if (ip.row < (NSInteger)self.items.count && [self.items[ip.row][@"path"] isEqualToString:pid]) [rows addObject:ip];
    }
    if (rows.count) [self.tableView reloadRowsAtIndexPaths:rows withRowAnimation:UITableViewRowAnimationNone];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self.view endEditing:YES];
    NSDictionary *it = self.items[indexPath.row];
    if (self.selecting) {
        if ([self.selectedPaths containsObject:it[@"path"]]) [self.selectedPaths removeObject:it[@"path"]];
        else [self.selectedPaths addObject:it[@"path"]];
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    if ([it[@"isDir"] boolValue]) [self enterFolder:it];
    else if ([it[@"kind"] integerValue] == FWFileKindAPK || [it[@"kind"] integerValue] == FWFileKindIPA) [self openAPKBrowserForItem:it];
    else [self showActionsForItem:it];
}
- (void)rootLongPressed:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan || self.selecting) return;
    CGPoint pt = [g locationInView:self.tableView];
    NSIndexPath *ip = [self.tableView indexPathForRowAtPoint:pt];
    if (!ip || ip.row >= (NSInteger)self.items.count) return;
    [self showActionsForItem:self.items[ip.row]];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *it = self.items[indexPath.row];
    __weak typeof(self) ws = self;
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"删除" handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)){
        [ws confirmDeleteItems:@[it]]; done(YES);
    }];
    UIContextualAction *info = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"详情" handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)){
        [ws showActionsForItem:it]; done(YES);
    }];
    UIContextualAction *ren = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"重命名" handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)){
        [ws renameItem:it]; done(YES);
    }];
    ren.backgroundColor = FWColor(0xF5A623, 1);
    info.backgroundColor = FWColor(0x2B98EA, 1);
    return [UISwipeActionsConfiguration configurationWithActions:@[del, ren, info]];
}
@end
