//
//  RootViewController.mm
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import <notify.h>
#import <unistd.h>
#import <dlfcn.h>

#import "HUDHelper.h"
#import "MainButton.h"
#import "MainApplication.h"
#import "HUDPresetPosition.h"
#import "RootViewController.h"
#import "UIApplication+Private.h"
#import "HUDRootViewController.h"

#define HUD_TRANSITION_DURATION 0.25

static BOOL _gShouldToggleHUDAfterLaunch = NO;
static const CGFloat _gTopButtonConstraintsConstantCompact = 46.f;
static const CGFloat _gTopButtonConstraintsConstantRegular = 28.f;
static const CGFloat _gTopButtonConstraintsConstantRegularPad = 46.f;
static const CGFloat _gAuthorLabelBottomConstraintConstantCompact = -20.f;
static const CGFloat _gAuthorLabelBottomConstraintConstantRegular = -80.f;

#pragma mark - Data Quota

static const double _gQuotaGigabyte = (double)(1ULL << 30);

static NSMutableDictionary *QuotaLoadDictionary(void)
{
    NSDictionary *dictionary = [NSDictionary dictionaryWithContentsOfFile:(HUD_QUOTA_PLIST_PATH)];
    return dictionary ? [dictionary mutableCopy] : [NSMutableDictionary dictionary];
}

static void QuotaSaveDictionary(NSDictionary *dictionary)
{
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dictionary
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:NULL];
    if (data) {
        [data writeToFile:(HUD_QUOTA_PLIST_PATH) atomically:YES];
    }

    NSMutableDictionary *attributes = [NSMutableDictionary dictionary];
    attributes[NSFilePosixPermissions] = @0644;
    if (geteuid() == 0) {
        attributes[NSFileOwnerAccountID] = @501;
        attributes[NSFileGroupOwnerAccountID] = @501;
    }
    [[NSFileManager defaultManager] setAttributes:attributes ofItemAtPath:(HUD_QUOTA_PLIST_PATH) error:NULL];
}

/* Returns a mutable copy of the per-SSID Wi-Fi profiles and stores it back into
   the quota dictionary, so callers can edit it freely. */
