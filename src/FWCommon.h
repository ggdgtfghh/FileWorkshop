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

#pragma mark - Theme & File Types

typedef NS_ENUM(NSInteger, FWUITheme) {
    FWUIThemeDefault = 0,   /* 默认 UI：原来的蓝色渐变顶栏风格 */
    FWUIThemeJSON = 1,      /* JSON UI：深色终端/代码风格，等宽字体 + 绿色强调色 */
    FWUIThemeOUI = 2        /* OUI：浅色卡片简约风格，大圆角 + 蓝色强调色 */
};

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
    FWFileKindOther
};


#pragma mark - Shared Helpers

UIColor *FWColor(uint32_t hex, CGFloat a);
FWUITheme FWCurrentTheme(void);
void FWSetCurrentTheme(FWUITheme t);
NSString *FWThemeDisplayName(FWUITheme t);
UIColor *FWThemeBackground(void);
UIColor *FWThemeCellBackground(void);
UIColor *FWThemeTextColor(void);
UIColor *FWThemeSubTextColor(void);
UIColor *FWThemeAccentColor(void);
UIColor *FWThemeHeaderTextColor(void);
UIColor *FWThemeHeaderBgA(void);
UIColor *FWThemeHeaderBgB(void);
UIColor *FWThemeCardColor(void);
UIColor *FWThemeSeparatorColor(void);
UIFont *FWThemeTitleFont(void);
UIFont *FWThemeNameFont(void);
void FWApplyNavAppearance(UINavigationController *nav);
void FWShowAlertOn(UIViewController *vc, NSString *title, NSString *message, int attempt);
NSString *FWHumanSize(uint64_t n);
NSString *FWDateString(NSDate *d);
NSString *FWUniquePath(NSString *path);
NSString *FWZipBaseName(NSString *name, BOOL isDir);
BOOL FWFHeadIs(NSString *path, const uint8_t *sig, size_t n);
BOOL FWIsZipMagic(NSString *path);
NSArray<NSString *> *FWZipEntryNames(NSString *path);
BOOL FWExtractEntryToFile(NSString *zipPath, NSString *entry, NSString *outPath, NSString **errOut);
int FWRenameSkipEntry(const char *name, void *ctx);
BOOL FWAtomicReplacePath(NSString *dst, NSString *tmp, NSString **errOut);
NSData *FWZipEntryData(NSString *zipPath, NSString *entry);
UIImage *FWExtractAPKIcon(NSString *apkPath);
UIImage *FWExtractIPAIcon(NSString *ipaPath);
UIImage *FWMakeThumbnail(UIImage *img, CGFloat size, BOOL aspectFit);
UIImage *FWImageFileThumbnail(NSString *path, CGFloat size);
dispatch_queue_t FWAppIconQueue(void);
UIImage *FWLoadCachedAppIcon(NSString *path);
void FWSaveCachedAppIcon(NSString *path, UIImage *img);
NSString *FWExtLower(NSString *path);
FWFileKind FWDetectKind(NSString *path, BOOL isDir);
NSString *FWKindLabel(FWFileKind k);
UIImage *FWFileIconImage(FWFileKind kind, NSString *name, CGFloat size);
char *FWAXmlHintCallback(void *ctx, const FWAxmlElement *el, const FWAxmlAttr *a);
NSArray<NSDictionary *> *FWFindSimilarRanges(NSString *text, NSString *query, NSUInteger maxResults);
NSString *FWSearchSnippet(NSString *text, NSRange range);

#pragma mark - UI Components

@interface FWHud : UIView
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *label;
+ (void)show:(NSString *)text;
+ (void)hide;
+ (void)toast:(NSString *)text;
@end

@interface FWActionPanel : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSArray<NSDictionary *> *actions;
@property (nonatomic, strong) NSMutableArray<UIButton *> *buttons;
@property (nonatomic, assign) BOOL dismissing;
+ (void)showTitle:(NSString *)title subtitle:(NSString *)subtitle actions:(NSArray<NSDictionary *> *)actions;
@end

@interface FWImagePreviewVC : UIViewController
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, strong) UIImageView *iv;
@end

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

@interface FWNavVC : UINavigationController
@end

#pragma mark - Editors & Tools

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
@property (nonatomic, assign) BOOL iconReloadScheduled;
@end

@interface FWRootViewController (Table) <UITableViewDataSource, UITableViewDelegate>
@end

@interface FWRootViewController (FWRootActions)
- (void)reloadData;
- (void)openHex:(NSString *)path;
- (void)openARSCItem:(NSDictionary *)it;
- (void)openDEXItem:(NSDictionary *)it;
- (void)extractItem:(NSDictionary *)it;
@end

#pragma mark - Search Result Bar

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

#pragma mark - App Delegate

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
- (void)applyThemeToWindow;
@end

