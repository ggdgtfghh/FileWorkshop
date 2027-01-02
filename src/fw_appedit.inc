#import <Photos/Photos.h>
/* 通用编辑：APK / IPA 的名称、包名、版本、图标。改动直接写回原包 */
/* API 等级 → 安卓版本号（例如 21 → Android 5.0） */
static NSString *FWAndroidVersionForAPI(NSInteger api) {
    static NSDictionary<NSNumber *, NSString *> *map; static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{ @1:@"Android 1.0", @2:@"Android 1.1", @3:@"Android 1.5", @4:@"Android 1.6",
                 @5:@"Android 2.0", @6:@"Android 2.0.1", @7:@"Android 2.1", @8:@"Android 2.2", @9:@"Android 2.3", @10:@"Android 2.3.3",
                 @11:@"Android 3.0", @12:@"Android 3.1", @13:@"Android 3.2", @14:@"Android 4.0", @15:@"Android 4.0.3",
                 @16:@"Android 4.1", @17:@"Android 4.2", @18:@"Android 4.3", @19:@"Android 4.4", @20:@"Android 4.4W",
                 @21:@"Android 5.0", @22:@"Android 5.1", @23:@"Android 6.0", @24:@"Android 7.0", @25:@"Android 7.1",
                 @26:@"Android 8.0", @27:@"Android 8.1", @28:@"Android 9", @29:@"Android 10", @30:@"Android 11",
                 @31:@"Android 12", @32:@"Android 12L", @33:@"Android 13", @34:@"Android 14", @35:@"Android 15",
                 @36:@"Android 16", @37:@"Android 17" };
    });
    return map[@(api)];
}
/* 从输入框文字里取出 API 数字（允许带 “（Android 5.0）” 这类注释） */
static NSString *FWExtractAPINumber(NSString *s) {
    if (![s isKindOfClass:NSString.class]) return @"";
    NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSUInteger i = 0, n = s.length;
    while (i < n && [ws characterIsMember:[s characterAtIndex:i]]) i++;
    NSUInteger start = i;
    while (i < n && [s characterAtIndex:i] >= '0' && [s characterAtIndex:i] <= '9') i++;
    return i > start ? [s substringWithRange:NSMakeRange(start, i - start)] : @"";
}

/* 从 resources.arsc 里按资源 ID 取字符串值（如 application 的 android:label 引用 @0x7F0E0001）；
   遇到引用型条目会继续追一层，最多 4 层 */
static NSString *FWArscStringForResId(FWArscDoc *doc, uint32_t resId, int depth) {
    if (!doc || !resId || depth > 4) return nil;
    for (int i = 0; i < doc->entryCount; i++) {
        FWArscEntry *e = &doc->entries[i];
        if (e->resId != resId) continue;
        if (e->valueType == 0x03 && e->valueStringIndex >= 0 && (uint32_t)e->valueStringIndex < doc->stringCount) {
            const char *cs = doc->strings[e->valueStringIndex];
            if (cs && cs[0]) { NSString *s = [NSString stringWithUTF8String:cs]; if (s.length) return s; }
        }
        if (e->valueType == 0x01 && e->valueData) {
            NSString *s = FWArscStringForResId(doc, e->valueData, depth + 1);
            if (s.length) return s;
        }
    }
    return nil;
}