static NSMutableDictionary *QuotaMutableWiFiProfiles(NSMutableDictionary *dictionary)
{
    id profiles = [dictionary objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    NSMutableDictionary *result = [profiles isKindOfClass:[NSDictionary class]] ? [profiles mutableCopy] : [NSMutableDictionary dictionary];
    [dictionary setObject:result forKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    return result;
}

static NSString *QuotaFormattedBytes(double bytes)
{
    if (bytes <= 0) {
        return NSLocalizedString(@"0 KB", @"QuotaFormattedBytes");
    }
    if (bytes >= _gQuotaGigabyte) {
        return [NSString stringWithFormat:@"%.2f GB", bytes / _gQuotaGigabyte];
    }
    if (bytes >= (double)(1ULL << 20)) {
        return [NSString stringWithFormat:@"%.0f MB", bytes / (double)(1ULL << 20)];
    }
    return [NSString stringWithFormat:@"%.0f KB", bytes / (double)(1ULL << 10)];
}

/* Read the currently connected Wi-Fi SSID through the public CaptiveNetwork
   API. Anything restricted here simply yields nil and the sheet falls back to
   the last SSID published by the HUD, instead of crashing the settings page. */
static NSString *QuotaReadCurrentWiFiSSID(void)
{
    @try {
        typedef CFDictionaryRef (*HUDCopyNetworkInfoFunc)(CFStringRef);
        static HUDCopyNetworkInfoFunc copyNetworkInfo = NULL;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            void *captiveHandle = dlopen("/System/Library/Frameworks/CaptiveNetwork.framework/CaptiveNetwork", RTLD_LAZY);
            if (!captiveHandle) {
                captiveHandle = dlopen("/System/Library/PrivateFrameworks/CaptiveNetwork.framework/CaptiveNetwork", RTLD_LAZY);
            }
            if (captiveHandle) {
                copyNetworkInfo = (HUDCopyNetworkInfoFunc)dlsym(captiveHandle, "CNCopyCurrentNetworkInfo");
            }
        });
        if (!copyNetworkInfo) {
            return nil;
        }
        NSArray<NSString *> *interfaces = @[@"en0", @"en1"];
        for (NSString *interfaceName in interfaces) {
            CFDictionaryRef info = copyNetworkInfo((__bridge CFStringRef)interfaceName);
            if (!info) {
                continue;
            }
            id ssid = [(__bridge NSDictionary *)info objectForKey:@"SSID"];
            NSString *name = [ssid isKindOfClass:[NSString class]] ? [ssid copy] : nil;
            CFRelease(info);
            if (name.length > 0) {
                return [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            }
        }
        return nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *QuotaTrimmedSSID(NSString *ssid)
{
    return [ssid stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *QuotaDecodeSSIDData(NSData *data)
{
    if (![data isKindOfClass:[NSData class]] || data.length == 0) {
        return nil;
    }
    NSString *utf8 = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (utf8.length > 0) {
        return utf8;
    }
    NSString *utf16 = [[NSString alloc] initWithData:data encoding:NSUTF16StringEncoding];
    return utf16.length > 0 ? utf16 : nil;
}

/* Enumerate the networks the device has saved (known Wi-Fi), since the sandboxed
   app cannot scan nearby networks. Both legacy and modern preference locations
   are read defensively; anything unreadable is skipped rather than crashing. */
static NSArray<NSString *> *QuotaKnownWiFiSSIDs(void)
{
    NSMutableOrderedSet<NSString *> *set = [NSMutableOrderedSet orderedSet];
    NSArray<NSString *> *paths = @[
        @"/private/var/preferences/SystemConfiguration/com.apple.airport.preferences.plist",
        @"/var/preferences/SystemConfiguration/com.apple.airport.preferences.plist",
        @"/Library/Preferences/com.apple.wifi.plist",
        @"/var/mobile/Library/Preferences/com.apple.wifi.plist"
    ];

    for (NSString *path in paths) {
        @try {
            NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:path];
            if (![dict isKindOfClass:[NSDictionary class]]) {
                continue;
            }

            id knownNetworks = [dict objectForKey:@"KnownNetworks"];
            if ([knownNetworks isKindOfClass:[NSDictionary class]]) {
                for (id key in knownNetworks) {
                    id entry = [knownNetworks objectForKey:key];
                    if (![entry isKindOfClass:[NSDictionary class]]) { continue; }
                    NSString *ssid = [entry objectForKey:@"SSIDString"];
                    if (![ssid isKindOfClass:[NSString class]]) {
                        ssid = QuotaDecodeSSIDData([entry objectForKey:@"SSIDData"]);
                    }
                    ssid = QuotaTrimmedSSID(ssid);
                    if (ssid.length > 0) { [set addObject:ssid]; }
                }
            }

            id legacyList = [dict objectForKey:@"List of known networks"];
            if ([legacyList isKindOfClass:[NSArray class]]) {
                for (id entry in legacyList) {
                    if (![entry isKindOfClass:[NSDictionary class]]) { continue; }
                    NSString *ssid = [entry objectForKey:@"SSIDString"];
                    if (![ssid isKindOfClass:[NSString class]]) {
                        ssid = QuotaDecodeSSIDData([entry objectForKey:@"SSIDData"]);
                    }
                    ssid = QuotaTrimmedSSID(ssid);
                    if (ssid.length > 0) { [set addObject:ssid]; }
                }
            }
        } @catch (__unused NSException *exception) {
            /* ignore an unreadable preference file */
        }
    }

    return [set array];
}

@implementation RootViewController {
    NSMutableDictionary *_userDefaults;
    MainButton *_mainButton;
    UIButton *_settingsButton;
    UIButton *_topLeftButton;
    UIButton *_topRightButton;
    UIButton *_topCenterButton;
    UIButton *_topCenterMostButton;
    UILabel *_authorLabel;
    BOOL _supportsCenterMost;
    NSLayoutConstraint *_topLeftConstraint;
    NSLayoutConstraint *_topRightConstraint;
    NSLayoutConstraint *_topCenterConstraint;
    NSLayoutConstraint *_authorLabelBottomConstraint;
    BOOL _isRemoteHUDActive;
    HUDRootViewController *_localHUDRootViewController;  // Only for debugging
    UIImpactFeedbackGenerator *_impactFeedbackGenerator;
}

+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag
{
    _gShouldToggleHUDAfterLaunch = flag;
}

+ (BOOL)shouldToggleHUDAfterLaunch
{
    return _gShouldToggleHUDAfterLaunch;
}

- (BOOL)isHUDEnabled
{
#if !NO_TROLL
    return IsHUDEnabled();
#else
    return _localHUDRootViewController != nil;
#endif
}

- (void)setHUDEnabled:(BOOL)enabled
{
#if !NO_TROLL
    SetHUDEnabled(enabled);
#else
    if (enabled && _localHUDRootViewController == nil) {
        _localHUDRootViewController = [[HUDRootViewController alloc] init];
        [self presentViewController:_localHUDRootViewController animated:YES completion:nil];
    } else {
        [_localHUDRootViewController dismissViewControllerAnimated:YES completion:nil];
        _localHUDRootViewController = nil;
    }
#endif
}

- (void)registerNotifications
{
    int token;
    notify_register_dispatch(NOTIFY_RELOAD_APP, &token, dispatch_get_main_queue(), ^(int token) {
        [self loadUserDefaults:YES];
    });
    
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(toggleHUDNotificationReceived:) name:kToggleHUDAfterLaunchNotificationName object:nil];
}

- (void)loadView
{
    CGRect bounds = UIScreen.mainScreen.bounds;

    self.view = [[UIView alloc] initWithFrame:bounds];
    self.view.backgroundColor = [UIColor colorWithRed:0.0f / 255.0f green:0.0f / 255.0f blue:0.0f / 255.0f alpha:.580f / 1.0f];  // rgba(0, 0, 0, 0.580)

    self.backgroundView = [[UIView alloc] initWithFrame:bounds];
    self.backgroundView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundView.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor * _Nonnull(UITraitCollection * _Nonnull traitCollection) {
        if ([traitCollection userInterfaceStyle] == UIUserInterfaceStyleDark) {
            return [UIColor colorWithRed:20/255.0 green:26/255.0 blue:27/255.0 alpha:1.0];
        } else {
            return [UIColor colorWithRed:34/255.0 green:42/255.0 blue:43/255.0 alpha:1.0];
        }
    }];
    [self.view addSubview:self.backgroundView];

    _topLeftButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_topLeftButton setTintColor:[UIColor whiteColor]];
    [_topLeftButton addTarget:self action:@selector(tapTopLeftButton:) forControlEvents:UIControlEventTouchUpInside];
    [_topLeftButton setImage:[UIImage systemImageNamed:@"arrow.up.left"] forState:UIControlStateNormal];
    [_topLeftButton setAdjustsImageWhenHighlighted:NO];
    [self.backgroundView addSubview:_topLeftButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_topLeftButton setConfiguration:config];
    }
    UILayoutGuide *safeArea = self.backgroundView.safeAreaLayoutGuide;
    [_topLeftButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    _topLeftConstraint = [_topLeftButton.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:_gTopButtonConstraintsConstantRegular];
    [NSLayoutConstraint activateConstraints:@[
        _topLeftConstraint,
        [_topLeftButton.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor constant:20.0f],
        [_topLeftButton.widthAnchor constraintEqualToConstant:40.0f],
        [_topLeftButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    _topRightButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_topRightButton setTintColor:[UIColor whiteColor]];
    [_topRightButton addTarget:self action:@selector(tapTopRightButton:) forControlEvents:UIControlEventTouchUpInside];
    [_topRightButton setImage:[UIImage systemImageNamed:@"arrow.up.right"] forState:UIControlStateNormal];
    [_topRightButton setAdjustsImageWhenHighlighted:NO];
    [self.backgroundView addSubview:_topRightButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_topRightButton setConfiguration:config];
    }
    [_topRightButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    _topRightConstraint = [_topRightButton.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:_gTopButtonConstraintsConstantRegular];
    [NSLayoutConstraint activateConstraints:@[
        _topRightConstraint,
        [_topRightButton.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor constant:-20.0f],
        [_topRightButton.widthAnchor constraintEqualToConstant:40.0f],
        [_topRightButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    _topCenterButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_topCenterButton setTintColor:[UIColor whiteColor]];
    [_topCenterButton addTarget:self action:@selector(tapTopCenterButton:) forControlEvents:UIControlEventTouchUpInside];
    [_topCenterButton setImage:[UIImage systemImageNamed:@"arrow.up"] forState:UIControlStateNormal];
    [_topCenterButton setAdjustsImageWhenHighlighted:NO];
    [self.backgroundView addSubview:_topCenterButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_topCenterButton setConfiguration:config];
    }
    [_topCenterButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    _topCenterConstraint = [_topCenterButton.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:_gTopButtonConstraintsConstantRegular];
    [NSLayoutConstraint activateConstraints:@[
        _topCenterConstraint,
        [_topCenterButton.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_topCenterButton.widthAnchor constraintEqualToConstant:40.0f],
        [_topCenterButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    [self reloadModeButtonState];

    _mainButton = [MainButton buttonWithType:UIButtonTypeSystem];
    [_mainButton setTintColor:[UIColor whiteColor]];
    [_mainButton addTarget:self action:@selector(tapMainButton:) forControlEvents:UIControlEventTouchUpInside];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
        config.background.backgroundColor = [UIColor whiteColor];
        config.contentInsets = NSDirectionalEdgeInsetsMake(16.0, 28.0, 16.0, 28.0);
        [config setTitleTextAttributesTransformer:^NSDictionary <NSAttributedStringKey, id> * _Nonnull(NSDictionary <NSAttributedStringKey, id> * _Nonnull textAttributes) {
            NSMutableDictionary *newAttributes = [textAttributes mutableCopy];
            [newAttributes setObject:[UIFont boldSystemFontOfSize:22.0] forKey:NSFontAttributeName];
            [newAttributes setObject:[UIColor colorWithWhite:0.12 alpha:1.0] forKey:NSForegroundColorAttributeName];
            return newAttributes;
        }];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_mainButton setConfiguration:config];
    }
    else
    {
        [_mainButton.titleLabel setFont:[UIFont boldSystemFontOfSize:22.0]];
        [_mainButton setBackgroundColor:[UIColor whiteColor]];
        [_mainButton setTitleColor:[UIColor colorWithWhite:0.12 alpha:1.0] forState:UIControlStateNormal];
    }
    [self.backgroundView addSubview:_mainButton];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = NSLocalizedString(@"流量悬浮窗", @"Home title");
    titleLabel.textColor = [UIColor whiteColor];
    titleLabel.font = [UIFont boldSystemFontOfSize:24.0];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.backgroundView addSubview:titleLabel];

    UILabel *subtitleLabel = [[UILabel alloc] init];
    subtitleLabel.text = NSLocalizedString(@"实时网速与配额统计", @"Home subtitle");
    subtitleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    subtitleLabel.font = [UIFont systemFontOfSize:14.0];
    subtitleLabel.textAlignment = NSTextAlignmentCenter;
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.backgroundView addSubview:subtitleLabel];

    [_mainButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    [NSLayoutConstraint activateConstraints:@[
        [titleLabel.bottomAnchor constraintEqualToAnchor:_mainButton.topAnchor constant:-28.0],
        [titleLabel.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [subtitleLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:8.0],
        [subtitleLabel.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_mainButton.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_mainButton.centerYAnchor constraintEqualToAnchor:self.backgroundView.centerYAnchor],
    ]];

    _settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_settingsButton setTintColor:[UIColor whiteColor]];
    [_settingsButton addTarget:self action:@selector(tapSettingsButton:) forControlEvents:UIControlEventTouchUpInside];
    [_settingsButton setImage:[UIImage systemImageNamed:@"gear"] forState:UIControlStateNormal];
    [self.backgroundView addSubview:_settingsButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration tintedButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_settingsButton setConfiguration:config];
    }
    [_settingsButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    [NSLayoutConstraint activateConstraints:@[
        [_settingsButton.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor constant:-20.0f],
        [_settingsButton.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_settingsButton.widthAnchor constraintEqualToConstant:40.0f],
        [_settingsButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    _authorLabel = [[UILabel alloc] init];
    [_authorLabel setNumberOfLines:0];
    [_authorLabel setTextAlignment:NSTextAlignmentCenter];
    [_authorLabel setTextColor:[UIColor whiteColor]];
    [_authorLabel setFont:[UIFont systemFontOfSize:14.0]];
    [_authorLabel sizeToFit];
    [self.backgroundView addSubview:_authorLabel];

    _authorLabelBottomConstraint = [_authorLabel.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor constant:_gAuthorLabelBottomConstraintConstantRegular];
    [_authorLabel setTranslatesAutoresizingMaskIntoConstraints:NO];
    [NSLayoutConstraint activateConstraints:@[
        _authorLabelBottomConstraint,
        [_authorLabel.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
    ]];

    UITapGestureRecognizer *authorTapGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapAuthorLabel:)];
    [_authorLabel setUserInteractionEnabled:YES];
    [_authorLabel addGestureRecognizer:authorTapGesture];

    [self verticalSizeClassUpdated];
    [self reloadMainButtonState];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _supportsCenterMost = CGRectGetMinY(self.view.window.safeAreaLayoutGuide.layoutFrame) >= 51;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    _impactFeedbackGenerator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];

    [self registerNotifications];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self toggleHUDAfterLaunch];
}

- (void)toggleHUDNotificationReceived:(NSNotification *)notification {
    NSString *toggleAction = notification.userInfo[kToggleHUDAfterLaunchNotificationActionKey];
    if (!toggleAction) {
        [self toggleHUDAfterLaunch];
    } else if ([toggleAction isEqualToString:kToggleHUDAfterLaunchNotificationActionToggleOn]) {
        [self toggleOnHUDAfterLaunch];
    } else if ([toggleAction isEqualToString:kToggleHUDAfterLaunchNotificationActionToggleOff]) {
        [self toggleOffHUDAfterLaunch];
    }
}

- (void)toggleHUDAfterLaunch {
    if ([RootViewController shouldToggleHUDAfterLaunch]) {
        [RootViewController setShouldToggleHUDAfterLaunch:NO];
        [self tapMainButton:_mainButton];
        [[UIApplication sharedApplication] suspend];
    }
}

- (void)toggleOnHUDAfterLaunch {
    if ([RootViewController shouldToggleHUDAfterLaunch]) {
        [RootViewController setShouldToggleHUDAfterLaunch:NO];
        if (!_isRemoteHUDActive) {
            [self tapMainButton:_mainButton];
        }
        [[UIApplication sharedApplication] suspend];
    }
}

- (void)toggleOffHUDAfterLaunch {
    if ([RootViewController shouldToggleHUDAfterLaunch]) {
        [RootViewController setShouldToggleHUDAfterLaunch:NO];
        if (_isRemoteHUDActive) {
            [self tapMainButton:_mainButton];
        }
        [[UIApplication sharedApplication] suspend];
    }
}

- (void)motionEnded:(UIEventSubtype)motion withEvent:(UIEvent *)event {
    if (motion == UIEventSubtypeMotionShake) {
        UIAlertController *alertController = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Developer Area", nil) message:NSLocalizedString(@"Choose an action below.", nil) preferredStyle:UIAlertControllerStyleAlert];
        [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Dismiss", nil) style:UIAlertActionStyleCancel handler:nil]];
        [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Reset Settings", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            [self resetUserDefaults];
        }]];
#if DEBUG && !NO_TROLL
        [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Memory Pressure", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
            SimulateMemoryPressure();
        }]];
#endif
        [self presentViewController:alertController animated:YES completion:nil];
    }
}

- (void)resetUserDefaults
{
#if !NO_TROLL
    // Reset user defaults
    NSString *bundleIdentifier = [[NSBundle mainBundle] bundleIdentifier];
    if (bundleIdentifier) {
        [GetStandardUserDefaults() removePersistentDomainForName:bundleIdentifier];
        [GetStandardUserDefaults() synchronize];
    }
#endif

    // Reset custom user defaults
    BOOL removed = [[NSFileManager defaultManager] removeItemAtPath:(ROOT_PATH_NS_VAR(USER_DEFAULTS_PATH)) error:nil];
    if (removed)
    {
        // Terminate HUD
        [self setHUDEnabled:NO];

        // Terminate App
        [[UIApplication sharedApplication] terminateWithSuccess];
    }
}

- (void)loadUserDefaults:(BOOL)forceReload
{
    if (forceReload || !_userDefaults) {
        _userDefaults = [[NSDictionary dictionaryWithContentsOfFile:(ROOT_PATH_NS_VAR(USER_DEFAULTS_PATH))] mutableCopy] ?: [NSMutableDictionary dictionary];
    }
}

- (void)saveUserDefaults
{
    [_userDefaults writeToFile:(ROOT_PATH_NS_VAR(USER_DEFAULTS_PATH)) atomically:YES];
    notify_post(NOTIFY_RELOAD_HUD);
}

- (BOOL)isLandscapeOrientation
{
    UIInterfaceOrientation orientation;
    orientation = self.view.window.windowScene.interfaceOrientation;
    BOOL isLandscape;
    if (orientation == UIInterfaceOrientationUnknown) {
        isLandscape = CGRectGetWidth(self.view.bounds) > CGRectGetHeight(self.view.bounds);
    } else {
        isLandscape = UIInterfaceOrientationIsLandscape(orientation);
    }
    return isLandscape;
}

- (HUDUserDefaultsKey)selectedModeKeyForCurrentOrientation
{
    return [self isLandscapeOrientation] ? HUDUserDefaultsKeySelectedModeLandscape : HUDUserDefaultsKeySelectedMode;
}

- (HUDPresetPosition)selectedModeForCurrentOrientation
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:[self selectedModeKeyForCurrentOrientation]];
    return mode != nil ? (HUDPresetPosition)[mode integerValue] : HUDPresetPositionTopCenter;
}

