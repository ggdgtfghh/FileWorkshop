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
