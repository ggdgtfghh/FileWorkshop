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