- (void)setSelectedModeForCurrentOrientation:(HUDPresetPosition)selectedMode
{
    [self loadUserDefaults:NO];
    // Remove some keys that are not persistent
    if ([self isLandscapeOrientation]) {
        [_userDefaults removeObjectForKey:HUDUserDefaultsKeyCurrentLandscapePositionY];
        [_userDefaults removeObjectForKey:HUDUserDefaultsKeyCurrentLandscapePositionX];
    } else {
        [_userDefaults removeObjectForKey:HUDUserDefaultsKeyCurrentPositionY];
        [_userDefaults removeObjectForKey:HUDUserDefaultsKeyCurrentPositionX];
    }
    [_userDefaults setObject:@(selectedMode) forKey:[self selectedModeKeyForCurrentOrientation]];
    [self saveUserDefaults];
}

- (BOOL)passthroughMode
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyPassthroughMode];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setPassthroughMode:(BOOL)passthroughMode
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(passthroughMode) forKey:HUDUserDefaultsKeyPassthroughMode];
    [self saveUserDefaults];
}

- (BOOL)singleLineMode
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeySingleLineMode];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setSingleLineMode:(BOOL)singleLineMode
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(singleLineMode) forKey:HUDUserDefaultsKeySingleLineMode];
    [self saveUserDefaults];
}

