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

#pragma mark - Hex Editor

@interface FWHexViewController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) NSData *mapped;
@property (nonatomic, assign) unsigned long long fileSize;
@property (nonatomic, assign) unsigned long long pageOffset;
@property (nonatomic, strong) NSData *pageData;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UILabel *infoLabel;
@property (nonatomic, strong) UIToolbar *bar;
@property (nonatomic, strong) NSMutableData *fileData;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) FWSearchResultBar *resultBar;
@property (nonatomic, strong) NSArray<NSDictionary *> *matches;
@property (nonatomic, assign) NSInteger currentMatch;
@property (nonatomic, assign) unsigned long long highlightOffset;
@property (nonatomic, assign) NSUInteger highlightLength;
@property (nonatomic, assign) BOOL scrollToHighlight;
@end
@implementation FWHexViewController
- (instancetype)initWithPath:(NSString *)path { self = [super initWithNibName:nil bundle:nil]; if (self) _path = [path copy]; return self; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = FWColor(0xF2F4F8, 1);
    self.title = [NSString stringWithFormat:@"十六进制 · %@", self.displayName.length ? self.displayName : self.path.lastPathComponent];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"跳转" style:UIBarButtonItemStyleDone target:self action:@selector(gotoTapped)];
    self.navigationController.navigationBar.tintColor = FWColor(0x258FE0, 1);
    self.navigationController.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWColor(0x151A22, 1)};
    self.navigationController.navigationBar.standardAppearance.backgroundColor = UIColor.whiteColor;
    self.navigationController.navigationBar.scrollEdgeAppearance = self.navigationController.navigationBar.standardAppearance;
    NSError *err = nil;
    self.mapped = [NSData dataWithContentsOfFile:self.path options:NSDataReadingMappedIfSafe error:&err];
    if (!self.mapped) {
        UILabel *l = [UILabel new]; l.frame = CGRectMake(24, 160, self.view.bounds.size.width - 48, 120);
        l.numberOfLines = 0; l.textAlignment = NSTextAlignmentCenter; l.textColor = FWColor(0x7A8495, 1);
        l.text = [NSString stringWithFormat:@"无法打开文件\n%@", err.localizedDescription ?: @""]; [self.view addSubview:l]; return;
    }
    self.fileSize = self.mapped.length;
    self.matches = @[];
    self.currentMatch = -1;
    [self setupSearchUI];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardChanged:) name:UIKeyboardWillChangeFrameNotification object:nil];
    self.infoLabel = [[UILabel alloc] initWithFrame:CGRectMake(12, 6, self.view.bounds.size.width - 24, 28)];
    self.infoLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    self.infoLabel.textColor = FWColor(0x4B5565, 1); self.infoLabel.textAlignment = NSTextAlignmentCenter;
    self.infoLabel.adjustsFontSizeToFitWidth = YES; self.infoLabel.minimumScaleFactor = 0.75; self.infoLabel.numberOfLines = 1;
    [self.view addSubview:self.infoLabel];
    self.table = [[UITableView alloc] initWithFrame:CGRectMake(0, 38, self.view.bounds.size.width, self.view.bounds.size.height - 38 - 48) style:UITableViewStylePlain];
    self.table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.table.dataSource = self; self.table.delegate = self; self.table.rowHeight = 24;
    self.table.separatorStyle = UITableViewCellSeparatorStyleNone; self.table.backgroundColor = UIColor.whiteColor;
    self.table.showsVerticalScrollIndicator = YES;
    self.table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:self.table];
    self.bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, self.view.bounds.size.height - 48, self.view.bounds.size.width, 48)];
    self.bar.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
    UIBarButtonItem *prev = [[UIBarButtonItem alloc] initWithTitle:@"上一页" style:UIBarButtonItemStylePlain target:self action:@selector(prevPage)];
    UIBarButtonItem *next = [[UIBarButtonItem alloc] initWithTitle:@"下一页" style:UIBarButtonItemStylePlain target:self action:@selector(nextPage)];
    UIBarButtonItem *sp = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *edit = [[UIBarButtonItem alloc] initWithTitle:@"修改行" style:UIBarButtonItemStyleDone target:self action:@selector(editCurrentRow)];
    self.bar.items = @[prev, sp, edit, sp, next]; self.bar.tintColor = FWColor(0x258FE0, 1);
    [self.view addSubview:self.bar];
    [self loadPage];
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }
- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.searchBar) return;
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bottom = self.view.safeAreaInsets.bottom;
    CGFloat searchH = MAX(44.0, [self.searchBar sizeThatFits:CGSizeMake(w, 1000)].height);
    if (self.searchBar.showsScopeBar) searchH = MAX(searchH, 88.0);
    self.searchBar.frame = CGRectMake(0, top, w, searchH);
    CGFloat y = top + searchH;
    BOOL strip = self.searchBar.text.length > 0;
    self.resultBar.hidden = !strip;
    self.resultBar.frame = CGRectMake(0, y, w, strip ? 44 : 0);
    if (strip) y += 44;
    self.infoLabel.frame = CGRectMake(12, y + 4, w - 24, 28);
    CGFloat tableY = y + 34;
    CGFloat barY = h - bottom - 48;
    self.table.frame = CGRectMake(0, tableY, w, MAX(0, barY - tableY));
    self.bar.frame = CGRectMake(0, barY, w, 48);
}
- (void)keyboardChanged:(NSNotification *)note {
    CGRect kb = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect kbv = [self.view convertRect:kb fromView:nil];
    CGFloat overlap = MAX(0.0, CGRectGetMaxY(self.table.frame) - kbv.origin.y);
    NSTimeInterval dur = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    [UIView animateWithDuration:dur delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut animations:^{
        self.table.contentInset = UIEdgeInsetsMake(0, 0, overlap, 0);
        self.table.scrollIndicatorInsets = UIEdgeInsetsMake(0, 0, overlap, 0);
    } completion:nil];
}
- (void)setupSearchUI {
    UISearchBar *sb = [[UISearchBar alloc] init];
    sb.delegate = self; sb.searchBarStyle = UISearchBarStyleMinimal;
    sb.backgroundImage = [UIImage new]; sb.backgroundColor = UIColor.whiteColor;
    sb.placeholder = @"搜索文本或十六进制字节，回车跳转下一处";
    sb.scopeButtonTitles = @[@"文本", @"十六进制"]; sb.showsScopeBar = YES; sb.selectedScopeButtonIndex = 0;
    sb.tintColor = FWColor(0x258FE0, 1);
    sb.searchTextField.returnKeyType = UIReturnKeySearch;
    self.searchBar = sb; [self.view addSubview:sb];
    FWSearchResultBar *rb = [FWSearchResultBar new]; rb.hidden = YES;
    __weak typeof(self) ws = self;
    rb.onSelect = ^(NSInteger idx) { [ws jumpToMatchIndex:idx]; };
    self.resultBar = rb; [self.view addSubview:rb];
}
- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText { [self computeMatches]; }
- (void)searchBar:(UISearchBar *)searchBar selectedScopeButtonIndexDidChange:(NSInteger)selectedScope { [self computeMatches]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    if (!self.matches.count) [self computeMatches];
    if (!self.matches.count) return;
    NSInteger next = self.currentMatch < 0 ? 0 : ((self.currentMatch + 1) % (NSInteger)self.matches.count);
    [self jumpToMatchIndex:next];
}
- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar { [searchBar setShowsCancelButton:YES animated:YES]; }
- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar { [searchBar setShowsCancelButton:NO animated:YES]; }
- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    searchBar.text = @""; [searchBar setShowsCancelButton:NO animated:YES]; [searchBar resignFirstResponder];
    [self clearSearch];
}
- (void)clearSearch {
    self.matches = @[]; self.currentMatch = -1;
    self.highlightLength = 0;
    [self.resultBar clear];
    [self.table reloadData];
    [self.view setNeedsLayout]; [self.view layoutIfNeeded];
}
- (void)computeMatches {
    NSString *raw = self.searchBar.text ?: @"";
    NSString *q = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.matches = @[]; self.currentMatch = -1;
    self.highlightLength = 0;
    if (!q.length) {
        [self.resultBar clear];
        [self.table reloadData];
        [self.view setNeedsLayout]; [self.view layoutIfNeeded];
        return;
    }
    NSMutableData *needle = [NSMutableData data];
    NSString *errMsg = nil;
    if (self.searchBar.selectedScopeButtonIndex == 1) {
        NSMutableString *hs = [NSMutableString string];
        for (NSUInteger i = 0; i < q.length; i++) {
            unichar c = [q characterAtIndex:i];
            if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) continue;
            [hs appendFormat:@"%C", c];
        }
        NSString *h = [hs lowercaseString];
        if ([h hasPrefix:@"0x"]) h = [h substringFromIndex:2];
        if (!h.length || h.length % 2 != 0) { errMsg = @"十六进制字节格式无效（示例：48 65 6C）"; }
        else {
            for (NSUInteger i = 0; errMsg == nil && i < h.length; i += 2) {
                unsigned int v = 0;
                NSScanner *sc = [NSScanner scannerWithString:[h substringWithRange:NSMakeRange(i, 2)]];
                if (![sc scanHexInt:&v] || !sc.isAtEnd) { errMsg = @"十六进制字节包含非 0-9/A-F 字符"; break; }
                uint8_t b = (uint8_t)v; [needle appendBytes:&b length:1];
            }
        }
    } else {
        NSData *d = [q dataUsingEncoding:NSUTF8StringEncoding];
        if (d.length) [needle appendData:d];
    }
    NSMutableArray<NSDictionary *> *arr = [NSMutableArray array];
    if (!errMsg && needle.length) {
        NSUInteger nl = needle.length, total = self.mapped.length;
        unsigned long long pos = 0;
        while (pos + nl <= total && arr.count < 200) {
            NSRange r = [self.mapped rangeOfData:needle options:0 range:NSMakeRange((NSUInteger)pos, total - (NSUInteger)pos)];
            if (r.location == NSNotFound) break;
            NSMutableString *snip = [NSMutableString string];
            const uint8_t *b = (const uint8_t *)needle.bytes;
            for (NSUInteger i = 0; i < MIN(nl, (NSUInteger)8); i++) [snip appendFormat:@"%@%02X", i ? @" " : @"", b[i]];
            if (nl > 8) [snip appendString:@" …"];
            NSString *title = [NSString stringWithFormat:@"%lu. 0x%08llX · %@", (unsigned long)arr.count + 1, (unsigned long long)r.location, snip];
            [arr addObject:@{@"range": [NSValue valueWithRange:r], @"title": title}];
            pos = (unsigned long long)r.location + MAX((NSUInteger)1, r.length);
        }
    }
    self.matches = arr;
    if (errMsg) [self.resultBar showMessage:errMsg];
    else if (!arr.count) [self.resultBar showMessage:@"没有找到匹配内容"];
    else {
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (NSDictionary *d in arr) [titles addObject:d[@"title"] ?: @""];
        [self.resultBar showTitles:titles selected:-1];
    }
    [self.view setNeedsLayout]; [self.view layoutIfNeeded];
}
- (void)jumpToMatchIndex:(NSInteger)idx {
    if (idx < 0 || idx >= (NSInteger)self.matches.count) return;
    self.currentMatch = idx;
    NSRange r = [self.matches[idx][@"range"] rangeValue];
    self.highlightOffset = r.location; self.highlightLength = r.length;
    self.scrollToHighlight = YES;
    const unsigned long long pageBytes = 512ULL * 16ULL;
    self.pageOffset = ((unsigned long long)r.location / pageBytes) * pageBytes;
    [self loadPage];
    [self.resultBar selectIndex:idx];
}
- (void)loadPage {
    const unsigned long long pageBytes = 512ULL * 16ULL;
    if (self.fileSize == 0) self.pageOffset = 0;
    unsigned long long rounded = (self.pageOffset / 16) * 16;
    if (self.fileSize > 0 && rounded >= self.fileSize) rounded = ((self.fileSize - 1) / pageBytes) * pageBytes;
    if (rounded > self.fileSize) rounded = 0;
    self.pageOffset = rounded;
    unsigned long long avail = (self.fileSize > rounded) ? (self.fileSize - rounded) : 0;
    NSUInteger len = (NSUInteger)MIN(pageBytes, avail);
    self.pageData = [self.mapped subdataWithRange:NSMakeRange((NSUInteger)rounded, len)];
    self.infoLabel.text = [NSString stringWithFormat:@"偏移 0x%llX - 0x%llX / 0x%llX（点行修改）", rounded, rounded + len, self.fileSize];
    [self.table reloadData];
    if (self.scrollToHighlight) {
        self.scrollToHighlight = NO;
        if (self.highlightLength > 0 && self.highlightOffset >= rounded && self.highlightOffset < rounded + len) {
            NSUInteger row = (NSUInteger)((self.highlightOffset - rounded) / 8);
            if (row < (NSUInteger)[self.table numberOfRowsInSection:0]) {
                [self.table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)row inSection:0] atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
                return;
            }
        }
    }
    [self.table setContentOffset:CGPointZero animated:NO];
}
- (void)prevPage { self.highlightLength = 0; if (self.pageOffset >= 512ULL * 16ULL) { self.pageOffset -= 512ULL * 16ULL; [self loadPage]; } }
- (void)nextPage { self.highlightLength = 0; if (self.pageOffset + 512ULL * 16ULL < self.fileSize) { self.pageOffset += 512ULL * 16ULL; [self loadPage]; } }
- (BOOL)isAppendRow:(NSUInteger)row {
    /* 最后一页末尾多显示一行空行：文件 0 字节时也能点它写入第一批字节 */
    NSUInteger existingRows = (self.pageData.length + 7) / 8;
    return row == existingRows && (self.pageOffset + self.pageData.length >= self.fileSize);
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    NSUInteger rows = (self.pageData.length + 7) / 8;
    if (self.pageOffset + self.pageData.length >= self.fileSize) rows += 1; // 末尾空行
    return rows;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"h"];
    if (!cell) { cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"h"]; cell.selectionStyle = UITableViewCellSelectionStyleNone; }
    cell.backgroundColor = UIColor.whiteColor;
    if ([self isAppendRow:indexPath.row]) {
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        cell.textLabel.textColor = FWColor(0x258FE0, 1);
        cell.textLabel.adjustsFontSizeToFitWidth = YES; cell.textLabel.minimumScaleFactor = 0.6;
        cell.textLabel.text = [NSString stringWithFormat:@"%08llX  ＋ 空行（点此写入字节）", self.fileSize];
        return cell;
    }
    NSUInteger off = indexPath.row * 8;
    NSUInteger n = MIN((NSUInteger)8, self.pageData.length - off);
    const uint8_t *p = (const uint8_t *)self.pageData.bytes + off;
    NSMutableString *hex = [NSMutableString string];
    NSMutableString *ascii = [NSMutableString string];
    for (NSUInteger i = 0; i < 8; i++) {
        if (i < n) { [hex appendFormat:@"%02X ", p[i]]; [ascii appendFormat:@"%c", (p[i] >= 32 && p[i] < 127) ? p[i] : '.']; }
        else { [hex appendString:@"   "]; }
        if (i == 3) [hex appendString:@" "];
    }
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    cell.textLabel.textColor = FWColor(0x1B2230, 1);
    cell.textLabel.adjustsFontSizeToFitWidth = YES; cell.textLabel.minimumScaleFactor = 0.6;   // 窄屏自动缩小，避免截断
    cell.textLabel.text = [NSString stringWithFormat:@"%08llX  %@ |%@|", self.pageOffset + off, hex, ascii];
    BOOL hit = NO;
    if (self.highlightLength > 0) {
        NSRange rowR = NSMakeRange((NSUInteger)(self.pageOffset + off), n);
        NSRange hr = NSMakeRange((NSUInteger)self.highlightOffset, self.highlightLength);
        hit = NSIntersectionRange(rowR, hr).length > 0;
    }
    cell.backgroundColor = hit ? FWColor(0xFFE68A, 0.85) : UIColor.whiteColor;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [self editRowAtIndex:indexPath.row];
}
- (void)editCurrentRow {
    /* 选当前屏幕中间附近的那一行，而不是永远改当前页第一行；末尾空行只通过点按进入 */
    NSInteger rows = [self.table numberOfRowsInSection:0];
    if (rows > 0 && [self isAppendRow:(NSUInteger)(rows - 1)]) rows -= 1;
    if (rows <= 0) return;
    CGFloat midY = self.table.contentOffset.y + self.table.bounds.size.height / 2.0;
    NSInteger row = (NSInteger)(midY / 24.0);
    NSArray<NSIndexPath *> *vis = [self.table indexPathsForVisibleRows];
    if (vis.count) {
        NSInteger bestRow = NSNotFound; CGFloat bestD = CGFLOAT_MAX;
        CGRect center = CGRectMake(0, midY, 1, 1);
        for (NSIndexPath *ip in vis) {
            if (ip.row >= rows) continue;
            CGRect r = [self.table rectForRowAtIndexPath:ip];
            CGFloat d = fabs(CGRectGetMidY(r) - CGRectGetMidY(center));
            if (d < bestD) { bestD = d; bestRow = ip.row; }
        }
        if (bestRow != NSNotFound) row = bestRow;
    }
    if (row < 0) row = 0;
    if (row >= rows) row = rows - 1;
    [self editRowAtIndex:(NSUInteger)row];
}
- (void)editRowAtIndex:(NSUInteger)row {
    BOOL appendRow = [self isAppendRow:row];
    NSUInteger off = appendRow ? 0 : row * 8;
    if (!appendRow && off >= self.pageData.length) return;
    unsigned long long absOff = appendRow ? self.fileSize : self.pageOffset + off;
    NSUInteger n = appendRow ? 0 : MIN((NSUInteger)8, self.pageData.length - off);
    const uint8_t *p = appendRow ? NULL : (const uint8_t *)self.pageData.bytes + off;
    NSMutableString *hex = [NSMutableString string];
    for (NSUInteger i = 0; i < n; i++) [hex appendFormat:@"%@%02X", i ? @" " : @"", p[i]];
    NSString *title = appendRow ? [NSString stringWithFormat:@"写入字节 · 空行 0x%08llX", absOff]
                                : [NSString stringWithFormat:@"修改字节 · 行 0x%08llX", absOff];
    NSString *message = appendRow ? @"在文件末尾追加十六进制字节（如 48 65 6C）；偏移默认是当前文件末尾"
                                  : @"偏移（十六进制，可改到文件末尾追加）与新的十六进制字节（如 48 65 6C）";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.text = [NSString stringWithFormat:@"%08llX", absOff]; tf.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular]; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){
        tf.text = hex; tf.placeholder = @"十六进制字节，如 48 65 6C";
        tf.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"写入" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        NSString *os = [[ac.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        if ([os hasPrefix:@"0x"]) os = [os substringFromIndex:2];
        char *end = NULL; unsigned long long o = strtoull(os.UTF8String, &end, 16);
        if (!os.length || !end || *end || o > ws.fileSize) {
            [ws showMsg:(o > ws.fileSize ? @"偏移不能超过文件末尾；追加请使用末尾空行" : @"偏移无效")]; return;
        }
        NSString *hs = ac.textFields[1].text ?: @"";
        NSMutableData *bytes = [NSMutableData data];
        NSArray *parts = [hs componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        for (NSString *part in parts) {
            if (!part.length) continue;
            if (part.length % 2 != 0) { [ws showMsg:@"十六进制字节必须是偶数位，例如 48 65 6C"]; return; }
            for (NSUInteger i = 0; i < part.length; i += 2) {
                NSString *by = [part substringWithRange:NSMakeRange(i, 2)];
                unsigned int v = 0; NSScanner *sc = [NSScanner scannerWithString:by];
                if (![sc scanHexInt:&v] || sc.isAtEnd == NO) { [ws showMsg:@"包含非十六进制字符"]; return; }
                uint8_t b = (uint8_t)v; [bytes appendBytes:&b length:1];
            }
        }
        if (!bytes.length) { [ws showMsg:@"请输入要写入的字节"]; return; }
        unsigned long long oldSize = ws.fileSize;
        BOOL extends = (o + bytes.length > oldSize);
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:ws.path];
        if (!fh) { [ws showMsg:@"文件不可写"]; return; }
        @try {
            [fh seekToFileOffset:o]; [fh writeData:bytes]; [fh synchronizeFile]; [fh closeFile];
        } @catch (NSException *ex) { [ws showMsg:[NSString stringWithFormat:@"写入失败：%@", ex.reason ?: @""]]; return; }
        ws.pageOffset = (o / (512ULL * 16ULL)) * (512ULL * 16ULL);
        NSData *fresh = [NSData dataWithContentsOfFile:ws.path options:NSDataReadingMappedIfSafe error:nil];
        if (!fresh) {
            [ws showMsg:@"写入成功，但重新读取文件失败，请关闭后重新打开"];
            if (ws.onSaved) ws.onSaved();
            return;
        }
        ws.mapped = fresh;
        ws.fileSize = fresh.length;
        ws.highlightLength = 0;
        [ws loadPage];
        if ([ws.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length) [ws computeMatches];
        NSString *done = extends ? [NSString stringWithFormat:@"已写入 %lu 字节，文件已扩展至 %llu 字节", (unsigned long)bytes.length, ws.fileSize]
                                 : [NSString stringWithFormat:@"已写入 %lu 字节", (unsigned long)bytes.length];
        [FWHud toast:done];
        if (ws.onSaved) ws.onSaved();
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)gotoTapped {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"跳转偏移" message:@"输入十六进制偏移，例如 0x100 或 1A0" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf){ tf.placeholder = @"十六进制偏移"; tf.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular]; tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters; tf.autocorrectionType = UITextAutocorrectionTypeNo; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"跳转" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *s = [[ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        if ([s hasPrefix:@"0x"]) s = [s substringFromIndex:2];
        char *end = NULL; unsigned long long o = strtoull(s.UTF8String, &end, 16);
        if (!s.length || !end || *end || o > ws.fileSize) { [ws showMsg:@"偏移无效或超出文件末尾"]; return; }
        ws.highlightLength = 0;
        ws.pageOffset = o; [ws loadPage];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)showMsg:(NSString *)msg {
    FWShowAlertOn(self, @"十六进制编辑", msg, 0);
}
@end
