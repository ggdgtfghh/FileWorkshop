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

@implementation FWSettingsViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"设置";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeTapped)];
    FWApplyNavAppearance(self.navigationController);
    self.tableView.backgroundColor = FWThemeBackground();
    self.tableView.separatorColor = FWThemeSeparatorColor();
}
- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 4; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @[@"界面风格", @"关于", @"已支持功能", @"存储位置"][section];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 3;
    if (section == 1) return 4;
    if (section == 2) return 6;
    return 1;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        FWUITheme t = (FWUITheme)indexPath.row;
        if (t != FWCurrentTheme()) {
            FWSetCurrentTheme(t);
            [[NSNotificationCenter defaultCenter] postNotificationName:@"FWThemeChangedNotification" object:nil];
            /* 切换风格：先关掉设置页，再立即按新风格重建主界面 */
            AppDelegate *del = (AppDelegate *)UIApplication.sharedApplication.delegate;
            UIViewController *nav = self.navigationController;
            if (nav.presentingViewController) {
                [nav dismissViewControllerAnimated:NO completion:^{
                    if ([del respondsToSelector:@selector(applyThemeToWindow)]) [del applyThemeToWindow];
                }];
            } else if ([del respondsToSelector:@selector(applyThemeToWindow)]) {
                [del applyThemeToWindow];
            }
        }
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 3) {
        UIPasteboard.generalPasteboard.string = @"2388890868@qq.com";
        [FWHud toast:@"已复制开发者邮箱"];
    }
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    c.backgroundColor = FWThemeCellBackground(); c.selectionStyle = UITableViewCellSelectionStyleNone;
    c.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]; c.textLabel.textColor = FWThemeTextColor();
    c.detailTextLabel.font = [UIFont systemFontOfSize:12]; c.detailTextLabel.textColor = FWThemeSubTextColor();
    c.detailTextLabel.numberOfLines = 1; c.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    if (indexPath.section == 0) {
        NSArray *descs = @[@"蓝色渐变顶栏", @"深色代码风", @"浅色简约风"];
        c.textLabel.text = FWThemeDisplayName((FWUITheme)indexPath.row);
        c.detailTextLabel.text = descs[indexPath.row];
        c.selectionStyle = UITableViewCellSelectionStyleDefault;
        if ((NSInteger)FWCurrentTheme() == indexPath.row) {
            c.accessoryType = UITableViewCellAccessoryCheckmark;
            c.tintColor = FWThemeAccentColor();
            c.textLabel.textColor = FWThemeAccentColor();
        }
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) { c.textLabel.text = @"文件工坊"; NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"2.0.36"; c.detailTextLabel.text = [NSString stringWithFormat:@"版本 %@", ver]; }
        else if (indexPath.row == 1) { c.textLabel.text = @"Bundle ID"; c.detailTextLabel.text = [[NSBundle mainBundle] bundleIdentifier] ?: @"com.example.filelab"; }
        else if (indexPath.row == 2) { c.textLabel.text = @"运行环境"; c.detailTextLabel.text = [NSString stringWithFormat:@"iOS %@ · %@", UIDevice.currentDevice.systemVersion, UIDevice.currentDevice.model]; }
        else {
            c.textLabel.text = @"开发者邮箱";
            c.detailTextLabel.text = @"2388890868@qq.com";
            c.detailTextLabel.textColor = FWThemeAccentColor();
            c.selectionStyle = UITableViewCellSelectionStyleDefault;
            c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
    } else if (indexPath.section == 2) {
        NSArray *rows = @[
            @[@"文件浏览与搜索", @"本地文件浏览、导入、新建、重命名、删除、分享"],
            @[@"压缩与加密", @"ZIP 压缩，可选 AES-256 加密"],
            @[@"解压与解密", @"ZIP / 7Z / RAR / TAR / GZ / BZ2 / XZ"],
            @[@"APK 工具", @"APK 浏览修改、编辑与 V1–V4 签名"],
            @[@"编辑器与预览", @"文本与十六进制编辑，图片/音视频预览"],
            @[@"按格式显示操作", @"按格式显示操作，APK/IPA 显示图标"]
        ];
        c.textLabel.text = rows[indexPath.row][0]; c.detailTextLabel.text = rows[indexPath.row][1];
    } else {
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        c.textLabel.text = @"文件存储目录"; c.detailTextLabel.text = docs;
        c.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    }
    return c;
}
@end