- (BOOL)usesBitrate
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesBitrate];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesBitrate:(BOOL)usesBitrate
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesBitrate) forKey:HUDUserDefaultsKeyUsesBitrate];
    [self saveUserDefaults];
}

- (BOOL)usesArrowPrefixes
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesArrowPrefixes];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesArrowPrefixes:(BOOL)usesArrowPrefixes
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesArrowPrefixes) forKey:HUDUserDefaultsKeyUsesArrowPrefixes];
    [self saveUserDefaults];
}

- (BOOL)usesLargeFont
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesLargeFont];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesLargeFont:(BOOL)usesLargeFont
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesLargeFont) forKey:HUDUserDefaultsKeyUsesLargeFont];
    [self saveUserDefaults];
}

- (BOOL)usesRotation
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesRotation];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesRotation:(BOOL)usesRotation
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesRotation) forKey:HUDUserDefaultsKeyUsesRotation];
    [self saveUserDefaults];
}

- (BOOL)usesInvertedColor
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesInvertedColor];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesInvertedColor:(BOOL)usesInvertedColor
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesInvertedColor) forKey:HUDUserDefaultsKeyUsesInvertedColor];
    [self saveUserDefaults];
}

- (BOOL)keepInPlace
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyKeepInPlace];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setKeepInPlace:(BOOL)keepInPlace
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(keepInPlace) forKey:HUDUserDefaultsKeyKeepInPlace];
    [self saveUserDefaults];
}

- (BOOL)hideAtSnapshot
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyHideAtSnapshot];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setHideAtSnapshot:(BOOL)hideAtSnapshot
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(hideAtSnapshot) forKey:HUDUserDefaultsKeyHideAtSnapshot];
    [self saveUserDefaults];
}

