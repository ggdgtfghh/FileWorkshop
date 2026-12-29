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

#pragma mark - Text Editor

@interface FWTextViewController () <UITextViewDelegate, UISearchBarDelegate>
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) UITextView *tv;
@property (nonatomic, assign) BOOL dirty;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) FWSearchResultBar *resultBar;
@property (nonatomic, strong) NSArray<NSDictionary *> *matches;
@property (nonatomic, assign) NSInteger currentMatch;
@property (nonatomic, assign) NSRange highlightRange;
@property (nonatomic, strong) UIView *highlightView;
@property (nonatomic, assign) NSStringEncoding textEncoding;
@end
@implementation FWTextViewController
- (instancetype)initWithPath:(NSString *)path { self = [super initWithNibName:nil bundle:nil]; if (self) _path = [path copy]; return self; }
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = FWColor(0xF2F4F8, 1);
    self.title = self.displayName.length ? self.displayName : self.path.lastPathComponent;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(saveTapped)];
    self.navigationController.navigationBar.tintColor = FWColor(0x258FE0, 1);
    self.navigationController.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWColor(0x151A22, 1)};
    self.navigationController.navigationBar.standardAppearance.backgroundColor = UIColor.whiteColor;
    self.navigationController.navigationBar.scrollEdgeAppearance = self.navigationController.navigationBar.standardAppearance;
    NSData *d = [NSData dataWithContentsOfFile:self.path];
    NSStringEncoding enc = NSUTF8StringEncoding;
    NSString *text = d ? [[NSString alloc] initWithData:d encoding:enc] : nil;
    if (!text && d) { enc = NSISOLatin1StringEncoding; text = [[NSString alloc] initWithData:d encoding:enc]; }
    if (!text) text = @"";
    self.textEncoding = enc;
    self.matches = @[]; self.currentMatch = -1; self.highlightRange = NSMakeRange(0, 0);
    self.tv = [[UITextView alloc] initWithFrame:self.view.bounds];
    self.tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tv.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    self.tv.textColor = FWColor(0x1B2230, 1); self.tv.backgroundColor = UIColor.whiteColor;
    self.tv.textContainerInset = UIEdgeInsetsMake(14, 12, 24, 12);
    self.tv.autocorrectionType = UITextAutocorrectionTypeNo; self.tv.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.tv.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tv.text = text; self.tv.delegate = self;
    [self.view addSubview:self.tv];
    [self setupSearchUI];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardChanged:) name:UIKeyboardWillChangeFrameNotification object:nil];
}
- (void)setupSearchUI {
    UISearchBar *sb = [[UISearchBar alloc] init];
    sb.delegate = self; sb.searchBarStyle = UISearchBarStyleMinimal;
    sb.backgroundImage = [UIImage new]; sb.backgroundColor = UIColor.whiteColor;
    sb.placeholder = @"搜索文本（支持相近匹配，回车跳转下一处）";
    sb.tintColor = FWColor(0x258FE0, 1);
    sb.searchTextField.returnKeyType = UIReturnKeySearch;
    self.searchBar = sb; [self.view addSubview:sb];
    FWSearchResultBar *rb = [FWSearchResultBar new]; rb.hidden = YES;
    __weak typeof(self) ws = self;
    rb.onSelect = ^(NSInteger idx) { [ws jumpToMatchIndex:idx]; };
    self.resultBar = rb; [self.view addSubview:rb];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bottom = self.view.safeAreaInsets.bottom;
    self.searchBar.frame = CGRectMake(0, top, w, 48);
    CGFloat y = top + 48;
    BOOL strip = self.searchBar.text.length > 0;
    self.resultBar.hidden = !strip;
    self.resultBar.frame = CGRectMake(0, y, w, strip ? 44 : 0);
    if (strip) y += 44;
    self.tv.frame = CGRectMake(0, y, w, MAX(0, h - y - bottom));
}
- (void)keyboardChanged:(NSNotification *)note {
    CGRect kb = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect kbv = [self.view convertRect:kb fromView:nil];
    CGFloat overlap = MAX(0.0, CGRectGetMaxY(self.tv.frame) - kbv.origin.y);
    NSTimeInterval dur = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    [UIView animateWithDuration:dur delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut animations:^{
        self.tv.contentInset = UIEdgeInsetsMake(0, 0, overlap, 0);
        self.tv.scrollIndicatorInsets = UIEdgeInsetsMake(0, 0, overlap, 0);
    } completion:nil];
}
- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText { [self computeMatches]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    if (!self.matches.count) [self computeMatches];
    if (!self.matches.count) return; // 没有结果就留在搜索框，绝不把回车送给正文变成换行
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
    [self removeHighlight];
    [self.resultBar clear];
    [self.view setNeedsLayout]; [self.view layoutIfNeeded];
}
- (void)computeMatches {
    NSString *raw = self.searchBar.text ?: @"";
    NSString *q = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.currentMatch = -1;
    [self removeHighlight];
    if (!q.length) {
        self.matches = @[];
        [self.resultBar clear];
        [self.view setNeedsLayout]; [self.view layoutIfNeeded];
        return;
    }
    NSString *text = self.tv.text ?: @"";
    NSArray<NSDictionary *> *rs = FWFindSimilarRanges(text, q, 200);
    self.matches = rs;
    if (!rs.count) {
        [self.resultBar showMessage:@"没有找到相近内容，换个关键词试试"];
    } else {
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (NSUInteger i = 0; i < rs.count; i++) {
            NSRange r = [rs[i][@"range"] rangeValue];
            NSString *sn = FWSearchSnippet(text, r);
            [titles addObject:[NSString stringWithFormat:@"%lu. %@", (unsigned long)i + 1, sn ?: @""]];
        }
        [self.resultBar showTitles:titles selected:-1];
    }
    [self.view setNeedsLayout]; [self.view layoutIfNeeded];
}
- (void)removeHighlight {
    [self.highlightView removeFromSuperview];
    self.highlightView = nil;
    self.highlightRange = NSMakeRange(0, 0);
}
- (void)placeHighlightForRange:(NSRange)r {
    if (r.length == 0 || NSMaxRange(r) > self.tv.textStorage.length) { [self removeHighlight]; return; }
    self.highlightRange = r;
    NSLayoutManager *lm = self.tv.layoutManager;
    [lm ensureLayoutForCharacterRange:r];
    NSRange gr = [lm glyphRangeForCharacterRange:r actualCharacterRange:NULL];
    CGRect rect = [lm boundingRectForGlyphRange:gr inTextContainer:self.tv.textContainer];
    CGRect hf = CGRectMake(rect.origin.x + self.tv.textContainerInset.left - 2.0,
                           rect.origin.y + self.tv.textContainerInset.top - 1.0,
                           MAX(rect.size.width + 4.0, 8.0),
                           MAX(rect.size.height + 2.0, 14.0));
    if (!self.highlightView) {
        self.highlightView = [UIView new];
        self.highlightView.userInteractionEnabled = NO;
        self.highlightView.backgroundColor = FWColor(0xFFE066, 0.42);
        self.highlightView.layer.cornerRadius = 3.0;
        [self.tv addSubview:self.highlightView];
    }
    self.highlightView.frame = hf;
    [self.tv bringSubviewToFront:self.highlightView];
}
- (void)jumpToMatchIndex:(NSInteger)idx {
    if (idx < 0 || idx >= (NSInteger)self.matches.count) return;
    NSRange r = [self.matches[idx][@"range"] rangeValue];
    if (NSMaxRange(r) > self.tv.textStorage.length) return;
    self.currentMatch = idx;
    [self removeHighlight];
    [self placeHighlightForRange:r];
    NSLayoutManager *lm = self.tv.layoutManager;
    [lm ensureLayoutForCharacterRange:r];
    NSRange gr = [lm glyphRangeForCharacterRange:r actualCharacterRange:NULL];
    CGRect rect = [lm boundingRectForGlyphRange:gr inTextContainer:self.tv.textContainer];
    CGFloat y = rect.origin.y + self.tv.textContainerInset.top - 80.0;
    CGFloat minY = -self.tv.contentInset.top;
    CGFloat maxY = MAX(minY, self.tv.contentSize.height + self.tv.contentInset.bottom - self.tv.bounds.size.height + self.tv.textContainerInset.bottom);
    if (y < minY) y = minY;
    if (y > maxY) y = maxY;
    [self.tv setContentOffset:CGPointMake(0, y) animated:YES];
    [self.resultBar selectIndex:idx];
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {}
- (void)textViewDidBeginEditing:(UITextView *)textView {
    [self removeHighlight];
    self.currentMatch = -1;
    [self.resultBar selectIndex:-1];
}
- (void)textViewDidChange:(UITextView *)textView {
    self.dirty = YES;
    if (self.searchBar.text.length > 0) {
        self.matches = @[]; self.currentMatch = -1;
        [self removeHighlight];
        [self.resultBar showMessage:@"文本已修改，点搜索框按搜索键重新查找"];
    }
}
- (void)closeTapped {
    if (!self.dirty) { [self dismissViewControllerAnimated:YES completion:nil]; return; }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"放弃修改？" message:@"文本还没有保存。" preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"继续编辑" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"放弃并关闭" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){ [self dismissViewControllerAnimated:YES completion:nil]; }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)saveTapped {
    NSError *err = nil;
    /* 保持原文件编码：原先能按 UTF-8 读出的就写 UTF-8；只能按 Latin-1 读出的仍按 Latin-1 写回，避免把原字节改坏 */
    NSStringEncoding enc = self.textEncoding ?: NSUTF8StringEncoding;
    if (![self.tv.text writeToFile:self.path atomically:YES encoding:enc error:&err]) {
        NSString *msg = err.localizedDescription ?: @"写入失败";
        if (enc != NSUTF8StringEncoding) msg = [msg stringByAppendingString:@"（原文件不是 UTF-8 编码，新输入的内容可能包含该编码无法保存的字符）"];
        FWShowAlertOn(self, @"保存失败", msg, 0);
    } else {
        self.dirty = NO;
        [FWHud toast:(enc == NSUTF8StringEncoding ? @"文本已保存（UTF-8）" : @"文本已保存（保持原 Latin-1 编码）")];
        if (self.onSaved) self.onSaved();
    }
}
@end
