#import <PhotosUI/PhotosUI.h>
#import <QuickLook/QuickLook.h>
#include <sys/xattr.h>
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

/* initForOpeningContentTypes:asCopy: 会把选中的文件复制到 App 临时目录（临时副本用完可删）；
   这里只清理确实位于 NSTemporaryDirectory() 下的那份副本，避免误删用户原文件 */
static void FWDiscardImportCopy(NSURL *u) {
    NSString *p = u.path; if (!p.length) return;
    NSString *tmp = NSTemporaryDirectory();
    if ([p hasPrefix:tmp]) [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
}

/* 在 iPad 上 UIDocumentPickerViewController 默认用 page sheet / 居中卡片呈现，位置侧边栏会被折叠隐藏，
   导致选择器里只看得到右边内容区（还常常停在上次/默认目录），看不到左侧“最近项目 / iCloud 云盘 / 位置”。
   统一改为全屏呈现，界面与系统“文件” App 一致，侧边栏完整显示。 */
static void FWPresentDocumentPicker(UIViewController *from, UIDocumentPickerViewController *dp) {
    if (!from || !dp) return;
    dp.modalPresentationStyle = UIModalPresentationFullScreen;
    UIViewController *top = from;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    if (top.isBeingDismissed || !top.view.window) top = from;
    [top presentViewController:dp animated:YES completion:nil];
}

static UIColor *FWColor(uint32_t hex, CGFloat a) {
    return [UIColor colorWithRed:((hex >> 16) & 255) / 255.0
                           green:((hex >> 8) & 255) / 255.0
                            blue:(hex & 255) / 255.0 alpha:a];
}
#pragma mark - UI Themes

typedef NS_ENUM(NSInteger, FWUITheme) {
    FWUIThemeDefault = 0,   /* 默认 UI：原来的蓝色渐变顶栏风格 */
    FWUIThemeJSON = 1,      /* JSON UI：深色终端/代码风格，等宽字体 + 绿色强调色 */
    FWUIThemeOUI = 2        /* OUI：浅色卡片简约风格，大圆角 + 蓝色强调色 */
};
static NSString * const FWUIThemeDefaultsKey = @"FWUITheme";
static FWUITheme FWCurrentTheme(void) {
    NSInteger v = [[NSUserDefaults standardUserDefaults] integerForKey:FWUIThemeDefaultsKey];
    if (v < 0 || v > 2) v = FWUIThemeDefault;
    return (FWUITheme)v;
}
static void FWSetCurrentTheme(FWUITheme t) {
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)t forKey:FWUIThemeDefaultsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static NSString *FWThemeDisplayName(FWUITheme t) {
    switch (t) { case FWUIThemeJSON: return @"JSON UI"; case FWUIThemeOUI: return @"OUI"; default: return @"默认 UI"; }
}
static BOOL FWThemeIsDark(void) { return FWCurrentTheme() == FWUIThemeJSON; }
static UIColor *FWThemeBackground(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x0D1117, 1); case FWUIThemeOUI: return FWColor(0xF2F4F7, 1); default: return FWColor(0xF2F4F8, 1); }
}
static UIColor *FWThemeCellBackground(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x161B22, 1); case FWUIThemeOUI: return UIColor.whiteColor; default: return UIColor.whiteColor; }
}
static UIColor *FWThemeTextColor(void) {
    return FWThemeIsDark() ? FWColor(0xE6EDF3, 1) : FWColor(0x171C25, 1);
}
static UIColor *FWThemeSubTextColor(void) {
    return FWThemeIsDark() ? FWColor(0x8B949E, 1) : FWColor(0x7C8595, 1);
}
static UIColor *FWThemeAccentColor(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x3FB950, 1); case FWUIThemeOUI: return FWColor(0x2563EB, 1); default: return FWColor(0x258FE0, 1); }
}
static UIColor *FWThemeHeaderTextColor(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0xE6EDF3, 1); case FWUIThemeOUI: return FWColor(0x101828, 1); default: return UIColor.whiteColor; }
}
static UIColor *FWThemeHeaderBgA(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x0D1117, 1); case FWUIThemeOUI: return FWColor(0xFFFFFF, 1); default: return FWColor(0x248FE0, 1); }
}
static UIColor *FWThemeHeaderBgB(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x161B22, 1); case FWUIThemeOUI: return FWColor(0xF5F8FE, 1); default: return FWColor(0x59B9F4, 1); }
}
static UIColor *FWThemeCardColor(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x161B22, 1); case FWUIThemeOUI: return UIColor.whiteColor; default: return UIColor.whiteColor; }
}
static UIColor *FWThemeSeparatorColor(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x21262D, 1); case FWUIThemeOUI: return FWColor(0xEAECF0, 1); default: return FWColor(0xE8ECF2, 1); }
}
static UIFont *FWThemeTitleFont(void) {
    switch (FWCurrentTheme()) {
        case FWUIThemeJSON: return [UIFont monospacedSystemFontOfSize:23 weight:UIFontWeightBold];
        case FWUIThemeOUI: return [UIFont systemFontOfSize:26 weight:UIFontWeightHeavy];
        default: return [UIFont systemFontOfSize:25 weight:UIFontWeightBold];
    }
}
static UIFont *FWThemeNameFont(void) {
    if (FWCurrentTheme() == FWUIThemeJSON) return [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightSemibold];
    return [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
}
static void FWApplyNavAppearance(UINavigationController *nav) {
    if (!nav) return;
    nav.navigationBar.tintColor = FWThemeAccentColor();
    nav.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWThemeHeaderTextColor()};
    nav.navigationBar.standardAppearance.backgroundColor = FWThemeCardColor();
    nav.navigationBar.standardAppearance.titleTextAttributes = @{NSForegroundColorAttributeName: FWThemeHeaderTextColor()};
    nav.navigationBar.scrollEdgeAppearance = nav.navigationBar.standardAppearance;
}

static void FWShowAlertOn(UIViewController *vc, NSString *title, NSString *message, int attempt) {
    if (!vc || vc.view.window == nil) return;
    UIViewController *top = vc;
    while (top.presentedViewController) top = top.presentedViewController;
    if (top.isBeingDismissed || [top isKindOfClass:[UIAlertController class]]) {
        if (attempt < 8) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                FWShowAlertOn(vc, title, message, attempt + 1);
            });
        }
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [top presentViewController:ac animated:YES completion:nil];
}
static NSString *FWHumanSize(uint64_t n) {
    if (n < 1024) return [NSString stringWithFormat:@"%llu B", n];
    if (n < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", n / 1024.0];
    if (n < 1024ULL * 1024 * 1024) return [NSString stringWithFormat:@"%.1f MB", n / 1048576.0];
    return [NSString stringWithFormat:@"%.2f GB", n / 1073741824.0];
}
static NSString *FWDateString(NSDate *d) {
    if (!d) return @"";
    static NSDateFormatter *f = nil;
    if (!f) { f = [NSDateFormatter new]; f.dateFormat = @"yyyy-MM-dd HH:mm"; }
    return [f stringFromDate:d];
}
static NSString *FWUniquePath(NSString *path) {
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return path;
    NSString *dir = [path stringByDeletingLastPathComponent];
    NSString *base = [path lastPathComponent];
    NSString *ext = [base pathExtension];
    NSString *stem = ext.length ? [base stringByDeletingPathExtension] : base;
    for (int i = 2; i < 10000; i++) {
        NSString *name = ext.length ? [NSString stringWithFormat:@"%@_%d.%@", stem, i, ext]
                                    : [NSString stringWithFormat:@"%@_%d", stem, i];
        NSString *cand = [dir stringByAppendingPathComponent:name];
        if (![[NSFileManager defaultManager] fileExistsAtPath:cand]) return cand;
    }
    return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_%d", stem, (int)arc4random()]];
}
static NSString *FWZipBaseName(NSString *name, BOOL isDir) {
    if (isDir) return name;
    NSString *ext = [name pathExtension];
    if (ext.length && ext.length < 10) return [name stringByDeletingPathExtension];
    return name;
}

@interface FWPDFPreview : NSObject <QLPreviewControllerDataSource>
@property (strong) NSURL *url;
+ (QLPreviewController *)controllerFor:(NSString *)path;
@end
@implementation FWPDFPreview
+ (QLPreviewController *)controllerFor:(NSString *)path {
    static FWPDFPreview *src; src = [FWPDFPreview new];
    // 复制成 .pdf 临时文件，去掉后缀的文件也能预览
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"preview.pdf"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    [[NSFileManager defaultManager] copyItemAtPath:path toPath:tmp error:nil];
    src.url = [NSURL fileURLWithPath:tmp];
    QLPreviewController *q = [QLPreviewController new]; q.dataSource = src; return q;
}
- (NSInteger)numberOfPreviewItemsInPreviewController:(QLPreviewController *)c { return 1; }
- (id<QLPreviewItem>)previewController:(QLPreviewController *)c previewItemAtIndex:(NSInteger)i { return self.url; }
@end

static NSString *FWSignNote(NSString *pkg) {
    NSString *e = pkg.pathExtension.lowercaseString;
    if ([e isEqualToString:@"apk"]) return @"（原 APK 签名已失效，请重新签名）";
    if ([e isEqualToString:@"ipa"]) return @"（安装前需重新签名 IPA）";
    return @"";
}

typedef NS_ENUM(NSInteger, FWFileKind) {
    FWFileKindFolder = 0,
    FWFileKindAPK,
    FWFileKindArchive,
    FWFileKindIPA,
    FWFileKindARSC,
    FWFileKindDEX,
    FWFileKindXML,
    FWFileKindImage,
    FWFileKindText,
    FWFileKindAudio,
    FWFileKindVideo,
    FWFileKindOther,
    FWFileKindPDF
};

static BOOL FWFHeadIs(NSString *path, const uint8_t *sig, size_t n) {
    FILE *f = fopen(path.fileSystemRepresentation, "rb"); if (!f) return NO;
    uint8_t b[16] = {0}; size_t r = fread(b, 1, n, f); fclose(f);
    return r >= n && memcmp(b, sig, n) == 0;
}
static BOOL FWIsZipMagic(NSString *path) {
    uint8_t b[4] = {0}; FILE *f = fopen(path.fileSystemRepresentation, "rb"); if (!f) return NO;
    size_t n = fread(b, 1, 4, f); fclose(f);
    return n == 4 && b[0] == 'P' && b[1] == 'K' && ((b[2] == 3 && b[3] == 4) || (b[2] == 5 && b[3] == 6) || (b[2] == 7 && b[3] == 8));
}
static int FWZipFindEntry(NSString *path, NSString *entry) {
    FWZipList *list = NULL; char err[256] = {0};
    if (fw_zip_list(path.fileSystemRepresentation, &list, err, sizeof(err)) != 0) return -1;
    int idx = fw_zip_find(list, entry.UTF8String);
    fw_zip_list_free(list);
    return idx;
}
static NSArray<NSString *> *FWZipEntryNames(NSString *path) {
    FWZipList *list = NULL; char err[256] = {0};
    if (fw_zip_list(path.fileSystemRepresentation, &list, err, sizeof(err)) != 0) return @[];
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < list->count; i++) {
        if (!list->entries[i].name) continue;
        NSString *name = [NSString stringWithUTF8String:list->entries[i].name];
        if (name) [a addObject:name];
    }
    fw_zip_list_free(list);
    return a;
}
static BOOL FWExtractEntryToFile(NSString *zipPath, NSString *entry, NSString *outPath, NSString **errOut) {
    FWZipList *list = NULL; char err[512] = {0};
    if (fw_zip_list(zipPath.fileSystemRepresentation, &list, err, sizeof(err)) != 0) {
        if (errOut) *errOut = [NSString stringWithUTF8String:err];
        return NO;
    }
    int idx = fw_zip_find(list, entry.UTF8String);
    if (idx < 0) {
        fw_zip_list_free(list);
        if (errOut) *errOut = [NSString stringWithFormat:@"压缩包内未找到 %@", entry];
        return NO;
    }
    uint8_t *data = NULL; size_t len = 0;
    int r = fw_zip_extract_entry_data(zipPath.fileSystemRepresentation, list, idx, "", &data, &len, err, sizeof(err));
    fw_zip_list_free(list);
    if (r != 0) {
        if (errOut) *errOut = [NSString stringWithUTF8String:err];
        return NO;
    }
    NSData *d = data ? [NSData dataWithBytes:data length:len] : [NSData data];
    free(data);
    NSError *e = nil;
    if (![d writeToFile:outPath options:NSDataWritingAtomic error:&e]) {
        if (errOut) *errOut = e.localizedDescription ?: @"写入临时文件失败";
        return NO;
    }
    return YES;
}
static int FWRenameSkipEntry(const char *name, void *ctx) {
    return (name && ctx && strcmp(name, (const char *)ctx) == 0) ? 1 : 0;
}
static BOOL FWAtomicReplacePath(NSString *dst, NSString *tmp, NSString **errOut) {
    /* POSIX rename 在同一目录/文件系统内是原子替换；失败时原文件不受影响。
       绝不能先删除原文件再移动临时文件：如果第二步也失败，原文件就永久丢失。 */
    if (rename(tmp.fileSystemRepresentation, dst.fileSystemRepresentation) == 0) return YES;
    int renameErr = errno;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *e = nil;
    BOOL ok = [fm replaceItemAtURL:[NSURL fileURLWithPath:dst] withItemAtURL:[NSURL fileURLWithPath:tmp] backupItemName:nil options:0 resultingItemURL:nil error:&e];
    if (!ok) {
        /* 保留原文件不动，交给调用方清理 tmp；不删除 dst，保证失败也不丢原文件。 */
        if (errOut) *errOut = e.localizedDescription ?: [NSString stringWithFormat:@"替换文件失败（errno %d）", renameErr];
        return NO;
    }
    return YES;
}
static NSData *FWZipEntryData(NSString *zipPath, NSString *entry) {
    FWZipList *list = NULL; char err[256] = {0};
    if (fw_zip_list(zipPath.fileSystemRepresentation, &list, err, sizeof(err)) != 0) return nil;
    int idx = fw_zip_find(list, entry.UTF8String);
    if (idx < 0) { fw_zip_list_free(list); return nil; }
    uint8_t *data = NULL; size_t len = 0;
    int r = fw_zip_extract_entry_data(zipPath.fileSystemRepresentation, list, idx, "", &data, &len, err, sizeof(err));
    fw_zip_list_free(list);
    if (r != 0 || (!data && len)) { free(data); return nil; }
    NSData *d = data ? [NSData dataWithBytes:data length:len] : [NSData data];
    free(data);
    return d;
}
static NSArray<NSString *> *FWArscPathsForResId(FWArscDoc *doc, uint32_t resId) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    if (!doc || resId == 0) return out;
    for (int i = 0; i < doc->entryCount; i++) {
        FWArscEntry *e = &doc->entries[i];
        if (e->resId != resId) continue;
        if (e->valueType == 0x03 && e->valueStringIndex >= 0 && (uint32_t)e->valueStringIndex < doc->stringCount) {
            NSString *s = [NSString stringWithUTF8String:doc->strings[e->valueStringIndex]];
            if (s.length && ![out containsObject:s]) [out addObject:s];
        }
    }
    return out;
}
static int FWDensityRank(NSString *path) {
    NSString *l = path.lowercaseString;
    if ([l containsString:@"xxxhdpi"]) return 6;
    if ([l containsString:@"xxhdpi"]) return 5;
    if ([l containsString:@"xhdpi"]) return 4;
    if ([l containsString:@"hdpi"]) return 3;
    if ([l containsString:@"mdpi"]) return 2;
    if ([l containsString:@"ldpi"]) return 1;
    return 0;
}
static BOOL FWIsRasterIconPath(NSString *p) {
    NSString *e = p.pathExtension.lowercaseString;
    return [e isEqualToString:@"png"] || [e isEqualToString:@"webp"] || [e isEqualToString:@"jpg"] || [e isEqualToString:@"jpeg"];
}
static UIImage *FWZipEntryImage(NSString *zipPath, NSString *entry) {
    NSData *d = FWZipEntryData(zipPath, entry);
    if (!d.length) return nil;
    return [UIImage imageWithData:d];
}
static NSString *FWBestFallbackAPKIcon(NSArray<NSString *> *names) {
    NSString *best = nil; int bestScore = -1;
    for (NSString *n in names) {
        NSString *l = n.lowercaseString;
        if (![l hasPrefix:@"res/"]) continue;
        if (![l hasSuffix:@".png"] && ![l hasSuffix:@".webp"]) continue;
        if ([l containsString:@"__macosx"] || [l containsString:@"_foreground"] || [l containsString:@"_background"] || [l containsString:@"_monochrome"]) continue;
        NSString *base = [[n.lastPathComponent stringByDeletingPathExtension] lowercaseString];
        int pat = 0;
        if ([base isEqualToString:@"ic_launcher"]) pat = 500;
        else if ([base isEqualToString:@"ic_launcher_round"]) pat = 480;
        else if ([base isEqualToString:@"app_icon"]) pat = 460;
        else if ([base isEqualToString:@"icon"]) pat = 440;
        else if ([base isEqualToString:@"launcher_icon"]) pat = 420;
        else if ([base hasPrefix:@"ic_launcher"]) pat = 300;
        else if ([base hasPrefix:@"app_icon"]) pat = 280;
        else if ([base hasPrefix:@"icon"]) pat = 250;
        if (pat == 0) continue;
        int score = pat * 100 + FWDensityRank(n) * 10;
        if (score > bestScore) { bestScore = score; best = n; }
    }
    return best;
}
static UIImage *FWExtractAPKIcon(NSString *apkPath) {
    NSArray<NSString *> *names = FWZipEntryNames(apkPath);
    if (!names.count) return nil;
    NSSet<NSString *> *nameSet = [NSSet setWithArray:names];
    FWArscDoc *arsc = NULL;
    NSData *arscData = FWZipEntryData(apkPath, @"resources.arsc");
    if (arscData.length) {
        char err[256] = {0};
        if (fw_arsc_parse(arscData.bytes, arscData.length, &arsc, err, sizeof(err)) != 0) arsc = NULL;
    }
    NSMutableArray<NSString *> *directRaster = [NSMutableArray array];
    NSMutableArray<NSString *> *xmlList = [NSMutableArray array];
    NSData *man = FWZipEntryData(apkPath, @"AndroidManifest.xml");
    if (man.length) {
        uint32_t rid = fw_axml_manifest_icon(man.bytes, man.length);
        if (rid) {
            for (NSString *p in FWArscPathsForResId(arsc, rid)) {
                if (![nameSet containsObject:p]) continue;
                if (FWIsRasterIconPath(p)) { if (![directRaster containsObject:p]) [directRaster addObject:p]; }
                else if ([p.pathExtension.lowercaseString isEqualToString:@"xml"]) { if (![xmlList containsObject:p]) [xmlList addObject:p]; }
            }
        }
    }
    NSMutableArray<NSString *> *adaptiveRaster = [NSMutableArray array];
    for (NSString *xp in xmlList) {
        NSData *xd = FWZipEntryData(apkPath, xp);
        if (!xd.length) continue;
        uint32_t refs[64]; int rn = fw_axml_collect_ref_values(xd.bytes, xd.length, refs, 64);
        for (int i = 0; i < rn; i++) {
            for (NSString *p in FWArscPathsForResId(arsc, refs[i])) {
                if ([nameSet containsObject:p] && FWIsRasterIconPath(p) && ![adaptiveRaster containsObject:p]) [adaptiveRaster addObject:p];
            }
        }
    }
    if (arsc) fw_arsc_free(arsc);
    NSArray<NSString *> *(^sortByDensity)(NSArray<NSString *> *) = ^NSArray<NSString *> *(NSArray<NSString *> *arr) {
        return [arr sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            int ra = FWDensityRank(a), rb = FWDensityRank(b);
            if (ra != rb) return ra > rb ? NSOrderedAscending : NSOrderedDescending;
            int fa = ([a.lowercaseString containsString:@"_foreground"] ? 0 : 1), fb = ([b.lowercaseString containsString:@"_foreground"] ? 0 : 1);
            if (fa != fb) return fa > fb ? NSOrderedAscending : NSOrderedDescending;
            return [a compare:b];
        }];
    };
    NSMutableArray<NSString *> *cands = [NSMutableArray array];
    [cands addObjectsFromArray:sortByDensity(directRaster)];
    [cands addObjectsFromArray:sortByDensity(adaptiveRaster)];
    NSString *fb = FWBestFallbackAPKIcon(names);
    if (fb.length && ![cands containsObject:fb]) {
        // 只有在 adaptive png 候选不足时才用回退图案
        if (cands.count == 0) [cands addObject:fb];
        else {
            // 如果 manifest 只解析到 adaptive 前景图，优先用传统方形图标
            if (directRaster.count == 0) [cands insertObject:fb atIndex:0];
        }
    }
    for (NSString *p in cands) {
        UIImage *img = FWZipEntryImage(apkPath, p);
        if (img) return img;
    }
    return nil;
}
static UIImage *FWExtractIPAIcon(NSString *ipaPath) {
    FWZipList *list = NULL; char err[256] = {0};
    if (fw_zip_list(ipaPath.fileSystemRepresentation, &list, err, sizeof(err)) != 0) return nil;
    NSString *plistName = nil;
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    for (int i = 0; i < list->count; i++) {
        FWZipEntry *e = &list->entries[i];
        if (!e->name || !e->name[0]) continue;
        NSString *n = [NSString stringWithUTF8String:e->name];
        if (!n.length) continue;
        [entries addObject:@{@"name": n, @"size": @(e->usize)}];
        if (!plistName && [n hasPrefix:@"Payload/"] && [n hasSuffix:@"/Info.plist"] && [n containsString:@".app/"]) plistName = n;
    }
    fw_zip_list_free(list);
    NSMutableArray<NSString *> *prefixes = [NSMutableArray array];
    if (plistName) {
        NSData *pd = FWZipEntryData(ipaPath, plistName);
        if (pd.length) {
            id pl = [NSPropertyListSerialization propertyListWithData:pd options:0 format:NULL error:nil];
            if ([pl isKindOfClass:NSDictionary.class]) {
                NSDictionary *d = pl;
                for (NSString *key in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
                    id icons = d[key];
                    if (![icons isKindOfClass:NSDictionary.class]) continue;
                    id prim = icons[@"CFBundlePrimaryIcon"];
                    if (![prim isKindOfClass:NSDictionary.class]) continue;
                    id files = prim[@"CFBundleIconFiles"];
                    if ([files isKindOfClass:NSArray.class]) for (id f in files) if ([f isKindOfClass:NSString.class] && [f length]) [prefixes addObject:f];
                    id iname = prim[@"CFBundleIconName"];
                    if ([iname isKindOfClass:NSString.class] && [iname length]) [prefixes addObject:iname];
                }
                id legacy = d[@"CFBundleIconFiles"];
                if ([legacy isKindOfClass:NSArray.class]) for (id f in legacy) if ([f isKindOfClass:NSString.class] && [f length]) [prefixes addObject:f];
            }
        }
    }
    NSDictionary *best = nil; long long bestScore = -1;
    for (NSDictionary *d in entries) {
        NSString *n = d[@"name"];
        if (![n hasPrefix:@"Payload/"] || ![n containsString:@".app/"]) continue;
        NSRange r = [n rangeOfString:@".app/"];
        NSString *sub = [n substringFromIndex:r.location + r.length];
        if ([sub containsString:@"/"]) continue;
        if (![n.pathExtension.lowercaseString isEqualToString:@"png"]) continue;
        NSString *base = n.lastPathComponent;
        NSString *lower = base.lowercaseString;
        long long score = 0;
        for (NSString *pref in prefixes) {
            if (pref.length && [base hasPrefix:pref]) { score += 10000; break; }
        }
        if (score == 0) {
            BOOL bad = [lower containsString:@"small"] || [lower containsString:@"settings"] || [lower containsString:@"spotlight"] || [lower containsString:@"notification"] || [lower containsString:@"launch"] || [lower containsString:@"splash"];
            if (!bad) {
                if ([lower hasPrefix:@"appicon"]) score = 5000;
                else if ([lower hasPrefix:@"icon"]) score = 4000;
                else if ([lower containsString:@"icon"]) score = 3000;
            }
        }
        if (score <= 0) continue;
        if ([lower containsString:@"@3x"]) score += 80;
        else if ([lower containsString:@"@2x"]) score += 40;
        score += MIN((long long)([d[@"size"] longLongValue] / 1024), 3000);
        if (score > bestScore) { bestScore = score; best = d; }
    }
    if (!best) return nil;
    return FWZipEntryImage(ipaPath, best[@"name"]);
}
static UIImage *FWMakeThumbnail(UIImage *img, CGFloat size, BOOL aspectFit) {
    if (!img) return nil;
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
    return [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx){
        CGSize is = img.size; if (is.width <= 0 || is.height <= 0) return;
        CGFloat sc = aspectFit ? MIN(size / is.width, size / is.height) : MAX(size / is.width, size / is.height);
        CGFloat w = is.width * sc, h = is.height * sc;
        [img drawInRect:CGRectMake((size - w) / 2, (size - h) / 2, w, h)];
    }];
}
static UIImage *FWImageFileThumbnail(NSString *path, CGFloat size) {
    /* 用 ImageIO 直接按目标像素解码缩略图，避免把整张大图读进内存导致内存峰值过高 */
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (src) {
        NSDictionary *opts = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                                (id)kCGImageSourceThumbnailMaxPixelSize: @((NSUInteger)MAX(32, size * 2)),
                                (id)kCGImageSourceCreateThumbnailWithTransform: @YES };
        CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
        CFRelease(src);
        if (cg) {
            UIImage *im = [UIImage imageWithCGImage:cg];
            CGImageRelease(cg);
            if (im) return FWMakeThumbnail(im, size, NO);
        }
    }
    UIImage *im = [UIImage imageWithContentsOfFile:path];
    return im ? FWMakeThumbnail(im, size, NO) : nil;
}