- (void)reloadMainButtonState
{
    _isRemoteHUDActive = [self isHUDEnabled];

    static NSAttributedString *hintAttributedString = nil;
    static NSAttributedString *creditsAttributedString = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *defaultAttributes = @{
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSFontAttributeName: [UIFont systemFontOfSize:14],
        };

        NSMutableParagraphStyle *creditsParaStyle = [[NSMutableParagraphStyle alloc] init];
        creditsParaStyle.lineHeightMultiple = 1.2;
        creditsParaStyle.alignment = NSTextAlignmentCenter;

        NSDictionary *creditsAttributes = @{
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSFontAttributeName: [UIFont systemFontOfSize:14],
            NSParagraphStyleAttributeName: creditsParaStyle,
        };

        NSString *hintText = NSLocalizedString(@"You can quit this app now.\nThe HUD will persist on your screen.", nil);
        hintAttributedString = [[NSAttributedString alloc] initWithString:hintText attributes:defaultAttributes];

        NSTextAttachment *githubIcon = [NSTextAttachment textAttachmentWithImage:[UIImage imageNamed:@"github-mark-white"]];
        [githubIcon setBounds:CGRectMake(0, 0, 14, 14)];

        NSTextAttachment *i18nIcon = [NSTextAttachment textAttachmentWithImage:[UIImage systemImageNamed:@"character.bubble.fill"]];
        [i18nIcon setBounds:CGRectMake(0, 0, 14, 14)];

        NSAttributedString *githubIconText = [NSAttributedString attributedStringWithAttachment:githubIcon];
        NSMutableAttributedString *githubIconTextFull = [[NSMutableAttributedString alloc] initWithAttributedString:githubIconText];
        [githubIconTextFull appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:creditsAttributes]];

        NSAttributedString *i18nIconText = [NSAttributedString attributedStringWithAttachment:i18nIcon];
        NSMutableAttributedString *i18nIconTextFull = [[NSMutableAttributedString alloc] initWithAttributedString:i18nIconText];
        [i18nIconTextFull appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:creditsAttributes]];

        NSString *creditsText = NSLocalizedString(@"Made with ♥ by @GITHUB@Lessica and @GITHUB@jmpews\nTranslation @TRANSLATION@", nil);
        NSMutableAttributedString *creditsAttributedText = [[NSMutableAttributedString alloc] initWithString:creditsText attributes:creditsAttributes];

        // replace all "@GITHUB@" with github icon
        NSRange atRange;
        
        atRange = [creditsAttributedText.string rangeOfString:@"@GITHUB@"];
        while (atRange.location != NSNotFound) {
            [creditsAttributedText replaceCharactersInRange:atRange withAttributedString:githubIconTextFull];
            atRange = [creditsAttributedText.string rangeOfString:@"@GITHUB@"];
        }
        
        // replace all "@TRANSLATION@" with character bubble
        atRange = [creditsAttributedText.string rangeOfString:@"@TRANSLATION@"];
        while (atRange.location != NSNotFound) {
            [creditsAttributedText replaceCharactersInRange:atRange withAttributedString:i18nIconTextFull];
            atRange = [creditsAttributedText.string rangeOfString:@"@TRANSLATION@"];
        }

        creditsAttributedString = creditsAttributedText;
    });

    __weak typeof(self) weakSelf = self;
    [UIView transitionWithView:self.backgroundView duration:HUD_TRANSITION_DURATION options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf->_mainButton setTitle:(strongSelf->_isRemoteHUDActive ? NSLocalizedString(@"Exit HUD", nil) : NSLocalizedString(@"Open HUD", nil)) forState:UIControlStateNormal];
        [strongSelf->_authorLabel setAttributedText:(strongSelf->_isRemoteHUDActive ? hintAttributedString : creditsAttributedString)];
    } completion:nil];
}

- (void)presentTopCenterMostHints
{
    if (!_isRemoteHUDActive) {
        return;
    }
    [_authorLabel setText:NSLocalizedString(@"Tap that button on the center again,\nto toggle ON/OFF “Dynamic Island” mode.", nil)];
}

- (BOOL)settingHighlightedWithKey:(NSString * _Nonnull)key
{
    if ([key isEqualToString:HUDUserDefaultsKeyUsesDataQuota]) {
        return [[QuotaLoadDictionary() objectForKey:HUDUserDefaultsKeyUsesDataQuota] boolValue];
    }

    if ([key isEqualToString:HUDUserDefaultsKeyCellularQuotaTotalBytes]) {
        return [[QuotaLoadDictionary() objectForKey:HUDUserDefaultsKeyCellularQuotaTotalBytes] doubleValue] > 0;
    }

    if ([key isEqualToString:@"wifiQuotaManage"]) {
        NSDictionary *profiles = [QuotaLoadDictionary() objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
        return [profiles isKindOfClass:[NSDictionary class]] && profiles.count > 0;
    }

    if ([key isEqualToString:@"freePosition"]) {
        return [self selectedModeForCurrentOrientation] == HUDPresetPositionFree;
    }

    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:key];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)settingDidSelectWithKey:(NSString * _Nonnull)key
{
    if ([key isEqualToString:HUDUserDefaultsKeyUsesDataQuota])
    {
        NSMutableDictionary *quota = QuotaLoadDictionary();
        BOOL enabled = [[quota objectForKey:HUDUserDefaultsKeyUsesDataQuota] boolValue];

        if (!enabled) {
            /* Turning the quota on: restart counting from the current counters */
            [quota setObject:@(0.0) forKey:HUDUserDefaultsKeyCellularQuotaLastRaw];
        }

        [quota setObject:@(!enabled) forKey:HUDUserDefaultsKeyUsesDataQuota];
        QuotaSaveDictionary(quota);
        notify_post(NOTIFY_RELOAD_HUD);
        return;
    }

    if ([key isEqualToString:HUDUserDefaultsKeyCellularQuotaTotalBytes])
    {
        [self presentCellularQuotaEditor];
        return;
    }

    if ([key isEqualToString:@"wifiQuotaManage"])
    {
        [self presentWiFiQuotaManagement];
        return;
    }

    if ([key isEqualToString:HUDUserDefaultsKeyResetAllDataQuotaUsage])
    {
        [self presentDataQuotaResetConfirmation];
        return;
    }

    if ([key isEqualToString:@"freePosition"])
    {
        HUDPresetPosition selectedMode = [self selectedModeForCurrentOrientation];
        [self setSelectedModeForCurrentOrientation:(selectedMode == HUDPresetPositionFree ? HUDPresetPositionTopCenter : HUDPresetPositionFree)];
        [self reloadModeButtonState];
        return;
    }

    BOOL highlighted = [self settingHighlightedWithKey:key];
    [_userDefaults setObject:@(!highlighted) forKey:key];
    [self saveUserDefaults];
}