@interface FWAppEditVC : UITableViewController <PHPickerViewControllerDelegate, UITextFieldDelegate>
@property (copy) NSString *path;
@property (copy) void (^onDone)(void);
@end
@implementation FWAppEditVC {
    BOOL ipa, labelFromRes; NSMutableArray<UITextField *> *fields; NSArray<NSString *> *titles; NSMutableArray<NSString *> *original;
    UIImage *newIcon; FWAxmlDoc *doc; NSMutableDictionary *plist; NSString *plistName; NSPropertyListFormat fmt;
}
- (void)dealloc { if (doc) fw_axml_free(doc); }
/* 在清单里找属性：标签名 + 属性名（忽略 android: 前缀） */
- (BOOL)find:(const char *)tag attr:(const char *)name el:(int *)el at:(int *)at {
    for (int i = 0; doc && i < doc->elementCount; i++) {
        if (strcmp(doc->elements[i].tag, tag)) continue;
        for (int k = 0; k < doc->elements[i].attrCount; k++) {
            const char *n = doc->elements[i].attrs[k].name, *c = strrchr(n, ':');
            if (!strcmp(c ? c + 1 : n, name)) { *el = i; *at = k; return YES; }
        }
    }
    return NO;
}
- (NSString *)value:(const char *)tag attr:(const char *)name {
    int e, a; if (![self find:tag attr:name el:&e at:&a]) return nil;
    char *v = fw_axml_value(doc, e, a); NSString *s = v ? @(v) : nil; free(v); return s;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"通用编辑"; ipa = [self.path.pathExtension.lowercaseString isEqualToString:@"ipa"];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    NSArray *values;
    if (ipa) {
        for (NSString *n in FWZipEntryNames(self.path)) {
            NSArray *c = n.pathComponents;
            if (c.count == 3 && [c[0] isEqualToString:@"Payload"] && [c[2] isEqualToString:@"Info.plist"]) { plistName = n; break; }
        }
        NSData *d = plistName ? FWZipEntryData(self.path, plistName) : nil;
        plist = d ? [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListMutableContainers format:&fmt error:nil] : nil;
        if (![plist isKindOfClass:NSDictionary.class]) plist = nil;
        titles = @[@"应用显示名称", @"应用包名", @"最低 iOS 版本"];
        values = @[plist[@"CFBundleDisplayName"] ?: plist[@"CFBundleName"] ?: @"", plist[@"CFBundleIdentifier"] ?: @"", plist[@"MinimumOSVersion"] ?: @""];
    } else {
        NSData *m = FWZipEntryData(self.path, @"AndroidManifest.xml"); char err[256] = {0};
        if (!m.length || fw_axml_parse(m.bytes, m.length, &doc, err, sizeof(err)) != 0) doc = NULL;
        titles = @[@"应用显示名称", @"应用包名", @"最低 API 版本", @"目标 API 版本"];
        /* application 的 label 常常是资源引用 @0x7F…，直接显示出来只是一个十六进制 ID，
           这里解析 resources.arsc 得到真正的应用名（中文/英文名称） */
        NSString *label = [self value:"application" attr:"label"] ?: @"";
        if ([label hasPrefix:@"@0x"]) {
            uint32_t rid = (uint32_t)strtoul(label.UTF8String + 3, NULL, 16);
            NSData *ad = FWZipEntryData(self.path, @"resources.arsc");
            FWArscDoc *arsc = NULL; char aerr[256] = {0};
            if (rid && ad.length && fw_arsc_parse(ad.bytes, ad.length, &arsc, aerr, sizeof(aerr)) == 0) {
                NSString *resolved = FWArscStringForResId(arsc, rid, 0);
                if (resolved.length) { label = resolved; labelFromRes = YES; }
                fw_arsc_free(arsc);
            }
        }
        values = @[label, [self value:"manifest" attr:"package"] ?: @"",
                   [self value:"uses-sdk" attr:"minSdkVersion"] ?: @"", [self value:"uses-sdk" attr:"targetSdkVersion"] ?: @""];
    }
    fields = [NSMutableArray array]; original = [values mutableCopy];
    for (NSUInteger i = 0; i < values.count; i++) {
        NSString *shown = [values[i] description];
        /* 最低 / 目标 API 版本带上安卓版本注释，例如 “21（Android 5.0）”；编辑时自动只留数字 */
        if (!ipa && i >= 2) shown = [self apiDisplayText:shown];
        UITextField *f = [[UITextField alloc] initWithFrame:CGRectMake(0, 0, 200, 36)];
        f.text = shown; f.textAlignment = NSTextAlignmentRight; f.autocorrectionType = UITextAutocorrectionTypeNo;
        f.autocapitalizationType = UITextAutocapitalizationTypeNone;
        if (!ipa && i >= 2) f.delegate = self;
        [fields addObject:f];
    }
}
/* 把 "21" 显示成 "21（Android 5.0）" */
- (NSString *)apiDisplayText:(NSString *)raw {
    NSString *num = FWExtractAPINumber(raw);
    if (!num.length) return raw ?: @"";
    NSString *ver = FWAndroidVersionForAPI(num.integerValue);
    return ver.length ? [NSString stringWithFormat:@"%@（%@）", num, ver] : num;
}
/* 输入框当前值：API 版本只取数字，其余原样 */
- (NSArray<NSString *> *)enteredValues {
    NSMutableArray<NSString *> *v = [NSMutableArray array];
    for (NSUInteger i = 0; i < fields.count; i++) {
        NSString *t = fields[i].text ?: @"";
        if (!ipa && i >= 2) t = FWExtractAPINumber(t);
        [v addObject:t];
    }
    return v;
}
- (BOOL)isAPIField:(UITextField *)tf {
    return !ipa && fields.count > 3 && (tf == fields[2] || tf == fields[3]);
}
- (void)textFieldDidBeginEditing:(UITextField *)tf {
    if ([self isAPIField:tf]) tf.text = FWExtractAPINumber(tf.text);
}
- (void)textFieldDidEndEditing:(UITextField *)tf {
    if ([self isAPIField:tf]) tf.text = [self apiDisplayText:tf.text];
}
- (void)viewDidAppear:(BOOL)a { [super viewDidAppear:a]; if (ipa ? !plist : !doc) [FWHud toast:@"读不到应用信息（文件可能损坏或加密）"]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return 2; }
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {
    if (s == 0) {
        if (labelFromRes) return @"应用显示名称当前来自资源引用（@0x…），这里显示的是解析后的实际名称；直接修改会写成固定文字，不再跟随资源。";
        return [original.firstObject hasPrefix:@"@"] ? @"名称当前引用资源（@0x…），直接输入文字即可替换。" : nil;
    }
    return ipa ? @"保存后直接写回原 IPA，原签名会失效，需重新签名才能安装。改包名会被系统当成新应用。" : @"保存后直接写回原 APK，原签名会失效，需重新签名才能安装。改包名可能导致部分应用闪退。";
}
- (NSArray *)actions { return @[@"保存 App 图标", @"更换图标"]; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return s == 0 ? fields.count : self.actions.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (p.section == 0) { c.textLabel.text = titles[p.row]; c.accessoryView = fields[p.row]; c.selectionStyle = UITableViewCellSelectionStyleNone; }
    else {
        c.textLabel.text = (p.row == 1 && newIcon) ? @"正在更换图标…" : self.actions[p.row];
        c.textLabel.textColor = self.view.tintColor;
    }
    return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p {
    [t deselectRowAtIndexPath:p animated:YES];
    if (p.section == 0) return;
    if (p.row == 0) {
        [self saveIconToAlbum];
    } else if (p.row == 1) {
        PHPickerConfiguration *cfg = [PHPickerConfiguration new]; cfg.filter = PHPickerFilter.imagesFilter;
        PHPickerViewController *pk = [[PHPickerViewController alloc] initWithConfiguration:cfg]; pk.delegate = self;
        [self presentViewController:pk animated:YES completion:nil];
    }
}
/* 保存 App 图标到系统相册：显式申请“仅添加照片”权限（会弹系统授权），授权后写入相册 */
- (void)saveIconToAlbum {
    UIImage *img = ipa ? FWExtractIPAIcon(self.path) : FWExtractAPKIcon(self.path);
    if (!img) { [FWHud toast:@"没找到可导出的位图图标"]; return; }
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) {
                [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
                    [PHAssetChangeRequest creationRequestForAssetFromImage:img];
                } completionHandler:^(BOOL success, NSError *error) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [FWHud toast:success ? @"图标已保存到系统相册" : @"保存到相册失败，请重试"];
                    });
                }];
            } else if (status == PHAuthorizationStatusDenied || status == PHAuthorizationStatusRestricted) {
                [self showPhotoPermissionAlert];
            } else {
                [FWHud toast:@"未获得相册权限"];
            }
        });
    }];
}
- (void)showPhotoPermissionAlert {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"需要相册权限"
        message:@"请允许文件工坊“添加照片”，才能把图标保存到系统相册。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"去设置" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSURL *u = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
        if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
/* 选好图片后直接替换图标并写回原包，不需要再点右上角“保存” */
- (void)picker:(PHPickerViewController *)pk didFinishPicking:(NSArray<PHPickerResult *> *)r {
    if (!r.count) { [pk dismissViewControllerAnimated:YES completion:nil]; return; }
    [r.firstObject.itemProvider loadObjectOfClass:UIImage.class completionHandler:^(id img, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [pk dismissViewControllerAnimated:YES completion:^{
                if (!img) { [FWHud toast:@"读取图片失败"]; return; }
                self->newIcon = img;
                [self applyNewIcon];
            }];
        });
    }];
}
- (NSData *)iconSide:(CGFloat)side {
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat defaultFormat]; f.scale = 1; f.opaque = ipa;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:f] PNGDataWithActions:^(UIGraphicsImageRendererContext *c) {
        CGSize s = self->newIcon.size; CGFloat k = MAX(side / s.width, side / s.height);
        [self->newIcon drawInRect:CGRectMake((side - s.width * k) / 2, (side - s.height * k) / 2, s.width * k, s.height * k)];
    }];
}
/* APK：清单改动 + 图标位图，写进 changes；返回错误文字 */
- (NSString *)buildAPK:(NSMutableDictionary *)changes {
    NSArray *v = [self enteredValues];
    NSMutableArray<NSString *> *vals = [NSMutableArray array]; NSMutableArray<NSArray *> *pos = [NSMutableArray array];
    void (^put)(int, int, NSString *) = ^(int e, int a, NSString *s) { [pos addObject:@[@(e), @(a)]]; [vals addObject:s]; };
    const char *where[4][2] = {{"application","label"},{"manifest","package"},{"uses-sdk","minSdkVersion"},{"uses-sdk","targetSdkVersion"}};
    for (int i = 0; i < 4; i++) {
        if ([v[i] isEqualToString:original[i]]) continue;
        int e, a;
        if (![self find:where[i][0] attr:where[i][1] el:&e at:&a]) return [NSString stringWithFormat:@"清单里没有“%@”这个属性，暂时无法新增", titles[i]];
        if (i >= 2 && [v[i] integerValue] <= 0) return @"API 版本请填正整数";
        put(e, a, v[i]);
    }
    NSString *oldPkg = original[1], *pkg = v[1];
    if (![pkg isEqualToString:oldPkg]) {
        if ([pkg rangeOfString:@"^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+$" options:NSRegularExpressionSearch].location == NSNotFound) return @"包名格式不对，例如 com.example.app";
        /* 组件的相对类名要补全成旧包名，否则改包名后找不到类；授权名和自定义权限跟着改 */
        for (int e = 0; e < doc->elementCount; e++) {
            const char *tag = doc->elements[e].tag;
            BOOL comp = !strcmp(tag,"application") || !strcmp(tag,"activity") || !strcmp(tag,"activity-alias") || !strcmp(tag,"service") || !strcmp(tag,"receiver") || !strcmp(tag,"provider");
            for (int a = 0; a < doc->elements[e].attrCount; a++) {
                const char *n = doc->elements[e].attrs[a].name, *c = strrchr(n, ':'); NSString *key = @(c ? c + 1 : n);
                char *raw = fw_axml_value(doc, e, a); NSString *s = raw ? @(raw) : @""; free(raw);
                if (comp && ([key isEqualToString:@"name"] || [key isEqualToString:@"targetActivity"] || [key isEqualToString:@"backupAgent"])) {
                    if ([s hasPrefix:@"."]) put(e, a, [oldPkg stringByAppendingString:s]);
                    else if (s.length && ![s hasPrefix:@"@"] && ![s containsString:@"."]) put(e, a, [NSString stringWithFormat:@"%@.%@", oldPkg, s]);
                } else if (([key isEqualToString:@"authorities"] || (([key isEqualToString:@"name"] || [key containsString:@"ermission"]) && ([s containsString:@".permission."] || [s containsString:@"_PERMISSION"]))) && [s hasPrefix:oldPkg]) {
                    put(e, a, [s stringByReplacingOccurrencesOfString:oldPkg withString:pkg]);
                }
            }
        }
    }
    if (vals.count) {
        int n = (int)vals.count; FWAxmlEdit *ed = calloc(n, sizeof(FWAxmlEdit));
        for (int i = 0; i < n; i++) ed[i] = (FWAxmlEdit){[pos[i][0] intValue], [pos[i][1] intValue], vals[i].UTF8String};
        uint8_t *out = NULL; size_t len = 0; char err[256] = {0};
        int r = fw_axml_apply_edits(doc, ed, n, &out, &len, err, sizeof(err)); free(ed);
        if (r != 0) return @(err);
        changes[@"AndroidManifest.xml"] = [NSData dataWithBytesNoCopy:out length:len freeWhenDone:YES];
    }
    return nil;
}
/* 计算 APK 图标要替换的位图条目（目标 res 路径 → 新 PNG），写进 changes */
- (NSString *)apkIconChanges:(NSMutableDictionary *)changes {
    NSArray *names = FWZipEntryNames(self.path); NSSet *set = [NSSet setWithArray:names];
    NSData *ad = FWZipEntryData(self.path, @"resources.arsc"), *m = FWZipEntryData(self.path, @"AndroidManifest.xml");
    FWArscDoc *arsc = NULL; char err[256]; if (ad.length && fw_arsc_parse(ad.bytes, ad.length, &arsc, err, sizeof(err)) != 0) arsc = NULL;
    NSMutableSet<NSString *> *targets = [NSMutableSet set];
    uint32_t rid = fw_axml_manifest_icon(m.bytes, m.length);
    for (NSString *p in (rid ? FWArscPathsForResId(arsc, rid) : @[])) {
        if (![set containsObject:p]) continue;
        if (FWIsRasterIconPath(p)) { [targets addObject:p]; continue; }
        NSData *x = FWZipEntryData(self.path, p); uint32_t refs[64]; int rn = x.length ? fw_axml_collect_ref_values(x.bytes, x.length, refs, 64) : 0;
        for (int i = 0; i < rn; i++) for (NSString *q in FWArscPathsForResId(arsc, refs[i])) if ([set containsObject:q] && FWIsRasterIconPath(q)) [targets addObject:q];
    }
    if (arsc) fw_arsc_free(arsc);
    if (!targets.count) { NSString *fb = FWBestFallbackAPKIcon(names); if (fb) [targets addObject:fb]; }
    if (!targets.count) return @"这个 APK 没有可替换的位图图标（可能是纯矢量图标）";
    for (NSString *p in targets) {
        UIImage *old = FWZipEntryImage(self.path, p); CGFloat side = old ? MAX(old.size.width * old.scale, old.size.height * old.scale) : 192;
        changes[p] = [self iconSide:side];
    }
    return nil;
}
/* 计算 IPA 图标改动：写入散装 PNG 图标并更新 d（Info.plist 字典）里的图标配置 */
- (NSString *)ipaIconChanges:(NSMutableDictionary *)changes plist:(NSMutableDictionary *)d {
    NSString *app = [plistName stringByDeletingLastPathComponent];
    /* 用散装 PNG 图标；去掉 CFBundleIconName，否则系统优先用 Assets.car 里的旧图 */
    NSArray *spec = @[@[@"FWIcon60x60@2x.png", @120], @[@"FWIcon60x60@3x.png", @180], @[@"FWIcon76x76@2x~ipad.png", @152]];
    for (NSArray *s in spec) changes[[app stringByAppendingPathComponent:s[0]]] = [self iconSide:[s[1] doubleValue]];
    d[@"CFBundleIcons"] = @{@"CFBundlePrimaryIcon": @{@"CFBundleIconFiles": @[@"FWIcon60x60"]}};
    d[@"CFBundleIcons~ipad"] = @{@"CFBundlePrimaryIcon": @{@"CFBundleIconFiles": @[@"FWIcon60x60", @"FWIcon76x76"]}};
    [d removeObjectForKey:@"CFBundleIconName"]; [d removeObjectForKey:@"CFBundleIconFiles"];
    changes[plistName] = [NSPropertyListSerialization dataWithPropertyList:d format:fmt options:0 error:nil];
    return nil;
}
- (NSString *)buildIPA:(NSMutableDictionary *)changes {
    NSArray *v = [self enteredValues]; NSString *name = v[0], *bid = v[1], *minOS = v[2], *oldID = original[1];
    if (!name.length || !bid.length) return @"名称和包名不能为空";
    if ([bid rangeOfString:@"^[A-Za-z0-9.\\-]+$" options:NSRegularExpressionSearch].location == NSNotFound) return @"包名只能用英文、数字、点和横线";
    if ([minOS rangeOfString:@"^[0-9]+(\\.[0-9]+)*$" options:NSRegularExpressionSearch].location == NSNotFound) return @"iOS 版本例如 14.0";
    NSString *app = [plistName stringByDeletingLastPathComponent];
    NSMutableDictionary *d = [plist mutableCopy];
    BOOL renamed = ![name isEqualToString:original[0]];
    if (renamed) { d[@"CFBundleDisplayName"] = name; d[@"CFBundleName"] = name; }
    d[@"CFBundleIdentifier"] = bid; d[@"MinimumOSVersion"] = minOS;
    changes[plistName] = [NSPropertyListSerialization dataWithPropertyList:d format:fmt options:0 error:nil];
    for (NSString *n in FWZipEntryNames(self.path)) {
        if (![n hasPrefix:[app stringByAppendingString:@"/"]]) continue;
        BOOL strings = renamed && [n.lastPathComponent isEqualToString:@"InfoPlist.strings"] && n.pathComponents.count == app.pathComponents.count + 2;
        BOOL ext = ![bid isEqualToString:oldID] && [n hasSuffix:@".appex/Info.plist"];
        if (!strings && !ext) continue;
        NSData *data = FWZipEntryData(self.path, n); NSPropertyListFormat f;
        NSMutableDictionary *x = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainers format:&f error:nil] : nil;
        if (![x isKindOfClass:NSDictionary.class]) continue;
        if (strings) { x[@"CFBundleDisplayName"] = name; x[@"CFBundleName"] = name; }
        else { NSString *e = x[@"CFBundleIdentifier"]; if (![e hasPrefix:[oldID stringByAppendingString:@"."]]) continue; x[@"CFBundleIdentifier"] = [bid stringByAppendingString:[e substringFromIndex:oldID.length]]; }
        changes[n] = [NSPropertyListSerialization dataWithPropertyList:x format:f options:0 error:nil];
    }
    return nil;
}
- (void)save {
    [self.view endEditing:YES];
    if (ipa ? !plist : !doc) return;
    if ([[self enteredValues] isEqual:original]) { [FWHud toast:@"没有任何改动"]; return; }
    NSMutableDictionary<NSString *, NSData *> *changes = [NSMutableDictionary dictionary];
    NSString *bad = ipa ? [self buildIPA:changes] : [self buildAPK:changes];
    if (bad) { [self alert:bad]; return; }
    /* 直接覆盖原包：原签名必然失效，先确认一次 */
    NSString *msg = [NSString stringWithFormat:@"保存后将直接覆盖原文件 %@，原签名会失效，需要重新签名后才能安装。", self.path.lastPathComponent];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"直接修改原包？" message:msg preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) ws = self;
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [ws writeBack:changes dismiss:YES message:[NSString stringWithFormat:@"已写回 %@，请重新签名后安装", ws.path.lastPathComponent]];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
/* 换图标：选完图片立刻写回原包（不再等“保存”） */
- (void)applyNewIcon {
    if (!newIcon) return;
    if (ipa ? !plist : !doc) { newIcon = nil; [self.tableView reloadData]; [self alert:@"读不到应用信息（文件可能损坏或加密）"]; return; }
    NSMutableDictionary<NSString *, NSData *> *changes = [NSMutableDictionary dictionary];
    NSMutableDictionary *newPlist = nil;
    NSString *bad = nil;
    if (ipa) {
        newPlist = [plist mutableCopy];
        bad = [self ipaIconChanges:changes plist:newPlist];
    } else {
        bad = [self apkIconChanges:changes];
    }
    if (bad) { newIcon = nil; [self.tableView reloadData]; [self alert:bad]; return; }
    BOOL ok = [self writeBack:changes dismiss:NO message:@"图标已更换并写回原包，请重新签名后安装"];
    newIcon = nil; [self.tableView reloadData];
    /* 内存里的 Info.plist 同步为带新图标配置的版本，之后改名称再保存不会把图标配置冲掉 */
    if (ok && ipa && newPlist) plist = newPlist;
}
/* 写回原文件：fw_zip_repack 先写 <原包>.fwtmp，全部写完后原子替换原包；
   中途失败只删临时文件，原包保持原样。返回是否成功 */
