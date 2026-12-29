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

#pragma mark - Tools

static unsigned long long FWTempDirectorySize(NSString *dir, NSUInteger *fileCount) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (!dir.length || ![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) {
        if (fileCount) *fileCount = 0;
        return 0;
    }
    unsigned long long total = 0;
    NSUInteger count = 0;
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:dir];
    for (NSString *rel in en) {
        NSString *full = [dir stringByAppendingPathComponent:rel];
        NSDictionary *at = [fm attributesOfItemAtPath:full error:nil];
        if ([at[NSFileType] isEqualToString:NSFileTypeRegular]) {
            total += [at[NSFileSize] unsignedLongLongValue];
            count++;
        }
    }
    if (fileCount) *fileCount = count;
    return total;
}

@interface FWToolsViewController ()
@property (nonatomic, assign) unsigned long long tempSize;
@property (nonatomic, assign) NSUInteger tempFileCount;
@property (nonatomic, assign) BOOL tempSizeReady;
@property (nonatomic, assign) BOOL estimatingTemp;
@end

@implementation FWToolsViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"工具";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeTapped)];
    self.navigationController.navigationBar.tintColor = FWColor(0x258FE0, 1);
    self.navigationController.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWColor(0x151A22, 1)};
    self.navigationController.navigationBar.standardAppearance.backgroundColor = UIColor.whiteColor;
    self.navigationController.navigationBar.scrollEdgeAppearance = self.navigationController.navigationBar.standardAppearance;
    self.tableView.backgroundColor = FWColor(0xF2F4F8, 1);
    self.tableView.rowHeight = 62;
    self.tempSizeReady = NO;
    self.estimatingTemp = NO;
    self.tempSize = 0;
    self.tempFileCount = 0;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshTempSize];
}
- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"选择文件后打开对应功能";
    if (section == 1) return @"使用提示";
    return @"维护";
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 4;
    if (section == 1) return 3;
    return 1;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    c.backgroundColor = UIColor.whiteColor;
    c.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    c.textLabel.textColor = FWColor(0x1B2230, 1);
    c.detailTextLabel.font = [UIFont systemFontOfSize:12];
    c.detailTextLabel.textColor = FWColor(0x7A8495, 1);
    c.detailTextLabel.numberOfLines = 2;
    if (indexPath.section == 0) {
        NSArray *titles = @[@"十六进制编辑器", @"ARSC 编辑器", @"DEX 查看器", @"解压压缩包（ZIP/7Z/RAR）"];
        NSArray *descs = @[@"选择任意文件，逐字节查看与修改", @"选择 resources.arsc 进入 ARSC 编辑器；APK 可从文件详情打开", @"选择 classes.dex 或 DEX 文件，查看类、方法和字符串", @"选择 7z / ZIP / RAR 等压缩包，输入密码后解压"];
        c.textLabel.text = titles[indexPath.row]; c.detailTextLabel.text = descs[indexPath.row];
        c.accessoryType = UITableViewCellAccessoryDisclosureIndicator; c.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else if (indexPath.section == 1) {
        NSArray *titles = @[@"文件详情里的操作", @"压缩与密码", @"7Z / 加密压缩包"];
        NSArray *descs = @[
            @"APK 显示“打包 APK”、ARSC、DEX 等功能；ZIP 只显示压缩/解压，没有单独“打包 ZIP”。",
            @"任意文件 → 压缩为 ZIP；密码输入框留空则不加密，输入密码则 AES-256 加密。",
            @"点列表里的 7z/rar/zip 选“解压”，输入正确密码即可解密解压。"
        ];
        c.textLabel.text = titles[indexPath.row]; c.detailTextLabel.text = descs[indexPath.row];
        c.accessoryType = UITableViewCellAccessoryNone; c.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        c.textLabel.text = @"清理临时缓存";
        if (self.estimatingTemp || !self.tempSizeReady) {
            c.detailTextLabel.text = @"正在估算临时文件大小…\n只清理解包 ARSC/DEX 的临时副本，不影响 Documents 里的文件";
        } else if (self.tempFileCount == 0) {
            c.detailTextLabel.text = @"已占用 0 B · 暂无临时文件\n只清理解包 ARSC/DEX 的临时副本，不影响 Documents 里的文件";
        } else {
            c.detailTextLabel.text = [NSString stringWithFormat:@"已占用约 %@（%lu 个文件，%llu 字节）\n点此清理会先要求确认，不影响 Documents 里的文件", FWHumanSize(self.tempSize), (unsigned long)self.tempFileCount, self.tempSize];
        }
        c.accessoryType = UITableViewCellAccessoryNone; c.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    return c;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        self.pendingMode = indexPath.row;
        UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.data"] inMode:UIDocumentPickerModeImport];
        dp.delegate = self; dp.allowsMultipleSelection = NO;
        [self presentViewController:dp animated:YES completion:nil];
    } else if (indexPath.section == 2) {
        [self confirmClearTemp];
    }
}
- (NSString *)tempDirPath {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"FileLabTmp"];
}
- (void)reloadTempRow {
    if ([self.tableView numberOfSections] > 2 && [self.tableView numberOfRowsInSection:2] > 0) {
        [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:0 inSection:2]] withRowAnimation:UITableViewRowAnimationNone];
    }
}
- (void)refreshTempSize {
    if (self.estimatingTemp) return;
    self.estimatingTemp = YES;
    self.tempSizeReady = NO;
    [self reloadTempRow];
    NSString *dir = [self tempDirPath];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSUInteger count = 0;
        unsigned long long size = FWTempDirectorySize(dir, &count);
        dispatch_async(dispatch_get_main_queue(), ^{
            FWToolsViewController *ss = ws;
            if (!ss) return;
            ss.tempSize = size; ss.tempFileCount = count;
            ss.tempSizeReady = YES; ss.estimatingTemp = NO;
            [ss reloadTempRow];
        });
    });
}
- (void)confirmClearTemp {
    if (self.tempSizeReady && !self.estimatingTemp) {
        [self showClearConfirmWithSize:self.tempSize count:self.tempFileCount];
        return;
    }
    NSString *dir = [self tempDirPath];
    [FWHud show:@"正在估算…"];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSUInteger count = 0;
        unsigned long long size = FWTempDirectorySize(dir, &count);
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            FWToolsViewController *ss = ws;
            if (!ss) return;
            ss.tempSize = size; ss.tempFileCount = count;
            ss.tempSizeReady = YES; ss.estimatingTemp = NO;
            [ss reloadTempRow];
            [ss showClearConfirmWithSize:size count:count];
        });
    });
}
- (void)showClearConfirmWithSize:(unsigned long long)size count:(NSUInteger)count {
    if (count == 0 || size == 0) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"清理临时缓存" message:@"当前没有临时文件（占用 0 B），无需清理。" preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
        return;
    }
    NSString *msg = [NSString stringWithFormat:@"当前临时文件 %lu 个，占用约 %@（%llu 字节）。\n清理后只会删除解包 ARSC/DEX 生成的临时副本，不会影响 Documents 里的文件。", (unsigned long)count, FWHumanSize(size), size];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"确认清理临时缓存？" message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"确认清理" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [ws doClearTempWithEstimatedSize:size];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)doClearTempWithEstimatedSize:(unsigned long long)estimated {
    NSString *dir = [self tempDirPath];
    [FWHud show:@"正在清理…"];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *err = nil;
        BOOL ok = YES;
        if ([fm fileExistsAtPath:dir]) ok = [fm removeItemAtPath:dir error:&err];
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            FWToolsViewController *ss = ws;
            if (!ss) return;
            if (!ok) {
                UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"清理失败" message:err.localizedDescription ?: @"无法删除临时文件" preferredStyle:UIAlertControllerStyleAlert];
                [ac addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
                [ss presentViewController:ac animated:YES completion:nil];
                [ss refreshTempSize];
                return;
            }
            ss.tempSize = 0; ss.tempFileCount = 0; ss.tempSizeReady = YES; ss.estimatingTemp = NO;
            [ss reloadTempRow];
            [FWHud toast:[NSString stringWithFormat:@"临时文件已清理，释放约 %@", FWHumanSize(estimated)]];
            [ss refreshTempSize];
        });
    });
}
- (NSString *)copyIntoDocuments:(NSURL *)u {
    [u startAccessingSecurityScopedResource];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dest = FWUniquePath([docs stringByAppendingPathComponent:u.lastPathComponent]);
    NSError *err = nil;
    BOOL ok = [[NSFileManager defaultManager] copyItemAtPath:u.path toPath:dest error:&err];
    [u stopAccessingSecurityScopedResource];
    if (!ok) { [FWHud toast:err.localizedDescription ?: @"导入失败"]; return nil; }
    return dest;
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *u = urls.firstObject; if (!u) return;
    NSInteger mode = self.pendingMode;
    NSString *dest = [self copyIntoDocuments:u];
    if (!dest) return;
    __weak typeof(self) ws = self;
    __weak typeof(self) wself = self;
    FWRootViewController *capturedRoot = self.rootVC;
    void (^afterClose)(void) = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            FWRootViewController *root = capturedRoot ?: ws.rootVC ?: (FWRootViewController *)UIApplication.sharedApplication.keyWindow.rootViewController;
            if (!root) return;
            [root reloadData];
            FWFileKind kind = FWDetectKind(dest, NO);
            NSDictionary *it = @{@"name": dest.lastPathComponent, @"path": dest, @"isDir": @NO,
                                 @"kind": @(kind), @"kindLabel": FWKindLabel(kind), @"size": @0, @"date": [NSDate date], @"ext": FWExtLower(dest)};
            if (mode == 0) [root openHex:dest];
            else if (mode == 1) [root openARSCItem:it];
            else if (mode == 2) [root openDEXItem:it];
            else [root extractItem:it];
        });
    };
    /* 工具面板本身是盖在根界面上的模态；必须把整个工具面板一起关掉，否则根界面还处于“正在展示工具面板”状态，打不开编辑器 */
    UIViewController *presenter = wself.navigationController.presentingViewController ?: wself.presentingViewController;
    if (presenter) [presenter dismissViewControllerAnimated:YES completion:afterClose];
    else [self dismissViewControllerAnimated:YES completion:afterClose];
}
@end