#pragma mark - Data Quota UI

- (void)refreshPresentedSettingsController:(UIViewController *)settingsController
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ([settingsController isKindOfClass:[TSSettingsController class]]) {
            [(TSSettingsController *)settingsController refreshAll];
        }
    });
}

- (void)presentQuotaAmountEditorWithTitle:(NSString *)title
                                  message:(NSString *)message
                              currentText:(NSString *)currentText
                               completion:(void (^)(double gigabytes))completion
{
    UIViewController *presenter = self.presentedViewController ?: self;

    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:title
                                                                             message:message
                                                                      preferredStyle:UIAlertControllerStyleAlert];
    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.keyboardType = UIKeyboardTypeDecimalPad;
        textField.placeholder = @"10";
        textField.text = currentText;
    }];

    __weak typeof(self) weakSelf = self;
    [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                                        style:UIAlertActionStyleCancel
                                                      handler:nil]];
    [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Save", nil)
                                                        style:UIAlertActionStyleDefault
                                                      handler:^(UIAlertAction *action) {
        NSString *text = alertController.textFields.firstObject.text ?: @"";
        double gigabytes = MAX(text.doubleValue, 0.0);
        if (completion) {
            completion(gigabytes);
        }
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf refreshPresentedSettingsController:presenter];
    }]];

    [presenter presentViewController:alertController animated:YES completion:nil];
}

- (void)presentCellularQuotaEditor
{
    NSMutableDictionary *quota = QuotaLoadDictionary();
    double totalBytes = [[quota objectForKey:HUDUserDefaultsKeyCellularQuotaTotalBytes] doubleValue];
    NSString *currentText = (totalBytes > 0) ? [NSString stringWithFormat:@"%.2f", totalBytes / _gQuotaGigabyte] : @"";

    [self presentQuotaAmountEditorWithTitle:@"4G 可用流量"
                                    message:@"这张卡本期一共多少 GB？填 0 表示不统计 4G 流量。"
                                currentText:currentText
                                 completion:^(double gigabytes) {
        NSMutableDictionary *dictionary = QuotaLoadDictionary();
        [dictionary setObject:@(gigabytes * _gQuotaGigabyte) forKey:HUDUserDefaultsKeyCellularQuotaTotalBytes];
        [dictionary setObject:@(0.0) forKey:HUDUserDefaultsKeyCellularQuotaUsedBytes];
        [dictionary setObject:@(0.0) forKey:HUDUserDefaultsKeyCellularQuotaLastRaw];
        if (gigabytes > 0) {
            [dictionary setObject:@(YES) forKey:HUDUserDefaultsKeyUsesDataQuota];
        }
        QuotaSaveDictionary(dictionary);
        notify_post(NOTIFY_RELOAD_HUD);
    }];
}

- (void)presentWiFiQuotaEditorForSSID:(NSString *)ssid
{
    NSMutableDictionary *quota = QuotaLoadDictionary();
    NSDictionary *profiles = [quota objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    NSDictionary *profile = [profiles isKindOfClass:[NSDictionary class]] ? [profiles objectForKey:ssid] : nil;
    double totalBytes = [[profile objectForKey:@"total"] doubleValue];
    NSString *currentText = (totalBytes > 0) ? [NSString stringWithFormat:@"%.2f", totalBytes / _gQuotaGigabyte] : @"";

    NSString *message = [NSString stringWithFormat:@"只在连接「%@」时统计，填 0 表示不统计这个 WiFi。", ssid];
    [self presentQuotaAmountEditorWithTitle:@"WiFi 可用流量"
                                    message:message
                                currentText:currentText
                                 completion:^(double gigabytes) {
        NSMutableDictionary *dictionary = QuotaLoadDictionary();
        NSMutableDictionary *allProfiles = QuotaMutableWiFiProfiles(dictionary);
        NSString *profileKey = QuotaTrimmedSSID(ssid);
        if (gigabytes > 0) {
            [allProfiles setObject:@{ @"total": @(gigabytes * _gQuotaGigabyte), @"used": @(0.0) } forKey:profileKey];
            [dictionary setObject:@(YES) forKey:HUDUserDefaultsKeyUsesDataQuota];
        } else {
            [allProfiles removeObjectForKey:profileKey];
        }
        [dictionary setObject:allProfiles forKey:HUDUserDefaultsKeyWifiQuotaProfiles];
        QuotaSaveDictionary(dictionary);
        notify_post(NOTIFY_RELOAD_HUD);
    }];
}

- (void)presentWiFiProfileActionsForSSID:(NSString *)ssid
{
    UIViewController *presenter = self.presentedViewController ?: self;
    NSMutableDictionary *quota = QuotaLoadDictionary();
    NSDictionary *profiles = [quota objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    NSDictionary *profile = [profiles isKindOfClass:[NSDictionary class]] ? [profiles objectForKey:ssid] : nil;
    double total = [[profile objectForKey:@"total"] doubleValue];
    double used = [[profile objectForKey:@"used"] doubleValue];

    NSString *message = [NSString stringWithFormat:@"可用 %@，已用 %@",
                         QuotaFormattedBytes(MAX(total - used, 0)), QuotaFormattedBytes(used)];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:ssid
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"修改可用流量"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf presentWiFiQuotaEditorForSSID:ssid];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"清零已用"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        NSMutableDictionary *dictionary = QuotaLoadDictionary();
        NSMutableDictionary *allProfiles = QuotaMutableWiFiProfiles(dictionary);
        NSDictionary *oldProfile = [allProfiles objectForKey:ssid];
        if (oldProfile) {
            NSMutableDictionary *newProfile = [oldProfile mutableCopy];
            [newProfile setObject:@(0.0) forKey:@"used"];
            [allProfiles setObject:newProfile forKey:ssid];
        }
        [dictionary setObject:allProfiles forKey:HUDUserDefaultsKeyWifiQuotaProfiles];
        QuotaSaveDictionary(dictionary);
        notify_post(NOTIFY_RELOAD_HUD);
        __strong typeof(weakSelf) strongSelf2 = weakSelf;
        [strongSelf2 refreshPresentedSettingsController:presenter];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"移除设置用量"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        NSMutableDictionary *dictionary = QuotaLoadDictionary();
        NSMutableDictionary *allProfiles = QuotaMutableWiFiProfiles(dictionary);
        [allProfiles removeObjectForKey:ssid];
        [dictionary setObject:allProfiles forKey:HUDUserDefaultsKeyWifiQuotaProfiles];
        QuotaSaveDictionary(dictionary);
        notify_post(NOTIFY_RELOAD_HUD);
        __strong typeof(weakSelf) strongSelf3 = weakSelf;
        [strongSelf3 refreshPresentedSettingsController:presenter];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = presenter.view;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 1, 1);
        sheet.popoverPresentationController.permittedArrowDirections = 0;
    }

    [presenter presentViewController:sheet animated:YES completion:nil];
}

