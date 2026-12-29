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

#pragma mark - APK Internal Browser

static FWFileKind FWZipEntryKind(NSString *full) {
    NSString *name = full.lastPathComponent;
    NSString *ext = name.pathExtension.lowercaseString;
    if ([name isEqualToString:@"resources.arsc"] || [ext isEqualToString:@"arsc"]) return FWFileKindARSC;
    if ([ext isEqualToString:@"dex"]) return FWFileKindDEX;
    if ([@[@"png",@"jpg",@"jpeg",@"gif",@"webp",@"heic",@"heif",@"bmp",@"tiff",@"tif"] containsObject:ext]) return FWFileKindImage;
    if ([@[@"mp3",@"m4a",@"m4b",@"aac",@"wav",@"wave",@"aif",@"aiff",@"caf",@"flac",@"alac",@"mp2",@"ac3",@"amr",@"ogg",@"oga",@"opus"] containsObject:ext]) return FWFileKindAudio;
    if ([@[@"mp4",@"m4v",@"mov",@"qt",@"3gp",@"3g2",@"mkv",@"webm",@"flv",@"avi"] containsObject:ext]) return FWFileKindVideo;
    if ([ext isEqualToString:@"xml"]) return FWFileKindXML;
    if ([@[@"txt",@"json",@"md",@"log",@"java",@"kt",@"smali",@"c",@"h",@"mm",@"py",@"js",@"html",@"css",@"conf",@"ini",@"csv",@"yaml",@"yml",@"gradle",@"properties",@"sh",@"version",@"mf",@"sf"] containsObject:ext]) return FWFileKindText;
    if ([name isEqualToString:@"MANIFEST.MF"]) return FWFileKindText;
    return FWFileKindOther;
}

typedef struct {
    const char *exact; size_t exactLen;
    const char *prefix; size_t prefixLen;
    const char **names; size_t *nameLens; size_t nameCount;
} FWVirtualSkipCtx;
static int FWVirtualSkipCB(const char *name, void *ctx) {
    if (!name || !ctx) return 0;
    FWVirtualSkipCtx *c = (FWVirtualSkipCtx *)ctx;
    size_t nlen = strlen(name);
    if (c->exact && c->exactLen && nlen == c->exactLen && strncmp(name, c->exact, c->exactLen) == 0) return 1;
    for (size_t i = 0; i < c->nameCount; i++) {
        if (c->names && c->nameLens && nlen == c->nameLens[i] && strncmp(name, c->names[i], nlen) == 0) return 1;
    }
    if (c->prefix && c->prefixLen && strncmp(name, c->prefix, c->prefixLen) == 0) return 1;
    return 0;
}

@interface FWAPKBrowserViewController () <UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate>
@property (nonatomic, copy) NSString *apkPath;
@property (nonatomic, copy) NSString *dirPrefix;
@property (nonatomic, strong) NSArray<NSDictionary *> *entries;
@property (nonatomic, strong) NSSet<NSString *> *dirSet;
@property (nonatomic, copy) NSString *loadError;
@property (nonatomic, strong) NSArray<NSDictionary *> *items;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UILabel *crumbLabel;
- (void)openXML:(NSString *)entry;
@end