- (BOOL)writeBack:(NSDictionary<NSString *, NSData *> *)changes dismiss:(BOOL)dismiss message:(NSString *)message {
    NSString *out = self.path;
    NSArray *keys = changes.allKeys; int n = (int)keys.count;
    const char **names = calloc(n, sizeof(char *)); const uint8_t **datas = calloc(n, sizeof(uint8_t *)); size_t *lens = calloc(n, sizeof(size_t)); int *stores = calloc(n, sizeof(int));
    for (int i = 0; i < n; i++) {
        NSString *k = keys[i];
        names[i] = k.UTF8String; datas[i] = changes[k].bytes; lens[i] = changes[k].length;
        /* resources.arsc 和 .so 不能压缩存储（Android 11+ 还要求 4 字节对齐），改到它们时按原规则存 */
        stores[i] = ([k isEqualToString:@"resources.arsc"] || [k.lowercaseString hasSuffix:@".so"]) ? 1 : 0;
    }
    char err[512] = {0};
    int r = fw_zip_repack(self.path.fileSystemRepresentation, out.fileSystemRepresentation, names, datas, lens, stores, n, NULL, NULL, err, sizeof(err));
    free(names); free(datas); free(lens); free(stores);
    if (r != 0) { [self alert:@(err)]; return NO; }
    void (^done)(void) = self.onDone;
    if (dismiss) [self dismissViewControllerAnimated:YES completion:^{ if (done) done(); [FWHud toast:message]; }];
    else { [FWHud toast:message]; if (done) done(); }
    return YES;
}
- (void)alert:(NSString *)m {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"无法保存" message:m preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]]; [self presentViewController:a animated:YES completion:nil];
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
@end