- (void)presentWiFiQuotaManagement
{
    UIViewController *presenter = self.presentedViewController ?: self;
    NSMutableDictionary *quota = QuotaLoadDictionary();
    NSDictionary *profiles = [quota objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    if (![profiles isKindOfClass:[NSDictionary class]]) {
        profiles = @{};
    }
    NSString *currentSSID = QuotaTrimmedSSID(QuotaReadCurrentWiFiSSID() ?: [quota objectForKey:HUDUserDefaultsKeyCurrentWifiSSID]);
    if (![currentSSID isKindOfClass:[NSString class]] || currentSSID.length == 0) {
        currentSSID = nil;
    }

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"WiFi 可用流量"
                                                                   message:@"每个 WiFi 单独一份可用量，没设置的 WiFi 不会统计。"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    __weak typeof(self) weakSelf = self;

    NSArray *ssids = [[profiles allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    for (NSString *ssid in ssids) {
        if ([ssid isEqualToString:@"__unknown_wifi__"]) {
            continue;
        }
        NSDictionary *profile = [profiles objectForKey:ssid];
        double total = [[profile objectForKey:@"total"] doubleValue];
        double used = [[profile objectForKey:@"used"] doubleValue];
        NSString *title = [NSString stringWithFormat:@"%@ · 剩余 %@", ssid, QuotaFormattedBytes(MAX(total - used, 0))];
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            [strongSelf presentWiFiProfileActionsForSSID:ssid];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"移除「%@」用量", ssid]
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
            NSMutableDictionary *dictionary = QuotaLoadDictionary();
            NSMutableDictionary *allProfiles = QuotaMutableWiFiProfiles(dictionary);
            [allProfiles removeObjectForKey:ssid];
            [dictionary setObject:allProfiles forKey:HUDUserDefaultsKeyWifiQuotaProfiles];
            QuotaSaveDictionary(dictionary);
            notify_post(NOTIFY_RELOAD_HUD);
            __strong typeof(weakSelf) strongSelf3 = weakSelf;
            [strongSelf3 refreshPresentedSettingsController:presenter];
        }]];
    }

    /* Known/saved Wi-Fi list. Configured networks are already listed above, so
       here we only offer the remaining saved networks the user can pick from. */
    NSMutableOrderedSet<NSString *> *candidates = [NSMutableOrderedSet orderedSet];
    if (currentSSID.length > 0) {
        [candidates addObject:currentSSID];
    }
    for (NSString *saved in QuotaKnownWiFiSSIDs()) {
        if (![profiles objectForKey:saved]) {
            [candidates addObject:saved];
        }
    }

    for (NSString *ssid in candidates) {
        NSString *title = [ssid isEqualToString:currentSSID]
            ? [NSString stringWithFormat:@"当前 WiFi：%@", ssid]
            : ssid;
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            [strongSelf presentWiFiQuotaEditorForSSID:ssid];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"手动输入 WiFi 名称"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        UIViewController *presenter2 = strongSelf.presentedViewController ?: strongSelf;
        UIAlertController *nameAlert = [UIAlertController alertControllerWithTitle:@"WiFi 名称"
                                                                           message:@"输入要设置可用流量的 WiFi 名称"
                                                                    preferredStyle:UIAlertControllerStyleAlert];
        [nameAlert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
            textField.placeholder = @"WiFi 名称";
            textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        }];
        [nameAlert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                                      style:UIAlertActionStyleCancel
                                                    handler:nil]];
        [nameAlert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Save", nil)
                                                      style:UIAlertActionStyleDefault
                                                    handler:^(UIAlertAction *innerAction) {
            NSString *name = QuotaTrimmedSSID(nameAlert.textFields.firstObject.text ?: @"");
            if (name.length == 0) {
                return;
            }
            [strongSelf presentWiFiQuotaEditorForSSID:name];
        }]];
        [presenter2 presentViewController:nameAlert animated:YES completion:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"前往 Wi-Fi 设置页选择"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        NSURL *settingsURL = [NSURL URLWithString:@"App-Prefs:root=WIFI"];
        if (settingsURL && [[UIApplication sharedApplication] canOpenURL:settingsURL]) {
            [[UIApplication sharedApplication] openURL:settingsURL options:@{} completionHandler:nil];
        }
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = presenter.view;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 1, 1);
        sheet.popoverPresentationController.permittedArrowDirections = 0;
    }

    [presenter presentViewController:sheet animated:YES completion:nil];
}

- (void)presentDataQuotaResetConfirmation
{
    UIViewController *presenter = self.presentedViewController ?: self;
    NSMutableDictionary *quota = QuotaLoadDictionary();
    double cellularUsed = [[quota objectForKey:HUDUserDefaultsKeyCellularQuotaUsedBytes] doubleValue];

    NSString *message = [NSString stringWithFormat:NSLocalizedString(@"Used %@ will be cleared.", @"DataQuotaReset"),
                         QuotaFormattedBytes(cellularUsed)];

    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"清零全部用量？"
                                                                             message:message
                                                                      preferredStyle:UIAlertControllerStyleAlert];

    __weak typeof(self) weakSelf = self;

    [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                                        style:UIAlertActionStyleCancel
                                                      handler:nil]];
    [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Reset", nil)
                                                        style:UIAlertActionStyleDestructive
                                                      handler:^(UIAlertAction *action) {
        NSMutableDictionary *quotaDictionary = QuotaLoadDictionary();
        [quotaDictionary setObject:@(0.0) forKey:HUDUserDefaultsKeyCellularQuotaUsedBytes];
        [quotaDictionary setObject:@(0.0) forKey:HUDUserDefaultsKeyCellularQuotaLastRaw];

        NSMutableDictionary *profiles = QuotaMutableWiFiProfiles(quotaDictionary);
        for (NSString *ssid in [profiles allKeys]) {
            NSDictionary *profile = [profiles objectForKey:ssid];
            NSMutableDictionary *newProfile = [profile mutableCopy];
            [newProfile setObject:@(0.0) forKey:@"used"];
            [profiles setObject:newProfile forKey:ssid];
        }

        QuotaSaveDictionary(quotaDictionary);
        notify_post(NOTIFY_RELOAD_HUD);

        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf refreshPresentedSettingsController:presenter];
    }]];

    [presenter presentViewController:alertController animated:YES completion:nil];
}

