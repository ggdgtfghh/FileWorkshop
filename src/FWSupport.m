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

UIColor *FWColor(uint32_t hex, CGFloat a) {
    return [UIColor colorWithRed:((hex >> 16) & 255) / 255.0
                           green:((hex >> 8) & 255) / 255.0
                            blue:(hex & 255) / 255.0 alpha:a];
}
#pragma mark - UI Themes

static NSString * const FWUIThemeDefaultsKey = @"FWUITheme";
FWUITheme FWCurrentTheme(void) {
    NSInteger v = [[NSUserDefaults standardUserDefaults] integerForKey:FWUIThemeDefaultsKey];
    if (v < 0 || v > 2) v = FWUIThemeDefault;
    return (FWUITheme)v;
}
void FWSetCurrentTheme(FWUITheme t) {
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)t forKey:FWUIThemeDefaultsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
NSString *FWThemeDisplayName(FWUITheme t) {
    switch (t) { case FWUIThemeJSON: return @"JSON UI"; case FWUIThemeOUI: return @"OUI"; default: return @"默认 UI"; }
}
static BOOL FWThemeIsDark(void) { return FWCurrentTheme() == FWUIThemeJSON; }
UIColor *FWThemeBackground(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x0D1117, 1); case FWUIThemeOUI: return FWColor(0xF2F4F7, 1); default: return FWColor(0xF2F4F8, 1); }
}
UIColor *FWThemeCellBackground(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x161B22, 1); case FWUIThemeOUI: return UIColor.whiteColor; default: return UIColor.whiteColor; }
}
UIColor *FWThemeTextColor(void) {
    return FWThemeIsDark() ? FWColor(0xE6EDF3, 1) : FWColor(0x171C25, 1);
}
UIColor *FWThemeSubTextColor(void) {
    return FWThemeIsDark() ? FWColor(0x8B949E, 1) : FWColor(0x7C8595, 1);
}
UIColor *FWThemeAccentColor(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x3FB950, 1); case FWUIThemeOUI: return FWColor(0x2563EB, 1); default: return FWColor(0x258FE0, 1); }
}
UIColor *FWThemeHeaderTextColor(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0xE6EDF3, 1); case FWUIThemeOUI: return FWColor(0x101828, 1); default: return UIColor.whiteColor; }
}
UIColor *FWThemeHeaderBgA(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x0D1117, 1); case FWUIThemeOUI: return FWColor(0xFFFFFF, 1); default: return FWColor(0x248FE0, 1); }
}
UIColor *FWThemeHeaderBgB(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x161B22, 1); case FWUIThemeOUI: return FWColor(0xF5F8FE, 1); default: return FWColor(0x59B9F4, 1); }
}
UIColor *FWThemeCardColor(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x161B22, 1); case FWUIThemeOUI: return UIColor.whiteColor; default: return UIColor.whiteColor; }
}
UIColor *FWThemeSeparatorColor(void) {
    switch (FWCurrentTheme()) { case FWUIThemeJSON: return FWColor(0x21262D, 1); case FWUIThemeOUI: return FWColor(0xEAECF0, 1); default: return FWColor(0xE8ECF2, 1); }
}
UIFont *FWThemeTitleFont(void) {
    switch (FWCurrentTheme()) {
        case FWUIThemeJSON: return [UIFont monospacedSystemFontOfSize:23 weight:UIFontWeightBold];
        case FWUIThemeOUI: return [UIFont systemFontOfSize:26 weight:UIFontWeightHeavy];
        default: return [UIFont systemFontOfSize:25 weight:UIFontWeightBold];
    }
}
UIFont *FWThemeNameFont(void) {
    if (FWCurrentTheme() == FWUIThemeJSON) return [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightSemibold];
    return [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
}
void FWApplyNavAppearance(UINavigationController *nav) {
    if (!nav) return;
    nav.navigationBar.tintColor = FWThemeAccentColor();
    nav.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: FWThemeHeaderTextColor()};
    nav.navigationBar.standardAppearance.backgroundColor = FWThemeCardColor();
    nav.navigationBar.standardAppearance.titleTextAttributes = @{NSForegroundColorAttributeName: FWThemeHeaderTextColor()};
    nav.navigationBar.scrollEdgeAppearance = nav.navigationBar.standardAppearance;
}