/* APK/IPA 应用图标的持久化缓存：按「路径 + 修改时间 + 文件大小」做键，存到 Caches/FileLabAppIcons。
   同一文件没改过时，下次启动直接读磁盘缓存显示；文件被改动（例如重新签名）后键变化，自动重新提取。 */
static dispatch_queue_t FWAppIconQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        q = dispatch_queue_create("com.example.filelab.appicon", attr);
    });
    return q;
}
static NSString *FWAppIconCacheDir(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (!base.length) return nil;
    NSString *dir = [base stringByAppendingPathComponent:@"FileLabAppIcons"];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
static NSString *FWAppIconCachePath(NSString *path) {
    if (!path.length) return nil;
    NSDictionary *at = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if (!at) return nil;
    unsigned long long sz = [at[NSFileSize] unsignedLongLongValue];
    long long mt = (long long)([at[NSFileModificationDate] timeIntervalSince1970] * 1000.0);
    uint64_t h = 1469598103934665603ULL;
    const char *cs = path.UTF8String ?: "";
    while (*cs) { h ^= (uint8_t)*cs++; h *= 1099511628211ULL; }
    NSString *dir = FWAppIconCacheDir();
    if (!dir.length) return nil;
    return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%016llx_%lld_%llu.png", (unsigned long long)h, mt, sz]];
}
static UIImage *FWLoadCachedAppIcon(NSString *path) {
    NSString *cp = FWAppIconCachePath(path);
    if (!cp.length) return nil;
    NSData *d = [NSData dataWithContentsOfFile:cp];
    return d.length ? [UIImage imageWithData:d] : nil;
}
static void FWSaveCachedAppIcon(NSString *path, UIImage *img) {
    if (!img) return;
    NSString *cp = FWAppIconCachePath(path);
    if (!cp.length) return;
    NSData *d = UIImagePNGRepresentation(img);
    if (d.length) [d writeToFile:cp options:NSDataWritingAtomic error:nil];
}

static BOOL FWZipIsAPK(NSString *path) {
    if (!FWIsZipMagic(path)) return NO;
    NSArray *names = FWZipEntryNames(path);
    BOOL manifest = NO, dex = NO, arsc = NO;
    for (NSString *n in names) {
        if ([n isEqualToString:@"AndroidManifest.xml"]) manifest = YES;
        if ([n isEqualToString:@"classes.dex"] || ([n hasPrefix:@"classes"] && [n hasSuffix:@".dex"])) dex = YES;
        if ([n isEqualToString:@"resources.arsc"]) arsc = YES;
    }
    return manifest && (dex || arsc);
}
static BOOL FWZipIsIPA(NSString *path) {
    if (!FWIsZipMagic(path)) return NO;
    for (NSString *n in FWZipEntryNames(path)) if ([n hasPrefix:@"Payload/"] && [n containsString:@".app/"]) return YES;
    return NO;
}
static BOOL FWIsArchiveMagic(NSString *path) {
    static const uint8_t z7[6] = {0x37,0x7A,0xBC,0xAF,0x27,0x1C};
    static const uint8_t rar[4] = {'R','a','r','!'};
    static const uint8_t gz[2] = {0x1F,0x8B};
    static const uint8_t bz[3] = {'B','Z','h'};
    static const uint8_t xz[6] = {0xFD,'7','z','X','Z',0x00};
    if (FWIsZipMagic(path)) return YES;
    if (FWFHeadIs(path, z7, 6) || FWFHeadIs(path, rar, 4) || FWFHeadIs(path, gz, 2) ||
        FWFHeadIs(path, bz, 3) || FWFHeadIs(path, xz, 6)) return YES;
    // tar: "ustar" at offset 257
    FILE *f = fopen(path.fileSystemRepresentation, "rb"); if (!f) return NO;
    uint8_t b[5] = {0}; fseek(f, 257, SEEK_SET); size_t r = fread(b, 1, 5, f); fclose(f);
    return r == 5 && memcmp(b, "ustar", 5) == 0;
}
static NSString *FWExtLower(NSString *path) { return [[path pathExtension] lowercaseString]; }
// 改名去掉后缀时，把原后缀记在文件的扩展属性里（随文件移动）
#define FW_PREV_EXT "com.example.filelab.prevext"
static void FWRememberExt(NSString *path) {
    NSString *e = FWExtLower(path);
    if (e.length) setxattr(path.fileSystemRepresentation, FW_PREV_EXT, e.UTF8String, strlen(e.UTF8String), 0, 0);
}
static NSString *FWEffectiveExt(NSString *path) {
    NSString *e = FWExtLower(path);
    if (e.length) return e;
    char buf[32] = {0};
    ssize_t n = getxattr(path.fileSystemRepresentation, FW_PREV_EXT, buf, sizeof buf - 1, 0, 0);
    return n > 0 ? (@(buf) ?: @"") : @"";
}
// 处理方式以后缀为准；完全没有后缀（也没记录过）时才看文件内容
static FWFileKind FWDetectKind(NSString *path, BOOL isDir) {
    if (isDir) return FWFileKindFolder;
    NSString *ext = FWEffectiveExt(path);
    if (ext.length) {
        if ([ext isEqualToString:@"apk"]) return FWFileKindAPK;
        if ([ext isEqualToString:@"ipa"]) return FWFileKindIPA;
        if ([@[@"zip",@"7z",@"rar",@"tar",@"gz",@"tgz",@"bz2",@"xz",@"jar",@"apks",@"xapk"] containsObject:ext]) return FWFileKindArchive;
        if ([ext isEqualToString:@"pdf"]) return FWFileKindPDF;
        if ([ext isEqualToString:@"arsc"]) return FWFileKindARSC;
        if ([ext isEqualToString:@"dex"]) return FWFileKindDEX;
        if ([ext isEqualToString:@"xml"] && FWFHeadIs(path, (const uint8_t[]){0x03,0x00,0x08,0x00}, 4)) return FWFileKindXML;
        if ([@[@"png",@"jpg",@"jpeg",@"gif",@"webp",@"heic",@"heif",@"bmp",@"tiff",@"tif"] containsObject:ext]) return FWFileKindImage;
        if ([@[@"mp3",@"m4a",@"m4b",@"m4p",@"aac",@"wav",@"wave",@"aif",@"aiff",@"aifc",@"caf",@"flac",@"alac",@"mp2",@"ac3",@"amr",@"ogg",@"oga",@"opus",@"wma",@"ape"] containsObject:ext]) return FWFileKindAudio;
        if ([@[@"mp4",@"m4v",@"mov",@"qt",@"3gp",@"3g2",@"m2ts",@"mts",@"mpg",@"mpeg",@"avi",@"mkv",@"webm",@"flv",@"wmv",@"vob",@"rmvb",@"rm",@"ogv"] containsObject:ext]) return FWFileKindVideo;
        if ([@[@"txt",@"json",@"xml",@"plist",@"md",@"log",@"java",@"kt",@"smali",@"c",@"h",@"m",@"mm",@"py",@"js",@"html",@"css",@"conf",@"ini",@"csv",@"yaml",@"yml",@"gradle",@"properties",@"sh"] containsObject:ext]) return FWFileKindText;
        return FWFileKindOther;
    }
    if (FWZipIsAPK(path)) return FWFileKindAPK;
    if (FWZipIsIPA(path)) return FWFileKindIPA;
    if (FWIsArchiveMagic(path)) return FWFileKindArchive;
    if (FWFHeadIs(path, (const uint8_t *)"%PDF", 4)) return FWFileKindPDF;
    if (FWFHeadIs(path, (const uint8_t *)"\x89PNG", 4) || FWFHeadIs(path, (const uint8_t[]){0xFF,0xD8,0xFF}, 3)) return FWFileKindImage;
    // 按文件头识别没有扩展名或被改错扩展名的音视频，再判断是否为文本
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *at = [fm attributesOfItemAtPath:path error:nil];
    if ([at[NSFileSize] unsignedLongLongValue] > 0 && [at[NSFileSize] unsignedLongLongValue] <= 64 * 1024 * 1024) {
        NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
        if (d.length >= 4) {
            const uint8_t *b = d.bytes; NSUInteger dn = d.length;
            if (dn >= 12 && !memcmp(b, "RIFF", 4)) {
                if (!memcmp(b + 8, "WAVE", 4)) return FWFileKindAudio;
                if (!memcmp(b + 8, "AVI ", 4)) return FWFileKindVideo;
            }
            if (dn >= 12 && !memcmp(b, "FORM", 4) && (!memcmp(b + 8, "AIFF", 4) || !memcmp(b + 8, "AIFC", 4))) return FWFileKindAudio;
            if (!memcmp(b, "fLaC", 4) || !memcmp(b, "caff", 4)) return FWFileKindAudio;
            if (!memcmp(b, "OggS", 4)) return FWFileKindAudio;
            if (dn >= 12 && !memcmp(b + 4, "ftyp", 4)) {
                if (!memcmp(b + 8, "M4A ", 4) || !memcmp(b + 8, "M4B ", 4)) return FWFileKindAudio;
                return FWFileKindVideo;
            }
            if (!memcmp(b, "FLV", 3) || (dn >= 4 && !memcmp(b, "\x1a\x45\xdf\xa3", 4))) return FWFileKindVideo;
            if (dn > 188 && b[0] == 0x47 && b[188] == 0x47) return FWFileKindVideo;
            if (!memcmp(b, "ID3", 3)) return FWFileKindAudio;
            if (b[0] == 0xff && (b[1] & 0xE0) == 0xE0) return FWFileKindAudio;
        }
        if (d.length > 0) {
            const uint8_t *p = d.bytes; NSUInteger n = MIN(d.length, (NSUInteger)4096); BOOL nul = NO;
            for (NSUInteger i = 0; i < n; i++) if (p[i] == 0) { nul = YES; break; }
            if (!nul) {
                NSString *s = [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(0, MIN(d.length, (NSUInteger)512))] encoding:NSUTF8StringEncoding];
                if (s) return FWFileKindText;
            }
        }
    }
    return FWFileKindOther;
}
static NSString *FWKindLabel(FWFileKind k) {
    switch (k) {
        case FWFileKindFolder: return @"文件夹";
        case FWFileKindAPK: return @"APK 安装包";
        case FWFileKindArchive: return @"压缩包";
        case FWFileKindIPA: return @"IPA 安装包";
        case FWFileKindARSC: return @"ARSC 资源";
        case FWFileKindDEX: return @"DEX 字节码";
        case FWFileKindXML: return @"XML 资源";
        case FWFileKindImage: return @"图片";
        case FWFileKindText: return @"文本";
        case FWFileKindAudio: return @"音频";
        case FWFileKindVideo: return @"视频";
        case FWFileKindPDF: return @"PDF 文档";
        default: return @"文件";
    }
}
static NSString *FWKindIcon(FWFileKind k) {
    switch (k) {
        case FWFileKindFolder: return @"folder.fill";
        case FWFileKindAPK: return @"shippingbox.fill";
        case FWFileKindArchive: return @"archivebox.fill";
        case FWFileKindIPA: return @"shippingbox.fill";
        case FWFileKindARSC: return @"list.bullet.rectangle";
        case FWFileKindDEX: return @"chevron.left.forwardslash.chevron.right";
        case FWFileKindXML: return @"doc.plaintext";
        case FWFileKindImage: return @"photo.fill";
        case FWFileKindText: return @"doc.text.fill";
        case FWFileKindAudio: return @"music.note";
        case FWFileKindVideo: return @"video.fill";
        default: return @"doc.fill";
    }
}
static UIColor *FWKindColor(FWFileKind k) {
    switch (k) {
        case FWFileKindFolder: return FWColor(0x3798EF, 1);
        case FWFileKindAPK: return FWColor(0x2DBE7A, 1);
        case FWFileKindArchive: return FWColor(0xF59E2F, 1);
        case FWFileKindIPA: return FWColor(0x5B7CFA, 1);
        case FWFileKindARSC: return FWColor(0x8167F5, 1);
        case FWFileKindDEX: return FWColor(0xE0569B, 1);
        case FWFileKindXML: return FWColor(0x1E9E8F, 1);
        case FWFileKindImage: return FWColor(0x27B0C9, 1);
        case FWFileKindText: return FWColor(0x667085, 1);
        case FWFileKindAudio: return FWColor(0xF0567A, 1);
        case FWFileKindVideo: return FWColor(0x7C5CFC, 1);
        default: return FWColor(0x7C8BA1, 1);
    }
}