- (void)reloadModeButtonState
{
    HUDPresetPosition selectedMode = [self selectedModeForCurrentOrientation];
    BOOL isCentered = (selectedMode == HUDPresetPositionTopCenter || selectedMode == HUDPresetPositionTopCenterMost);
    BOOL isCenteredMost = (selectedMode == HUDPresetPositionTopCenterMost);
    [_topLeftButton setSelected:(selectedMode == HUDPresetPositionTopLeft)];
    [_topCenterButton setSelected:isCentered];
    [_topRightButton setSelected:(selectedMode == HUDPresetPositionTopRight)];
    UIImage *topCenterImage = (isCenteredMost ? [UIImage systemImageNamed:@"arrow.up.to.line"] : [UIImage systemImageNamed:@"arrow.up"]);
    [_topCenterButton setImage:topCenterImage forState:UIControlStateNormal];
}

- (void)tapAuthorLabel:(UITapGestureRecognizer *)sender
{
    if (_isRemoteHUDActive) {
        return;
    }
    NSString *repoURLString = @"https://trollspeed.app";
    NSURL *repoURL = [NSURL URLWithString:repoURLString];
    [[UIApplication sharedApplication] openURL:repoURL options:@{} completionHandler:nil];
}

- (void)tapTopLeftButton:(UIButton *)sender
{
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapTopLeftButton:%{public}@]", sender);
    [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopLeft];
    [self reloadModeButtonState];
}

- (void)tapTopRightButton:(UIButton *)sender
{
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapTopRightButton:%{public}@]", sender);
    [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopRight];
    [self reloadModeButtonState];
}

- (void)tapTopCenterButton:(UIButton *)sender
{
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapTopCenterButton:%{public}@]", sender);
    HUDPresetPosition selectedMode = [self selectedModeForCurrentOrientation];
    BOOL isCenteredMost = (selectedMode == HUDPresetPositionTopCenterMost);
    if (!sender.isSelected || !_supportsCenterMost) {
        [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopCenter];
        if (_supportsCenterMost) {
            [self presentTopCenterMostHints];
        }
    } else {
        if (isCenteredMost) {
            [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopCenter];
        } else {
            [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopCenterMost];
        }
    }
    [self reloadModeButtonState];
}

- (void)tapMainButton:(UIButton *)sender
{
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapMainButton:%{public}@]", sender);

    BOOL isNowEnabled = [self isHUDEnabled];
    [self setHUDEnabled:!isNowEnabled];
    isNowEnabled = !isNowEnabled;

    if (isNowEnabled)
    {
        dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);

        [_impactFeedbackGenerator prepare];
        int anyToken;
        __weak typeof(self) weakSelf = self;
        notify_register_dispatch(NOTIFY_LAUNCHED_HUD, &anyToken, dispatch_get_main_queue(), ^(int token) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            notify_cancel(token);
            [strongSelf->_impactFeedbackGenerator impactOccurred];
            dispatch_semaphore_signal(semaphore);
        });

        [self.backgroundView setUserInteractionEnabled:NO];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            intptr_t timedOut = dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)));
            dispatch_async(dispatch_get_main_queue(), ^{
                if (timedOut) {
                    log_error(OS_LOG_DEFAULT, "Timed out waiting for HUD to launch");
                }
                [self reloadMainButtonState];
                [self.backgroundView setUserInteractionEnabled:YES];
            });
        });
    }
    else
    {
        [self.backgroundView setUserInteractionEnabled:NO];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self reloadMainButtonState];
            [self.backgroundView setUserInteractionEnabled:YES];
        });
    }
}

- (void)tapSettingsButton:(UIButton *)sender
{
    if (![_mainButton isEnabled]) return;
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapSettingsButton:%{public}@]", sender);

    TSSettingsController *settingsViewController = [[TSSettingsController alloc] init];
    settingsViewController.delegate = self;
    settingsViewController.alreadyLaunched = _isRemoteHUDActive;

    SPLarkTransitioningDelegate *transitioningDelegate = [[SPLarkTransitioningDelegate alloc] init];
    settingsViewController.transitioningDelegate = transitioningDelegate;
    settingsViewController.modalPresentationStyle = UIModalPresentationCustom;
    settingsViewController.modalPresentationCapturesStatusBarAppearance = YES;
    [self presentViewController:settingsViewController animated:YES completion:nil];
}

- (void)verticalSizeClassUpdated
{
    UIUserInterfaceSizeClass verticalClass = self.traitCollection.verticalSizeClass;
    BOOL isPad = ([[UIDevice currentDevice] userInterfaceIdiom] == UIUserInterfaceIdiomPad);
    if (verticalClass == UIUserInterfaceSizeClassCompact) {
        CGFloat topConstant = _gTopButtonConstraintsConstantCompact;
        [_settingsButton setHidden:YES];
        [_authorLabelBottomConstraint setConstant:_gAuthorLabelBottomConstraintConstantCompact];
        [_topLeftConstraint setConstant:topConstant];
        [_topRightConstraint setConstant:topConstant];
        [_topCenterConstraint setConstant:topConstant];
    } else {
        CGFloat topConstant = isPad ? _gTopButtonConstraintsConstantRegularPad : _gTopButtonConstraintsConstantRegular;
        [_settingsButton setHidden:NO];
        [_authorLabelBottomConstraint setConstant:_gAuthorLabelBottomConstraintConstantRegular];
        [_topLeftConstraint setConstant:topConstant];
        [_topRightConstraint setConstant:topConstant];
        [_topCenterConstraint setConstant:topConstant];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection
{
    [self verticalSizeClassUpdated];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator
{
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];

    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
        [self reloadModeButtonState];
    } completion:nil];
}

@end
