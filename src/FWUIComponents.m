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

@implementation FWNavVC
- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleDarkContent; }
@end