#pragma mark - File Type Badge Icons

static NSString *FWIconBadgeText(FWFileKind kind, NSString *name) {
    NSString *ext = name.pathExtension.uppercaseString;
    switch (kind) {
        case FWFileKindFolder: return nil;
        case FWFileKindAPK: return @"APK";
        case FWFileKindIPA: return @"IPA";
        case FWFileKindArchive:
            if ([@[@"ZIP",@"7Z",@"RAR",@"TAR",@"GZ",@"TGZ",@"BZ2",@"XZ"] containsObject:ext]) return ext;
            return @"ZIP";
        case FWFileKindARSC: return @"ARSC";
        case FWFileKindDEX: return @"DEX";
        case FWFileKindXML: return @"XML";
        case FWFileKindImage: return @"IMG";
        case FWFileKindAudio:
            return (ext.length >= 1 && ext.length <= 4) ? ext : @"AUD";
        case FWFileKindVideo:
            return (ext.length >= 1 && ext.length <= 4) ? ext : @"VID";
        case FWFileKindText: {
            if ([ext isEqualToString:@"HTM"]) return @"HTML";
            if ([ext isEqualToString:@"YAML"]) return @"YML";
            if ([@[@"JSON",@"HTML",@"XML",@"CSS",@"JS",@"TS",@"MD",@"PY",@"JAVA",@"KT",@"C",@"H",@"M",@"MM",@"SH",@"CSV",@"INI",@"CONF",@"YML",@"TXT",@"LOG",@"SMALI",@"GRADLE",@"PROPERTIES"] containsObject:ext]) {
                return ext.length <= 4 ? ext : [ext substringToIndex:4];
            }
            return @"TXT";
        }
        default: {
            if (ext.length >= 1 && ext.length <= 4 && [[ext stringByTrimmingCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet] length] == ext.length) return ext;
            return @"FILE";
        }
    }
}
static UIColor *FWIconBaseColor(FWFileKind kind, NSString *name) {
    NSString *label = FWIconBadgeText(kind, name) ?: @"";
    if (kind == FWFileKindText) {
        if ([label isEqualToString:@"JSON"]) return FWColor(0xC8890E, 1);
        if ([label isEqualToString:@"HTML"]) return FWColor(0xDE5A3A, 1);
        if ([label isEqualToString:@"CSS"]) return FWColor(0x2E7BD6, 1);
        if ([label isEqualToString:@"JS"] || [label isEqualToString:@"TS"]) return FWColor(0xC39A16, 1);
        if ([label isEqualToString:@"XML"]) return FWColor(0x149E90, 1);
        if ([label isEqualToString:@"PY"]) return FWColor(0x3572A5, 1);
        if ([label isEqualToString:@"JAVA"] || [label isEqualToString:@"KT"]) return FWColor(0xD0702B, 1);
        if ([label isEqualToString:@"CSV"]) return FWColor(0x2E9B6B, 1);
        return FWColor(0x68768C, 1);
    }
    if (kind == FWFileKindArchive) {
        if ([label isEqualToString:@"7Z"]) return FWColor(0xD9822B, 1);
        if ([label isEqualToString:@"RAR"]) return FWColor(0xA85BD8, 1);
        if ([label isEqualToString:@"TAR"] || [label isEqualToString:@"GZ"] || [label isEqualToString:@"TGZ"] || [label isEqualToString:@"BZ2"] || [label isEqualToString:@"XZ"]) return FWColor(0x9A7B4F, 1);
        return FWColor(0xF2994A, 1);
    }
    switch (kind) {
        case FWFileKindFolder: return FWColor(0x3D9BFF, 1);
        case FWFileKindAPK: return FWColor(0x23B26B, 1);
        case FWFileKindIPA: return FWColor(0x5B7CFA, 1);
        case FWFileKindARSC: return FWColor(0x8B62E8, 1);
        case FWFileKindDEX: return FWColor(0xE0569B, 1);
        case FWFileKindXML: return FWColor(0x149E90, 1);
        case FWFileKindImage: return FWColor(0x1FA8C4, 1);
        case FWFileKindAudio: return FWColor(0xEE5B7C, 1);
        case FWFileKindVideo: return FWColor(0x6E5BF7, 1);
        default: return FWColor(0x8490A5, 1);
    }
}
static UIImage *FWFileIconImage(FWFileKind kind, NSString *name, CGFloat size) {
    static NSMutableDictionary<NSString *, UIImage *> *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSString *label = FWIconBadgeText(kind, name) ?: @"folder";
    NSString *key = [NSString stringWithFormat:@"%ld|%@|%.0f", (long)kind, label, size];
    UIImage *hit = cache[key];
    if (hit) return hit;
    UIColor *base = FWIconBaseColor(kind, name);
    CGFloat rr = 0, gg = 0, bb = 0, aa = 1;
    [base getRed:&rr green:&gg blue:&bb alpha:&aa];
    UIColor *top = [UIColor colorWithRed:MIN(1.0, rr * 1.16 + 0.05) green:MIN(1.0, gg * 1.16 + 0.05) blue:MIN(1.0, bb * 1.16 + 0.05) alpha:1];
    UIColor *bot = [UIColor colorWithRed:rr * 0.86 green:gg * 0.86 blue:bb * 0.86 alpha:1];
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
    UIImage *img = [ren imageWithActions:^(UIGraphicsImageRendererContext *rc){
        CGRect r = CGRectMake(0, 0, size, size);
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:size * 0.235];
        [path addClip];
        CGContextRef cg = rc.CGContext;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        const CGFloat locs[2] = {0, 1};
        CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)@[(__bridge id)top.CGColor, (__bridge id)bot.CGColor], locs);
        if (grad) {
            CGContextDrawLinearGradient(cg, grad, CGPointMake(0, 0), CGPointMake(0, size), 0);
            CGGradientRelease(grad);
        }
        CGColorSpaceRelease(cs);
        [[UIColor colorWithWhite:1.0 alpha:0.10] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(-size * 0.28, -size * 0.58, size * 1.56, size * 0.95)] fill];
        if (kind == FWFileKindFolder) {
            UIImage *sym = [[UIImage systemImageNamed:@"folder.fill"] imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
            CGFloat is = size * 0.52;
            [sym drawInRect:CGRectMake((size - is) / 2, (size - is) / 2, is, is)];
        } else if (kind == FWFileKindAPK) {
            /* 没有图标的 APK 默认图标：绿色圆角方块上的白色安卓机器人 */
            CGFloat cx = size / 2.0;
            CGFloat hr = size * 0.155;          /* 头部半径 */
            CGFloat hcy = size * 0.405;         /* 头部圆心（平底所在高度） */
            CGFloat bw = size * 0.300, bh = size * 0.225;
            CGFloat bodyTop = hcy + size * 0.030;
            /* 触角 */
            UIBezierPath *ant = [UIBezierPath bezierPath];
            [ant moveToPoint:CGPointMake(cx - hr * 0.60, hcy - hr * 0.82)];
            [ant addLineToPoint:CGPointMake(cx - hr * 0.98, hcy - hr * 1.34)];
            [ant moveToPoint:CGPointMake(cx + hr * 0.60, hcy - hr * 0.82)];
            [ant addLineToPoint:CGPointMake(cx + hr * 0.98, hcy - hr * 1.34)];
            ant.lineWidth = size * 0.030;
            ant.lineCapStyle = kCGLineCapRound;
            [UIColor.whiteColor setStroke];
            [ant stroke];
            /* 头部（上半圆，底边平直） */
            UIBezierPath *head = [UIBezierPath bezierPath];
            [head addArcWithCenter:CGPointMake(cx, hcy) radius:hr startAngle:M_PI endAngle:2 * M_PI clockwise:YES];
            [head closePath];
            [UIColor.whiteColor setFill];
            [head fill];
            /* 眼睛（深绿镂空感） */
            [bot setFill];
            CGFloat er = size * 0.026;
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(cx - hr * 0.48 - er, hcy - hr * 0.42 - er, er * 2, er * 2)] fill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(cx + hr * 0.48 - er, hcy - hr * 0.42 - er, er * 2, er * 2)] fill];
            /* 身体 */
            [UIColor.whiteColor setFill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - bw / 2, bodyTop, bw, bh) cornerRadius:size * 0.045] fill];
            /* 手臂 */
            CGFloat aw = size * 0.058, ah = size * 0.180;
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - bw / 2 - aw - size * 0.022, bodyTop + size * 0.004, aw, ah) cornerRadius:aw / 2] fill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx + bw / 2 + size * 0.022, bodyTop + size * 0.004, aw, ah) cornerRadius:aw / 2] fill];
            /* 腿 */
            CGFloat lw = size * 0.058, lh = size * 0.105;
            CGFloat legTop = bodyTop + bh + size * 0.016;
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - bw * 0.32 - lw / 2, legTop, lw, lh) cornerRadius:lw / 2] fill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx + bw * 0.32 - lw / 2, legTop, lw, lh) cornerRadius:lw / 2] fill];
        } else {
            CGFloat fs;
            if (label.length >= 4) fs = size * 0.262;
            else if (label.length == 3) fs = size * 0.300;
            else if (label.length == 2) fs = size * 0.345;
            else fs = size * 0.390;
            UIFont *bf = [UIFont systemFontOfSize:fs weight:UIFontWeightHeavy];
            UIFontDescriptor *desc = [bf.fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
            UIFont *font = desc ? [UIFont fontWithDescriptor:desc size:fs] : bf;
            NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
            ps.alignment = NSTextAlignmentCenter;
            NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.whiteColor, NSParagraphStyleAttributeName: ps };
            CGSize ts = [label sizeWithAttributes:attrs];
            CGFloat maxW = size * 0.86;
            if (ts.width > maxW) {
                CGFloat shrunk = fs * maxW / ts.width;
                UIFont *f2 = desc ? [UIFont fontWithDescriptor:desc size:shrunk] : [UIFont systemFontOfSize:shrunk weight:UIFontWeightHeavy];
                attrs = @{ NSFontAttributeName: f2, NSForegroundColorAttributeName: UIColor.whiteColor, NSParagraphStyleAttributeName: ps };
                ts = [label sizeWithAttributes:attrs];
            }
            CGFloat ty = (size - ts.height) / 2 - size * 0.015;
            CGContextSetShadowWithColor(cg, CGSizeMake(0, 1), 1.0, [UIColor colorWithWhite:0 alpha:0.18].CGColor);
            [label drawInRect:CGRectMake((size - ts.width) / 2, ty, ts.width, ts.height) withAttributes:attrs];
        }
    }];
    if (img) cache[key] = img;
    return img;
}

#pragma mark - AXML Auto Comments

static NSString *FWDescribeResId(FWArscDoc *arsc, uint32_t resId) {
    if (!arsc || resId == 0) return nil;
    for (int i = 0; i < arsc->entryCount; i++) {
        FWArscEntry *e = &arsc->entries[i];
        if (e->resId != resId) continue;
        NSString *tn = e->typeName ? [NSString stringWithUTF8String:e->typeName] : @"?";
        NSString *kn = e->keyName ? [NSString stringWithUTF8String:e->keyName] : @"?";
        NSMutableString *s = [NSMutableString stringWithFormat:@"%@/%@", tn, kn];
        if (e->valueType == 0x03 && e->valueStringIndex >= 0 && (uint32_t)e->valueStringIndex < arsc->stringCount) {
            const char *sv = arsc->strings[e->valueStringIndex];
            if (sv) {
                NSString *v = [NSString stringWithUTF8String:sv];
                if (v.length > 40) v = [[v substringToIndex:40] stringByAppendingString:@"…"];
                if (v.length) [s appendFormat:@" = “%@”", v];
            }
        } else if (e->valueType == 0x10 || e->valueType == 0x11 || e->valueType == 0x12 || e->valueType == 0x04 ||
                   (e->valueType >= 0x1C && e->valueType <= 0x1F)) {
            if (e->valueText) {
                NSString *v = [NSString stringWithUTF8String:e->valueText];
                if (v.length) [s appendFormat:@" = %@", v];
            }
        }
        if (e->valueType != 0x03) {
            NSArray<NSString *> *paths = FWArscPathsForResId(arsc, resId);
            for (NSString *p in paths) {
                if ([p hasPrefix:@"res/"]) {
                    [s appendFormat:@"（%@%@）", p, paths.count > 1 ? [NSString stringWithFormat:@" 等 %lu 个", (unsigned long)paths.count] : @""];
                    break;
                }
            }
        }
        return s;
    }
    return nil;
}
static NSDictionary<NSString *, NSString *> *FWAttrHints(void) {
    static NSDictionary<NSString *, NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"package": @"包名（应用唯一标识）",
            @"versionCode": @"版本号（整数，每次发版递增）",
            @"versionName": @"版本名（文本，如 1.0.0）",
            @"sharedUserId": @"共享用户 ID（一般不用改）",
            @"installLocation": @"安装位置（auto / internalOnly / preferExternal）",
            @"compileSdkVersion": @"编译用 SDK 版本（整数）",
            @"compileSdkVersionCodename": @"编译用 SDK 代号（文本）",
            @"platformBuildVersionCode": @"构建平台版本号（一般不用改）",
            @"platformBuildVersionName": @"构建平台版本名（一般不用改）",
            @"minSdkVersion": @"最低支持的 Android 版本（整数）",
            @"targetSdkVersion": @"目标 Android 版本（整数）",
            @"maxSdkVersion": @"最高支持的 Android 版本（整数）",
            @"label": @"显示名称（文本或 @string 资源）",
            @"icon": @"应用图标（@0x 资源引用）",
            @"roundIcon": @"圆形应用图标（@0x 资源引用）",
            @"theme": @"主题样式（@style 资源引用）",
            @"allowBackup": @"是否允许系统备份（true / false）",
            @"debuggable": @"是否允许调试（true / false）",
            @"supportsRtl": @"是否支持从右到左布局（true / false）",
            @"usesCleartextTraffic": @"是否允许明文 HTTP（true / false）",
            @"networkSecurityConfig": @"网络安全配置文件（@xml 资源引用）",
            @"largeHeap": @"是否申请大内存（true / false）",
            @"hardwareAccelerated": @"是否启用硬件加速（true / false）",
            @"extractNativeLibs": @"是否把 so 解压到磁盘（true / false）",
            @"requestLegacyExternalStorage": @"是否兼容旧版存储访问（true / false）",
            @"preserveLegacyExternalStorage": @"升级后是否保留旧版存储兼容（true / false）",
            @"enabled": @"是否启用（true / false）",
            @"exported": @"是否允许其他应用调用（true / false）",
            @"launchMode": @"启动模式（standard / singleTop / singleTask / singleInstance）",
            @"screenOrientation": @"屏幕方向（portrait 竖屏 / landscape 横屏 / user 跟随系统 等）",
            @"configChanges": @"横竖屏或尺寸变化时自行处理（多值用 | 分隔）",
            @"process": @"进程名（让组件运行在独立进程）",
            @"persistent": @"是否常驻内存（true / false）",
            @"fullBackupContent": @"备份规则文件（@xml 资源引用）",
            @"dataExtractionRules": @"数据提取规则文件（@xml 资源引用）",
            @"appComponentFactory": @"组件工厂类名（高级选项）",
            @"authorities": @"ContentProvider 授权名（URI 前缀）",
            @"grantUriPermissions": @"是否授予 URI 临时权限（true / false）",
            @"readPermission": @"读取所需权限",
            @"writePermission": @"写入所需权限",
            @"priority": @"优先级（整数，越大越优先）",
            @"autoVerify": @"是否自动验证 App Links（true / false）",
            @"scheme": @"URL 协议（如 http / https / content）",
            @"host": @"主机名或域名",
            @"port": @"端口号（文本）",
            @"path": @"完整路径匹配（/ 开头）",
            @"pathPrefix": @"路径前缀匹配",
            @"pathPattern": @"路径正则匹配",
            @"mimeType": @"MIME 类型（如 image/png）",
            @"required": @"是否必需（true / false）",
            @"glEsVersion": @"所需 OpenGL ES 版本（十六进制，如 0x00020000）",
            @"value": @"键值（文本）",
            @"resource": @"资源引用（@0x 资源引用）",
            @"targetPackage": @"目标应用包名",
            @"sharedUserLabel": @"共享用户标签",
            @"multiprocess": @"是否允许多进程（true / false）",
            @"backupAgent": @"备份代理类名",
            @"killAfterRestore": @"恢复后是否结束进程（true / false）",
            @"restoreAnyVersion": @"是否允许跨版本恢复（true / false）",
            @"testOnly": @"是否仅测试用（true / false）",
            @"vmSafeMode": @"是否关闭 JIT 优化（true / false）",
            @"banner": @"横幅图片（@0x 资源引用）",
            @"logo": @"Logo 图片（@0x 资源引用）",
            @"description": @"描述文本（文本或 @string 资源）",
            @"taskAffinity": @"任务栈亲和性",
            @"noHistory": @"离开后是否移除界面（true / false）",
            @"excludeFromRecents": @"是否从最近任务隐藏（true / false）",
            @"finishOnTaskLaunch": @"重新打开任务时是否结束（true / false）",
            @"clearTaskOnLaunch": @"启动时是否清空任务栈（true / false）",
            @"allowTaskReparenting": @"是否允许任务重归属（true / false）",
            @"resizeableActivity": @"是否支持多窗口（true / false）",
            @"directBootAware": @"是否支持直接启动模式（true / false）",
            @"foregroundServiceType": @"前台服务类型（多值用 | 分隔）",
            @"isolatedProcess": @"是否运行在隔离进程（true / false）",
            @"stopWithTask": @"任务移除时是否停止服务（true / false）",
            @"visibleToInstantApps": @"是否对免安装应用可见（true / false）",
            @"layout_width": @"宽度（match_parent / wrap_content 或数值，如 120dp）",
            @"layout_height": @"高度（match_parent / wrap_content 或数值）",
            @"layout_weight": @"布局权重（数值）",
            @"layout_gravity": @"在父布局中的对齐方式",
            @"gravity": @"内容对齐方式",
            @"layout_margin": @"外边距",
            @"layout_marginTop": @"上外边距",
            @"layout_marginBottom": @"下外边距",
            @"layout_marginLeft": @"左外边距",
            @"layout_marginRight": @"右外边距",
            @"layout_marginStart": @"起始外边距",
            @"layout_marginEnd": @"结束外边距",
            @"padding": @"内边距",
            @"paddingTop": @"上内边距",
            @"paddingBottom": @"下内边距",
            @"paddingLeft": @"左内边距",
            @"paddingRight": @"右内边距",
            @"paddingStart": @"起始内边距",
            @"paddingEnd": @"结束内边距",
            @"orientation": @"排列方向（vertical 竖排 / horizontal 横排）",
            @"background": @"背景（颜色或 @drawable 资源引用）",
            @"text": @"显示文字",
            @"textSize": @"字号（如 14sp）",
            @"textColor": @"文字颜色（#RRGGBB 或 @color 资源引用）",
            @"hint": @"输入框提示文字",
            @"src": @"图片源（@drawable / @mipmap 资源引用）",
            @"scaleType": @"图片缩放方式（fitCenter / centerCrop 等）",
            @"visibility": @"是否可见（visible / invisible / gone）",
            @"id": @"控件 ID",
            @"contentDescription": @"无障碍朗读文字",
            @"onClick": @"点击时调用的方法名",
            @"alpha": @"透明度（0～1 的小数）",
            @"elevation": @"阴影高度",
            @"singleLine": @"是否单行显示（true / false）",
            @"inputType": @"输入类型（如 text / number / textPassword）",
            @"maxLines": @"最多显示行数",
            @"minHeight": @"最小高度",
            @"minWidth": @"最小宽度",
            @"clickable": @"是否可点击（true / false）",
            @"focusable": @"是否可获取焦点（true / false）",
            @"checked": @"是否选中（true / false）",
            @"selected": @"是否选中状态（true / false）",
            @"tag": @"标签文本",
            @"weightSum": @"权重总和（数值）",
            @"divider": @"分割线（颜色或 @drawable）",
            @"time": @"时间",
            @"date": @"日期"
        };
    });
    return map;
}
static char *FWAXmlHintCallback(void *ctx, const FWAxmlElement *el, const FWAxmlAttr *a) {
    if (!a || !a->name) return NULL;
    NSString *tag = [NSString stringWithUTF8String:el->tag ?: ""];
    NSString *name = [NSString stringWithUTF8String:a->name];
    NSString *hint = FWAttrHints()[name];
    if ([name isEqualToString:@"name"]) {
        if ([tag isEqualToString:@"meta-data"]) hint = @"键名";
        else if ([tag isEqualToString:@"action"]) hint = @"动作名（如 android.intent.action.MAIN）";
        else if ([tag isEqualToString:@"category"]) hint = @"类别名（如 android.intent.category.LAUNCHER）";
        else if ([tag isEqualToString:@"uses-permission"] || [tag isEqualToString:@"uses-permission-sdk-23"] || [tag isEqualToString:@"permission"]) hint = @"权限名（如 android.permission.INTERNET）";
        else if ([tag isEqualToString:@"uses-feature"]) hint = @"功能名";
        else if ([@[@"provider",@"activity",@"activity-alias",@"service",@"receiver",@"application"] containsObject:tag]) hint = @"类名（完整包名+类名）";
        else hint = @"名称";
    } else if ([name isEqualToString:@"value"] && [tag isEqualToString:@"meta-data"]) {
        hint = @"键值（文本）";
    } else if ([name isEqualToString:@"resource"] && [tag isEqualToString:@"meta-data"]) {
        hint = @"资源引用（@0x 资源引用）";
    } else if ([name isEqualToString:@"process"]) {
        hint = @"进程名（让组件运行在独立进程）";
    }
    NSMutableString *out = [NSMutableString string];
    if (hint.length) [out appendString:hint];
    if (a->dataType == 0x01 && a->data) {
        NSString *desc = FWDescribeResId((FWArscDoc *)ctx, a->data);
        if (desc.length) {
            if (out.length) [out appendString:@"；"];
            [out appendFormat:@"资源引用 @0x%08X → %@", a->data, desc];
        } else {
            if (out.length) [out appendString:@"；"];
            [out appendFormat:@"资源引用 @0x%08X", a->data];
        }
    } else if (a->dataType == 0x02 && a->data && out.length == 0) {
        [out appendFormat:@"主题属性引用 ?0x%08X", a->data];
    }
    return out.length ? strdup(out.UTF8String) : NULL;
}

