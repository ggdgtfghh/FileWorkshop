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

#pragma mark - DEX Editor

@interface FWDexViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSData *data;
@property (nonatomic, copy) NSString *sourcePath;
@property (nonatomic, copy) NSString *entryName;
@property (nonatomic, assign) FWDexDoc *doc;
@property (nonatomic, strong) NSMutableArray<NSString *> *strings;
@property (nonatomic, strong) NSArray<NSString *> *originalStrings;
@property (nonatomic, strong) UISegmentedControl *seg;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *infoRows;
@property (nonatomic, assign) BOOL dirty;
@property (nonatomic, assign) BOOL saving;
@end
@implementation FWDexViewController
- (instancetype)initWithData:(NSData *)data title:(NSString *)title {
    self = [self initWithSourcePath:nil entryName:nil data:data];
    if (self) _fileTitle = [title copy];
    return self;
}
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName dataPath:(NSString *)dataPath {
    NSData *d = dataPath.length ? [NSData dataWithContentsOfFile:dataPath] : nil;
    return [self initWithSourcePath:sourcePath entryName:entryName data:d];
}
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName data:(NSData *)data {
    self = [super initWithNibName:nil bundle:nil];
    if (self) { _sourcePath = [sourcePath copy]; _entryName = [entryName copy]; _data = data; }
    return self;
}
- (void)dealloc { if (_doc) fw_dex_free(_doc); }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = FWColor(0xF2F4F8, 1);
    self.title = @"DEX 编辑器";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(saveTapped)];
    self.navigationController.navigationBar.tintColor = FWColor(0x258FE0, 1);
    self.navigationController.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWColor(0x151A22, 1)};
    self.navigationController.navigationBar.standardAppearance.backgroundColor = UIColor.whiteColor;
    self.navigationController.navigationBar.scrollEdgeAppearance = self.navigationController.navigationBar.standardAppearance;
    char err[512] = {0};
    if (!self.data.length || fw_dex_parse(self.data.bytes, self.data.length, &_doc, err, sizeof(err)) != 0) {
        UILabel *l = [UILabel new]; l.frame = CGRectMake(24, 160, self.view.bounds.size.width - 48, 120);
        l.numberOfLines = 0; l.textAlignment = NSTextAlignmentCenter; l.textColor = FWColor(0x7A8495, 1);
        l.text = [NSString stringWithFormat:@"无法解析 DEX 文件\n%s", err]; [self.view addSubview:l]; return;
    }
    self.strings = [NSMutableArray array];
    for (uint32_t i = 0; i < self.doc->stringCount; i++) {
        const char *s = self.doc->strings[i] ?: "";
        [self.strings addObject:[NSString stringWithUTF8String:s] ?: @""];
    }
    self.originalStrings = [self.strings copy];
    self.infoRows = @[
        @[@"文件", self.fileTitle ?: @"classes.dex"],
        @[@"格式", [NSString stringWithUTF8String:self.doc->magic ?: "DEX"]],
        @[@"校验和", [NSString stringWithUTF8String:self.doc->checksum ?: ""]],
        @[@"SHA-1", [NSString stringWithUTF8String:self.doc->signature ?: ""]],
        @[@"字符串数量", [NSString stringWithFormat:@"%u（点「字符串」可编辑）", self.doc->stringCount]],
        @[@"类型数量", [NSString stringWithFormat:@"%u", self.doc->typeCount]],
        @[@"类数量", [NSString stringWithFormat:@"%u", self.doc->classCount]],
        @[@"编辑说明", @"只允许改成能安全放回原位置的内容（字节数刚好、不打乱字典顺序）；保存时自动重算 SHA-1 与 Adler-32 校验和"]
    ];
    self.seg = [[UISegmentedControl alloc] initWithItems:@[@"类", @"字符串", @"信息"]];
    self.seg.selectedSegmentIndex = 0; self.seg.frame = CGRectMake(16, 8, self.view.bounds.size.width - 32, 34);
    [self.seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:self.seg];
    self.table = [[UITableView alloc] initWithFrame:CGRectMake(0, 50, self.view.bounds.size.width, self.view.bounds.size.height - 50) style:UITableViewStyleInsetGrouped];
    self.table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.table.dataSource = self; self.table.delegate = self; self.table.backgroundColor = UIColor.clearColor;
    self.table.rowHeight = UITableViewAutomaticDimension; self.table.estimatedRowHeight = 68;
    [self.view addSubview:self.table];
    [self updateTitle];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.seg) return;
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bottom = self.view.safeAreaInsets.bottom;
    self.seg.frame = CGRectMake(16, top + 8, w - 32, 34);
    self.table.frame = CGRectMake(0, top + 50, w, MAX(0, h - top - 50 - bottom));
}
- (void)segChanged { [self updateTitle]; [self.table reloadData]; }
- (void)updateTitle {
    NSInteger idx = self.seg.selectedSegmentIndex;
    NSUInteger count = idx == 0 ? self.doc->classCount : (idx == 1 ? self.strings.count : 0);
    self.title = idx == 2 ? @"DEX 信息" : [NSString stringWithFormat:@"DEX %@ · %lu%@", idx == 0 ? @"类" : @"字符串", (unsigned long)count, self.dirty ? @" ●" : @""];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.seg.selectedSegmentIndex == 0) return self.doc->classCount;
    if (self.seg.selectedSegmentIndex == 1) return self.strings.count;
    return self.infoRows.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"d"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"d"];
    cell.backgroundColor = UIColor.whiteColor; cell.textLabel.numberOfLines = 0; cell.detailTextLabel.numberOfLines = 2;
    cell.accessoryType = UITableViewCellAccessoryNone; cell.accessoryView = nil;
    if (self.seg.selectedSegmentIndex == 0) {
        FWDexClass *c = &self.doc->classes[indexPath.row];
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightSemibold];
        cell.textLabel.textColor = FWColor(0x1B2230, 1);
        cell.textLabel.text = [NSString stringWithUTF8String:c->descriptor ?: "?"];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
        cell.detailTextLabel.textColor = FWColor(0x6B7587, 1);
        NSString *sup = [[NSString stringWithUTF8String:c->superDescriptor ?: ""] stringByReplacingOccurrencesOfString:@"L" withString:@""];
        NSString *ms = [NSString stringWithUTF8String:c->methods ?: ""];
        if (ms.length > 120) ms = [[ms substringToIndex:120] stringByAppendingString:@"…"];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"父类 %@ · %u 个方法\n%@", sup.length ? sup : @"-", c->methodCount, ms];
    } else if (self.seg.selectedSegmentIndex == 1) {
        NSUInteger i = (NSUInteger)indexPath.row;
        BOOL changed = ![self.strings[i] isEqualToString:self.originalStrings[i]];
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:changed ? UIFontWeightSemibold : UIFontWeightRegular];
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.textColor = changed ? FWColor(0xE06A00, 1) : FWColor(0x1B2230, 1);
        cell.textLabel.text = [NSString stringWithFormat:@"%lu  %@%@", (unsigned long)i, self.strings[i], changed ? @"  ●已修改" : @""];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
        cell.detailTextLabel.textColor = FWColor(0x6B7587, 1);
        cell.detailTextLabel.text = changed ? [NSString stringWithFormat:@"原：%@", self.originalStrings[i]] : nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]; cell.textLabel.textColor = FWColor(0x4B5565, 1);
        cell.textLabel.text = self.infoRows[indexPath.row][0];
        cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = FWColor(0x1B2230, 1); cell.detailTextLabel.text = self.infoRows[indexPath.row][1];
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.seg.selectedSegmentIndex == 0) {
        FWDexClass *c = &self.doc->classes[indexPath.row];
        NSString *desc = [NSString stringWithUTF8String:c->descriptor ?: "?"];
        NSString *sup = [NSString stringWithUTF8String:c->superDescriptor ?: ""];
        NSString *ms = [NSString stringWithUTF8String:c->methods ?: ""];
        NSString *msg = [NSString stringWithFormat:@"类：%@\n父类：%@\n\n方法（%u）：\n%@", desc, sup.length ? sup : @"-", c->methodCount, ms.length ? ms : @"（无）"];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"类详情" message:msg preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"复制类名" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ UIPasteboard.generalPasteboard.string = desc; }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    } else if (self.seg.selectedSegmentIndex == 1) {
        [self editStringAtIndex:(NSUInteger)indexPath.row];
    }
}
- (void)editStringAtIndex:(NSUInteger)idx {
    if (idx >= self.strings.count) return;
    int cap = fw_dex_string_capacity(self.doc, (uint32_t)idx);
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"编辑字符串 #%lu", (unsigned long)idx]
        message:[NSString stringWithFormat:@"DEX 字符串池按字典顺序首尾相接排列：新内容编码后必须刚好占满原位置（最多约 %d 个字符，中文按 1 字算；不够长可在末尾补空格），且不能打乱前后顺序。保存时自动重算 SHA-1 与校验和；不安全的修改会被拒绝，不会写出坏 DEX。", cap]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
        tf.text = self.strings[idx]; tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.autocorrectionType = UITextAutocorrectionTypeNo; tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *s = ac.textFields.firstObject.text ?: @"";
        char cerr[512] = {0};
        if (fw_dex_string_replace_check(ws.doc, (uint32_t)idx, s.UTF8String, cerr, sizeof(cerr)) != 0) {
            NSString *reason = [NSString stringWithUTF8String:cerr] ?: @"这个修改会破坏 DEX 结构，已拒绝。";
            FWShowAlertOn(ws, @"不能这样改", reason, 0);
            return;
        }
        ws.strings[idx] = s;
        ws.dirty = ![ws.strings isEqualToArray:ws.originalStrings];
        [ws updateTitle];
        [ws.table reloadData];
        [FWHud toast:@"已修改字符串，点右上角保存"];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)closeTapped {
    if (self.saving) return;
    if (!self.dirty) { [self dismissViewControllerAnimated:YES completion:nil]; return; }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"放弃修改？" message:@"字符串修改还没保存。" preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"继续编辑" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"放弃并关闭" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){ [self dismissViewControllerAnimated:YES completion:nil]; }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)saveTapped {
    if (!self.doc || self.saving) return;
    self.saving = YES; [FWHud show:@"正在保存 DEX…"];
    self.navigationItem.leftBarButtonItem.enabled = NO;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    NSArray<NSString *> *snapshot = [self.strings copy];
    NSArray<NSString *> *orig = [self.originalStrings copy];
    NSString *sourcePath = self.sourcePath, *entryName = self.entryName;
    FWDexDoc *doc = self.doc;
    FWDexViewController *holdSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        (void)holdSelf;
        int n = (int)snapshot.count;
        const char **arr = (const char **)malloc(sizeof(char *) * (n ? n : 1));
        for (int i = 0; i < n; i++) {
            /* 没改过的字符串传 NULL，让保存函数原样跳过（原始字节有异常的字符串也不会被误改） */
            if (i < (int)orig.count && [snapshot[i] isEqualToString:orig[i]]) arr[i] = NULL;
            else arr[i] = snapshot[i].UTF8String;
        }
        uint8_t *out = NULL; size_t outLen = 0; char err[512] = {0};
        int r = fw_dex_save(doc, arr, n, &out, &outLen, err, sizeof(err));
        free(arr);
        int finalR = r;
        if (r == 0) {
            if (entryName.length && sourcePath.length) {
                NSString *tmpZip = [sourcePath stringByAppendingString:@".fwtmp.zip"];
                [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
                finalR = fw_zip_replace_entry(sourcePath.fileSystemRepresentation, tmpZip.fileSystemRepresentation,
                                              entryName.UTF8String, out, outLen, 0, err, sizeof(err));
                if (finalR == 0) {
                    NSString *repErr = nil;
                    if (!FWAtomicReplacePath(sourcePath, tmpZip, &repErr)) {
                        finalR = -1;
                        snprintf(err, sizeof(err), "%s", repErr.UTF8String ?: "替换 APK 失败");
                        [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
                    }
                } else {
                    [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
                }
            } else if (sourcePath.length) {
                NSData *d = [NSData dataWithBytes:out length:outLen];
                NSError *e = nil;
                if (![d writeToFile:sourcePath options:NSDataWritingAtomic error:&e]) {
                    finalR = -1;
                    snprintf(err, sizeof(err), "%s", e.localizedDescription.UTF8String ?: "保存失败");
                }
            } else {
                finalR = -1;
                snprintf(err, sizeof(err), "没有可写入的目标文件");
            }
        }
        if (out) free(out);
        NSString *errMsg = [NSString stringWithUTF8String:err] ?: @"保存失败";
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide]; self.saving = NO;
            self.navigationItem.leftBarButtonItem.enabled = YES;
            self.navigationItem.rightBarButtonItem.enabled = YES;
            if (finalR == 0) {
                self.dirty = NO;
                [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
                NSString *msg = entryName.length
                    ? @"DEX 已写回 APK（SHA-1 与 Adler-32 校验和已更新）。\n原 APK 签名已失效，请退出后点「签名」重新签名。"
                    : @"DEX 已保存（SHA-1 与 Adler-32 校验和已更新）。";
                UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"保存成功" message:msg preferredStyle:UIAlertControllerStyleAlert];
                __weak typeof(self) ws = self;
                [ac addAction:[UIAlertAction actionWithTitle:@"完成" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                    UIViewController *nav = ws.navigationController;
                    if (nav) [nav dismissViewControllerAnimated:YES completion:nil];
                    else [ws dismissViewControllerAnimated:YES completion:nil];
                }]];
                [self presentViewController:ac animated:YES completion:nil];
            } else {
                FWShowAlertOn(self, @"保存失败", errMsg, 0);
            }
        });
    });
}
@end
