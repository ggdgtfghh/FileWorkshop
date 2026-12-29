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

#pragma mark - ARSC Editor

@interface FWARSCViewController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property (nonatomic, copy) NSString *sourcePath;
@property (nonatomic, copy) NSString *entryName;
@property (nonatomic, strong) NSData *initialData;
@property (nonatomic, assign) FWArscDoc *doc;
@property (nonatomic, strong) NSMutableArray<NSString *> *strings;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *invalidStringIdx;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *intPatches;
@property (nonatomic, strong) UISegmentedControl *seg;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, copy) NSString *query;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *filteredStrings;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *filteredEntries;
@property (nonatomic, assign) BOOL dirty;
@property (nonatomic, assign) BOOL saving;
@end

static NSString *editStringForEntry(FWArscEntry *e);
@implementation FWARSCViewController
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName dataPath:(NSString *)dataPath {
    NSData *d = [NSData dataWithContentsOfFile:dataPath];
    return [self initWithSourcePath:sourcePath entryName:entryName data:d];
}
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName data:(NSData *)data {
    self = [super initWithNibName:nil bundle:nil];
    if (self) { _sourcePath = [sourcePath copy]; _entryName = [entryName copy]; _initialData = data; }
    return self;
}
- (void)dealloc { if (_doc) fw_arsc_free(_doc); }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = FWColor(0xF2F4F8, 1);
    self.title = @"ARSC 编辑器";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(saveTapped)];
    self.navigationController.navigationBar.tintColor = FWColor(0x258FE0, 1);
    self.navigationController.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWColor(0x151A22, 1)};
    self.navigationController.navigationBar.standardAppearance.backgroundColor = UIColor.whiteColor;
    self.navigationController.navigationBar.scrollEdgeAppearance = self.navigationController.navigationBar.standardAppearance;
    self.strings = [NSMutableArray array]; self.invalidStringIdx = [NSMutableSet set]; self.intPatches = [NSMutableDictionary dictionary];
    self.filteredStrings = [NSMutableArray array]; self.filteredEntries = [NSMutableArray array]; self.query = @"";
    char err[512] = {0};
    if (!self.initialData.length || fw_arsc_parse(self.initialData.bytes, self.initialData.length, &_doc, err, sizeof(err)) != 0) {
        UILabel *l = [UILabel new]; l.frame = CGRectMake(24, 160, self.view.bounds.size.width - 48, 120);
        l.numberOfLines = 0; l.textAlignment = NSTextAlignmentCenter; l.textColor = FWColor(0x7A8495, 1);
        l.text = [NSString stringWithFormat:@"无法解析 ARSC 文件\n%s", err];
        [self.view addSubview:l];
        return;
    }
    for (uint32_t i = 0; i < self.doc->stringCount; i++) {
        const char *s = self.doc->strings[i] ?: "";
        NSString *so = [NSString stringWithUTF8String:s];
        if (!so) { [self.invalidStringIdx addObject:@(i)]; so = @""; }
        [self.strings addObject:so];
    }
    self.seg = [[UISegmentedControl alloc] initWithItems:@[@"字符串池", @"资源项"]];
    self.seg.selectedSegmentIndex = 0; self.seg.frame = CGRectMake(16, 8, self.view.bounds.size.width - 32, 34);
    [self.seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:self.seg];
    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(8, 46, self.view.bounds.size.width - 16, 44)];
    self.searchBar.placeholder = @"搜索字符串或资源项"; self.searchBar.delegate = self;
    self.searchBar.backgroundImage = [UIImage new];
    [self.view addSubview:self.searchBar];
    self.table = [[UITableView alloc] initWithFrame:CGRectMake(0, 92, self.view.bounds.size.width, self.view.bounds.size.height - 92) style:UITableViewStyleInsetGrouped];
    self.table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.table.dataSource = self; self.table.delegate = self; self.table.rowHeight = UITableViewAutomaticDimension;
    self.table.estimatedRowHeight = 62; self.table.backgroundColor = UIColor.clearColor;
    [self.view addSubview:self.table];
    [self rebuildFilter];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.seg) return;
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bottom = self.view.safeAreaInsets.bottom;
    self.seg.frame = CGRectMake(16, top + 8, w - 32, 34);
    self.searchBar.frame = CGRectMake(8, top + 46, w - 16, 44);
    self.table.frame = CGRectMake(0, top + 92, w, MAX(0, h - top - 92 - bottom));
}
- (void)segChanged { [self rebuildFilter]; }
- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText { self.query = searchText ?: @""; [self rebuildFilter]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; }
- (void)rebuildFilter {
    [self.filteredStrings removeAllObjects]; [self.filteredEntries removeAllObjects];
    NSString *q = self.query ?: @"";
    if (self.seg.selectedSegmentIndex == 0) {
        for (NSUInteger i = 0; i < self.strings.count; i++)
            if (!q.length || [self.strings[i] localizedCaseInsensitiveContainsString:q]) [self.filteredStrings addObject:@(i)];
    } else {
        for (int i = 0; i < self.doc->entryCount; i++) {
            FWArscEntry *e = &self.doc->entries[i];
            NSString *line = [NSString stringWithFormat:@"%s %s/%s %s", e->typeName ?: "", e->keyName ?: "", [self valueTextForEntry:i].UTF8String ?: "", e->valueText ?: ""];
            if (!q.length || [line localizedCaseInsensitiveContainsString:q] || (e->keyName && [[NSString stringWithUTF8String:e->keyName] localizedCaseInsensitiveContainsString:q])) [self.filteredEntries addObject:@(i)];
        }
    }
    [self.table reloadData];
    self.title = [NSString stringWithFormat:@"ARSC 编辑器 · %lu", (unsigned long)(self.seg.selectedSegmentIndex == 0 ? self.filteredStrings.count : self.filteredEntries.count)];
}
- (NSString *)valueTextForEntry:(int)idx {
    FWArscEntry *e = &self.doc->entries[idx];
    if (e->valueType == 0x03) {
        if (e->valueStringIndex >= 0 && (NSUInteger)e->valueStringIndex < self.strings.count) return [NSString stringWithFormat:@"\"%@\"", self.strings[e->valueStringIndex]];
        return [NSString stringWithUTF8String:e->valueText ?: ""];
    }
    NSNumber *patch = self.intPatches[@(e->valueDataOffset)];
    if (patch) {
        uint32_t v = patch.unsignedIntValue;
        if (e->valueType == 0x10) return [NSString stringWithFormat:@"%d", (int32_t)v];
        if (e->valueType == 0x12) return v ? @"true" : @"false";
        return [NSString stringWithFormat:@"0x%08X", v];
    }
    return [NSString stringWithUTF8String:e->valueText ?: ""];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.seg.selectedSegmentIndex == 0 ? self.filteredStrings.count : self.filteredEntries.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"c"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
    cell.backgroundColor = UIColor.whiteColor; cell.accessoryType = UITableViewCellAccessoryNone;
    if (self.seg.selectedSegmentIndex == 0) {
        NSUInteger i = self.filteredStrings[indexPath.row].unsignedIntegerValue;
        cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
        cell.textLabel.textColor = FWColor(0x1B2230, 1); cell.textLabel.numberOfLines = 0;
        cell.textLabel.text = [NSString stringWithFormat:@"#%lu  %@", (unsigned long)i, self.strings[i]];
        cell.detailTextLabel.text = nil;
    } else {
        int i = self.filteredEntries[indexPath.row].intValue;
        FWArscEntry *e = &self.doc->entries[i];
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightSemibold];
        cell.textLabel.textColor = FWColor(0x1B2230, 1); cell.textLabel.numberOfLines = 1;
        cell.textLabel.text = [NSString stringWithFormat:@"0x%08X  %s/%s", e->resId, e->typeName ?: "?", e->keyName ?: "?"];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = FWColor(0x4B5565, 1); cell.detailTextLabel.numberOfLines = 0;
        NSNumber *patch = self.intPatches[@(e->valueDataOffset)];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"= %@%@%@", [self valueTextForEntry:i], editStringForEntry(e), patch ? @"  ●已修改" : @""];
    }
    return cell;
}
static NSString *editStringForEntry(FWArscEntry *e) {
    if (e->valueType == 0x03) return @"  （点按编辑字符串）";
    if (e->valueType == 0x10 || e->valueType == 0x11 || e->valueType == 0x12) return @"  （点按编辑数值）";
    return @"  （点按编辑原始值，十六进制）";
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.seg.selectedSegmentIndex == 0) {
        NSUInteger idx = self.filteredStrings[indexPath.row].unsignedIntegerValue;
        [self editStringAtIndex:idx];
    } else {
        int idx = self.filteredEntries[indexPath.row].intValue;
        FWArscEntry *e = &self.doc->entries[idx];
        if (e->valueType == 0x03 && e->valueStringIndex >= 0) [self editStringAtIndex:(NSUInteger)e->valueStringIndex];
        else [self editIntForEntry:idx];
    }
}
- (void)editStringAtIndex:(NSUInteger)idx {
    if (idx >= self.strings.count) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"编辑字符串 #%lu", (unsigned long)idx] message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.text = self.strings[idx]; tf.clearButtonMode = UITextFieldViewModeWhileEditing; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *s = ac.textFields.firstObject.text ?: @"";
        self.strings[idx] = s; self.dirty = YES; [ws rebuildFilter];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)editIntForEntry:(int)idx {
    FWArscEntry *e = &self.doc->entries[idx];
    uint32_t cur = e->valueData;
    NSNumber *patch = self.intPatches[@(e->valueDataOffset)];
    if (patch) cur = patch.unsignedIntValue;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"编辑 %s/%s", e->typeName ?: "?", e->keyName ?: "?"]
        message:@"输入十进制或 0x 开头的十六进制整数（支持 true/false）" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.text = [NSString stringWithFormat:@"%u", cur]; tf.autocapitalizationType = UITextAutocapitalizationTypeNone; tf.autocorrectionType = UITextAutocorrectionTypeNo; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *s = [[ac.textFields.firstObject.text ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        uint32_t v = 0; BOOL ok = YES;
        if ([s isEqualToString:@"true"]) v = 1;
        else if ([s isEqualToString:@"false"]) v = 0;
        else if ([s hasPrefix:@"0x"]) {
            const char *hp = s.UTF8String + 2;
            if (!hp[0]) ok = NO;
            else { char *end = NULL; errno = 0; unsigned long long x = strtoull(hp, &end, 16); if (errno || !end || *end || x > 0xFFFFFFFFULL) ok = NO; else v = (uint32_t)x; }
        }
        else if (s.length) { char *end = NULL; errno = 0; unsigned long long x = strtoull(s.UTF8String, &end, 10); if (errno || !end || *end || x > 0xFFFFFFFFULL) ok = NO; else v = (uint32_t)x; }
        else ok = NO;
        if (!ok) { [ws showMessage:@"数值格式无效" title:@"输入错误"]; return; }
        self.intPatches[@(e->valueDataOffset)] = @(v); self.dirty = YES; [ws rebuildFilter];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)showMessage:(NSString *)msg title:(NSString *)title {
    FWShowAlertOn(self, title, msg, 0);
}
- (void)closeTapped {
    if (self.saving) return;
    if (!self.dirty) { [self dismissViewControllerAnimated:YES completion:nil]; return; }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"放弃修改？" message:@"还有未保存的修改，关闭后会丢失。" preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"继续编辑" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"放弃并关闭" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){ [self dismissViewControllerAnimated:YES completion:nil]; }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)saveTapped {
    if (!self.doc || self.saving) return;
    self.saving = YES; [FWHud show:@"正在保存 ARSC…"];
    self.navigationItem.leftBarButtonItem.enabled = NO;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    FWArscDoc *doc = self.doc;
    NSMutableArray<NSString *> *strs = [self.strings mutableCopy];
    NSSet<NSNumber *> *invalid = [self.invalidStringIdx copy];
    NSMutableDictionary *patchesDict = [self.intPatches mutableCopy];
    NSString *sourcePath = self.sourcePath, *entryName = self.entryName;
    FWARSCViewController *holdSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        (void)holdSelf;
        int n = (int)strs.count;
        const char **arr = (const char **)malloc(sizeof(char *) * (n ? n : 1));
        for (int i = 0; i < n; i++) {
            /* 解析失败的原始字符串如果用户没动，就保留原始字节，避免被改写成空串 */
            if ([invalid containsObject:@(i)] && strs[i].length == 0 && i < (int)doc->stringCount && doc->strings[i]) arr[i] = doc->strings[i];
            else arr[i] = strs[i].UTF8String;
        }
        int pc = (int)patchesDict.count;
        FWArscPatch *patches = (FWArscPatch *)calloc(pc ? pc : 1, sizeof(FWArscPatch));
        int pi = 0;
        for (NSNumber *k in patchesDict) { patches[pi].offset = k.unsignedIntValue; patches[pi].value = [(NSNumber *)patchesDict[k] unsignedIntValue]; pi++; }
        uint8_t *out = NULL; size_t outLen = 0; char err[512] = {0};
        int r = fw_arsc_save(doc, arr, n, patches, pc, &out, &outLen, err, sizeof(err));
        free(arr); free(patches);
        int finalR = r;
        if (r == 0) {
            if (entryName.length) {
                NSString *tmpZip = [sourcePath stringByAppendingString:@".fwtmp.zip"];
                [[NSFileManager defaultManager] removeItemAtPath:tmpZip error:nil];
                finalR = fw_zip_replace_entry(sourcePath.fileSystemRepresentation, tmpZip.fileSystemRepresentation, entryName.UTF8String, out, outLen, 1, err, sizeof(err));
                if (finalR == 0) {
                    NSString *repErr = nil;
                    if (!FWAtomicReplacePath(sourcePath, tmpZip, &repErr)) {
                        finalR = -1; snprintf(err, sizeof(err), "%s", repErr.UTF8String ?: "保存失败");
                    }
                }
            } else {
                NSData *d = [NSData dataWithBytes:out length:outLen]; NSError *e = nil;
                if (![d writeToFile:sourcePath options:NSDataWritingAtomic error:&e]) { finalR = -1; snprintf(err, sizeof(err), "%s", e.localizedDescription.UTF8String ?: "保存失败"); }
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
                BOOL inAPK = (self.entryName.length > 0);
                [FWHud toast:inAPK ? @"ARSC 已写回 APK" : @"ARSC 已保存"];
                [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
                [self showMessage:(inAPK ? @"resources.arsc 已写回 APK。\n原 APK 签名已失效，请退出后点「签名 APK」重新签名。" : @"resources.arsc 已写回并保存成功。")
                             title:@"保存成功"];
            } else [self showMessage:errMsg title:@"保存失败"];
        });
    });
}
@end