#pragma mark - HUD

@interface FWHud : UIView
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *label;
+ (void)show:(NSString *)text;
+ (void)hide;
+ (void)toast:(NSString *)text;
@end

@implementation FWHud
static CGFloat gFWKeyboardTopInWindow = 0;

static void fwPositionToast(UIView *toast, UIWindow *w, BOOL animated, NSTimeInterval duration) {
    if (!toast || !w) return;
    CGFloat sh = w.bounds.size.height, sw = w.bounds.size.width;
    CGFloat targetY = sh - 170; /* 默认位置：底部上方（避开底部悬浮栏） */
    if (gFWKeyboardTopInWindow > 0 && gFWKeyboardTopInWindow < sh - 20) {
        targetY = gFWKeyboardTopInWindow - toast.bounds.size.height / 2.0 - 24.0;
    }
    CGFloat minY = w.safeAreaInsets.top + 70.0 + toast.bounds.size.height / 2.0;
    if (targetY < minY) targetY = minY;
    CGPoint c = CGPointMake(sw / 2.0, targetY);
    if (animated) {
        [UIView animateWithDuration:duration > 0 ? duration : 0.25
                              delay:0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                         animations:^{ toast.center = c; } completion:nil];
    } else {
        toast.center = c;
    }
}

+ (void)load {
    [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillChangeFrameNotification
                                                      object:nil
                                                       queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification *note) {
        CGRect kbScreen = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
        NSTimeInterval dur = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            UIView *t = [w viewWithTag:0x9F02];
            if (!t) continue;
            CGRect kbWin = [w convertRect:kbScreen fromWindow:nil];
            BOOL shown = kbWin.size.height > 0 && kbWin.origin.y < w.bounds.size.height - 20.0;
            gFWKeyboardTopInWindow = shown ? kbWin.origin.y : 0;
            fwPositionToast(t, w, YES, dur);
        }
        /* 没有 toast 时也记录一下键盘高度，供下一次 toast 初始定位 */
        UIWindow *kw = nil;
        for (UIWindow *win in UIApplication.sharedApplication.windows) if (win.isKeyWindow) { kw = win; break; }
        if (kw) {
            CGRect kbWin = [kw convertRect:kbScreen fromWindow:nil];
            BOOL shown = kbWin.size.height > 0 && kbWin.origin.y < kw.bounds.size.height - 20.0;
            gFWKeyboardTopInWindow = shown ? kbWin.origin.y : 0;
        }
    }];
}

+ (void)show:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = nil;
        for (UIWindow *win in UIApplication.sharedApplication.windows) if (win.isKeyWindow) { w = win; break; }
        if (!w) w = UIApplication.sharedApplication.windows.firstObject;
        if (!w) return;
        [[w viewWithTag:0x9F01] removeFromSuperview];
        /* 全屏透明遮罩：处理中挡住所有点击，防止用户中途关闭编辑器/重复触发操作 */
        FWHud *h = [[FWHud alloc] initWithFrame:w.bounds];
        h.tag = 0x9F01; h.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        h.backgroundColor = UIColor.clearColor; h.userInteractionEnabled = YES;
        FWHud *card = [[FWHud alloc] initWithFrame:CGRectMake(0, 0, 150, 104)];
        card.center = CGPointMake(w.bounds.size.width / 2, w.bounds.size.height / 2);
        card.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        card.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.86]; card.layer.cornerRadius = 18;
        card.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
        card.spinner.color = UIColor.whiteColor; card.spinner.frame = CGRectMake(55, 14, 40, 40); [card.spinner startAnimating];
        card.label = [[UILabel alloc] initWithFrame:CGRectMake(8, 60, 134, 34)];
        card.label.textColor = UIColor.whiteColor; card.label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        card.label.textAlignment = NSTextAlignmentCenter; card.label.numberOfLines = 2; card.label.text = text ?: @"处理中…";
        [card addSubview:card.spinner]; [card addSubview:card.label]; [h addSubview:card]; [w addSubview:h];
    });
}
+ (void)hide {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIWindow *win in UIApplication.sharedApplication.windows) [[win viewWithTag:0x9F01] removeFromSuperview];
    });
}
+ (void)toast:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = nil;
        for (UIWindow *win in UIApplication.sharedApplication.windows) if (win.isKeyWindow) { w = win; break; }
        if (!w) w = UIApplication.sharedApplication.windows.firstObject;
        if (!w) return;
        [[w viewWithTag:0x9F02] removeFromSuperview];
        UILabel *l = [UILabel new]; l.tag = 0x9F02;
        l.text = text; l.textColor = UIColor.whiteColor; l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        l.numberOfLines = 0; l.textAlignment = NSTextAlignmentCenter;
        CGSize sz = [l sizeThatFits:CGSizeMake(MIN(320, w.bounds.size.width - 60), 200)];
        CGFloat wd = MIN(320, sz.width + 36), ht = sz.height + 22;
        l.frame = CGRectMake(0, 0, wd, ht);
        l.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.86]; l.layer.cornerRadius = 16; l.clipsToBounds = YES;
        l.alpha = 0; [w addSubview:l];
        fwPositionToast(l, w, NO, 0); /* 键盘弹着时自动放到键盘上方，不再被遮住 */
        [UIView animateWithDuration:0.2 animations:^{ l.alpha = 1; } completion:^(BOOL f){
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [UIView animateWithDuration:0.3 animations:^{ l.alpha = 0; } completion:^(BOOL ff){ [l removeFromSuperview]; }];
            });
        }];
    });
}
@end

#pragma mark - Action Panel

typedef void (^FWActionBlock)(void);

@interface FWActionPanel : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSArray<NSDictionary *> *actions;
@property (nonatomic, strong) NSMutableArray<UIButton *> *buttons;
@property (nonatomic, assign) BOOL dismissing;
+ (void)showTitle:(NSString *)title subtitle:(NSString *)subtitle actions:(NSArray<NSDictionary *> *)actions;
@end

@implementation FWActionPanel
+ (void)showTitle:(NSString *)title subtitle:(NSString *)subtitle actions:(NSArray<NSDictionary *> *)actions {
    UIWindow *w = nil;
    for (UIWindow *win in UIApplication.sharedApplication.windows) if (win.isKeyWindow) { w = win; break; }
    if (!w) w = UIApplication.sharedApplication.windows.firstObject;
    if (!w) return;
    /* 弹出操作菜单前先收起键盘，避免菜单底部被键盘挡住 */
    [w endEditing:YES];
    [[w viewWithTag:0x9F03] removeFromSuperview];
    FWActionPanel *p = [[FWActionPanel alloc] initWithFrame:w.bounds];
    p.tag = 0x9F03; p.actions = actions; p.buttons = [NSMutableArray array];
    p.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    p.backgroundColor = [UIColor colorWithWhite:0 alpha:0.0];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:p action:@selector(backTapped)];
    tap.delegate = p; tap.cancelsTouchesInView = NO;
    [p addGestureRecognizer:tap];
    CGFloat sw = w.bounds.size.width, sh = w.bounds.size.height;
    CGFloat pw = MIN(sw - 28, 420);
    CGFloat topPad = 22, btnH = 50, gap = 9;
    CGFloat titleH = title.length ? 28 : 0;
    CGFloat subH = subtitle.length ? 22 : 0;
    CGFloat maxH = sh - (w.safeAreaInsets.top + 24) - (w.safeAreaInsets.bottom + 24);
    CGFloat naturalH = topPad + titleH + subH + 14 + actions.count * (btnH + gap) + 8;
    
    CGFloat panelH = MIN(naturalH, maxH);
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake((sw - pw) / 2, sh + 20, pw, panelH)];
    panel.backgroundColor = [UIColor colorWithWhite:0.985 alpha:1]; panel.layer.cornerRadius = 28; panel.clipsToBounds = YES;
    panel.layer.shadowColor = UIColor.blackColor.CGColor; panel.layer.shadowOpacity = 0.22; panel.layer.shadowRadius = 24; panel.layer.shadowOffset = CGSizeMake(0, 8);
    [p addSubview:panel]; p.buttons = [NSMutableArray array];
    UIScrollView *sv = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 0, pw, panelH)];
    sv.showsVerticalScrollIndicator = NO; panel.clipsToBounds = YES; [panel addSubview:sv];
    CGFloat y = 0;
    if (title.length) {
        UILabel *tl = [[UILabel alloc] initWithFrame:CGRectMake(16, y + 16, pw - 32, 28)];
        tl.text = title; tl.font = [UIFont systemFontOfSize:19 weight:UIFontWeightBold]; tl.textColor = FWColor(0x151A22, 1);
        tl.textAlignment = NSTextAlignmentCenter; tl.lineBreakMode = NSLineBreakByTruncatingMiddle; [sv addSubview:tl]; y += 40;
    } else y += 14;
    if (subtitle.length) {
        UILabel *sl = [[UILabel alloc] initWithFrame:CGRectMake(16, y - 4, pw - 32, 20)];
        sl.text = subtitle; sl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular]; sl.textColor = FWColor(0x7B8494, 1);
        sl.textAlignment = NSTextAlignmentCenter; sl.lineBreakMode = NSLineBreakByTruncatingMiddle; [sv addSubview:sl]; y += 24;
    }
    y += 8;
    for (NSUInteger i = 0; i < actions.count; i++) {
        NSDictionary *a = actions[i];
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(14, y, pw - 28, btnH); b.layer.cornerRadius = 16;
        b.backgroundColor = FWColor(0xF1F3F6, 1); b.tag = i;
        BOOL destructive = [a[@"destructive"] boolValue];
        [b setTitle:a[@"title"] forState:UIControlStateNormal];
        [b setTitleColor:destructive ? FWColor(0xFF3B30, 1) : FWColor(0x1B2230, 1) forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:17 weight:destructive ? UIFontWeightSemibold : UIFontWeightMedium];
        [b addTarget:p action:@selector(actionTapped:) forControlEvents:UIControlEventTouchUpInside];
        [sv addSubview:b]; [p.buttons addObject:b]; y += btnH + gap;
    }
    y += 6;
    sv.contentSize = CGSizeMake(pw, y);
    CGFloat endY = sh - panelH - (w.safeAreaInsets.bottom + 10);
    panel.frame = CGRectMake((sw - pw) / 2, sh + 20, pw, panelH);
    [w addSubview:p];
    [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:0.4 options:UIViewAnimationOptionCurveEaseOut animations:^{
        p.backgroundColor = [UIColor colorWithWhite:0 alpha:0.36];
        panel.frame = CGRectMake((sw - pw) / 2, endY, pw, panelH);
    } completion:nil];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t { return t.view == self; }
- (void)actionTapped:(UIButton *)b {
    if (self.dismissing) return; self.dismissing = YES;
    NSDictionary *a = self.actions[b.tag]; FWActionBlock handler = a[@"handler"];
    [self dismissWithCompletion:^{ if (handler) handler(); }];
}
- (void)backTapped {
    if (self.dismissing) return; self.dismissing = YES;
    [self dismissWithCompletion:nil];
}
- (void)dismissWithCompletion:(void (^)(void))completion {
    UIView *panel = nil; for (UIView *v in self.subviews) if (v.layer.cornerRadius >= 27) { panel = v; break; }
    CGPoint target = CGPointMake(panel.center.x, self.bounds.size.height + panel.bounds.size.height / 2 + 20);
    [UIView animateWithDuration:0.2 animations:^{
        self.backgroundColor = [UIColor colorWithWhite:0 alpha:0];
        if (panel) panel.center = target;
    } completion:^(BOOL f){ [self removeFromSuperview]; if (completion) completion(); }];
}
@end

#pragma mark - Simple Image Preview

@interface FWImagePreviewVC : UIViewController
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, strong) UIImageView *iv;
@end
@implementation FWImagePreviewVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    self.iv = [[UIImageView alloc] initWithImage:self.image];
    self.iv.contentMode = UIViewContentModeScaleAspectFit; self.iv.frame = self.view.bounds;
    self.iv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.iv];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    [close setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    close.frame = CGRectMake(16, 54, 64, 36); close.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55]; close.layer.cornerRadius = 18;
    [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:close];
}
- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

#pragma mark - Media Player (Audio / Video)

static NSString *FWMediaTimeString(double sec) {
    if (!isfinite(sec) || sec < 0) sec = 0;
    int total = (int)llround(sec);
    int h = total / 3600, m = (total % 3600) / 60, s2 = total % 60;
    if (h > 0) return [NSString stringWithFormat:@"%d:%02d:%02d", h, m, s2];
    return [NSString stringWithFormat:@"%02d:%02d", m, s2];
}