void FWShowAlertOn(UIViewController *vc, NSString *title, NSString *message, int attempt) {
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
NSString *FWHumanSize(uint64_t n) {
    if (n < 1024) return [NSString stringWithFormat:@"%llu B", n];
    if (n < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", n / 1024.0];
    if (n < 1024ULL * 1024 * 1024) return [NSString stringWithFormat:@"%.1f MB", n / 1048576.0];
    return [NSString stringWithFormat:@"%.2f GB", n / 1073741824.0];
}
NSString *FWDateString(NSDate *d) {
    if (!d) return @"";
    static NSDateFormatter *f = nil;
    if (!f) { f = [NSDateFormatter new]; f.dateFormat = @"yyyy-MM-dd HH:mm"; }
    return [f stringFromDate:d];
}
NSString *FWUniquePath(NSString *path) {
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
NSString *FWZipBaseName(NSString *name, BOOL isDir) {
    if (isDir) return name;
    NSString *ext = [name pathExtension];
    if (ext.length && ext.length < 10) return [name stringByDeletingPathExtension];
    return name;
}


BOOL FWFHeadIs(NSString *path, const uint8_t *sig, size_t n) {
    FILE *f = fopen(path.fileSystemRepresentation, "rb"); if (!f) return NO;
    uint8_t b[16] = {0}; size_t r = fread(b, 1, n, f); fclose(f);
    return r >= n && memcmp(b, sig, n) == 0;
}
BOOL FWIsZipMagic(NSString *path) {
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
NSArray<NSString *> *FWZipEntryNames(NSString *path) {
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
BOOL FWExtractEntryToFile(NSString *zipPath, NSString *entry, NSString *outPath, NSString **errOut) {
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
int FWRenameSkipEntry(const char *name, void *ctx) {
    return (name && ctx && strcmp(name, (const char *)ctx) == 0) ? 1 : 0;
}
BOOL FWAtomicReplacePath(NSString *dst, NSString *tmp, NSString **errOut) {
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
NSData *FWZipEntryData(NSString *zipPath, NSString *entry) {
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
UIImage *FWExtractAPKIcon(NSString *apkPath) {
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
UIImage *FWExtractIPAIcon(NSString *ipaPath) {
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
UIImage *FWMakeThumbnail(UIImage *img, CGFloat size, BOOL aspectFit) {
    if (!img) return nil;
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
    return [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx){
        CGSize is = img.size; if (is.width <= 0 || is.height <= 0) return;
        CGFloat sc = aspectFit ? MIN(size / is.width, size / is.height) : MAX(size / is.width, size / is.height);
        CGFloat w = is.width * sc, h = is.height * sc;
        [img drawInRect:CGRectMake((size - w) / 2, (size - h) / 2, w, h)];
    }];
}
UIImage *FWImageFileThumbnail(NSString *path, CGFloat size) {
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
dispatch_queue_t FWAppIconQueue(void) {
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
UIImage *FWLoadCachedAppIcon(NSString *path) {
    NSString *cp = FWAppIconCachePath(path);
    if (!cp.length) return nil;
    NSData *d = [NSData dataWithContentsOfFile:cp];
    return d.length ? [UIImage imageWithData:d] : nil;
}
void FWSaveCachedAppIcon(NSString *path, UIImage *img) {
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
NSString *FWExtLower(NSString *path) { return [[path pathExtension] lowercaseString]; }
FWFileKind FWDetectKind(NSString *path, BOOL isDir) {
    if (isDir) return FWFileKindFolder;
    NSString *ext = FWExtLower(path);
    if (FWZipIsAPK(path) || [ext isEqualToString:@"apk"]) return FWFileKindAPK;
    if (FWZipIsIPA(path) || [ext isEqualToString:@"ipa"]) return FWFileKindIPA;
    if (FWIsArchiveMagic(path) || [@[@"zip",@"7z",@"rar",@"tar",@"gz",@"tgz",@"bz2",@"xz"] containsObject:ext]) return FWFileKindArchive;
    if ([ext isEqualToString:@"arsc"] || FWFHeadIs(path, (const uint8_t[]){0x02,0x00,0x0c,0x00}, 4)) return FWFileKindARSC;
    if ([ext isEqualToString:@"dex"] || FWFHeadIs(path, (const uint8_t*)"dex\n", 4)) return FWFileKindDEX;
    if (FWFHeadIs(path, (const uint8_t[]){0x03,0x00,0x08,0x00}, 4)) return FWFileKindXML;
    if ([@[@"png",@"jpg",@"jpeg",@"gif",@"webp",@"heic",@"heif",@"bmp",@"tiff",@"tif"] containsObject:ext]) return FWFileKindImage;
    if ([@[@"mp3",@"m4a",@"m4b",@"m4p",@"aac",@"wav",@"wave",@"aif",@"aiff",@"aifc",@"caf",@"flac",@"alac",@"mp2",@"ac3",@"amr",@"ogg",@"oga",@"opus",@"wma",@"ape"] containsObject:ext]) return FWFileKindAudio;
    if ([@[@"mp4",@"m4v",@"mov",@"qt",@"3gp",@"3g2",@"m2ts",@"mts",@"mpg",@"mpeg",@"avi",@"mkv",@"webm",@"flv",@"wmv",@"vob",@"rmvb",@"rm",@"ogv"] containsObject:ext]) return FWFileKindVideo;
    if ([@[@"txt",@"json",@"xml",@"plist",@"md",@"log",@"java",@"kt",@"smali",@"c",@"h",@"m",@"mm",@"py",@"js",@"html",@"css",@"conf",@"ini",@"csv",@"yaml",@"yml",@"gradle",@"properties",@"sh"] containsObject:ext]) return FWFileKindText;
    if ([ext isEqualToString:@"so"]) return FWFileKindOther;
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
NSString *FWKindLabel(FWFileKind k) {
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
UIImage *FWFileIconImage(FWFileKind kind, NSString *name, CGFloat size) {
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
char *FWAXmlHintCallback(void *ctx, const FWAxmlElement *el, const FWAxmlAttr *a) {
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
