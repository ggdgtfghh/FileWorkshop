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

#pragma mark - XML Editor (binary AXML)

@interface FWAxmlViewController () <UITextViewDelegate>
@property (nonatomic, copy) NSString *sourcePath;
@property (nonatomic, copy) NSString *entryName;
@property (nonatomic, strong) NSData *data;
@property (nonatomic, assign) FWAxmlDoc *doc;
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, assign) FWArscDoc *arsc;
@property (nonatomic, assign) BOOL dirty;
@property (nonatomic, assign) BOOL saving;
@end
@implementation FWAxmlViewController
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName dataPath:(NSString *)dataPath {
    NSData *d = dataPath.length ? [NSData dataWithContentsOfFile:dataPath] : nil;
    return [self initWithSourcePath:sourcePath entryName:entryName data:d];
}
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName data:(NSData *)data {
    self = [super initWithNibName:nil bundle:nil];
    if (self) { _sourcePath = [sourcePath copy]; _entryName = [entryName copy]; _data = data; }
    return self;
}
- (void)dealloc {
    if (_doc) fw_axml_free(_doc);
    if (_arsc) fw_arsc_free(_arsc);
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = FWColor(0xF2F4F8, 1);
    self.title = @"XML 编辑器";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(saveTapped)];
    self.navigationController.navigationBar.tintColor = FWColor(0x258FE0, 1);
    self.navigationController.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWColor(0x151A22, 1)};
    self.navigationController.navigationBar.standardAppearance.backgroundColor = UIColor.whiteColor;
    self.navigationController.navigationBar.scrollEdgeAppearance = self.navigationController.navigationBar.standardAppearance;
    char err[512] = {0};
    if (!self.data.length || fw_axml_parse(self.data.bytes, self.data.length, &_doc, err, sizeof(err)) != 0) {
        UILabel *l = [UILabel new]; l.frame = CGRectMake(24, 160, self.view.bounds.size.width - 48, 120);
        l.numberOfLines = 0; l.textAlignment = NSTextAlignmentCenter; l.textColor = FWColor(0x7A8495, 1);
        l.text = [NSString stringWithFormat:@"无法解析二进制 XML\n%s", err]; [self.view addSubview:l]; return;
    }
    self.hintLabel = [UILabel new];
    self.hintLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    self.hintLabel.textColor = FWColor(0x7C8595, 1);
    self.hintLabel.numberOfLines = 2;
    self.hintLabel.text = @"自动注释会提示属性含义，并标出 @0x 资源引用对应的资源；直接改属性值即可，注释保存时会被忽略。";
    [self.view addSubview:self.hintLabel];
    self.textView = [UITextView new];
    self.textView.backgroundColor = UIColor.whiteColor;
    self.textView.textColor = FWColor(0x1B2230, 1);
    self.textView.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.textView.textContainerInset = UIEdgeInsetsMake(12, 10, 24, 10);
    self.textView.autocorrectionType = UITextAutocorrectionTypeNo;
    self.textView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.textView.spellCheckingType = UITextSpellCheckingTypeNo;
    self.textView.smartQuotesType = UITextSmartQuotesTypeNo;
    self.textView.smartDashesType = UITextSmartDashesTypeNo;
    self.textView.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    self.textView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.textView.delegate = self;
    if (self.entryName.length && self.sourcePath.length) {
        NSData *arscData = FWZipEntryData(self.sourcePath, @"resources.arsc");
        if (arscData.length) {
            char aerr[256] = {0};
            if (fw_arsc_parse(arscData.bytes, arscData.length, &_arsc, aerr, sizeof(aerr)) != 0) _arsc = NULL;
        }
    }
    char *txt = fw_axml_to_text_annotated(self.doc, FWAXmlHintCallback, self.arsc);
    self.textView.text = txt ? [NSString stringWithUTF8String:txt] : @"";
    free(txt);
    [self.view addSubview:self.textView];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bottom = self.view.safeAreaInsets.bottom;
    self.hintLabel.frame = CGRectMake(16, top + 6, w - 32, 34);
    self.textView.frame = CGRectMake(0, top + 44, w, MAX(0, h - top - 44 - bottom));
}
- (void)textViewDidChange:(UITextView *)textView { self.dirty = YES; }
- (void)closeTapped {
    if (self.saving) return;
    if (!self.dirty) { [self dismissViewControllerAnimated:YES completion:nil]; return; }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"放弃修改？" message:@"XML 修改还没保存。" preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"继续编辑" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"放弃并关闭" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){ [self dismissViewControllerAnimated:YES completion:nil]; }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)showResultTitle:(NSString *)title message:(NSString *)msg dismiss:(BOOL)dismiss {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:(dismiss ? @"完成" : @"知道了") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        if (!dismiss) return;
        UIViewController *nav = ws.navigationController;
        if (nav) [nav dismissViewControllerAnimated:YES completion:nil];
        else [ws dismissViewControllerAnimated:YES completion:nil];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)saveTapped {
    if (!self.doc || self.saving) return;
    self.saving = YES; [FWHud show:@"正在保存 XML…"];
    self.navigationItem.leftBarButtonItem.enabled = NO;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    NSString *text = [self.textView.text copy];
    NSString *sourcePath = self.sourcePath, *entryName = self.entryName;
    FWAxmlDoc *doc = self.doc;
    FWAxmlViewController *holdSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        (void)holdSelf;
        uint8_t *out = NULL; size_t outLen = 0; char err[512] = {0};
        int r = fw_axml_apply_text(doc, text.UTF8String, &out, &outLen, err, sizeof(err));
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
                    ? @"XML 已写回 APK（字符串池已重建）。\n原 APK 签名已失效，请退出后点「签名」重新签名。"
                    : @"XML 已保存（字符串池已重建）。";
                [self showResultTitle:@"保存成功" message:msg dismiss:YES];
            } else {
                [self showResultTitle:@"保存失败" message:errMsg dismiss:NO];
            }
        });
    });
}
@end