@interface FWMediaPlayerVC : UIViewController
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, assign) BOOL isVideo;
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItem *item;
@property (nonatomic, strong) AVPlayerLayer *playerLayer;
@property (nonatomic, strong) UIView *videoBox;
@property (nonatomic, strong) UIView *artworkBox;
@property (nonatomic, strong) UIView *controls;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) UILabel *curLabel;
@property (nonatomic, strong) UILabel *durLabel;
@property (nonatomic, strong) UILabel *errorLabel;
@property (nonatomic, strong) UIButton *playBtn;
@property (nonatomic, strong) UIButton *closeBtn;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) id timeObs;
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) BOOL wasPlayingBeforeSeek;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, assign) BOOL observersAdded;
@property (nonatomic, assign) double duration;
- (instancetype)initWithPath:(NSString *)path isVideo:(BOOL)isVideo;
@end

@implementation FWMediaPlayerVC
- (instancetype)initWithPath:(NSString *)path isVideo:(BOOL)isVideo {
    self = [super initWithNibName:nil bundle:nil];
    if (self) { _filePath = [path copy]; _isVideo = isVideo; }
    return self;
}
- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.025 alpha:1];
    [self buildMediaUI];
    [self setupPlayer];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bottom = self.view.safeAreaInsets.bottom;
    self.closeBtn.frame = CGRectMake(12, top + 6, 40, 40);
    self.closeBtn.layer.cornerRadius = 20;
    self.titleLabel.frame = CGRectMake(62, top + 6, MAX(0, w - 124), 40);
    CGFloat ctrlH = 92, ctrlY = h - bottom - ctrlH - 12;
    self.controls.frame = CGRectMake(12, ctrlY, w - 24, ctrlH);
    self.controls.layer.cornerRadius = 20;
    self.playBtn.frame = CGRectMake(12, (ctrlH - 52) / 2, 52, 52);
    self.playBtn.layer.cornerRadius = 26;
    CGFloat sx = 78, sw = MAX(10, w - 24 - sx - 14);
    self.slider.frame = CGRectMake(sx, 22, sw, 28);
    self.curLabel.frame = CGRectMake(sx, 55, 64, 16);
    self.durLabel.frame = CGRectMake(sx + sw - 64, 55, 64, 16);
    self.curLabel.textAlignment = NSTextAlignmentLeft;
    self.durLabel.textAlignment = NSTextAlignmentRight;
    CGFloat mediaTop = top + 54, mediaBottom = ctrlY - 14;
    CGFloat mediaH = MAX(80, mediaBottom - mediaTop);
    self.videoBox.frame = CGRectMake(0, mediaTop, w, mediaH);
    if (self.playerLayer) self.playerLayer.frame = self.videoBox.bounds;
    CGFloat artW = MIN(170.0, MIN(w - 40, mediaH - 64));
    artW = MAX(96, artW);
    self.artworkBox.frame = CGRectMake((w - artW) / 2.0, mediaTop + MAX(0, (mediaH - artW - 36) / 2.0), artW, artW);
    self.artworkBox.layer.cornerRadius = artW / 2.0;
    UIView *ico = [self.artworkBox viewWithTag:801];
    if (ico) ico.frame = CGRectMake((artW - artW * 0.42) / 2.0, (artW - artW * 0.42) / 2.0, artW * 0.42, artW * 0.42);
    self.subLabel.frame = CGRectMake((w - 280) / 2.0, CGRectGetMaxY(self.artworkBox.frame) + 12, 280, 20);
    self.errorLabel.frame = CGRectMake(28, mediaTop + mediaH / 2.0 - 60, w - 56, 120);
    self.spinner.center = CGPointMake(w / 2.0, mediaTop + mediaH / 2.0);
}
- (void)buildMediaUI {
    self.videoBox = [UIView new]; self.videoBox.backgroundColor = UIColor.blackColor;
    self.videoBox.clipsToBounds = YES; self.videoBox.hidden = !self.isVideo;
    [self.view addSubview:self.videoBox];
    self.artworkBox = [UIView new];
    self.artworkBox.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
    self.artworkBox.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.13].CGColor;
    self.artworkBox.layer.borderWidth = 1.0; self.artworkBox.hidden = self.isVideo;
    [self.view addSubview:self.artworkBox];
    UIImageView *ico = [[UIImageView alloc] initWithImage:[self symbol:@"music.note" size:64 weight:UIImageSymbolWeightMedium]];
    ico.tag = 801; ico.tintColor = [UIColor colorWithWhite:1 alpha:0.92];
    ico.contentMode = UIViewContentModeScaleAspectFit; [self.artworkBox addSubview:ico];

    self.titleLabel = [UILabel new]; self.titleLabel.textColor = UIColor.whiteColor;
    self.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    self.titleLabel.textAlignment = NSTextAlignmentCenter; self.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    self.titleLabel.text = self.filePath.lastPathComponent;
    [self.view addSubview:self.titleLabel];
    self.closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.closeBtn setImage:[self symbol:@"xmark" size:17 weight:UIImageSymbolWeightSemibold] forState:UIControlStateNormal];
    self.closeBtn.tintColor = UIColor.whiteColor; self.closeBtn.backgroundColor = [UIColor colorWithWhite:1 alpha:0.16];
    [self.closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.closeBtn];

    self.subLabel = [UILabel new]; self.subLabel.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    self.subLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium]; self.subLabel.textAlignment = NSTextAlignmentCenter;
    NSString *ext = self.filePath.pathExtension.uppercaseString;
    self.subLabel.text = [NSString stringWithFormat:@"%@%@", self.isVideo ? @"视频" : @"音频", ext.length ? [@" · " stringByAppendingString:ext] : @""];
    self.subLabel.hidden = self.isVideo; [self.view addSubview:self.subLabel];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    self.spinner.color = UIColor.whiteColor; [self.view addSubview:self.spinner]; [self.spinner startAnimating];

    self.errorLabel = [UILabel new]; self.errorLabel.numberOfLines = 0; self.errorLabel.hidden = YES;
    self.errorLabel.textColor = [UIColor colorWithWhite:1 alpha:0.78]; self.errorLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    self.errorLabel.textAlignment = NSTextAlignmentCenter; [self.view addSubview:self.errorLabel];

    self.controls = [UIView new]; self.controls.backgroundColor = [UIColor colorWithWhite:1 alpha:0.075];
    [self.view addSubview:self.controls];
    self.playBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.playBtn setImage:[self symbol:@"play.fill" size:23 weight:UIImageSymbolWeightSemibold] forState:UIControlStateNormal];
    self.playBtn.tintColor = UIColor.whiteColor; self.playBtn.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];
    [self.playBtn addTarget:self action:@selector(playTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.controls addSubview:self.playBtn];
    self.slider = [UISlider new]; self.slider.minimumValue = 0; self.slider.maximumValue = 1; self.slider.value = 0;
    self.slider.minimumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.9]; self.slider.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.24];
    [self.slider addTarget:self action:@selector(sliderDown) forControlEvents:UIControlEventTouchDown];
    [self.slider addTarget:self action:@selector(sliderMoved) forControlEvents:UIControlEventValueChanged];
    [self.slider addTarget:self action:@selector(sliderUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.controls addSubview:self.slider];
    self.curLabel = [UILabel new]; self.curLabel.textColor = [UIColor colorWithWhite:1 alpha:0.62]; self.curLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium]; self.curLabel.text = @"00:00";
    [self.controls addSubview:self.curLabel];
    self.durLabel = [UILabel new]; self.durLabel.textColor = [UIColor colorWithWhite:1 alpha:0.62]; self.durLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium]; self.durLabel.text = @"00:00"; self.durLabel.textAlignment = NSTextAlignmentRight;
    [self.controls addSubview:self.durLabel];
}
- (UIImage *)symbol:(NSString *)name size:(CGFloat)sz weight:(UIImageSymbolWeight)weight {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:sz weight:weight];
    return [UIImage systemImageNamed:name withConfiguration:cfg] ?: [UIImage systemImageNamed:name];
}
- (void)setupPlayer {
    NSError *se = nil;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    [session setCategory:AVAudioSessionCategoryPlayback error:&se];
    [session setActive:YES error:&se];
    NSURL *url = [NSURL fileURLWithPath:self.filePath];
    self.item = [AVPlayerItem playerItemWithURL:url];
    self.player = [AVPlayer playerWithPlayerItem:self.item];
    self.player.automaticallyWaitsToMinimizeStalling = YES;
    if (self.isVideo) {
        self.playerLayer = [AVPlayerLayer playerLayerWithPlayer:self.player];
        self.playerLayer.videoGravity = AVLayerVideoGravityResizeAspect;
        [self.videoBox.layer addSublayer:self.playerLayer];
        self.playerLayer.frame = self.videoBox.bounds;
    }
    [self.item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew context:nil];
    [self.item addObserver:self forKeyPath:@"duration" options:NSKeyValueObservingOptionNew context:nil];
    self.observersAdded = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(playEnded:) name:AVPlayerItemDidPlayToEndTimeNotification object:self.item];
    __weak typeof(self) ws = self;
    self.timeObs = [self.player addPeriodicTimeObserverForInterval:CMTimeMake(1, 4) queue:dispatch_get_main_queue() usingBlock:^(CMTime time) {
        [ws updateProgress];
    }];
    [self.view setNeedsLayout];
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (object == self.item && [keyPath isEqualToString:@"status"]) {
        if (self.item.status == AVPlayerItemStatusReadyToPlay) {
            self.errorLabel.hidden = YES; [self.spinner stopAnimating]; self.spinner.hidden = YES;
            [self updateDuration];
            [self.player play]; [self updatePlayIcon];
        } else if (self.item.status == AVPlayerItemStatusFailed) {
            [self showPlaybackError];
        }
    } else if (object == self.item && [keyPath isEqualToString:@"duration"] && self.item.status == AVPlayerItemStatusReadyToPlay) {
        [self updateDuration];
    }
}
- (void)updateDuration {
    double d = CMTimeGetSeconds(self.item.duration);
    if (isfinite(d) && d > 0) {
        self.duration = d; self.slider.maximumValue = d; self.slider.enabled = YES;
        self.durLabel.text = FWMediaTimeString(d);
    }
}
- (void)updatePlayIcon {
    BOOL playing = self.player.rate > 0.01;
    [self.playBtn setImage:[self symbol:playing ? @"pause.fill" : @"play.fill" size:23 weight:UIImageSymbolWeightSemibold] forState:UIControlStateNormal];
}
- (void)updateProgress {
    if (self.dragging || !self.player) return;
    double cur = CMTimeGetSeconds(self.player.currentTime);
    if (!isfinite(cur) || cur < 0) return;
    self.curLabel.text = FWMediaTimeString(cur);
    if (self.duration > 0) {
        if (!self.finished) self.slider.value = (float)MIN(MAX(cur, 0), self.duration);
    }
    [self updatePlayIcon];
}
- (void)showPlaybackError {
    [self.spinner stopAnimating]; self.spinner.hidden = YES;
    self.controls.hidden = YES;
    NSString *detail = self.item.error.localizedDescription;
    self.errorLabel.text = [NSString stringWithFormat:@"无法播放这个文件\n系统解码器不支持该格式，或文件已损坏%@", detail.length ? [@"\n" stringByAppendingString:detail] : @""];
    self.errorLabel.hidden = NO;
}
- (void)playTapped {
    if (!self.player || self.item.status != AVPlayerItemStatusReadyToPlay) return;
    if (self.finished) {
        self.finished = NO;
        __weak typeof(self) ws = self;
        [self.player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL done) {
            [ws.player play]; [ws updatePlayIcon];
        }];
        return;
    }
    if (self.player.rate > 0.01) { [self.player pause]; }
    else { [self.player play]; }
    [self updatePlayIcon];
}
- (void)sliderDown {
    self.dragging = YES;
    self.wasPlayingBeforeSeek = (self.player.rate > 0.01);
    [self.player pause]; [self updatePlayIcon];
}
- (void)sliderMoved {
    self.finished = NO;
    self.curLabel.text = FWMediaTimeString(self.slider.value);
}
- (void)sliderUp {
    if (!self.player) { self.dragging = NO; return; }
    self.dragging = NO; self.finished = NO;
    double target = self.slider.value;
    __weak typeof(self) ws = self;
    [self.player seekToTime:CMTimeMakeWithSeconds(target, 600) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL done) {
        if (ws.wasPlayingBeforeSeek) { [ws.player play]; }
        [ws updatePlayIcon];
    }];
}
- (void)playEnded:(NSNotification *)note {
    self.finished = YES;
    self.slider.value = (float)self.duration;
    self.curLabel.text = FWMediaTimeString(self.duration);
    [self updatePlayIcon];
}
- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.player pause];
    if (self.timeObs && self.player) { [self.player removeTimeObserver:self.timeObs]; self.timeObs = nil; }
    if (self.observersAdded && self.item) {
        @try { [self.item removeObserver:self forKeyPath:@"status"]; } @catch (__unused NSException *e) {}
        @try { [self.item removeObserver:self forKeyPath:@"duration"]; } @catch (__unused NSException *e) {}
        self.observersAdded = NO;
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:self.item];
    self.playerLayer.player = nil;
    [[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}
@end

#pragma mark - File Cell

@interface FWFileCell : UITableViewCell
@property (nonatomic, strong) UIView *iconBg;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UIImageView *thumbView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *infoBtn;
@property (nonatomic, assign) BOOL hideInfo;
@property (nonatomic, copy) void (^onInfo)(void);
@end
@implementation FWFileCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.whiteColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _iconBg = [UIView new]; _iconBg.layer.cornerRadius = 12; [self.contentView addSubview:_iconBg];
        _iconView = [UIImageView new]; _iconView.contentMode = UIViewContentModeScaleAspectFit; _iconView.tintColor = UIColor.whiteColor; [self.contentView addSubview:_iconView];
        _thumbView = [UIImageView new]; _thumbView.contentMode = UIViewContentModeScaleAspectFill; _thumbView.layer.cornerRadius = 12; _thumbView.clipsToBounds = YES; _thumbView.hidden = YES; [self.contentView addSubview:_thumbView];
        _nameLabel = [UILabel new]; _nameLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; _nameLabel.textColor = FWColor(0x171C25, 1); _nameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle; [self.contentView addSubview:_nameLabel];
        _detailLabel = [UILabel new]; _detailLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular]; _detailLabel.textColor = FWColor(0x7C8595, 1); _detailLabel.lineBreakMode = NSLineBreakByTruncatingMiddle; [self.contentView addSubview:_detailLabel];
        _infoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [_infoBtn setImage:[UIImage systemImageNamed:@"info.circle"] forState:UIControlStateNormal];
        _infoBtn.tintColor = FWColor(0x3798EF, 1); _infoBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
        [_infoBtn addTarget:self action:@selector(infoTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_infoBtn];
    }
    return self;
}
- (void)infoTapped { if (self.onInfo) self.onInfo(); }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width, h = self.contentView.bounds.size.height;
    _iconBg.frame = CGRectMake(14, (h - 46) / 2, 46, 46);
    _thumbView.frame = _iconBg.frame;
    _iconView.frame = _iconBg.frame;
    CGFloat right = w - 12;
    _infoBtn.frame = CGRectMake(w - 42, (h - 34) / 2, 34, 34);
    CGFloat textX = 72, textW = right - 38 - textX;
    if (self.accessoryType == UITableViewCellAccessoryCheckmark || self.hideInfo) {
        _infoBtn.hidden = YES;
        BOOL hasAcc = (self.accessoryType != UITableViewCellAccessoryNone && self.accessoryType != UITableViewCellAccessoryCheckmark);
        textW = w - (hasAcc ? 42 : 20) - textX;
    } else {
        _infoBtn.hidden = NO;
    }
    _nameLabel.frame = CGRectMake(textX, h / 2 - 22, textW, 22);
    _detailLabel.frame = CGRectMake(textX, h / 2, textW, 18);
}
@end

#pragma mark - Base Nav Helper

@interface FWNavVC : UINavigationController
@end
@implementation FWNavVC
- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleDarkContent; }
@end

#pragma mark - Early Interfaces

@class FWRootViewController;

@interface FWToolsViewController : UITableViewController <UIDocumentPickerDelegate>
@property (nonatomic, weak) FWRootViewController *rootVC;
@property (nonatomic, assign) NSInteger pendingMode;
@end

@interface FWSettingsViewController : UITableViewController
@end

@interface FWARSCViewController : UIViewController
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName dataPath:(NSString *)dataPath;
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName data:(NSData *)data;
@end
@interface FWDexViewController : UIViewController
@property (nonatomic, copy) NSString *fileTitle;
- (instancetype)initWithData:(NSData *)data title:(NSString *)title;
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName dataPath:(NSString *)dataPath;
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName data:(NSData *)data;
@end
@interface FWAxmlViewController : UIViewController
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName dataPath:(NSString *)dataPath;
- (instancetype)initWithSourcePath:(NSString *)sourcePath entryName:(NSString *)entryName data:(NSData *)data;
@end
@interface FWHexViewController : UIViewController
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) void (^onSaved)(void);
- (instancetype)initWithPath:(NSString *)path;
@end
@interface FWTextViewController : UIViewController
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) void (^onSaved)(void);
- (instancetype)initWithPath:(NSString *)path;
@end

@interface FWSignViewController : UIViewController
@property (nonatomic, copy) void (^onSigned)(void);
- (instancetype)initWithAPKPath:(NSString *)apkPath;
@end
@interface FWAPKBrowserViewController : UIViewController
- (instancetype)initWithAPKPath:(NSString *)apkPath dirPrefix:(NSString *)dirPrefix;
@end

#pragma mark - Root File Browser

@class FWRootViewController;

@interface FWRootViewController : UIViewController <UIDocumentPickerDelegate, UITextFieldDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSString *currentPath;
@property (nonatomic, strong) NSMutableArray<NSString *> *pathStack;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *allItems;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *items;
@property (nonatomic, assign) NSInteger filterIndex;
@property (nonatomic, copy) NSString *searchText;
@property (nonatomic, assign) BOOL selecting;
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedPaths;