@implementation FWAPKBrowserViewController
- (instancetype)initWithAPKPath:(NSString *)apkPath dirPrefix:(NSString *)dirPrefix {
    self = [super initWithNibName:nil bundle:nil];
    if (self) { _apkPath = [apkPath copy]; _dirPrefix = [dirPrefix copy] ?: @""; }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = FWThemeBackground();
    self.title = self.dirPrefix.length ? self.dirPrefix.lastPathComponent : self.apkPath.lastPathComponent;
    if (!self.dirPrefix.length) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeTapped)];
    }
    UIBarButtonItem *plusItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(plusTapped)];
    if (self.isIPA) {
        self.navigationItem.rightBarButtonItems = @[plusItem];
    } else {
        UIBarButtonItem *signItem = [[UIBarButtonItem alloc] initWithTitle:@"签名" style:UIBarButtonItemStyleDone target:self action:@selector(signTapped)];
        self.navigationItem.rightBarButtonItems = @[signItem, plusItem];
    }
    FWApplyNavAppearance(self.navigationController);

    self.crumbLabel = [UILabel new];
    self.crumbLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    self.crumbLabel.textColor = FWThemeSubTextColor();
    self.crumbLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [self.view addSubview:self.crumbLabel];

    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.table.backgroundColor = FWCurrentTheme() == FWUIThemeJSON ? FWThemeBackground() : UIColor.clearColor;
    self.table.dataSource = self; self.table.delegate = self;
    self.table.rowHeight = 68; self.table.estimatedRowHeight = 68;
    self.table.separatorInset = UIEdgeInsetsMake(0, 72, 0, 16);
    self.table.separatorColor = FWThemeSeparatorColor();
    self.table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.table.contentInset = UIEdgeInsetsMake(0, 0, 20, 0);
    [self.table registerClass:[FWFileCell class] forCellReuseIdentifier:@"apkcell"];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(tableLongPressed:)];
    lp.minimumPressDuration = 0.45;
    [self.table addGestureRecognizer:lp];
    [self.view addSubview:self.table];
    [self loadEntries];
}
- (BOOL)isIPA {
    return [self.apkPath.pathExtension.lowercaseString isEqualToString:@"ipa"];
}
- (void)plusTapped {
    __weak typeof(self) ws = self;
    [FWActionPanel showTitle:@"添加到当前目录" subtitle:self.dirPrefix.length ? self.dirPrefix : self.apkPath.lastPathComponent actions:@[
        @{@"title": @"导入文件", @"handler": ^{ [ws importFiles]; }},
        @{@"title": @"导入文件夹", @"handler": ^{ [ws importFolder]; }},
        @{@"title": @"新建文件夹", @"handler": ^{ [ws createFolder]; }},
        @{@"title": @"新建文件", @"handler": ^{ [ws createFile]; }},
        @{@"title": @"取消", @"handler": ^{}}
    ]];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bottom = self.view.safeAreaInsets.bottom;
    self.crumbLabel.frame = CGRectMake(20, top + 4, w - 40, 22);
    self.table.frame = CGRectMake(0, top + 28, w, MAX(0, h - top - 28 - bottom));
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.isViewLoaded) [self loadEntries];
}
- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:^{
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    }];
}
- (void)signTapped {
    FWSignViewController *vc = [[FWSignViewController alloc] initWithAPKPath:self.apkPath];
    __weak typeof(self) ws = self;
    vc.onSigned = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
        [ws loadEntries];
    };
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)loadEntries {
    NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
    NSMutableSet<NSString *> *dirs = [NSMutableSet set];
    FWZipList *list = NULL; char err[512] = {0};
    BOOL ok = NO;
    if (fw_zip_list(self.apkPath.fileSystemRepresentation, &list, err, sizeof(err)) == 0) {
        ok = YES;
        for (int i = 0; i < list->count; i++) {
            FWZipEntry *e = &list->entries[i];
            if (!e->name || !e->name[0]) continue;
            NSString *full = [NSString stringWithUTF8String:e->name];
            if (!full.length) continue;
            BOOL isDir = e->is_dir || [full hasSuffix:@"/"];
            while ([full hasSuffix:@"/"]) full = [full substringToIndex:full.length - 1];
            while ([full hasPrefix:@"/"]) full = [full substringFromIndex:1];
            if (!full.length) continue;
            NSArray<NSString *> *comps = [full componentsSeparatedByString:@"/"];
            NSUInteger maxK = isDir ? comps.count : (comps.count > 0 ? comps.count - 1 : 0);
            NSMutableString *acc = [NSMutableString string];
            for (NSUInteger k = 0; k < maxK; k++) {
                if (k) [acc appendString:@"/"];
                [acc appendString:comps[k]];
                if (acc.length) [dirs addObject:[acc copy]];
            }
            if (!isDir) {
                FWFileKind kind = FWZipEntryKind(full);
                [files addObject:@{@"full": full, @"isDir": @NO, @"size": @(e->usize),
                                   @"method": @(e->method), @"kind": @(kind)}];
            }
        }
        fw_zip_list_free(list);
    }
    self.entries = files;
    self.dirSet = dirs;
    self.loadError = ok ? nil : ([NSString stringWithUTF8String:err] ?: @"读取 APK 目录失败");
    [self reloadItems];
}
- (void)reloadItems {
    NSMutableArray<NSDictionary *> *arr = [NSMutableArray array];
    NSString *pref = self.dirPrefix.length ? [self.dirPrefix stringByAppendingString:@"/"] : @"";
    /* 注意：Foundation 里 [str hasPrefix:@""] 返回 NO，根目录 pref 为空时不能直接用 hasPrefix 过滤，否则根目录永远是 0 项 */
    for (NSString *d in self.dirSet) {
        if (pref.length && ![d hasPrefix:pref]) continue;
        NSString *rem = pref.length ? [d substringFromIndex:pref.length] : d;
        if (!rem.length || [rem containsString:@"/"]) continue;
        [arr addObject:@{@"isDir": @YES, @"name": rem, @"full": d, @"kind": @(FWFileKindFolder)}];
    }
    for (NSDictionary *f in self.entries) {
        NSString *full = f[@"full"];
        if (pref.length && ![full hasPrefix:pref]) continue;
        NSString *rem = pref.length ? [full substringFromIndex:pref.length] : full;
        if (!rem.length || [rem containsString:@"/"]) continue;
        NSMutableDictionary *m = [f mutableCopy];
        m[@"name"] = rem;
        [arr addObject:m];
    }
    [arr sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL ad = [a[@"isDir"] boolValue], bd = [b[@"isDir"] boolValue];
        if (ad != bd) return ad ? NSOrderedAscending : NSOrderedDescending;
        return [(NSString *)a[@"name"] localizedStandardCompare:(NSString *)b[@"name"]];
    }];
    self.items = arr;
    NSString *pathLabel = self.dirPrefix.length
        ? [NSString stringWithFormat:@"%@/%@", self.apkPath.lastPathComponent, self.dirPrefix]
        : [NSString stringWithFormat:@"%@ · 未解压直接浏览，点按进入/修改，长按或 ⓘ 可编辑", self.apkPath.lastPathComponent];
    if (self.loadError.length && !self.dirPrefix.length) {
        self.crumbLabel.text = [NSString stringWithFormat:@"%@ · 读取失败：%@", self.apkPath.lastPathComponent, self.loadError];
    } else {
        self.crumbLabel.text = [NSString stringWithFormat:@"%@（%lu 项）", pathLabel, (unsigned long)arr.count];
    }
    [self.table reloadData];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)self.items.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    FWFileCell *cell = [tableView dequeueReusableCellWithIdentifier:@"apkcell" forIndexPath:indexPath];
    NSDictionary *it = self.items[indexPath.row];
    FWFileKind kind = [it[@"kind"] integerValue];
    BOOL isDir = [it[@"isDir"] boolValue];
    cell.hideInfo = NO;
    cell.backgroundColor = FWThemeCellBackground();
    cell.nameLabel.textColor = FWThemeTextColor();
    cell.nameLabel.font = FWThemeNameFont();
    cell.detailLabel.textColor = FWThemeSubTextColor();
    cell.infoBtn.tintColor = FWThemeAccentColor();
    cell.nameLabel.text = it[@"name"];
    cell.detailLabel.text = isDir ? @"文件夹 · 点按进入，ⓘ 可重命名/压缩/删除"
        : [NSString stringWithFormat:@"%@ · %@", FWKindLabel(kind), FWHumanSize([it[@"size"] unsignedLongLongValue])];
    cell.iconBg.hidden = YES; cell.iconView.hidden = NO;
    cell.iconView.image = FWFileIconImage(kind, it[@"name"], 46);
    cell.thumbView.hidden = YES; cell.thumbView.image = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    __weak typeof(self) ws = self;
    cell.onInfo = ^{ [ws showActionsForEntry:it]; };
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *it = self.items[indexPath.row];
    if ([it[@"isDir"] boolValue]) {
        FWAPKBrowserViewController *child = [[FWAPKBrowserViewController alloc] initWithAPKPath:self.apkPath dirPrefix:it[@"full"]];
        [self.navigationController pushViewController:child animated:YES];
        return;
    }
    [self showActionsForEntry:it];
}
- (void)tableLongPressed:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [g locationInView:self.table];
    NSIndexPath *ip = [self.table indexPathForRowAtPoint:pt];
    if (!ip || ip.row >= (NSInteger)self.items.count) return;
    [self showActionsForEntry:self.items[ip.row]];
}
- (void)showActionsForEntry:(NSDictionary *)it {
    NSString *full = it[@"full"];
    FWFileKind kind = [it[@"kind"] integerValue];
    NSMutableArray *acts = [NSMutableArray array];
    __weak typeof(self) ws = self;
    if ([it[@"isDir"] boolValue]) {
        [acts addObject:@{@"title": @"打开文件夹", @"handler": ^{
            FWAPKBrowserViewController *child = [[FWAPKBrowserViewController alloc] initWithAPKPath:ws.apkPath dirPrefix:full];
            [ws.navigationController pushViewController:child animated:YES];
        }}];
        [acts addObject:@{@"title": @"压缩为 ZIP（存入当前目录）", @"handler": ^{ [ws compressFolderEntry:full]; }}];
        [acts addObject:@{@"title": @"导出文件夹到 Documents（ZIP）", @"handler": ^{ [ws exportFolderEntry:full]; }}];
        [acts addObject:@{@"title": @"重命名文件夹", @"handler": ^{ [ws renameFolderEntry:full]; }}];
        [acts addObject:@{@"title": @"删除文件夹", @"destructive": @YES, @"handler": ^{ [ws deleteFolderEntry:full]; }}];
        [acts addObject:@{@"title": @"取消", @"handler": ^{}}];
        NSString *sub = [NSString stringWithFormat:@"%@ 内文件夹 · 可压缩/重命名/删除", ws.apkPath.lastPathComponent];
        [FWActionPanel showTitle:it[@"name"] subtitle:sub actions:acts];
        return;
    }
    if (kind == FWFileKindARSC) {
        [acts addObject:@{@"title": @"ARSC 编辑器", @"handler": ^{ [ws openARSC:full]; }}];
    } else if (kind == FWFileKindDEX) {
        [acts addObject:@{@"title": @"DEX 编辑器", @"handler": ^{ [ws openDEX:full]; }}];
    } else if (kind == FWFileKindXML) {
        NSData *head = FWZipEntryData(self.apkPath, full);
        const uint8_t *hb = head.bytes;
        BOOL isBinaryAXML = head.length >= 4 && hb[0] == 0x03 && hb[1] == 0x00 && hb[2] == 0x08 && hb[3] == 0x00;
        if (isBinaryAXML) [acts addObject:@{@"title": @"XML 编辑器（二进制 AXML）", @"handler": ^{ [ws openXML:full]; }}];
    } else if (kind == FWFileKindImage) {
        [acts addObject:@{@"title": @"图片预览", @"handler": ^{ [ws previewImage:full]; }}];
    } else if (kind == FWFileKindAudio) {
        [acts addObject:@{@"title": @"音乐预览", @"handler": ^{ [ws playMedia:full isVideo:NO]; }}];
    } else if (kind == FWFileKindVideo) {
        [acts addObject:@{@"title": @"视频预览", @"handler": ^{ [ws playMedia:full isVideo:YES]; }}];
    }
    /* 与主文件列表保持一致：APK 内任何文件都同时提供文本编辑器、十六进制修改、导出和分享，
       不再出现“某类文件只能预览/只能用十六进制”而改不了文本的情况 */
    if ([ws entryLooksLikeArchive:full]) {
        [acts addObject:@{@"title": @"解压到当前目录（覆盖同名文件）", @"handler": ^{ [ws promptExtractEntry:full]; }}];
    }
    [acts addObject:@{@"title": @"压缩为 ZIP（存入当前目录）", @"handler": ^{ [ws compressEntry:full]; }}];
    [acts addObject:@{@"title": @"文本编辑器", @"handler": ^{ [ws openText:full]; }}];
    [acts addObject:@{@"title": @"十六进制编辑", @"handler": ^{ [ws openHex:full]; }}];
    [acts addObject:@{@"title": @"重命名", @"handler": ^{ [ws renameEntry:full]; }}];
    [acts addObject:@{@"title": @"删除文件", @"destructive": @YES, @"handler": ^{ [ws confirmDeleteEntry:full]; }}];
    [acts addObject:@{@"title": @"导出到 Documents", @"handler": ^{ [ws exportEntry:full]; }}];
    [acts addObject:@{@"title": @"分享", @"handler": ^{ [ws shareEntry:full]; }}];
    [acts addObject:@{@"title": @"取消", @"handler": ^{}}];
    NSString *sub = [NSString stringWithFormat:@"APK 内文件 · %@ · %@", FWKindLabel(kind), FWHumanSize([it[@"size"] unsignedLongLongValue])];
    [FWActionPanel showTitle:it[@"name"] subtitle:sub actions:acts];
}
- (void)alertTitle:(NSString *)title message:(NSString *)msg {
    FWShowAlertOn(self, title, msg, 0);
}
- (void)presentEditorVC:(UIViewController *)vc {
    FWNavVC *nav = [[FWNavVC alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}
- (NSString *)tmpFileForEntry:(NSString *)entry error:(NSString **)errOut {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"FileLabTmp"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *name = entry.lastPathComponent;
    if (!name.length) name = @"entry.bin";
    NSString *tmp = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"apk_%u_%@", arc4random(), name]];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    if (!FWExtractEntryToFile(self.apkPath, entry, tmp, errOut)) return nil;
    return tmp;
}
- (BOOL)shouldStoreEntry:(NSString *)entry {
    if ([entry isEqualToString:@"resources.arsc"] || [entry.lowercaseString hasSuffix:@".so"]) return YES;
    for (NSDictionary *f in self.entries) {
        if ([f[@"full"] isEqualToString:entry]) return [f[@"method"] integerValue] == 0;
    }
    return NO;
}
- (NSString *)fullNameInDir:(NSString *)dir forName:(NSString *)name {
    return dir.length ? [dir stringByAppendingFormat:@"/%@", name] : name;
}
- (BOOL)virtualExistsFull:(NSString *)full extraReserved:(NSSet<NSString *> *)reserved {
    if (!full.length) return YES;
    if ([reserved containsObject:full]) return YES;
    if ([self.dirSet containsObject:full]) return YES;
    for (NSDictionary *f in self.entries) if ([f[@"full"] isEqualToString:full]) return YES;
    return NO;
}
- (NSString *)uniqueVirtualFullInDir:(NSString *)dir forName:(NSString *)name isDir:(BOOL)isDir reserved:(NSSet<NSString *> *)reserved {
    NSString *stem = name, *ext = @"";
    if (!isDir) {
        NSString *e = name.pathExtension;
        if (e.length && name.length > e.length + 1) {
            ext = [@"." stringByAppendingString:e];
            stem = [name substringToIndex:name.length - ext.length];
        }
    }
    for (int i = 0; i < 2000; i++) {
        NSString *cand = i == 0 ? name : [stem stringByAppendingFormat:@" (%d)%@", i, ext];
        NSString *full = [self fullNameInDir:dir forName:cand];
        if (![self virtualExistsFull:full extraReserved:reserved]) return full;
    }
    return [self fullNameInDir:dir forName:[NSString stringWithFormat:@"%@_%u%@", stem, arc4random(), ext]];
}
- (BOOL)applyVirtualAdditions:(NSArray<NSDictionary *> *)additions skipExact:(NSString *)skipExact skipPrefix:(NSString *)skipPrefix error:(NSString **)errOut {
    return [self applyVirtualAdditions:additions skipNames:nil skipExact:skipExact skipPrefix:skipPrefix error:errOut];
}
- (BOOL)applyVirtualAdditions:(NSArray<NSDictionary *> *)additions skipNames:(NSArray<NSString *> *)skipNames skipExact:(NSString *)skipExact skipPrefix:(NSString *)skipPrefix error:(NSString **)errOut {
    NSString *tmpZip = [self.apkPath stringByAppendingString:@".fwtmp.zip"];
    [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
    NSUInteger n = additions.count;
    const char **names = NULL; const uint8_t **datas = NULL; size_t *lens = NULL; int *stores = NULL;
    NSMutableArray<NSData *> *keep = [NSMutableArray arrayWithCapacity:n];
    if (n > 0) {
        names = (const char **)calloc(n, sizeof(char *));
        datas = (const uint8_t **)calloc(n, sizeof(uint8_t *));
        lens = (size_t *)calloc(n, sizeof(size_t));
        stores = (int *)calloc(n, sizeof(int));
        if (!names || !datas || !lens || !stores) {
            free(names); free(datas); free(lens); free(stores);
            if (errOut) *errOut = @"内存不足";
            return NO;
        }
        for (NSUInteger i = 0; i < n; i++) {
            NSDictionary *a = additions[i];
            NSString *nm = a[@"name"] ?: @"";
            NSData *d = [a[@"data"] isKindOfClass:[NSData class]] ? a[@"data"] : [NSData data];
            [keep addObject:d];
            names[i] = nm.UTF8String;
            datas[i] = (const uint8_t *)d.bytes;
            lens[i] = d.length;
            stores[i] = [a[@"store"] boolValue] ? 1 : 0;
        }
    }
    FWVirtualSkipCtx ctx; memset(&ctx, 0, sizeof(ctx));
    NSString *ex = skipExact.length ? [skipExact copy] : nil;
    NSString *px = skipPrefix.length ? [skipPrefix copy] : nil;
    if (ex) { ctx.exact = ex.UTF8String; ctx.exactLen = strlen(ctx.exact); }
    if (px) { ctx.prefix = px.UTF8String; ctx.prefixLen = strlen(ctx.prefix); }
    NSUInteger sn = skipNames.count;
    const char **snPtrs = NULL; size_t *snLens = NULL;
    if (sn > 0) {
        snPtrs = (const char **)calloc(sn, sizeof(char *));
        snLens = (size_t *)calloc(sn, sizeof(size_t));
        for (NSUInteger i = 0; i < sn; i++) {
            NSString *snName = skipNames[i];
            snPtrs[i] = snName.UTF8String;
            snLens[i] = snPtrs[i] ? strlen(snPtrs[i]) : 0;
        }
        ctx.names = snPtrs; ctx.nameLens = snLens; ctx.nameCount = sn;
    }
    char err[512] = {0};
    int r = fw_zip_repack(self.apkPath.fileSystemRepresentation, tmpZip.fileSystemRepresentation,
                          names, datas, lens, stores, (int)n,
                          (ex || px || sn > 0) ? FWVirtualSkipCB : NULL, &ctx, err, sizeof(err));
    free(snPtrs); free(snLens);
    free(names); free(datas); free(lens); free(stores);
    (void)keep;
    if (r == 0) {
        NSString *repErr = nil;
        if (!FWAtomicReplacePath(self.apkPath, tmpZip, &repErr)) {
            r = -1;
            snprintf(err, sizeof(err), "%s", repErr.UTF8String ?: "替换文件失败");
            [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
        }
    } else {
        [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
    }
    if (r != 0 && errOut) *errOut = [NSString stringWithUTF8String:err] ?: @"操作失败";
    return r == 0;
}
- (void)finishVirtualOp:(BOOL)ok error:(NSString *)errMsg toast:(NSString *)toast {
    [FWHud hide];
    if (ok) {
        if (toast.length) [FWHud toast:toast];
        [self loadEntries];
    } else {
        [self alertTitle:@"操作失败" message:errMsg.length ? errMsg : @"未知错误"];
    }
}
- (void)createFolder {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"新建文件夹" message:[NSString stringWithFormat:@"在 %@ 内创建文件夹", self.apkPath.lastPathComponent] preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.placeholder = @"文件夹名称"; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"创建" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *name = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!name.length) return;
        if ([name isEqualToString:@"."] || [name isEqualToString:@".."] || [name containsString:@"/"] || [name containsString:@"\\"] || [name containsString:@":"]) { [ws alertTitle:@"名称无效" message:@"文件夹名称不能包含 /、\\ 或 :，也不能是 . 或 .."]; return; }
        NSString *full = [ws fullNameInDir:ws.dirPrefix forName:name];
        if ([ws virtualExistsFull:full extraReserved:nil]) { [ws alertTitle:@"创建失败" message:@"当前目录已存在同名文件或文件夹"]; return; }
        NSArray *adds = @[@{@"name":[full stringByAppendingString:@"/"], @"data":[NSData data], @"store":@YES}];
        [FWHud show:@"正在创建文件夹…"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *err = nil;
            BOOL ok = [ws applyVirtualAdditions:adds skipExact:nil skipPrefix:nil error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{ [ws finishVirtualOp:ok error:err toast:@"文件夹已创建"]; });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)createFile {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"新建文件" message:[NSString stringWithFormat:@"在 %@ 内创建空文件", self.apkPath.lastPathComponent] preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.placeholder = @"文件名（例如 note.txt）"; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"创建" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *name = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!name.length) return;
        if ([name isEqualToString:@"."] || [name isEqualToString:@".."] || [name containsString:@"/"] || [name containsString:@"\\"] || [name containsString:@":"]) { [ws alertTitle:@"名称无效" message:@"文件名不能包含 /、\\ 或 :，也不能是 . 或 .."]; return; }
        NSString *full = [ws fullNameInDir:ws.dirPrefix forName:name];
        if ([ws virtualExistsFull:full extraReserved:nil]) { [ws alertTitle:@"创建失败" message:@"当前目录已存在同名文件或文件夹"]; return; }
        NSArray *adds = @[@{@"name":full, @"data":[NSData data], @"store":@YES}];
        [FWHud show:@"正在创建文件…"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *err = nil;
            BOOL ok = [ws applyVirtualAdditions:adds skipExact:nil skipPrefix:nil error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{ [ws finishVirtualOp:ok error:err toast:@"文件已创建，点文件可编辑内容"]; });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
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
    if (!urls.count) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"FileLabVImport_%u", arc4random()]];
    [fm createDirectoryAtPath:tmpRoot withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray<NSDictionary *> *picked = [NSMutableArray array];
    NSMutableSet<NSString *> *reserved = [NSMutableSet set];
    for (NSUInteger i = 0; i < urls.count; i++) {
        NSURL *u = urls[i];
        [u startAccessingSecurityScopedResource];
        NSNumber *isDirNum = nil;
        [u getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
        BOOL isDir = isDirNum.boolValue || u.hasDirectoryPath;
        NSString *name = u.lastPathComponent.length ? u.lastPathComponent : (isDir ? @"导入的文件夹" : @"导入的文件");
        NSString *full = [self uniqueVirtualFullInDir:self.dirPrefix forName:name isDir:isDir reserved:reserved];
        [reserved addObject:full];
        NSString *tmp = [tmpRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu_%@", (unsigned long)i, name]];
        NSError *e = nil;
        BOOL copied = [fm copyItemAtPath:u.path toPath:tmp error:&e];
        [u stopAccessingSecurityScopedResource];
        if (copied) [picked addObject:@{@"full":full, @"isDir":@(isDir), @"temp":tmp, @"name":name}];
    }
    if (!picked.count) {
        [fm removeItemAtPath:tmpRoot error:nil];
        [self alertTitle:@"导入失败" message:@"无法读取所选文件或文件夹"];
        return;
    }
    [FWHud show:@"正在导入…"];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSDictionary *> *adds = [NSMutableArray array];
        NSString *failMsg = nil;
        for (NSDictionary *p in picked) {
            @autoreleasepool {
                NSString *full = p[@"full"]; NSString *tmp = p[@"temp"];
                BOOL isDir = [p[@"isDir"] boolValue];
                if (isDir) {
                    [adds addObject:@{@"name":[full stringByAppendingString:@"/"], @"data":[NSData data], @"store":@YES}];
                    NSURL *rootURL = [NSURL fileURLWithPath:tmp isDirectory:YES];
                    NSDirectoryEnumerator<NSURL *> *en = [fm enumeratorAtURL:rootURL includingPropertiesForKeys:@[NSURLIsDirectoryKey] options:0 errorHandler:nil];
                    NSString *base = [tmp hasSuffix:@"/"] ? tmp : [tmp stringByAppendingString:@"/"];
                    for (NSURL *fu in en) {
                        NSString *fp = fu.path;
                        if (![fp hasPrefix:base]) continue;
                        NSString *rel = [fp substringFromIndex:base.length];
                        if (!rel.length) continue;
                        NSNumber *dnum = nil; [fu getResourceValue:&dnum forKey:NSURLIsDirectoryKey error:nil];
                        BOOL fd = dnum.boolValue;
                        NSString *ename = [full stringByAppendingFormat:@"/%@", rel];
                        if (fd) {
                            [adds addObject:@{@"name":[ename stringByAppendingString:@"/"], @"data":[NSData data], @"store":@YES}];
                        } else {
                            NSData *d = [NSData dataWithContentsOfFile:fp];
                            if (!d) { failMsg = [NSString stringWithFormat:@"读取文件失败：%@", rel]; break; }
                            NSString *low = ename.lowercaseString;
                            BOOL store = [low hasSuffix:@".arsc"] || [low hasSuffix:@".so"];
                            [adds addObject:@{@"name":ename, @"data":d, @"store":@(store)}];
                        }
                    }
                    if (failMsg) break;
                } else {
                    NSData *d = [NSData dataWithContentsOfFile:tmp];
                    if (!d) { failMsg = [NSString stringWithFormat:@"读取文件失败：%@", p[@"name"]]; break; }
                    NSString *low = full.lowercaseString;
                    BOOL store = [low hasSuffix:@".arsc"] || [low hasSuffix:@".so"];
                    [adds addObject:@{@"name":full, @"data":d, @"store":@(store)}];
                }
            }
        }
        BOOL ok = NO; NSString *err = failMsg;
        if (!failMsg) ok = [ws applyVirtualAdditions:adds skipExact:nil skipPrefix:nil error:&err];
        [fm removeItemAtPath:tmpRoot error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            [ws finishVirtualOp:ok error:err toast:[NSString stringWithFormat:@"已导入 %lu 个项目", (unsigned long)picked.count]];
        });
    });
}
- (void)confirmDeleteEntry:(NSString *)entry {
    NSString *name = entry.lastPathComponent;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"删除确认" message:[NSString stringWithFormat:@"确定从 %@ 删除文件「%@」吗？删除后原签名失效，需要重新签名。", self.apkPath.lastPathComponent, name] preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [FWHud show:@"正在删除…"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *err = nil;
            BOOL ok = [ws applyVirtualAdditions:@[] skipExact:entry skipPrefix:nil error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{ [ws finishVirtualOp:ok error:err toast:@"已删除文件（原签名已失效，请重新签名）"]; });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)deleteFolderEntry:(NSString *)folder {
    NSString *name = folder.lastPathComponent;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"删除文件夹" message:[NSString stringWithFormat:@"确定从 %@ 删除文件夹「%@」及其中所有文件吗？此操作无法撤销，删除后原签名失效，需要重新签名。", self.apkPath.lastPathComponent, name] preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"删除文件夹" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [FWHud show:@"正在删除文件夹…"];
        NSString *prefix = [folder stringByAppendingString:@"/"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *err = nil;
            BOOL ok = [ws applyVirtualAdditions:@[] skipExact:nil skipPrefix:prefix error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{ [ws finishVirtualOp:ok error:err toast:@"已删除文件夹（原签名已失效，请重新签名）"]; });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)renameFolderEntry:(NSString *)folder {
    NSString *oldName = folder.lastPathComponent;
    NSString *parent = folder.length > oldName.length ? [folder substringToIndex:folder.length - oldName.length] : @"";
    if ([parent hasSuffix:@"/"]) parent = [parent substringToIndex:parent.length - 1];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"重命名文件夹" message:[NSString stringWithFormat:@"原路径：%@\n会同时改名该文件夹及里面所有文件；改名后原签名失效，需要重新签名。", folder] preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
        tf.text = oldName; tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.autocorrectionType = UITextAutocorrectionTypeNo; tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确认重命名" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *nm = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!nm.length) { [ws alertTitle:@"无法重命名" message:@"新文件夹名称不能为空"]; return; }
        if ([nm isEqualToString:oldName]) return;
        if ([nm isEqualToString:@"."] || [nm isEqualToString:@".."] || [nm containsString:@"/"] || [nm containsString:@"\\"] || [nm containsString:@":"]) { [ws alertTitle:@"无法重命名" message:@"新文件夹名称不能包含 /、\\ 或 :，也不能是 . 或 .."]; return; }
        NSString *newFull = [ws fullNameInDir:parent forName:nm];
        if ([ws virtualExistsFull:newFull extraReserved:nil]) { [ws alertTitle:@"无法重命名" message:[NSString stringWithFormat:@"当前目录已存在同名文件或文件夹：%@", nm]]; return; }
        [FWHud show:@"正在重命名文件夹…"];
        NSString *oldFull = folder, *apk = ws.apkPath;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSMutableArray<NSDictionary *> *adds = [NSMutableArray array];
            NSString *errMsg = nil;
            FWZipList *list = NULL; char lerr[512] = {0};
            if (fw_zip_list(apk.fileSystemRepresentation, &list, lerr, sizeof(lerr)) != 0) {
                errMsg = [NSString stringWithUTF8String:lerr] ?: @"读取包目录失败";
            } else {
                NSString *oldPrefix = [oldFull stringByAppendingString:@"/"];
                for (int i = 0; i < list->count; i++) {
                    FWZipEntry *e = &list->entries[i];
                    if (!e->name || strncmp(e->name, oldPrefix.UTF8String, oldPrefix.length) != 0) continue;
                    NSString *full = [NSString stringWithUTF8String:e->name];
                    if (!full.length) continue;
                    NSString *suffix = [full substringFromIndex:oldFull.length]; /* "/..." or "/" */
                    NSString *newName = [newFull stringByAppendingString:suffix];
                    BOOL isDir = e->is_dir || [full hasSuffix:@"/"];
                    if (isDir) {
                        [adds addObject:@{@"name":newName, @"data":[NSData data], @"store":@YES}];
                    } else {
                        uint8_t *raw = NULL; size_t len = 0; char xerr[512] = {0};
                        if (fw_zip_extract_entry_data(apk.fileSystemRepresentation, list, i, "", &raw, &len, xerr, sizeof(xerr)) != 0) {
                            errMsg = [NSString stringWithFormat:@"读取 %@ 失败：%s", full, xerr]; break;
                        }
                        NSData *d = raw ? [NSData dataWithBytes:raw length:len] : [NSData data];
                        free(raw);
                        NSString *low = newName.lowercaseString;
                        BOOL store = (e->method == 0) || [low hasSuffix:@".arsc"] || [low hasSuffix:@".so"];
                        [adds addObject:@{@"name":newName, @"data":d, @"store":@(store)}];
                    }
                }
                fw_zip_list_free(list);
                if (!errMsg && adds.count == 0) errMsg = @"文件夹不存在或没有可重命名的内容";
            }
            BOOL ok = NO;
            if (!errMsg) ok = [ws applyVirtualAdditions:adds skipExact:nil skipPrefix:[oldFull stringByAppendingString:@"/"] error:&errMsg];
            dispatch_async(dispatch_get_main_queue(), ^{ [ws finishVirtualOp:ok error:errMsg toast:@"文件夹已重命名（原签名已失效，请重新签名）"]; });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (NSData *)zipDataForVirtualFolder:(NSString *)folderFull error:(NSString **)errOut {
    if (!folderFull.length) { if (errOut) *errOut = @"文件夹路径无效"; return nil; }
    NSString *apk = self.apkPath;
    NSString *prefix = [folderFull stringByAppendingString:@"/"];
    FWZipList *list = NULL; char lerr[512] = {0};
    if (fw_zip_list(apk.fileSystemRepresentation, &list, lerr, sizeof(lerr)) != 0) {
        if (errOut) *errOut = [NSString stringWithUTF8String:lerr] ?: @"读取包目录失败";
        return nil;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSData *> *datas = [NSMutableArray array];
    NSMutableArray<NSNumber *> *dirFlags = [NSMutableArray array];
    NSString *fail = nil;
    for (int i = 0; i < list->count; i++) {
        FWZipEntry *e = &list->entries[i];
        if (!e->name || strncmp(e->name, prefix.UTF8String, prefix.length) != 0) continue;
        NSString *full = [NSString stringWithUTF8String:e->name];
        if (!full.length) continue;
        NSString *rel = [full substringFromIndex:prefix.length];
        if (!rel.length) continue;
        BOOL isDir = e->is_dir || [full hasSuffix:@"/"];
        if (isDir) {
            [names addObject:rel]; [datas addObject:[NSData data]]; [dirFlags addObject:@YES];
        } else {
            uint8_t *raw = NULL; size_t len = 0; char xerr[512] = {0};
            if (fw_zip_extract_entry_data(apk.fileSystemRepresentation, list, i, "", &raw, &len, xerr, sizeof(xerr)) != 0) {
                fail = [NSString stringWithFormat:@"读取 %@ 失败：%s", full, xerr]; break;
            }
            NSData *d = raw ? [NSData dataWithBytes:raw length:len] : [NSData data];
            free(raw);
            [names addObject:rel]; [datas addObject:d]; [dirFlags addObject:@NO];
        }
    }
    fw_zip_list_free(list);
    if (fail) { if (errOut) *errOut = fail; return nil; }
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"FileLabTmp"];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *tmpZip = [tmpDir stringByAppendingPathComponent:[NSString stringWithFormat:@"folderzip_%u.zip", arc4random()]];
    [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
    NSUInteger n = names.count;
    const char **cnames = (const char **)calloc(n ? n : 1, sizeof(char *));
    const uint8_t **cdatas = (const uint8_t **)calloc(n ? n : 1, sizeof(uint8_t *));
    size_t *clens = (size_t *)calloc(n ? n : 1, sizeof(size_t));
    int *cflags = (int *)calloc(n ? n : 1, sizeof(int));
    for (NSUInteger i = 0; i < n; i++) {
        cnames[i] = names[i].UTF8String;
        NSData *d = datas[i];
        cdatas[i] = (const uint8_t *)d.bytes;
        clens[i] = d.length;
        cflags[i] = dirFlags[i].boolValue ? 1 : 0;
    }
    char zerr[512] = {0};
    int r = fw_zip_create_entries(tmpZip.fileSystemRepresentation, cnames, cdatas, clens, cflags, (int)n, zerr, sizeof(zerr));
    free(cnames); free(cdatas); free(clens); free(cflags);
    if (r != 0) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
        if (errOut) *errOut = [NSString stringWithUTF8String:zerr] ?: @"压缩文件夹失败";
        return nil;
    }
    NSData *outData = [NSData dataWithContentsOfFile:tmpZip options:NSDataReadingMappedIfSafe error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
    if (!outData) { if (errOut) *errOut = @"读取压缩结果失败"; return nil; }
    return outData;
}
- (BOOL)entryLooksLikeArchive:(NSString *)entryFull {
    NSString *ext = entryFull.pathExtension.lowercaseString;
    return [@[@"zip",@"jar",@"7z",@"rar",@"tar",@"gz",@"tgz",@"bz2",@"xz",@"apk",@"ipa"] containsObject:ext];
}
- (NSData *)zipDataForVirtualEntry:(NSString *)entryFull error:(NSString **)errOut {
    if (!entryFull.length) { if (errOut) *errOut = @"文件路径无效"; return nil; }
    NSString *apk = self.apkPath;
    FWZipList *list = NULL; char lerr[512] = {0};
    if (fw_zip_list(apk.fileSystemRepresentation, &list, lerr, sizeof(lerr)) != 0) {
        if (errOut) *errOut = [NSString stringWithUTF8String:lerr] ?: @"读取包目录失败";
        return nil;
    }
    int idx = fw_zip_find(list, entryFull.UTF8String);
    if (idx < 0) { fw_zip_list_free(list); if (errOut) *errOut = @"压缩包内未找到该文件"; return nil; }
    uint8_t *raw = NULL; size_t len = 0; char xerr[512] = {0};
    if (fw_zip_extract_entry_data(apk.fileSystemRepresentation, list, idx, "", &raw, &len, xerr, sizeof(xerr)) != 0) {
        fw_zip_list_free(list);
        if (errOut) *errOut = [NSString stringWithUTF8String:xerr] ?: @"读取包内文件失败";
        return nil;
    }
    NSData *d = raw ? [NSData dataWithBytes:raw length:len] : [NSData data];
    free(raw);
    fw_zip_list_free(list);
    NSString *zipEntryName = entryFull.lastPathComponent;
    if (!zipEntryName.length) zipEntryName = @"file";
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"FileLabTmp"];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *tmpZip = [tmpDir stringByAppendingPathComponent:[NSString stringWithFormat:@"entryzip_%u.zip", arc4random()]];
    [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
    const char *cname = zipEntryName.UTF8String;
    const uint8_t *cdata = (const uint8_t *)d.bytes;
    size_t clen = d.length;
    int cflag = 0;
    char zerr[512] = {0};
    int r = fw_zip_create_entries(tmpZip.fileSystemRepresentation, &cname, &cdata, &clen, &cflag, 1, zerr, sizeof(zerr));
    if (r != 0) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
        if (errOut) *errOut = [NSString stringWithUTF8String:zerr] ?: @"压缩文件失败";
        return nil;
    }
    NSData *outData = [NSData dataWithContentsOfFile:tmpZip options:NSDataReadingMappedIfSafe error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
    if (!outData) { if (errOut) *errOut = @"读取压缩结果失败"; return nil; }
    return outData;
}
- (void)compressEntry:(NSString *)entryFull {
    NSString *name = entryFull.lastPathComponent;
    if (!name.length) { [self alertTitle:@"无法压缩" message:@"文件路径无效"]; return; }
    NSString *zipName = [FWZipBaseName(name, NO) stringByAppendingString:@".zip"];
    NSString *full = [self uniqueVirtualFullInDir:self.dirPrefix forName:zipName isDir:NO reserved:nil];
    [FWHud show:@"正在压缩文件…"];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *err = nil;
            NSData *zipData = [ws zipDataForVirtualEntry:entryFull error:&err];
            BOOL ok = NO;
            if (zipData) ok = [ws applyVirtualAdditions:@[@{@"name":full, @"data":zipData, @"store":@NO}] skipExact:nil skipPrefix:nil error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{
                [ws finishVirtualOp:ok error:err toast:[NSString stringWithFormat:@"已压缩为 %@", full.lastPathComponent]];
            });
        }
    });
}
- (void)promptExtractEntry:(NSString *)entryFull {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"解压到当前目录" message:@"若压缩包已加密，请输入密码；未加密留空即可" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
        tf.placeholder = @"此处输入密码空则没有";
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确认解压" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *pwd = ac.textFields.firstObject.text ?: @"";
        [ws doExtractEntryToVirtualFolder:entryFull password:pwd];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)doExtractEntryToVirtualFolder:(NSString *)entryFull password:(NSString *)pwd {
    NSString *curDir = self.dirPrefix ?: @"";
    [FWHud show:@"正在解压…"];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *errMsg = nil;
            NSString *tmpRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"FileLabTmp/extract_%u", arc4random()]];
            NSString *tmpArchive = [tmpRoot stringByAppendingPathComponent:@"archive.bin"];
            NSString *tmpOut = [tmpRoot stringByAppendingPathComponent:@"out"];
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm removeItemAtPath:tmpRoot error:nil];
            [fm createDirectoryAtPath:tmpRoot withIntermediateDirectories:YES attributes:nil error:nil];
            BOOL ok = NO;
            NSUInteger addCount = 0;
            if (![fm createDirectoryAtPath:tmpOut withIntermediateDirectories:YES attributes:nil error:nil]) {
                errMsg = @"无法创建临时解压目录";
            } else {
                NSString *exErr = nil;
                if (!FWExtractEntryToFile(ws.apkPath, entryFull, tmpArchive, &exErr)) {
                    errMsg = exErr ?: @"读取压缩包文件失败";
                } else {
                    char err[512] = {0}; int count = 0, r = 0;
                    NSString *pw = pwd ?: @"";
                    if (FWIsZipMagic(tmpArchive)) r = fw_zip_extract_all(tmpArchive.fileSystemRepresentation, tmpOut.fileSystemRepresentation, pw.UTF8String, &count, err, sizeof(err));
                    else r = fw_archive_extract(tmpArchive.fileSystemRepresentation, tmpOut.fileSystemRepresentation, pw.UTF8String, &count, err, sizeof(err));
                    if (r != 0) {
                        errMsg = [NSString stringWithUTF8String:err] ?: @"解压失败";
                    } else {
                        NSMutableArray<NSDictionary *> *adds = [NSMutableArray array];
                        NSMutableArray<NSString *> *skipNames = [NSMutableArray array];
                        NSArray<NSString *> *subpaths = [fm subpathsAtPath:tmpOut];
                        BOOL readFail = NO;
                        for (NSString *sub in subpaths) {
                            NSString *disk = [tmpOut stringByAppendingPathComponent:sub];
                            BOOL isDir = NO;
                            if (![fm fileExistsAtPath:disk isDirectory:&isDir] || isDir) continue;
                            NSData *d = [NSData dataWithContentsOfFile:disk options:NSDataReadingMappedIfSafe error:nil];
                            if (!d) { readFail = YES; errMsg = [NSString stringWithFormat:@"读取解压出的 %@ 失败", sub]; break; }
                            NSString *vname = curDir.length ? [curDir stringByAppendingFormat:@"/%@", sub] : sub;
                            if ([ws.dirSet containsObject:vname]) {
                                readFail = YES; errMsg = [NSString stringWithFormat:@"目标路径是文件夹，无法写入文件：%@", vname]; break;
                            }
                            if ([ws virtualExistsFull:vname extraReserved:nil]) [skipNames addObject:vname];
                            NSString *low = vname.lowercaseString;
                            BOOL store = [low hasSuffix:@".arsc"] || [low hasSuffix:@".so"];
                            [adds addObject:@{@"name":vname, @"data":d, @"store":@(store)}];
                        }
                        if (!readFail) {
                            if (adds.count == 0) {
                                errMsg = @"压缩包内没有可解压的文件";
                            } else {
                                ok = [ws applyVirtualAdditions:adds skipNames:skipNames skipExact:nil skipPrefix:nil error:&errMsg];
                                addCount = adds.count;
                            }
                        }
                    }
                }
            }
            [fm removeItemAtPath:tmpRoot error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [FWHud hide];
                if (ok) {
                    [FWHud toast:[NSString stringWithFormat:@"已解压 %lu 个文件到当前目录", (unsigned long)addCount]];
                    [ws loadEntries];
                } else {
                    [ws alertTitle:@"解压失败" message:errMsg.length ? errMsg : @"未知错误"];
                }
            });
        }
    });
}