@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) CAGradientLayer *gradLayer;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *backBtn;
@property (nonatomic, strong) UIButton *selectBtn;
@property (nonatomic, strong) UIScrollView *tabScroll;
@property (nonatomic, strong) NSMutableArray<UILabel *> *tabLabels;
@property (nonatomic, strong) NSMutableArray<UIView *> *tabDots;
@property (nonatomic, strong) UIView *searchBox;
@property (nonatomic, strong) UITextField *searchField;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIView *bottomBar;
@property (nonatomic, strong) NSMutableArray<UIButton *> *bottomButtons;
@property (nonatomic, strong) UIButton *fab;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) NSArray<NSString *> *topTabs;
@property (nonatomic, strong) NSArray<NSString *> *topIcons;
@property (nonatomic, strong) NSArray<NSString *> *bottomTitles;
@property (nonatomic, strong) NSArray<NSString *> *bottomIcons;
@property (nonatomic, assign) NSInteger bottomIndex;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIImage *> *thumbCache;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *thumbDates;
@property (nonatomic, strong) NSMutableSet<NSString *> *thumbLoading;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *thumbRetries;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *offsetStack;
@property (nonatomic, strong) UIButton *sortBtn;
@property (nonatomic, assign) NSInteger sortMode;
@property (nonatomic, assign) BOOL iconReloadScheduled;
@end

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
    self.pathStack = [NSMutableArray array]; self.selectedPaths = [NSMutableSet set]; self.offsetStack = [NSMutableArray array];
    self.filterIndex = 0; self.bottomIndex = 0;
    NSInteger sm = [[NSUserDefaults standardUserDefaults] integerForKey:@"FWSortMode"];
    self.sortMode = (sm >= 0 && sm <= 5) ? sm : 0;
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
    self.tabScroll.frame = CGRectMake(0, top + 50, w - 48, 36);
    self.sortBtn.frame = CGRectMake(w - 42, top + 52, 30, 30);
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
    self.sortBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.sortBtn setImage:[UIImage systemImageNamed:@"arrow.up.arrow.down"] forState:UIControlStateNormal];
    self.sortBtn.tintColor = FWThemeHeaderTextColor();
    self.sortBtn.backgroundColor = FWCurrentTheme() == FWUIThemeDefault ? [UIColor colorWithWhite:1 alpha:0.20] : [FWThemeAccentColor() colorWithAlphaComponent:0.14];
    self.sortBtn.layer.cornerRadius = 15;
    [self.sortBtn addTarget:self action:@selector(sortTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.sortBtn];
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
- (void)sortTapped {
    __weak typeof(self) ws = self;
    NSArray<NSString *> *names = @[@"按名称（A→Z）", @"按修改时间（新→旧）", @"按修改时间（旧→新）", @"按大小（大→小）", @"按大小（小→大）", @"按类型分组"];
    NSMutableArray *acts = [NSMutableArray array];
    for (NSInteger i = 0; i < names.count; i++) {
        NSString *t = [NSString stringWithFormat:@"%@ %@", (ws.sortMode == i ? @"✓" : @"　"), names[i]];
        [acts addObject:@{@"title": t, @"handler": ^{
            ws.sortMode = i;
            [[NSUserDefaults standardUserDefaults] setInteger:i forKey:@"FWSortMode"];
            [ws reloadData];
            [FWHud toast:[NSString stringWithFormat:@"排序：%@", names[i]]];
        }}];
    }
    [acts addObject:@{@"title": @"取消", @"handler": ^{}}];
    [FWActionPanel showTitle:@"排序方式" subtitle:@"文件夹始终排在最前" actions:acts];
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
    NSInteger sm = self.sortMode;
    [arr sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL da = [a[@"isDir"] boolValue], db = [b[@"isDir"] boolValue];
        if (da != db) return da ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult r = NSOrderedSame;
        switch (sm) {
            case 1: r = [b[@"date"] compare:a[@"date"]]; break;
            case 2: r = [a[@"date"] compare:b[@"date"]]; break;
            case 3: r = [b[@"size"] compare:a[@"size"]]; break;
            case 4: r = [a[@"size"] compare:b[@"size"]]; break;
            case 5: r = [a[@"kindLabel"] localizedCaseInsensitiveCompare:b[@"kindLabel"]]; break;
            default: break;
        }
        if (r == NSOrderedSame) r = [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
        return r;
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
    CGFloat savedY = -self.tableView.adjustedContentInset.top;
    if (self.offsetStack.count) { savedY = [self.offsetStack.lastObject doubleValue]; [self.offsetStack removeLastObject]; }
    self.currentPath = self.pathStack.lastObject ?: [self documentsPath];
    self.selecting = NO; [self.selectedPaths removeAllObjects]; self.searchField.text = @""; self.searchText = @"";
    [self updateHeaderForPath]; [self refreshSelectButton]; [self reloadData];
    /* 返回上级目录时回到离开前的位置，而不是跳回最顶上 */
    [self.tableView layoutIfNeeded];
    CGFloat minY = -self.tableView.adjustedContentInset.top;
    CGFloat maxY = MAX(minY, self.tableView.contentSize.height - self.tableView.bounds.size.height + self.tableView.adjustedContentInset.bottom);
    savedY = MIN(MAX(savedY, minY), maxY);
    [self.tableView setContentOffset:CGPointMake(0, savedY) animated:NO];
}
- (void)enterFolder:(NSDictionary *)it {
    [self.offsetStack addObject:@(self.tableView.contentOffset.y)];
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
        /* “导入文件夹”因在部分系统上点按即闪退，暂时移除，稍后版本修复后恢复 */
        @{@"title": @"导入文件", @"handler": ^{ [ws importFiles]; }},
        @{@"title": @"新建文件夹", @"handler": ^{ [ws createFolder]; }},
        @{@"title": @"新建文件", @"handler": ^{ [ws createFile]; }},
        @{@"title": @"取消", @"handler": ^{}}
    ]];
}
- (void)resetFilterForNewItem {
    /* 保留当前顶部分类（例如在“压缩包”里导入后仍留在“压缩包”），只清空搜索词让新项目能显示出来 */
    if (self.searchField.text.length || self.searchText.length) { self.searchField.text = @""; self.searchText = @""; }
}
- (void)importFiles {
    UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
    dp.delegate = self; dp.allowsMultipleSelection = YES;
    FWPresentDocumentPicker(self, dp);
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSInteger ok = 0, folderCount = 0; NSString *lastErr = nil;
    for (NSURL *u in urls) {
        [u startAccessingSecurityScopedResource];
        NSNumber *isDirNum = nil;
        [u getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
        BOOL isDir = isDirNum ? isDirNum.boolValue : NO;
        if (!isDirNum) { BOOL d = NO; isDir = [fm fileExistsAtPath:u.path isDirectory:&d] && d; }
        NSString *name = u.lastPathComponent;
        if (!name.length) name = isDir ? @"导入的文件夹" : @"导入的文件";
        NSString *dest = FWUniquePath([self.currentPath stringByAppendingPathComponent:name]);
        NSError *err = nil;
        if ([fm copyItemAtPath:u.path toPath:dest error:&err]) { ok++; if (isDir) folderCount++; }
        else lastErr = err.localizedDescription ?: @"复制失败";
        [u stopAccessingSecurityScopedResource];
        FWDiscardImportCopy(u);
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

#include "fw_appedit.inc"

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
        } else if (kind == FWFileKindPDF) {
            [acts addObject:@{@"title": @"PDF 预览", @"handler": ^{ [ws presentViewController:[FWPDFPreview controllerFor:path] animated:YES completion:nil]; }}];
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
        char err[512] = {0}; int count = 0, r = -1;
        /* 后缀优先：.zip/.apk/.jar/.apks/.xapk 一律先按 ZIP 解，即使文件开头是别的内容（如 7z/PDF 后面追加 ZIP 的“改后缀变身”文件）；
           其余（7z/rar/tar/gz 等）走通用解析。绝不能把 r 初始化为 0 再只在失败时回退，否则非 ZIP 会直接“成功解出 0 个文件” */
        NSString *low = path.lowercaseString;
        BOOL zipExt = [low hasSuffix:@".zip"] || [low hasSuffix:@".apk"] || [low hasSuffix:@".jar"] || [low hasSuffix:@".apks"] || [low hasSuffix:@".xapk"];
        BOOL zipMagic = FWIsZipMagic(path);
        if (zipExt || zipMagic) {
            r = fw_zip_extract_all(path.fileSystemRepresentation, dest.fileSystemRepresentation, pwd.UTF8String ?: "", &count, err, sizeof(err));
            if (r != 0 && !zipMagic) { /* 后缀写的是 zip 但实际不是 ZIP，回退通用解析 */
                err[0] = 0; count = 0;
                r = fw_archive_extract(path.fileSystemRepresentation, dest.fileSystemRepresentation, pwd.UTF8String ?: "", &count, err, sizeof(err));
            }
        } else {
            r = fw_archive_extract(path.fileSystemRepresentation, dest.fileSystemRepresentation, pwd.UTF8String ?: "", &count, err, sizeof(err));
        }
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
        if (![it[@"isDir"] boolValue]) FWRememberExt(it[@"path"]);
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

@interface FWRootViewController (Table) <UITableViewDataSource, UITableViewDelegate>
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
@implementation FWARSCViewController {
    NSInteger _shownSeg;   /* 表格当前实际显示的分页，只在 reloadData 时一起更新 */
}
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
    self.seg.selectedSegmentIndex = 0; _shownSeg = 0; self.seg.frame = CGRectMake(16, 8, self.view.bounds.size.width - 32, 34);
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
- (void)segChanged { _shownSeg = self.seg.selectedSegmentIndex; [self rebuildFilter]; }
- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText { self.query = searchText ?: @""; [self rebuildFilter]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; }
- (void)rebuildFilter { _shownSeg = self.seg.selectedSegmentIndex;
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
    return _shownSeg == 0 ? self.filteredStrings.count : self.filteredEntries.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"c"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
    cell.backgroundColor = UIColor.whiteColor; cell.accessoryType = UITableViewCellAccessoryNone;
    if (_shownSeg == 0) {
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
    if (_shownSeg == 0) {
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
                [self showMessage:(inAPK ? @"resources.arsc 已写回 APK。\n原 APK 签名已失效，请退出后点「功能」里的「签名 APK」重新签名。" : @"resources.arsc 已写回并保存成功。")
                             title:@"保存成功"];
            } else [self showMessage:errMsg title:@"保存失败"];
        });
    });
}
@end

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
@implementation FWDexViewController {
    NSInteger _shownSeg;   /* 表格当前实际显示的分页，只在 reloadData 时一起更新 */
}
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
    self.seg.selectedSegmentIndex = 0; _shownSeg = 0; self.seg.frame = CGRectMake(16, 8, self.view.bounds.size.width - 32, 34);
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
- (void)segChanged { _shownSeg = self.seg.selectedSegmentIndex; [self updateTitle]; [self.table reloadData]; }
- (void)updateTitle {
    NSInteger idx = self.seg.selectedSegmentIndex;
    NSUInteger count = idx == 0 ? self.doc->classCount : (idx == 1 ? self.strings.count : 0);
    self.title = idx == 2 ? @"DEX 信息" : [NSString stringWithFormat:@"DEX %@ · %lu%@", idx == 0 ? @"类" : @"字符串", (unsigned long)count, self.dirty ? @" ●" : @""];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (_shownSeg == 0) return self.doc->classCount;
    if (_shownSeg == 1) return self.strings.count;
    return self.infoRows.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"d"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"d"];
    cell.backgroundColor = UIColor.whiteColor; cell.textLabel.numberOfLines = 0; cell.detailTextLabel.numberOfLines = 2;
    cell.accessoryType = UITableViewCellAccessoryNone; cell.accessoryView = nil;
    if (_shownSeg == 0) {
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
    } else if (_shownSeg == 1) {
        NSUInteger i = (NSUInteger)indexPath.row;
        if (i >= self.strings.count) return cell;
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
        if (indexPath.row >= (NSInteger)self.infoRows.count) return cell;
        cell.textLabel.text = self.infoRows[indexPath.row][0];
        cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = FWColor(0x1B2230, 1); cell.detailTextLabel.text = self.infoRows[indexPath.row][1];
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_shownSeg == 0) {
        FWDexClass *c = &self.doc->classes[indexPath.row];
        NSString *desc = [NSString stringWithUTF8String:c->descriptor ?: "?"];
        NSString *sup = [NSString stringWithUTF8String:c->superDescriptor ?: ""];
        NSString *ms = [NSString stringWithUTF8String:c->methods ?: ""];
        NSString *msg = [NSString stringWithFormat:@"类：%@\n父类：%@\n\n方法（%u）：\n%@", desc, sup.length ? sup : @"-", c->methodCount, ms.length ? ms : @"（无）"];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"类详情" message:msg preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"复制类名" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ UIPasteboard.generalPasteboard.string = desc; }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    } else if (_shownSeg == 1) {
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
                    ? @"DEX 已写回 APK（SHA-1 与 Adler-32 校验和已更新）。\n原 APK 签名已失效，请退出后点「功能」里的「签名 APK」重新签名。"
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
                    ? @"XML 已写回 APK（字符串池已重建）。\n原 APK 签名已失效，请退出后点「功能」里的「签名 APK」重新签名。"
                    : @"XML 已保存（字符串池已重建）。";
                [self showResultTitle:@"保存成功" message:msg dismiss:YES];
            } else {
                [self showResultTitle:@"保存失败" message:errMsg dismiss:NO];
            }
        });
    });
}
@end

#pragma mark - Search Helpers

static NSArray<NSDictionary *> *FWFindSimilarRanges(NSString *text, NSString *query, NSUInteger maxResults) {
    if (!text.length || !query.length) return @[];
    NSString *q = [query lowercaseString];
    NSString *t = [text lowercaseString];
    if (t.length != text.length || q.length != query.length) { t = text; q = query; }
    NSUInteger tn = t.length, qn = q.length;
    if (!tn || !qn || qn > 160) return @[];
    NSMutableArray<NSDictionary *> *accepted = [NSMutableArray array];
    // 1) 连续原文完全一致（最高优先级）
    NSUInteger cursor = 0;
    while (cursor < tn && accepted.count < maxResults) {
        NSRange r = [t rangeOfString:q options:0 range:NSMakeRange(cursor, tn - cursor)];
        if (r.location == NSNotFound) break;
        [accepted addObject:@{@"range": [NSValue valueWithRange:r], @"score": @1000.0}];
        cursor = r.location + MAX((NSUInteger)1, r.length);
    }
    // 2) 跳字相近匹配：例如搜「你好」也能命中「你真好」「你你真好」；搜「我是人类」可命中夹在长句中的原文
    if (accepted.count < maxResults && qn >= 2 && tn <= 5000000) {
        NSUInteger maxGap = MAX((NSUInteger)2, qn);
        if (maxGap > 16) maxGap = 16;
        NSUInteger maxSpan = qn + maxGap;
        unichar *qbuf = (unichar *)malloc(qn * sizeof(unichar));
        unichar *tbuf = (unichar *)malloc(tn * sizeof(unichar));
        if (qbuf && tbuf) {
            [q getCharacters:qbuf range:NSMakeRange(0, qn)];
            [t getCharacters:tbuf range:NSMakeRange(0, tn)];
            NSMutableArray<NSDictionary *> *cand = [NSMutableArray array];
            NSUInteger candCap = 1800;
            for (NSUInteger i = 0; i < tn && cand.count < candCap; i++) {
                if (tbuf[i] != qbuf[0]) continue;
                NSUInteger qi = 1, j = i + 1;
                NSUInteger limit = MIN(tn, i + maxSpan);
                while (qi < qn && j < limit) {
                    if (tbuf[j] == qbuf[qi]) qi++;
                    j++;
                }
                if (qi == qn) {
                    NSRange r = NSMakeRange(i, j - i);
                    NSUInteger extra = r.length - qn;
                    double score = 800.0 - MIN(extra, (NSUInteger)20) * 15.0 + (double)qn;
                    [cand addObject:@{@"range": [NSValue valueWithRange:r], @"score": @(score)}];
                }
            }
            [cand sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                double sa = [a[@"score"] doubleValue], sb = [b[@"score"] doubleValue];
                if (fabs(sa - sb) > 0.001) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
                NSRange ra = [a[@"range"] rangeValue], rb = [b[@"range"] rangeValue];
                if (ra.location != rb.location) return ra.location < rb.location ? NSOrderedAscending : NSOrderedDescending;
                return NSOrderedSame;
            }];
            for (NSDictionary *d in cand) {
                if (accepted.count >= maxResults) break;
                NSRange r = [d[@"range"] rangeValue];
                BOOL overlaps = NO;
                for (NSDictionary *e in accepted) {
                    NSRange er = [e[@"range"] rangeValue];
                    if (NSIntersectionRange(r, er).length > 0) { overlaps = YES; break; }
                }
                if (!overlaps) [accepted addObject:d];
            }
        }
        if (qbuf) free(qbuf);
        if (tbuf) free(tbuf);
    }
    [accepted sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double sa = [a[@"score"] doubleValue], sb = [b[@"score"] doubleValue];
        if (fabs(sa - sb) > 0.001) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
        NSRange ra = [a[@"range"] rangeValue], rb = [b[@"range"] rangeValue];
        if (ra.location != rb.location) return ra.location < rb.location ? NSOrderedAscending : NSOrderedDescending;
        if (ra.length != rb.length) return ra.length < rb.length ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    return accepted;
}

static NSString *FWSearchSnippet(NSString *text, NSRange range) {
    if (!text.length || range.location == NSNotFound || NSMaxRange(range) > text.length) return @"";
    NSUInteger start = range.location > 10 ? range.location - 10 : 0;
    NSUInteger end = MIN(text.length, NSMaxRange(range) + 10);
    NSString *s = [text substringWithRange:NSMakeRange(start, end - start)];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    if (s.length > 26) s = [[s substringToIndex:24] stringByAppendingString:@"…"];
    return [NSString stringWithFormat:@"%@%@%@", start > 0 ? @"…" : @"", s, end < text.length ? @"…" : @""];
}

@interface FWSearchResultBar : UIView
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UILabel *msgLabel;
@property (nonatomic, strong) NSMutableArray<UIButton *> *chips;
@property (nonatomic, copy) void (^onSelect)(NSInteger index);
- (void)clear;
- (void)showMessage:(NSString *)msg;
- (void)showTitles:(NSArray<NSString *> *)titles selected:(NSInteger)selected;
- (void)selectIndex:(NSInteger)index;
@end

@implementation FWSearchResultBar
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = FWColor(0xF2F6FC, 1);
        self.layer.borderColor = FWColor(0xDCE6F2, 1).CGColor;
        self.layer.borderWidth = 0.5;
        _scroll = [UIScrollView new]; _scroll.showsHorizontalScrollIndicator = NO; _scroll.showsVerticalScrollIndicator = NO;
        [self addSubview:_scroll];
        _msgLabel = [UILabel new]; _msgLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        _msgLabel.textColor = FWColor(0x6B778A, 1); _msgLabel.textAlignment = NSTextAlignmentCenter; _msgLabel.hidden = YES;
        [self addSubview:_msgLabel];
        _chips = [NSMutableArray array];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.scroll.frame = self.bounds;
    self.msgLabel.frame = CGRectInset(self.bounds, 14, 0);
}
- (void)removeChips {
    for (UIButton *b in self.chips) [b removeFromSuperview];
    [self.chips removeAllObjects];
}
- (void)clear {
    [self removeChips]; self.msgLabel.hidden = YES; self.scroll.contentSize = CGSizeZero;
}
- (void)showMessage:(NSString *)msg {
    [self removeChips]; self.msgLabel.text = msg ?: @""; self.msgLabel.hidden = NO; self.scroll.contentSize = CGSizeZero;
}
- (void)showTitles:(NSArray<NSString *> *)titles selected:(NSInteger)selected {
    [self removeChips]; self.msgLabel.hidden = YES;
    UIFont *f = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    CGFloat x = 10, h = 44, chipH = 30;
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSString *title = titles[i];
        CGFloat tw = [title sizeWithAttributes:@{NSFontAttributeName: f}].width + 24;
        tw = MIN(MAX(tw, 54), 200);
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = (NSInteger)i;
        [b setTitle:title forState:UIControlStateNormal];
        b.titleLabel.font = f; b.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        b.titleLabel.textAlignment = NSTextAlignmentCenter;
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
        b.frame = CGRectMake(x, (h - chipH) / 2.0, tw, chipH);
        b.layer.cornerRadius = chipH / 2.0;
        b.backgroundColor = FWColor(0xE5F0FD, 1);
        [b setTitleColor:FWColor(0x1D6FC4, 1) forState:UIControlStateNormal];
        [b addTarget:self action:@selector(chipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.scroll addSubview:b]; [self.chips addObject:b];
        x += tw + 8;
    }
    self.scroll.contentSize = CGSizeMake(x + 4, h);
    [self selectIndex:selected];
}
- (void)selectIndex:(NSInteger)index {
    for (NSUInteger i = 0; i < self.chips.count; i++) {
        UIButton *b = self.chips[i];
        if ((NSInteger)i == index) {
            b.backgroundColor = FWColor(0x258FE0, 1);
            [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        } else {
            b.backgroundColor = FWColor(0xE5F0FD, 1);
            [b setTitleColor:FWColor(0x1D6FC4, 1) forState:UIControlStateNormal];
        }
    }
    if (index >= 0 && index < (NSInteger)self.chips.count) {
        [self.scroll scrollRectToVisible:self.chips[index].frame animated:YES];
    }
}
- (void)chipTapped:(UIButton *)sender {
    if (self.onSelect) self.onSelect(sender.tag);
}
@end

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

#pragma mark - APK Signing

static int FWRSASignSHA256(const uint8_t *data, size_t len, uint8_t *sigOut, size_t *sigLenInOut, void *ctx) {
    SecKeyRef key = (SecKeyRef)ctx;
    if (!key || !sigOut || !sigLenInOut) return -1;
    NSData *msg = [NSData dataWithBytes:data length:len];
    CFErrorRef cfErr = NULL;
    CFDataRef sig = SecKeyCreateSignature(key, kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256, (__bridge CFDataRef)msg, &cfErr);
    if (!sig) { if (cfErr) CFRelease(cfErr); return -1; }
    size_t n = (size_t)CFDataGetLength(sig);
    if (n > *sigLenInOut) { CFRelease(sig); return -1; }
    memcpy(sigOut, CFDataGetBytePtr(sig), n);
    *sigLenInOut = n;
    CFRelease(sig);
    return 0;
}

#pragma mark - Per-device APK signing key

static NSString * const FWSignKeyService = @"com.example.filelab.apksign";
static NSString * const FWSignKeyAccount = @"device-rsa2048-pkcs1";
static NSObject *FWSignKeyLock(void) {
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}
static NSString *FWSignKeyFilePath(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    if (!base.length) base = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject ?: NSHomeDirectory() stringByAppendingPathComponent:@"Application Support"];
    return [[base stringByAppendingPathComponent:@"FileLab"] stringByAppendingPathComponent:@"apksign_rsa2048.der"];
}
static NSData *FWLoadSigningKeyData(void) {
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: FWSignKeyService,
        (__bridge id)kSecAttrAccount: FWSignKeyAccount,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &result);
    if (st == errSecSuccess && result) {
        NSData *d = (NSData *)CFBridgingRelease(result);
        if (d.length > 0) return d;
    }
    NSData *fileData = [NSData dataWithContentsOfFile:FWSignKeyFilePath()];
    return fileData.length ? fileData : nil;
}
static void FWSaveSigningKeyData(NSData *data) {
    if (!data.length) return;
    NSString *path = FWSignKeyFilePath();
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if ([data writeToFile:path options:NSDataWritingAtomic error:nil]) {
        [fm setAttributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication} ofItemAtPath:path error:nil];
        NSURL *u = [NSURL fileURLWithPath:path];
        [u setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    }
    /* 首选存系统 Keychain；少数侧载环境没有 Keychain 权限时会失败，此时上面的沙盒备份文件仍可正常使用 */
    NSDictionary *del = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: FWSignKeyService,
        (__bridge id)kSecAttrAccount: FWSignKeyAccount,
    };
    SecItemDelete((__bridge CFDictionaryRef)del);
    NSDictionary *add = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: FWSignKeyService,
        (__bridge id)kSecAttrAccount: FWSignKeyAccount,
        (__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    SecItemAdd((__bridge CFDictionaryRef)add, NULL);
}
static void FWDeleteSigningKey(void) {
    @synchronized(FWSignKeyLock()) {
        NSDictionary *del = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: FWSignKeyService,
            (__bridge id)kSecAttrAccount: FWSignKeyAccount,
        };
        SecItemDelete((__bridge CFDictionaryRef)del);
        [[NSFileManager defaultManager] removeItemAtPath:FWSignKeyFilePath() error:nil];
    }
}
static SecKeyRef FWCreateSigningKeyFromData(NSData *data) {
    if (!data.length) return NULL;
    NSDictionary *attrs = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate,
    };
    CFErrorRef cfErr = NULL;
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)attrs, &cfErr);
    if (cfErr) CFRelease(cfErr);
    return key;
}
/* 返回 +1 引用计数的私钥；首次调用会在本机随机生成 RSA 2048 密钥并持久化，不再使用任何内置私钥 */
static SecKeyRef FWGetOrCreateSigningKey(NSString **errOut) {
    @synchronized(FWSignKeyLock()) {
        NSData *saved = FWLoadSigningKeyData();
        if (saved.length) {
            SecKeyRef existing = FWCreateSigningKeyFromData(saved);
            if (existing) return existing;
        }
        CFErrorRef cfErr = NULL;
        NSDictionary *attrs = @{
            (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
            (__bridge id)kSecAttrKeySizeInBits: @2048,
        };
        SecKeyRef priv = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attrs, &cfErr);
        if (!priv) {
            if (errOut) *errOut = cfErr ? CFBridgingRelease(CFErrorCopyDescription(cfErr)) : @"无法生成 RSA 2048 密钥";
            if (cfErr) CFRelease(cfErr);
            return NULL;
        }
        CFDataRef ext = SecKeyCopyExternalRepresentation(priv, &cfErr);
        if (!ext) {
            if (errOut) *errOut = cfErr ? CFBridgingRelease(CFErrorCopyDescription(cfErr)) : @"无法导出本机私钥";
            if (cfErr) CFRelease(cfErr);
            CFRelease(priv);
            return NULL;
        }
        NSData *keyData = [NSData dataWithBytes:CFDataGetBytePtr(ext) length:CFDataGetLength(ext)];
        CFRelease(ext);
        FWSaveSigningKeyData(keyData);
        return priv;
    }
}
/* 生成/加载本机私钥，并用它签名一张自签证书；调用方负责 CFRelease(key) 和 fw_generated_cert_free(&cert) */
static BOOL FWPrepareSigner(SecKeyRef *outKey, FWGeneratedSignerCert *outCert, NSString **errOut) {
    if (outKey) *outKey = NULL;
    if (outCert) memset(outCert, 0, sizeof(*outCert));
    SecKeyRef key = FWGetOrCreateSigningKey(errOut);
    if (!key) return NO;
    SecKeyRef pub = SecKeyCopyPublicKey(key);
    if (!pub) { if (errOut) *errOut = @"无法读取本机公钥"; CFRelease(key); return NO; }
    CFErrorRef cfErr = NULL;
    CFDataRef ext = SecKeyCopyExternalRepresentation(pub, &cfErr);
    CFRelease(pub);
    if (!ext) {
        if (errOut) *errOut = cfErr ? CFBridgingRelease(CFErrorCopyDescription(cfErr)) : @"无法导出本机公钥";
        if (cfErr) CFRelease(cfErr);
        CFRelease(key);
        return NO;
    }
    NSData *pubData = [NSData dataWithBytes:CFDataGetBytePtr(ext) length:CFDataGetLength(ext)];
    CFRelease(ext);
    FWGeneratedSignerCert g; memset(&g, 0, sizeof(g));
    char err[512] = {0};
    int r = fw_make_self_signed_cert(pubData.bytes, pubData.length, FWRSASignSHA256, (void *)key, &g, err, sizeof(err));
    if (r != 0) {
        if (errOut) *errOut = [NSString stringWithUTF8String:err] ?: @"生成自签证书失败";
        CFRelease(key);
        return NO;
    }
    if (outKey) *outKey = key; else CFRelease(key);
    if (outCert) *outCert = g; else fw_generated_cert_free(&g);
    return YES;
}
static NSString *FWSignerCertFingerprint(NSString **errOut) {
    SecKeyRef key = NULL; FWGeneratedSignerCert cert;
    NSString *err = nil;
    if (!FWPrepareSigner(&key, &cert, &err)) { if (errOut) *errOut = err; return nil; }
    uint8_t dig[32];
    fw_sha256(cert.certDer, cert.certLen, dig);
    NSMutableString *fp = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < 32; i++) [fp appendFormat:@"%02X", dig[i]];
    CFRelease(key);
    fw_generated_cert_free(&cert);
    return fp;
}
@interface FWSignViewController ()
@property (nonatomic, copy) NSString *apkPath;
@property (nonatomic, strong) UISwitch *sw1, *sw2, *sw3, *sw4;
@property (nonatomic, strong) UIButton *signBtn;
@property (nonatomic, strong) UILabel *certLabel;
@property (nonatomic, assign) BOOL signing;
@end