- (void)compressFolderEntry:(NSString *)folder {
    NSString *folderName = folder.lastPathComponent;
    if (!folderName.length) { [self alertTitle:@"无法压缩" message:@"文件夹名称无效"]; return; }
    NSString *zipName = [folderName stringByAppendingString:@".zip"];
    NSString *full = [self uniqueVirtualFullInDir:self.dirPrefix forName:zipName isDir:NO reserved:nil];
    [FWHud show:@"正在压缩文件夹…"];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *err = nil;
            NSData *zipData = [ws zipDataForVirtualFolder:folder error:&err];
            BOOL ok = NO;
            if (zipData) {
                NSArray *adds = @[@{@"name":full, @"data":zipData, @"store":@NO}];
                ok = [ws applyVirtualAdditions:adds skipExact:nil skipPrefix:nil error:&err];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [ws finishVirtualOp:ok error:err toast:[NSString stringWithFormat:@"已压缩为 %@", full.lastPathComponent]];
            });
        }
    });
}
- (void)exportFolderEntry:(NSString *)folder {
    NSString *folderName = folder.lastPathComponent;
    [FWHud show:@"正在打包文件夹…"];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *err = nil;
            NSData *zipData = [ws zipDataForVirtualFolder:folder error:&err];
            NSString *destName = nil;
            if (zipData) {
                NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
                if (docs.length) {
                    NSString *dest = FWUniquePath([docs stringByAppendingPathComponent:[folderName stringByAppendingString:@".zip"]]);
                    if ([zipData writeToFile:dest options:NSDataWritingAtomic error:nil]) destName = dest.lastPathComponent;
                    else err = @"写入 Documents 失败";
                } else err = @"找不到 Documents 目录";
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [FWHud hide];
                if (destName.length) {
                    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
                    [FWHud toast:[NSString stringWithFormat:@"已导出到 Documents：%@", destName]];
                } else {
                    [ws alertTitle:@"导出失败" message:err ?: @"压缩文件夹失败"];
                }
            });
        }
    });
}
- (void)renameEntry:(NSString *)entry {
    NSString *oldName = entry.lastPathComponent;
    if (!oldName.length) { [self alertTitle:@"无法重命名" message:@"文件路径无效"]; return; }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"重命名 APK 内文件" message:[NSString stringWithFormat:@"原路径：%@\n只修改文件名，保留所在目录；改名后原签名失效，需要重新签名。\n改名 AndroidManifest.xml / resources.arsc / classes.dex 可能导致 APK 无法安装或打开。", entry] preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
        tf.text = oldName;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.autocorrectionType = UITextAutocorrectionTypeNo; tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确认重命名" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [ws doRenameEntry:entry newName:ac.textFields.firstObject.text ?: @""];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)doRenameEntry:(NSString *)entry newName:(NSString *)rawName {
    NSString *newName = [rawName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *oldName = entry.lastPathComponent;
    if (!newName.length) { [self alertTitle:@"无法重命名" message:@"新文件名不能为空"]; return; }
    if ([newName isEqualToString:oldName]) return;
    if ([newName isEqualToString:@"."] || [newName isEqualToString:@".."] || [newName containsString:@"/"] || [newName containsString:@"\\"] || [newName containsString:@":"]) {
        [self alertTitle:@"无法重命名" message:@"新文件名不能包含 /、\\ 或 :，也不能是 . 或 .."]; return;
    }
    NSString *dir = entry.length > oldName.length ? [entry substringToIndex:entry.length - oldName.length] : @"";
    NSString *newFull = [dir stringByAppendingString:newName];
    if ([newFull isEqualToString:entry]) return;
    for (NSDictionary *f in self.entries) {
        if ([f[@"full"] isEqualToString:newFull]) { [self alertTitle:@"无法重命名" message:[NSString stringWithFormat:@"APK 内已经存在同名文件：%@", newFull]]; return; }
    }
    if ([self.dirSet containsObject:newFull]) { [self alertTitle:@"无法重命名" message:[NSString stringWithFormat:@"APK 内已经存在同名文件夹：%@", newFull]]; return; }
    NSData *data = FWZipEntryData(self.apkPath, entry);
    if (!data) { [self alertTitle:@"无法重命名" message:@"读取包内原文件失败"]; return; }
    BOOL store = [self shouldStoreEntry:entry];
    NSString *apk = self.apkPath;
    [FWHud show:@"正在重命名…"];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *tmpZip = [apk stringByAppendingString:@".fwtmp.zip"];
        [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
        char err[512] = {0};
        const char *oldC = entry.UTF8String;
        const char *newC = newFull.UTF8String;
        const uint8_t *bytes = data.bytes;
        size_t len = data.length;
        int st = store ? 1 : 0;
        int r = fw_zip_repack(apk.fileSystemRepresentation, tmpZip.fileSystemRepresentation,
                              &newC, &bytes, &len, &st, 1, FWRenameSkipEntry, (void *)oldC, err, sizeof(err));
        if (r == 0) {
            NSString *repErr = nil;
            if (!FWAtomicReplacePath(apk, tmpZip, &repErr)) {
                r = -1;
                snprintf(err, sizeof(err), "%s", repErr.UTF8String ?: "替换 APK 失败");
                [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
            }
        } else {
            [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
        }
        NSString *errMsg = [NSString stringWithUTF8String:err] ?: @"未知错误";
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            if (r == 0) {
                [FWHud toast:@"已重命名（原签名已失效，请重新签名）"];
                [ws loadEntries];
            } else {
                [ws alertTitle:@"重命名失败" message:errMsg];
            }
        });
    });
}
- (void)exportEntry:(NSString *)entry {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"导出失败" message:err ?: @"提取失败"]; return; }
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!docs.length) { [self alertTitle:@"导出失败" message:@"找不到 Documents 目录"]; return; }
    NSString *name = entry.lastPathComponent;
    if (!name.length) name = @"entry.bin";
    NSString *dest = FWUniquePath([docs stringByAppendingPathComponent:name]);
    NSError *e = nil;
    if (![[NSFileManager defaultManager] copyItemAtPath:tmp toPath:dest error:&e]) {
        [self alertTitle:@"导出失败" message:e.localizedDescription ?: @"复制文件失败"];
        return;
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    [FWHud toast:[NSString stringWithFormat:@"已导出到 Documents：%@", dest.lastPathComponent]];
}
- (void)shareEntry:(NSString *)entry {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"分享失败" message:err ?: @"提取失败"]; return; }
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:tmp]] applicationActivities:nil];
    if (avc.popoverPresentationController) {
        avc.popoverPresentationController.sourceView = self.view;
        avc.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
        avc.popoverPresentationController.permittedArrowDirections = 0;
    }
    [self presentViewController:avc animated:YES completion:nil];
}
- (void)openARSC:(NSString *)entry {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"无法打开 ARSC" message:err ?: @"提取失败"]; return; }
    FWARSCViewController *vc = [[FWARSCViewController alloc] initWithSourcePath:self.apkPath entryName:entry dataPath:tmp];
    [self presentEditorVC:vc];
}
- (void)openDEX:(NSString *)entry {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"无法打开 DEX" message:err ?: @"提取失败"]; return; }
    NSData *d = [NSData dataWithContentsOfFile:tmp];
    if (!d.length) { [self alertTitle:@"无法打开 DEX" message:@"读取失败"]; return; }
    FWDexViewController *vc = [[FWDexViewController alloc] initWithSourcePath:self.apkPath entryName:entry data:d];
    vc.fileTitle = entry.lastPathComponent;
    [self presentEditorVC:vc];
}
- (void)openXML:(NSString *)entry {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"无法打开 XML" message:err ?: @"提取失败"]; return; }
    FWAxmlViewController *vc = [[FWAxmlViewController alloc] initWithSourcePath:self.apkPath entryName:entry dataPath:tmp];
    [self presentEditorVC:vc];
}
- (void)openText:(NSString *)entry {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"无法打开文本" message:err ?: @"提取失败"]; return; }
    FWTextViewController *vc = [[FWTextViewController alloc] initWithPath:tmp];
    vc.displayName = entry.lastPathComponent;
    __weak typeof(self) ws = self;
    BOOL store = [self shouldStoreEntry:entry];
    vc.onSaved = ^{ [ws writeBackTempPath:tmp entry:entry store:store]; };
    [self presentEditorVC:vc];
}
- (void)openHex:(NSString *)entry {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"无法打开" message:err ?: @"提取失败"]; return; }
    FWHexViewController *vc = [[FWHexViewController alloc] initWithPath:tmp];
    vc.displayName = entry.lastPathComponent;
    __weak typeof(self) ws = self;
    BOOL store = [self shouldStoreEntry:entry];
    vc.onSaved = ^{ [ws writeBackTempPath:tmp entry:entry store:store]; };
    [self presentEditorVC:vc];
}
- (void)previewImage:(NSString *)entry {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"无法预览" message:err ?: @"提取失败"]; return; }
    UIImage *img = [UIImage imageWithContentsOfFile:tmp];
    if (!img) { [self alertTitle:@"无法预览" message:@"无法解码这张图片"]; return; }
    FWImagePreviewVC *vc = [FWImagePreviewVC new];
    vc.image = img;
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    UIViewController *top = self;
    while (top.presentedViewController) top = top.presentedViewController;
    [top presentViewController:vc animated:YES completion:nil];
}
- (void)playMedia:(NSString *)entry isVideo:(BOOL)isVideo {
    NSString *err = nil;
    NSString *tmp = [self tmpFileForEntry:entry error:&err];
    if (!tmp) { [self alertTitle:@"无法预览" message:err ?: @"提取失败"]; return; }
    FWMediaPlayerVC *vc = [[FWMediaPlayerVC alloc] initWithPath:tmp isVideo:isVideo];
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)writeBackTempPath:(NSString *)tmpPath entry:(NSString *)entry store:(BOOL)store {
    [FWHud show:@"正在写回 APK…"];
    NSString *apk = self.apkPath;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *d = [NSData dataWithContentsOfFile:tmpPath];
        char err[512] = {0};
        int r = -1;
        if (!d) {
            snprintf(err, sizeof(err), "读取临时文件失败");
        } else {
            NSString *tmpZip = [apk stringByAppendingString:@".fwtmp.zip"];
            [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
            r = fw_zip_replace_entry(apk.fileSystemRepresentation, tmpZip.fileSystemRepresentation, entry.UTF8String,
                                     d.bytes, d.length, store ? 1 : 0, err, sizeof(err));
            if (r == 0) {
                NSString *repErr = nil;
                if (!FWAtomicReplacePath(apk, tmpZip, &repErr)) {
                    r = -1;
                    snprintf(err, sizeof(err), "%s", repErr.UTF8String ?: "替换 APK 失败");
                    [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
                }
            } else {
                [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
            }
        }
        NSString *errMsg = [NSString stringWithUTF8String:err] ?: @"未知错误";
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            if (r == 0) {
                [FWHud toast:@"已写回 APK（原签名已失效，请重新签名）"];
                [self loadEntries];
            } else {
                [self alertTitle:@"写回失败" message:errMsg];
            }
        });
    });
}
@end