@implementation FWSignViewController
- (instancetype)initWithAPKPath:(NSString *)apkPath {
    self = [super initWithNibName:nil bundle:nil];
    if (self) _apkPath = [apkPath copy];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = FWColor(0xF2F4F8, 1);
    self.title = @"签名 APK";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"取消" style:UIBarButtonItemStylePlain target:self action:@selector(cancelTapped)];
    self.navigationController.navigationBar.tintColor = FWColor(0x258FE0, 1);
    self.navigationController.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWColor(0x151A22, 1)};
    self.navigationController.navigationBar.standardAppearance.backgroundColor = UIColor.whiteColor;
    self.navigationController.navigationBar.scrollEdgeAppearance = self.navigationController.navigationBar.standardAppearance;

    self.signBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.signBtn.translatesAutoresizingMaskIntoConstraints = NO;
    self.signBtn.backgroundColor = FWColor(0x2B98EA, 1);
    self.signBtn.layer.cornerRadius = 16;
    [self.signBtn setTitle:@"立即签名" forState:UIControlStateNormal];
    [self.signBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.signBtn.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    [self.signBtn addTarget:self action:@selector(signTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.signBtn];
    [NSLayoutConstraint activateConstraints:@[
        [self.signBtn.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.signBtn.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.signBtn.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-10],
        [self.signBtn.heightAnchor constraintEqualToConstant:50],
    ]];

    UIScrollView *sv = [UIScrollView new];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    sv.alwaysBounceVertical = YES;
    [self.view addSubview:sv];
    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [sv addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [sv.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [sv.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [sv.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [sv.bottomAnchor constraintEqualToAnchor:self.signBtn.topAnchor constant:-10],
        [stack.topAnchor constraintEqualToAnchor:sv.contentLayoutGuide.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:sv.contentLayoutGuide.bottomAnchor constant:-12],
        [stack.leadingAnchor constraintEqualToAnchor:sv.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:sv.contentLayoutGuide.trailingAnchor constant:-16],
        [stack.widthAnchor constraintEqualToAnchor:sv.frameLayoutGuide.widthAnchor constant:-32],
    ]];

    // Header card
    UIView *headerCard = [UIView new];
    headerCard.backgroundColor = UIColor.whiteColor; headerCard.layer.cornerRadius = 16; headerCard.clipsToBounds = YES;
    UIStackView *headInner = [UIStackView new];
    headInner.axis = UILayoutConstraintAxisVertical; headInner.spacing = 5;
    headInner.translatesAutoresizingMaskIntoConstraints = NO;
    headInner.layoutMarginsRelativeArrangement = YES; headInner.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
    [headerCard addSubview:headInner];
    [NSLayoutConstraint activateConstraints:@[
        [headInner.topAnchor constraintEqualToAnchor:headerCard.topAnchor],
        [headInner.bottomAnchor constraintEqualToAnchor:headerCard.bottomAnchor],
        [headInner.leadingAnchor constraintEqualToAnchor:headerCard.leadingAnchor],
        [headInner.trailingAnchor constraintEqualToAnchor:headerCard.trailingAnchor],
    ]];
    UILabel *nameL = [UILabel new];
    nameL.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]; nameL.textColor = FWColor(0x171C25, 1);
    nameL.numberOfLines = 2; nameL.lineBreakMode = NSLineBreakByTruncatingMiddle; nameL.text = self.apkPath.lastPathComponent;
    UILabel *certL = [UILabel new];
    certL.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular]; certL.textColor = FWColor(0x7C8595, 1);
    certL.numberOfLines = 0; certL.text = @"证书：本机独立签名密钥（首次签名自动生成 · RSA 2048 / SHA-256）";
    self.certLabel = certL;
    [headInner addArrangedSubview:nameL];
    [headInner addArrangedSubview:certL];
    [stack addArrangedSubview:headerCard];

    UILabel *presetL = [UILabel new];
    presetL.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]; presetL.textColor = FWColor(0x7C8595, 1);
    presetL.text = @"快捷组合（点一下自动勾选）";
    [stack addArrangedSubview:presetL];

    UIScrollView *chipScroll = [UIScrollView new];
    chipScroll.showsHorizontalScrollIndicator = NO;
    chipScroll.alwaysBounceHorizontal = YES;
    UIStackView *chipRow = [UIStackView new];
    chipRow.axis = UILayoutConstraintAxisHorizontal; chipRow.spacing = 8;
    chipRow.translatesAutoresizingMaskIntoConstraints = NO;
    [chipScroll addSubview:chipRow];
    [NSLayoutConstraint activateConstraints:@[
        [chipScroll.heightAnchor constraintEqualToConstant:38],
        [chipRow.topAnchor constraintEqualToAnchor:chipScroll.contentLayoutGuide.topAnchor],
        [chipRow.bottomAnchor constraintEqualToAnchor:chipScroll.contentLayoutGuide.bottomAnchor],
        [chipRow.leadingAnchor constraintEqualToAnchor:chipScroll.contentLayoutGuide.leadingAnchor],
        [chipRow.trailingAnchor constraintEqualToAnchor:chipScroll.contentLayoutGuide.trailingAnchor],
        [chipRow.heightAnchor constraintEqualToAnchor:chipScroll.frameLayoutGuide.heightAnchor],
    ]];
    NSArray<NSString *> *presetNames = @[@"仅 V1", @"V1 + V2", @"V1 + V3", @"V1 + V2 + V3", @"V2 + V3", @"V2 + V4", @"V3 + V4", @"V1 + V2 + V3 + V4"];
    NSArray<NSNumber *> *presetMasks = @[@1, @3, @5, @7, @6, @10, @12, @15];
    for (NSUInteger i = 0; i < presetNames.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = presetMasks[i].integerValue;
        b.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
        b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        [b setTitle:presetNames[i] forState:UIControlStateNormal];
        [b setTitleColor:FWColor(0x2577C8, 1) forState:UIControlStateNormal];
        b.backgroundColor = FWColor(0xE8F3FF, 1);
        b.layer.cornerRadius = 14;
        [b.heightAnchor constraintEqualToConstant:30].active = YES;
        [b addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [chipRow addArrangedSubview:b];
    }
    [stack addArrangedSubview:chipScroll];

    UILabel *secL = [UILabel new];
    secL.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]; secL.textColor = FWColor(0x7C8595, 1);
    secL.text = @"签名方案（可单独调整）";
    [stack addArrangedSubview:secL];

    self.sw1 = [UISwitch new]; self.sw2 = [UISwitch new]; self.sw3 = [UISwitch new]; self.sw4 = [UISwitch new];
    self.sw1.on = YES; self.sw2.on = YES; self.sw3.on = YES; self.sw4.on = NO;
    UISwitch *sws[4] = { self.sw1, self.sw2, self.sw3, self.sw4 };
    for (int i = 0; i < 4; i++) {
        sws[i].translatesAutoresizingMaskIntoConstraints = NO;
        sws[i].onTintColor = FWColor(0x2B98EA, 1);
        [sws[i] addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    }
    NSArray<UIView *> *rows = @[
        [self switchRowTitle:@"V1（JAR 签名）" subtitle:@"兼容所有 Android 版本，兼容性最好" sw:self.sw1],
        [self switchRowTitle:@"V2（APK Signature Scheme v2）" subtitle:@"Android 7.0+ 整包校验签名" sw:self.sw2],
        [self switchRowTitle:@"V3（APK Signature Scheme v3）" subtitle:@"Android 9.0+，支持密钥轮换信息" sw:self.sw3],
        [self switchRowTitle:@"V4（增量签名 .idsig）" subtitle:@"Android 11+，额外生成 .idsig 文件（需同时选 V2 或 V3）" sw:self.sw4],
    ];
    UIView *signCard = [UIView new];
    signCard.backgroundColor = UIColor.whiteColor; signCard.layer.cornerRadius = 16; signCard.clipsToBounds = YES;
    UIStackView *signStack = [UIStackView new];
    signStack.axis = UILayoutConstraintAxisVertical; signStack.spacing = 0;
    signStack.translatesAutoresizingMaskIntoConstraints = NO;
    [signCard addSubview:signStack];
    [NSLayoutConstraint activateConstraints:@[
        [signStack.topAnchor constraintEqualToAnchor:signCard.topAnchor constant:4],
        [signStack.bottomAnchor constraintEqualToAnchor:signCard.bottomAnchor constant:-4],
        [signStack.leadingAnchor constraintEqualToAnchor:signCard.leadingAnchor],
        [signStack.trailingAnchor constraintEqualToAnchor:signCard.trailingAnchor],
    ]];
    for (UIView *r in rows) [signStack addArrangedSubview:r];
    [stack addArrangedSubview:signCard];

    UILabel *note = [UILabel new];
    note.numberOfLines = 0;
    note.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    note.textColor = FWColor(0x7C8595, 1);
    NSString *stem = self.apkPath.lastPathComponent.stringByDeletingPathExtension;
    note.text = [NSString stringWithFormat:@"• 输出到当前目录：%@_signed.apk（重名自动加序号，不覆盖原 APK）\n• 勾选 V4 会同时生成同名 .idsig 文件\n• 修改 APK 内文件后原签名会失效，需要重新签名\n• 每台设备首次签名时独立生成 RSA 2048 密钥（存 Keychain，失败时存受保护的应用沙盒），安装包里不包含任何私钥", stem.length ? stem : @"app"];
    [stack addArrangedSubview:note];
    UIButton *keyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    keyBtn.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [keyBtn setTitle:@"查看 / 重置本机签名密钥" forState:UIControlStateNormal];
    [keyBtn setTitleColor:FWColor(0x2577C8, 1) forState:UIControlStateNormal];
    [keyBtn.heightAnchor constraintEqualToConstant:38].active = YES;
    [keyBtn addTarget:self action:@selector(showKeyInfo) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:keyBtn];
    [self refreshSignerInfo];
}
- (void)refreshSignerInfo {
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *err = nil;
        NSString *fp = FWSignerCertFingerprint(&err);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(ws) ss = ws;
            if (!ss) return;
            if (fp.length) ss.certLabel.text = [NSString stringWithFormat:@"证书：本机独立签名密钥（RSA 2048 / SHA-256）\n证书 SHA-256：%@", fp];
            else ss.certLabel.text = [NSString stringWithFormat:@"本机签名密钥准备失败：%@", err ?: @"未知错误"];
        });
    });
}
- (void)showKeyInfo {
    if (self.signing) return;
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *err = nil;
        NSString *fp = FWSignerCertFingerprint(&err);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(ws) ss = ws;
            if (!ss) return;
            if (!fp.length) {
                UIAlertController *a = [UIAlertController alertControllerWithTitle:@"本机签名密钥" message:err ?: @"无法准备本机签名密钥" preferredStyle:UIAlertControllerStyleAlert];
                [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
                [ss presentViewController:a animated:YES completion:nil];
                return;
            }
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"本机签名密钥" message:[NSString stringWithFormat:@"每台设备独立生成，不再使用内置固定私钥。\n\n证书 SHA-256：\n%@\n\n重置后会生成新的密钥；用旧密钥签过的 APK 将无法直接用新密钥覆盖安装。", fp] preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
            [ac addAction:[UIAlertAction actionWithTitle:@"复制指纹" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                UIPasteboard.generalPasteboard.string = fp;
                [FWHud toast:@"已复制证书指纹"];
            }]];
            [ac addAction:[UIAlertAction actionWithTitle:@"重置密钥" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
                [ss confirmResetSigningKey];
            }]];
            [ss presentViewController:ac animated:YES completion:nil];
        });
    });
}
- (void)confirmResetSigningKey {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"重置本机签名密钥？" message:@"将删除当前设备上的 RSA 2048 签名密钥并生成新密钥。之前用旧密钥签名的 APK 不能直接用新密钥覆盖安装，只能卸载重装或用旧密钥继续签。此操作不可撤销。" preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"确认重置" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        FWDeleteSigningKey();
        [ws refreshSignerInfo];
        [FWHud toast:@"已重置，下次签名会生成新密钥"];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (UIView *)switchRowTitle:(NSString *)title subtitle:(NSString *)sub sw:(UISwitch *)sw {
    UIView *row = [UIView new];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row.heightAnchor constraintEqualToConstant:66].active = YES;
    UILabel *t = [UILabel new]; t.translatesAutoresizingMaskIntoConstraints = NO;
    t.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]; t.textColor = FWColor(0x1B2230, 1); t.text = title;
    t.adjustsFontSizeToFitWidth = YES; t.minimumScaleFactor = 0.85;
    UILabel *d = [UILabel new]; d.translatesAutoresizingMaskIntoConstraints = NO;
    d.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular]; d.textColor = FWColor(0x7C8595, 1);
    d.numberOfLines = 2; d.text = sub;
    [row addSubview:t]; [row addSubview:d]; [row addSubview:sw];
    [NSLayoutConstraint activateConstraints:@[
        [t.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16],
        [t.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-10],
        [t.topAnchor constraintEqualToAnchor:row.topAnchor constant:11],
        [d.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16],
        [d.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-10],
        [d.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:3],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    ]];
    return row;
}
- (void)presetTapped:(UIButton *)sender {
    NSInteger m = sender.tag;
    self.sw1.on = (m & 1) != 0;
    self.sw2.on = (m & 2) != 0;
    self.sw3.on = (m & 4) != 0;
    self.sw4.on = (m & 8) != 0;
}
- (void)switchChanged:(UISwitch *)sender {
    if (sender == self.sw4 && self.sw4.isOn && !self.sw2.isOn && !self.sw3.isOn) {
        self.sw2.on = YES; // V4 必须搭配 V2 或 V3
    }
    if (sender != self.sw4 && self.sw4.isOn && !self.sw2.isOn && !self.sw3.isOn) {
        self.sw4.on = NO;
        [FWHud toast:@"V4 需要搭配 V2 或 V3，已自动取消 V4"];
    }
}
- (void)cancelTapped {
    if (self.signing) return;
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
    if (!self.navigationController) [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)showAlertTitle:(NSString *)title message:(NSString *)message dismissOnOK:(BOOL)dismiss {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:(dismiss ? @"完成" : @"知道了") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        if (dismiss) {
            UIViewController *nav = ws.navigationController;
            if (nav) [nav dismissViewControllerAnimated:YES completion:nil];
            else [ws dismissViewControllerAnimated:YES completion:nil];
        }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)signTapped {
    if (self.signing) return;
    BOOL v1 = self.sw1.isOn, v2 = self.sw2.isOn, v3 = self.sw3.isOn, v4 = self.sw4.isOn;
    if (!v1 && !v2 && !v3 && !v4) { [FWHud toast:@"请至少选择一种签名方案"]; return; }
    if (v4 && !v2 && !v3) { self.sw2.on = YES; v2 = YES; }
    NSString *apkPath = self.apkPath;
    NSString *dir = [apkPath stringByDeletingLastPathComponent];
    NSString *stem = [apkPath.lastPathComponent stringByDeletingPathExtension];
    if (!stem.length) stem = @"app";
    NSString *outPath = FWUniquePath([dir stringByAppendingPathComponent:[stem stringByAppendingString:@"_signed.apk"]]);
    NSString *idsigPath = v4 ? [outPath stringByAppendingString:@".idsig"] : @"";
    self.signing = YES;
    self.signBtn.enabled = NO;
    self.navigationItem.leftBarButtonItem.enabled = NO;
    [FWHud show:@"正在签名 APK…"];
    FWSignViewController *holdSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        (void)holdSelf;
        char err[512] = {0}; int v4w = 0;
        SecKeyRef key = NULL; FWGeneratedSignerCert gc; memset(&gc, 0, sizeof(gc));
        NSString *keyErr = nil;
        int r = -1;
        if (!FWPrepareSigner(&key, &gc, &keyErr)) {
            snprintf(err, sizeof(err), "%s", keyErr.UTF8String ?: "无法准备本机签名密钥");
        } else {
            FWApkSignerCert sc;
            sc.certDer = gc.certDer; sc.certLen = gc.certLen;
            sc.issuerDer = gc.issuerDer; sc.issuerLen = gc.issuerLen;
            sc.serialDer = gc.serialDer; sc.serialLen = gc.serialLen;
            sc.spkiDer = gc.spkiDer; sc.spkiLen = gc.spkiLen;
            r = fw_apk_sign(apkPath.fileSystemRepresentation, outPath.fileSystemRepresentation,
                            v4 ? idsigPath.fileSystemRepresentation : NULL,
                            v1 ? 1 : 0, v2 ? 1 : 0, v3 ? 1 : 0, v4 ? 1 : 0,
                            &sc, FWRSASignSHA256, (void *)key, &v4w, err, sizeof(err));
            CFRelease(key);
            fw_generated_cert_free(&gc);
        }
        NSString *errMsg = [NSString stringWithUTF8String:err] ?: @"未知错误";
        dispatch_async(dispatch_get_main_queue(), ^{
            [FWHud hide];
            self.signing = NO;
            self.signBtn.enabled = YES;
            self.navigationItem.leftBarButtonItem.enabled = YES;
            if (r != 0) {
                [self showAlertTitle:@"签名失败" message:errMsg dismissOnOK:NO];
                return;
            }
            NSMutableArray<NSString *> *schemes = [NSMutableArray array];
            if (v1) [schemes addObject:@"V1"];
            if (v2) [schemes addObject:@"V2"];
            if (v3) [schemes addObject:@"V3"];
            if (v4) [schemes addObject:@"V4"];
            NSMutableString *msg = [NSMutableString stringWithFormat:@"已生成：%@\n签名方案：%@", outPath.lastPathComponent, [schemes componentsJoinedByString:@" + "]];
            if (v4w) [msg appendFormat:@"\n已同时生成：%@", [outPath stringByAppendingString:@".idsig"].lastPathComponent];
            if (self.onSigned) self.onSigned();
            [self showSignedAlertWithMessage:msg outPath:outPath idsig:(v4w ? [outPath stringByAppendingString:@".idsig"] : @"")];
        });
    });
}
- (void)showSignedAlertWithMessage:(NSString *)msg outPath:(NSString *)outPath idsig:(NSString *)idsig {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"签名完成" message:msg preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"分享" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [ws shareSignedAtPath:outPath idsig:idsig];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"完成" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        UIViewController *nav = ws.navigationController;
        if (nav) [nav dismissViewControllerAnimated:YES completion:nil];
        else [ws dismissViewControllerAnimated:YES completion:nil];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)shareSignedAtPath:(NSString *)outPath idsig:(NSString *)idsig {
    NSMutableArray *items = [NSMutableArray array];
    if (outPath.length && [[NSFileManager defaultManager] fileExistsAtPath:outPath]) [items addObject:[NSURL fileURLWithPath:outPath]];
    if (idsig.length && [[NSFileManager defaultManager] fileExistsAtPath:idsig]) [items addObject:[NSURL fileURLWithPath:idsig]];
    if (!items.count) { [FWHud toast:@"找不到已签名的文件"]; return; }
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    if (avc.popoverPresentationController) {
        avc.popoverPresentationController.sourceView = self.view;
        avc.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
        avc.popoverPresentationController.permittedArrowDirections = 0;
    }
    __weak typeof(self) ws = self;
    avc.completionWithItemsHandler = ^(UIActivityType activityType, BOOL completed, NSArray *returnedItems, NSError *activityError) {
        if (!completed) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *nav = ws.navigationController;
            if (nav) [nav dismissViewControllerAnimated:YES completion:nil];
            else [ws dismissViewControllerAnimated:YES completion:nil];
        });
    };
    [self presentViewController:avc animated:YES completion:nil];
}
@end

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
    UIBarButtonItem *funcItem = [[UIBarButtonItem alloc] initWithTitle:@"功能" style:UIBarButtonItemStyleDone target:self action:@selector(funcTapped:)];
    self.navigationItem.rightBarButtonItems = @[funcItem, plusItem];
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
        /* “导入文件夹”因在部分系统上点按即闪退，暂时移除，稍后版本修复后恢复 */
        @{@"title": @"导入文件", @"handler": ^{ [ws importFiles]; }},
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
- (void)funcTapped:(UIBarButtonItem *)sender {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"功能" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) ws = self;
    [a addAction:[UIAlertAction actionWithTitle:@"通用编辑" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        FWAppEditVC *e = [[FWAppEditVC alloc] initWithStyle:UITableViewStyleInsetGrouped]; e.path = ws.apkPath;
        e.onDone = ^{ [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil]; };
        [ws presentViewController:[[UINavigationController alloc] initWithRootViewController:e] animated:YES completion:nil];
    }]];
    if (!self.isIPA) [a addAction:[UIAlertAction actionWithTitle:@"签名 APK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [ws signTapped]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:a animated:YES completion:nil];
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
    UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
    dp.delegate = self; dp.allowsMultipleSelection = YES;
    FWPresentDocumentPicker(self, dp);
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
        FWDiscardImportCopy(u);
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
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"删除确认" message:[NSString stringWithFormat:@"确定从 %@ 删除文件「%@」吗？", self.apkPath.lastPathComponent, name] preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [FWHud show:@"正在删除…"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *err = nil;
            BOOL ok = [ws applyVirtualAdditions:@[] skipExact:entry skipPrefix:nil error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{ [ws finishVirtualOp:ok error:err toast:[@"已删除文件" stringByAppendingString:FWSignNote(ws.apkPath)]]; });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)deleteFolderEntry:(NSString *)folder {
    NSString *name = folder.lastPathComponent;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"删除文件夹" message:[NSString stringWithFormat:@"确定从 %@ 删除文件夹「%@」及其中所有文件吗？此操作无法撤销，", self.apkPath.lastPathComponent, name] preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"删除文件夹" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [FWHud show:@"正在删除文件夹…"];
        NSString *prefix = [folder stringByAppendingString:@"/"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *err = nil;
            BOOL ok = [ws applyVirtualAdditions:@[] skipExact:nil skipPrefix:prefix error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{ [ws finishVirtualOp:ok error:err toast:[@"已删除文件夹" stringByAppendingString:FWSignNote(ws.apkPath)]]; });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)renameFolderEntry:(NSString *)folder {
    NSString *oldName = folder.lastPathComponent;
    NSString *parent = folder.length > oldName.length ? [folder substringToIndex:folder.length - oldName.length] : @"";
    if ([parent hasSuffix:@"/"]) parent = [parent substringToIndex:parent.length - 1];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"重命名文件夹" message:[NSString stringWithFormat:@"原路径：%@\n会同时改名该文件夹及里面所有文件；", folder] preferredStyle:UIAlertControllerStyleAlert];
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
            dispatch_async(dispatch_get_main_queue(), ^{ [ws finishVirtualOp:ok error:errMsg toast:[@"文件夹已重命名" stringByAppendingString:FWSignNote(ws.apkPath)]]; });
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
                    NSString *elow = entryFull.lowercaseString;
                    BOOL entryZipExt = [elow hasSuffix:@".zip"] || [elow hasSuffix:@".apk"] || [elow hasSuffix:@".jar"] || [elow hasSuffix:@".apks"] || [elow hasSuffix:@".xapk"];
                    BOOL entryZipMagic = FWIsZipMagic(tmpArchive);
                    if (entryZipExt || entryZipMagic) {
                        r = fw_zip_extract_all(tmpArchive.fileSystemRepresentation, tmpOut.fileSystemRepresentation, pw.UTF8String, &count, err, sizeof(err));
                        if (r != 0 && !entryZipMagic) { err[0] = 0; count = 0; r = fw_archive_extract(tmpArchive.fileSystemRepresentation, tmpOut.fileSystemRepresentation, pw.UTF8String, &count, err, sizeof(err)); }
                    } else {
                        r = fw_archive_extract(tmpArchive.fileSystemRepresentation, tmpOut.fileSystemRepresentation, pw.UTF8String, &count, err, sizeof(err));
                    }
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
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"重命名 APK 内文件" message:[NSString stringWithFormat:@"原路径：%@\n只修改文件名，保留所在目录；\n改名 AndroidManifest.xml / resources.arsc / classes.dex 可能导致 APK 无法安装或打开。", entry] preferredStyle:UIAlertControllerStyleAlert];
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
                [FWHud toast:[@"已重命名" stringByAppendingString:FWSignNote(ws.apkPath)]];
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
                [FWHud toast:[@"已写回" stringByAppendingString:FWSignNote(self.apkPath)]];
                [self loadEntries];
            } else {
                [self alertTitle:@"写回失败" message:errMsg];
            }
        });
    });
}
@end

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
        UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
        dp.delegate = self; dp.allowsMultipleSelection = NO;
        FWPresentDocumentPicker(self, dp);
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
    FWDiscardImportCopy(u);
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

#pragma mark - Settings

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
- (void)applyThemeToWindow;
@end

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
        if (indexPath.row == 0) { c.textLabel.text = @"文件工坊"; NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"2.0.51"; c.detailTextLabel.text = [NSString stringWithFormat:@"版本 %@", ver]; }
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

#pragma mark - App Delegate

@implementation AppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    FWRootViewController *root = [FWRootViewController new];
    self.window.rootViewController = root;
    self.window.backgroundColor = FWThemeBackground();
    [self.window makeKeyAndVisible];
    return YES;
}
- (void)applyThemeToWindow {
    if (!self.window) return;
    FWRootViewController *root = [FWRootViewController new];
    [UIView transitionWithView:self.window duration:0.22 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
        self.window.rootViewController = root;
        self.window.backgroundColor = FWThemeBackground();
    } completion:nil];
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
