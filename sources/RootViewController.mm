//
//  RootViewController.mm
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import <notify.h>
#import <unistd.h>
#import <dlfcn.h>
#import <stdlib.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreMotion/CoreMotion.h>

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
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    NSString *fallbackPath = [[NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) firstObject] stringByAppendingPathComponent:@"ch.xxtou.hudapp.quota.plist"];
    NSDictionary *fallback = [NSDictionary dictionaryWithContentsOfFile:fallbackPath];
    NSDictionary *dictionary = [NSDictionary dictionaryWithContentsOfFile:(HUD_QUOTA_PLIST_PATH)];
    if ([fallback isKindOfClass:[NSDictionary class]]) {
        [result addEntriesFromDictionary:fallback];
    }
    if ([dictionary isKindOfClass:[NSDictionary class]]) {
        [result addEntriesFromDictionary:dictionary];
    }

    /* The two physical plists can fall out of sync when the app writes one of
       them successfully and the other fails. A shallow add above would then let
       the stale file erase a Wi-Fi profile the newer file just got, which is the
       exact reason the HUD used to keep showing "4G网络" on a Wi-Fi connection.
       Merge the per-SSID profiles so every configured network survives. */
    NSMutableDictionary *mergedProfiles = [NSMutableDictionary dictionary];
    NSDictionary *fallbackProfiles = [fallback objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    NSDictionary *absoluteProfiles = [dictionary objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    if ([fallbackProfiles isKindOfClass:[NSDictionary class]]) {
        [mergedProfiles addEntriesFromDictionary:fallbackProfiles];
    }
    if ([absoluteProfiles isKindOfClass:[NSDictionary class]]) {
        [mergedProfiles addEntriesFromDictionary:absoluteProfiles];
    }
    if (mergedProfiles.count > 0) {
        [result setObject:mergedProfiles forKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    }
    return result;
}

static void QuotaSaveDictionary(NSDictionary *dictionary)
{
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dictionary
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:NULL];
    if (data) {
        [data writeToFile:(HUD_QUOTA_PLIST_PATH) atomically:YES];
        NSString *fallbackPath = [[NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) firstObject] stringByAppendingPathComponent:@"ch.xxtou.hudapp.quota.plist"];
        [data writeToFile:fallbackPath atomically:YES];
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

static NSString *QuotaFormattedToday(double bytes)
{
    return [NSString stringWithFormat:@"今日 %@", QuotaFormattedBytes(bytes)];
}

static NSString *QuotaFormattedPeriod(NSDate *start, NSDate *end)
{
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"MM/dd";
    });
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (start) {
        [parts addObject:[formatter stringFromDate:start]];
    }
    if (end) {
        [parts addObject:[formatter stringFromDate:end]];
    }
    if (parts.count == 0) {
        return nil;
    }
    return [NSString stringWithFormat:@"计量 %@", [parts componentsJoinedByString:@" - "]];
}

/* Parse a loosely-typed date ("MM/dd" or "yyyy-MM-dd") into a local-day NSDate. */
static NSDate *QuotaDateFromText(NSString *text)
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return nil;
    }
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.timeZone = [NSTimeZone localTimeZone];
    });
    formatter.dateFormat = @"MM/dd";
    NSDate *date = [formatter dateFromString:trimmed];
    if (!date) {
        formatter.dateFormat = @"yyyy-MM-dd";
        date = [formatter dateFromString:trimmed];
    }
    return date;
}

static NSString *QuotaFormattedShortDate(NSDate *date)
{
    if (!date) {
        return @"";
    }
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"MM/dd";
    });
    return [formatter stringFromDate:date];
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

/* On iOS 14+ CaptiveNetwork needs a location prompt the app never asked for, so
   it almost always returns nil. MobileWiFi (private framework) does not need one
   and is available in the no-sandbox TrollStore build; it is loaded defensively
   so a missing symbol simply falls through instead of crashing. */
static NSString *QuotaReadCurrentWiFiSSIDViaMobileWiFi(void)
{
    @try {
        typedef void *(*WiFiManagerCreateFunc)(CFAllocatorRef, int);
        typedef CFDictionaryRef (*WiFiCopyNetworkFunc)(void *);
        static WiFiManagerCreateFunc createManager = NULL;
        static WiFiCopyNetworkFunc copyNetwork = NULL;
        static void *manager = NULL;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            void *handle = dlopen("/System/Library/PrivateFrameworks/MobileWiFi.framework/MobileWiFi", RTLD_LAZY);
            if (handle) {
                createManager = (WiFiManagerCreateFunc)dlsym(handle, "WiFiManagerClientCreate");
                copyNetwork = (WiFiCopyNetworkFunc)dlsym(handle, "WiFiManagerClientCopyCurrentNetwork");
                if (createManager) {
                    manager = createManager(kCFAllocatorDefault, 0);
                }
            }
        });
        if (!copyNetwork || !manager) {
            return nil;
        }
        CFDictionaryRef info = copyNetwork(manager);
        if (!info) {
            return nil;
        }
        id ssid = [(__bridge NSDictionary *)info objectForKey:@"SSID_STR"];
        if (![ssid isKindOfClass:[NSString class]] || [ssid length] == 0) {
            ssid = [(__bridge NSDictionary *)info objectForKey:@"SSID"];
        }
        NSString *name = [ssid isKindOfClass:[NSString class]] ? [ssid copy] : nil;
        if (info) {
            CFRelease(info);
        }
        return name.length > 0 ? [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

/* Combined SSID lookup: MobileWiFi first (no prompt), then CaptiveNetwork. */
static NSString *QuotaCurrentWiFiSSIDBestEffort(void)
{
    NSString *ssid = QuotaReadCurrentWiFiSSIDViaMobileWiFi();
    if (ssid.length == 0) {
        ssid = QuotaReadCurrentWiFiSSID();
    }
    return ssid;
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

#pragma mark - Home quota cards

/* Green liquid surface that fills a card from the bottom: the height is the
   remaining quota, the sloshing amplitude follows how hard the phone is moved. */
@interface TSLiquidFillView : UIView
@property (nonatomic, assign) double level;
@property (nonatomic, assign) double displayedLevel;
@property (nonatomic, assign) CGFloat phase;
@property (nonatomic, assign) CGFloat amplitude;
@property (nonatomic, assign) CGFloat tilt;
@property (nonatomic, strong) NSArray<NSDictionary *> *bubbles;
@end

@implementation TSLiquidFillView

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = NO;
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.amplitude = 1.6;
        self.bubbles = [TSLiquidFillView makeRandomBubbles];
    }
    return self;
}

/* Random per-view bubble table: each bubble gets its own start X, rise speed,
   size, growth and opacity so the stream looks irregular instead of looped. */
+ (NSArray<NSDictionary *> *)makeRandomBubbles
{
    NSMutableArray<NSDictionary *> *bubbles = [NSMutableArray array];
    NSInteger count = 7;
    for (NSInteger index = 0; index < count; index++) {
        double x = 0.08 + (arc4random_uniform(850) / 1000.0);
        double speed = 0.08 + (arc4random_uniform(120) / 1000.0);
        double offset = (arc4random_uniform(1000) / 1000.0);
        double baseRadius = 1.4 + (arc4random_uniform(28) / 10.0);
        double growth = 2.0 + (arc4random_uniform(40) / 10.0);
        double alpha = 0.30 + (arc4random_uniform(35) / 100.0);
        [bubbles addObject:@{
            @"x": @(x),
            @"speed": @(speed),
            @"offset": @(offset),
            @"baseRadius": @(baseRadius),
            @"growth": @(growth),
            @"alpha": @(alpha),
        }];
    }
    return bubbles;
}

- (void)drawRect:(CGRect)rect
{
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    if (w <= 1.0 || h <= 1.0) {
        return;
    }

    double level = MIN(MAX(self.displayedLevel, 0.0), 1.0);
    CGFloat baseY = h * (CGFloat)(1.0 - level);
    CGFloat amp = MAX(self.amplitude, 0.6);

    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(0, h)];
    [path addLineToPoint:CGPointMake(0, baseY)];

    NSInteger steps = (NSInteger)(w / 4.0) + 2;
    for (NSInteger index = 0; index <= steps; index++) {
        CGFloat x = w * (CGFloat)index / (CGFloat)steps;
        CGFloat y = baseY
                  + sinf((float)(x / 24.0 + self.phase)) * amp
                  + sinf((float)(x / 9.0 - self.phase * 1.35)) * amp * 0.45;
        /* Tilting the phone slants the surface, as real liquid would. */
        y += self.tilt * amp * 1.8 * ((x / w) - 0.5) * 2.0;
        [path addLineToPoint:CGPointMake(x, y)];
    }

    [path addLineToPoint:CGPointMake(w, h)];
    [path closePath];

    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) {
        return;
    }

    CGContextSaveGState(context);
    [path addClip];

    CGGradientRef gradient = CGGradientCreateWithColors(NULL,
        (__bridge CFArrayRef)@[ (__bridge id)[UIColor colorWithRed:0.22 green:0.92 blue:0.52 alpha:0.95].CGColor,
                                (__bridge id)[UIColor colorWithRed:0.03 green:0.60 blue:0.34 alpha:0.95].CGColor ],
        (CGFloat[]){ 0.0, 1.0 });
    CGContextDrawLinearGradient(context, gradient, CGPointMake(0, baseY), CGPointMake(0, h), 0);
    CGGradientRelease(gradient);

    /* Rising bubbles: every bubble comes from its own random spot and rises at its
       own speed, growing and fading as it climbs. The clip path keeps them inside
       the liquid so the surface never shows a bubble above it. */
    CGFloat liquidHeight = MAX(h - baseY, 1.0);
    for (NSDictionary *bubble in self.bubbles) {
        double speed = [bubble[@"speed"] doubleValue];
        double offset = [bubble[@"offset"] doubleValue];
        CGFloat t = (CGFloat)self.phase * (CGFloat)speed + (CGFloat)offset;
        t -= floorf((float)t);

        CGFloat baseX = (CGFloat)[bubble[@"x"] doubleValue];
        CGFloat drift = sinf((float)(self.phase * 0.7 + offset * (CGFloat)(2 * M_PI))) * 0.025;
        CGFloat bubbleX = w * (baseX + drift);
        CGFloat bubbleY = h - liquidHeight * t;
        CGFloat radius = (CGFloat)[bubble[@"baseRadius"] doubleValue] + t * (CGFloat)[bubble[@"growth"] doubleValue];
        CGFloat alpha = (CGFloat)[bubble[@"alpha"] doubleValue] * (1.0 - t) + 0.06;

        CGRect bubbleRect = CGRectMake(bubbleX - radius, bubbleY - radius, radius * 2.0, radius * 2.0);
        CGContextSetFillColorWithColor(context, [UIColor colorWithWhite:1.0 alpha:alpha].CGColor);
        CGContextFillEllipseInRect(context, bubbleRect);
    }

    CGContextRestoreGState(context);
}

@end

@interface TSLiquidQuotaCard : UIView

@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UILabel *todayLabel;
@property (nonatomic, strong) UILabel *periodLabel;
@property (nonatomic, strong) TSLiquidFillView *fillView;
@property (nonatomic, assign) double level;
@property (nonatomic, assign) double displayedLevel;
@property (nonatomic, assign) CGFloat phase;
@property (nonatomic, assign) CGFloat shake;
@property (nonatomic, assign) CGFloat tilt;

- (instancetype)initWithTitle:(NSString *)title;
- (void)updateLevel:(double)level value:(NSString *)value detail:(NSString *)detail today:(NSString *)today period:(NSString *)period;
- (void)stepAnimation;

@end

@implementation TSLiquidQuotaCard

- (instancetype)initWithTitle:(NSString *)title
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        self.layer.cornerRadius = 18.0;
        self.layer.masksToBounds = YES;

        _fillView = [[TSLiquidFillView alloc] initWithFrame:CGRectZero];
        _fillView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_fillView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.text = title;
        _titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        _titleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.85];
        [self addSubview:_titleLabel];

        _valueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _valueLabel.text = @"--";
        _valueLabel.font = [UIFont boldSystemFontOfSize:22.0];
        _valueLabel.textColor = [UIColor whiteColor];
        _valueLabel.adjustsFontSizeToFitWidth = YES;
        _valueLabel.minimumScaleFactor = 0.6;
        [self addSubview:_valueLabel];

        _detailLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _detailLabel.text = @"";
        _detailLabel.font = [UIFont systemFontOfSize:11.0];
        _detailLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.75];
        [self addSubview:_detailLabel];

        _todayLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _todayLabel.text = @"";
        _todayLabel.font = [UIFont systemFontOfSize:11.0];
        _todayLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.85];
        [self addSubview:_todayLabel];

        _periodLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _periodLabel.text = @"";
        _periodLabel.font = [UIFont systemFontOfSize:10.0];
        _periodLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        [self addSubview:_periodLabel];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    _fillView.frame = self.bounds;
    _titleLabel.frame = CGRectMake(14.0, 12.0, width - 28.0, 16.0);
    _valueLabel.frame = CGRectMake(14.0, 29.0, width - 28.0, 25.0);
    _todayLabel.frame = CGRectMake(14.0, 55.0, width - 28.0, 14.0);
    _periodLabel.frame = CGRectMake(14.0, 71.0, width - 28.0, 13.0);
    _detailLabel.frame = CGRectMake(14.0, CGRectGetHeight(self.bounds) - 24.0, width - 28.0, 14.0);
}

- (void)updateLevel:(double)level value:(NSString *)value detail:(NSString *)detail today:(NSString *)today period:(NSString *)period
{
    self.level = MIN(MAX(level, 0.0), 1.0);
    self.valueLabel.text = value;
    self.detailLabel.text = detail;
    self.todayLabel.text = today ?: @"";
    self.periodLabel.text = period ?: @"";
}

- (void)stepAnimation
{
    double difference = self.level - self.displayedLevel;
    if (fabs(difference) > 0.0004) {
        self.displayedLevel += difference * 0.10;
    } else {
        self.displayedLevel = self.level;
    }

    /* Idle ripple is gentle; shaking the phone adds amplitude and speed. */
    CGFloat shake = MIN(MAX(self.shake, 0.0), 1.0);
    self.phase += 0.045 + shake * 0.30;
    if (self.phase > (CGFloat)(2 * M_PI)) {
        self.phase -= (CGFloat)(2 * M_PI);
    }

    self.fillView.displayedLevel = self.displayedLevel;
    self.fillView.phase = self.phase;
    self.fillView.amplitude = 1.4 + shake * 9.0;
    self.fillView.tilt = self.tilt * (0.35 + shake);
    [self.fillView setNeedsDisplay];
}

@end

@interface RootViewController ()
- (void)refreshQuotaCards;
- (void)startLiquidAnimation;
- (void)stopLiquidAnimation;
- (void)stepLiquidAnimation;
- (void)presentCellularQuotaEditor;
- (void)presentCellularCardActions;
- (void)presentCellularUsedEditor;
- (void)presentCellularDateEditorForStart:(BOOL)isStart;
- (void)presentWiFiUsedEditorForSSID:(NSString *)ssid;
- (void)presentWiFiDateEditorForSSID:(NSString *)ssid isStart:(BOOL)isStart;
- (void)presentWiFiQuotaManagement;
@end

@implementation RootViewController {
    NSMutableDictionary *_userDefaults;
    MainButton *_mainButton;
    TSLiquidQuotaCard *_cellularCard;
    TSLiquidQuotaCard *_wifiCard;
    CMMotionManager *_motionManager;
    CADisplayLink *_liquidDisplayLink;
    NSTimer *_quotaRefreshTimer;
    CGFloat _shakeEnergy;
    CGFloat _tiltValue;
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
    TSSettingsController *_settingsController;
    BOOL _pendingWiFiSettingsChoice;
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
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handleAppReturnedFromSettings:) name:UIApplicationDidBecomeActiveNotification object:nil];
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

    UILayoutGuide *safeArea = self.backgroundView.safeAreaLayoutGuide;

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
    _mainButton.hidden = YES;

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = NSLocalizedString(@"多功能网速悬浮", @"Home title");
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
        [titleLabel.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:56.0],
        [titleLabel.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [subtitleLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:8.0],
        [subtitleLabel.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_mainButton.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
    ]];

    _settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_settingsButton setTintColor:[UIColor whiteColor]];
    [_settingsButton setImage:[UIImage systemImageNamed:@"gear"] forState:UIControlStateNormal];
    _settingsButton.hidden = YES;
    _settingsButton.userInteractionEnabled = NO;
    [self.backgroundView addSubview:_settingsButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration tintedButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_settingsButton setConfiguration:config];
    }
    [_settingsButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    _settingsButton.hidden = YES;
    [NSLayoutConstraint activateConstraints:@[
        [_settingsButton.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:16.0f],
        [_settingsButton.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor constant:-20.0f],
        [_settingsButton.widthAnchor constraintEqualToConstant:40.0f],
        [_settingsButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    _authorLabel = [[UILabel alloc] init];
    [_authorLabel setNumberOfLines:0];
    [_authorLabel setTextAlignment:NSTextAlignmentCenter];
    [_authorLabel setTextColor:[UIColor whiteColor]];
    [_authorLabel setFont:[UIFont systemFontOfSize:14.0]];
    [_authorLabel sizeToFit];
    _authorLabel.hidden = YES;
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

    _cellularCard = [[TSLiquidQuotaCard alloc] initWithTitle:@"4G 流量"];
    _cellularCard.translatesAutoresizingMaskIntoConstraints = NO;
    _cellularCard.userInteractionEnabled = YES;
    [_cellularCard addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapCellularCard:)]];
    [self.backgroundView addSubview:_cellularCard];

    _wifiCard = [[TSLiquidQuotaCard alloc] initWithTitle:@"WiFi 用量"];
    _wifiCard.translatesAutoresizingMaskIntoConstraints = NO;
    _wifiCard.userInteractionEnabled = YES;
    [_wifiCard addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapWiFiCard:)]];
    [self.backgroundView addSubview:_wifiCard];

    [NSLayoutConstraint activateConstraints:@[
        [_cellularCard.topAnchor constraintEqualToAnchor:subtitleLabel.bottomAnchor constant:22.0],
        [_cellularCard.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor constant:16.0],
        [_cellularCard.heightAnchor constraintEqualToConstant:150.0],
        [_wifiCard.topAnchor constraintEqualToAnchor:_cellularCard.topAnchor],
        [_wifiCard.heightAnchor constraintEqualToAnchor:_cellularCard.heightAnchor],
        [_wifiCard.leadingAnchor constraintEqualToAnchor:_cellularCard.trailingAnchor constant:12.0],
        [_wifiCard.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor constant:-16.0],
        [_wifiCard.widthAnchor constraintEqualToAnchor:_cellularCard.widthAnchor],
    ]];

    _settingsController = [[TSSettingsController alloc] init];
    _settingsController.delegate = self;
    _settingsController.alreadyLaunched = _isRemoteHUDActive;
    [self addChildViewController:_settingsController];
    _settingsController.view.translatesAutoresizingMaskIntoConstraints = NO;
    _settingsController.view.backgroundColor = [UIColor clearColor];
    [self.backgroundView addSubview:_settingsController.view];
    [_settingsController hideEmbeddedChrome];
    [_settingsController didMoveToParentViewController:self];

    [NSLayoutConstraint activateConstraints:@[
        [_settingsController.view.topAnchor constraintEqualToAnchor:_cellularCard.bottomAnchor constant:20.0],
        [_settingsController.view.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor constant:0.0],
        [_settingsController.view.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor constant:0.0],
        [_settingsController.view.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor constant:-16.0],
    ]];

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
    [self refreshQuotaCards];
    [self startLiquidAnimation];
    if (!_quotaRefreshTimer) {
        _quotaRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                                                             target:self
                                                           selector:@selector(refreshQuotaCards)
                                                           userInfo:nil
                                                            repeats:YES];
    }
    [self toggleHUDAfterLaunch];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_quotaRefreshTimer invalidate];
    _quotaRefreshTimer = nil;
    [self stopLiquidAnimation];
}

- (void)dealloc {
    [_quotaRefreshTimer invalidate];
    [_liquidDisplayLink invalidate];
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

- (void)handleAppReturnedFromSettings:(NSNotification *)notification
{
    if (!_pendingWiFiSettingsChoice) {
        return;
    }
    _pendingWiFiSettingsChoice = NO;

    NSString *ssid = QuotaTrimmedSSID(QuotaCurrentWiFiSSIDBestEffort());
    if (ssid.length == 0) {
        return;
    }

    NSMutableDictionary *quota = QuotaLoadDictionary();
    NSDictionary *profiles = [quota objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    if (![profiles isKindOfClass:[NSDictionary class]] || ![profiles objectForKey:ssid]) {
        [self presentWiFiQuotaEditorForSSID:ssid];
    } else {
        [self refreshPresentedSettingsController:self];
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
    /* The shake-driven developer alert is removed on purpose: shaking the app
       must not bring up the debug panel anymore. */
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

        creditsAttributedString = [[NSAttributedString alloc] init];
    });

    __weak typeof(self) weakSelf = self;
    [UIView transitionWithView:self.backgroundView duration:HUD_TRANSITION_DURATION options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf->_mainButton setTitle:(strongSelf->_isRemoteHUDActive ? NSLocalizedString(@"Exit HUD", nil) : NSLocalizedString(@"Open HUD", nil)) forState:UIControlStateNormal];
        [strongSelf->_authorLabel setAttributedText:(strongSelf->_isRemoteHUDActive ? hintAttributedString : creditsAttributedString)];
        if (strongSelf->_settingsController) {
            strongSelf->_settingsController.alreadyLaunched = strongSelf->_isRemoteHUDActive;
            [strongSelf->_settingsController refreshAll];
        }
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
    if ([key isEqualToString:@"hudSwitch"]) {
        return [self isHUDEnabled];
    }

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
    if ([key isEqualToString:@"hudSwitch"])
    {
        [self tapMainButton:_mainButton];
        return;
    }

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

    if ([key isEqualToString:@"clearAllData"])
    {
        [self presentClearAllDataConfirmation];
        return;
    }

    if ([key isEqualToString:HUDUserDefaultsKeyUsesBitrate])
    {
        [self presentBitrateChooser];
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
        if (self->_settingsController) {
            [self->_settingsController refreshAll];
        }
        [self refreshQuotaCards];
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

- (void)presentCellularCardActions
{
    UIViewController *presenter = self.presentedViewController ?: self;
    NSMutableDictionary *quota = QuotaLoadDictionary();
    double used = [[quota objectForKey:HUDUserDefaultsKeyCellularQuotaUsedBytes] doubleValue];
    id start = [quota objectForKey:HUDUserDefaultsKeyCellularQuotaStartDate];
    id end = [quota objectForKey:HUDUserDefaultsKeyCellularQuotaEndDate];
    NSString *startText = ([start isKindOfClass:[NSDate class]] ? QuotaFormattedShortDate((NSDate *)start) : @"");
    NSString *endText = ([end isKindOfClass:[NSDate class]] ? QuotaFormattedShortDate((NSDate *)end) : @"");

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"4G 流量"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"设置可用流量"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf presentCellularQuotaEditor];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"设置已用量（当前 %@）", QuotaFormattedBytes(used)]
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf presentCellularUsedEditor];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:(startText.length > 0 ? [NSString stringWithFormat:@"开始计量日（%@）", startText] : @"设置开始计量日")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf presentCellularDateEditorForStart:YES];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:(endText.length > 0 ? [NSString stringWithFormat:@"结束计量日（%@）", endText] : @"设置结束计量日")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf presentCellularDateEditorForStart:NO];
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

- (void)presentCellularUsedEditor
{
    NSMutableDictionary *quota = QuotaLoadDictionary();
    double used = [[quota objectForKey:HUDUserDefaultsKeyCellularQuotaUsedBytes] doubleValue];
    NSString *currentText = used > 0 ? [NSString stringWithFormat:@"%.2f", used / _gQuotaGigabyte] : @"";
    [self presentQuotaAmountEditorWithTitle:@"4G 已用量"
                                    message:@"手动填已用了多少 GB，用于修正统计。"
                                currentText:currentText
                                 completion:^(double gigabytes) {
        NSMutableDictionary *dictionary = QuotaLoadDictionary();
        [dictionary setObject:@(gigabytes * _gQuotaGigabyte) forKey:HUDUserDefaultsKeyCellularQuotaUsedBytes];
        QuotaSaveDictionary(dictionary);
        notify_post(NOTIFY_RELOAD_HUD);
    }];
}

- (void)presentCellularDateEditorForStart:(BOOL)isStart
{
    UIViewController *presenter = self.presentedViewController ?: self;
    NSMutableDictionary *quota = QuotaLoadDictionary();
    NSString *key = isStart ? HUDUserDefaultsKeyCellularQuotaStartDate : HUDUserDefaultsKeyCellularQuotaEndDate;
    id existing = [quota objectForKey:key];
    NSString *current = ([existing isKindOfClass:[NSDate class]] ? QuotaFormattedShortDate((NSDate *)existing) : @"");

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:(isStart ? @"开始计量日" : @"结束计量日")
                                                                   message:@"格式 MM/dd，例如 12/01。留空表示不设置。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"MM/dd";
        textField.text = current;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Save", nil)
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        NSString *text = alert.textFields.firstObject.text ?: @"";
        NSDate *date = QuotaDateFromText(text);
        NSMutableDictionary *dictionary = QuotaLoadDictionary();
        if (date) {
            [dictionary setObject:date forKey:key];
        } else {
            [dictionary removeObjectForKey:key];
        }
        QuotaSaveDictionary(dictionary);
        [self refreshQuotaCards];
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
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
            /* Publish the typed name as the current Wi-Fi too. The HUD often cannot
               read the SSID itself (CaptiveNetwork needs a location prompt), so this
               is the one reliable hint it can use to light the Wi-Fi tank. */
            [dictionary setObject:profileKey forKey:HUDUserDefaultsKeyCurrentWifiSSID];
        } else {
            [allProfiles removeObjectForKey:profileKey];
            NSString *published = [dictionary objectForKey:HUDUserDefaultsKeyCurrentWifiSSID];
            if ([published isKindOfClass:[NSString class]] && [published isEqualToString:profileKey]) {
                [dictionary removeObjectForKey:HUDUserDefaultsKeyCurrentWifiSSID];
            }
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
    [sheet addAction:[UIAlertAction actionWithTitle:@"设置已用量"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf presentWiFiUsedEditorForSSID:ssid];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"设置开始计量日"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf presentWiFiDateEditorForSSID:ssid isStart:YES];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"设置结束计量日"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf presentWiFiDateEditorForSSID:ssid isStart:NO];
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

- (void)presentWiFiUsedEditorForSSID:(NSString *)ssid
{
    NSMutableDictionary *quota = QuotaLoadDictionary();
    NSDictionary *profiles = [quota objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    NSDictionary *profile = [profiles isKindOfClass:[NSDictionary class]] ? [profiles objectForKey:ssid] : nil;
    double used = [[profile objectForKey:@"used"] doubleValue];
    NSString *currentText = used > 0 ? [NSString stringWithFormat:@"%.2f", used / _gQuotaGigabyte] : @"";
    [self presentQuotaAmountEditorWithTitle:@"WiFi 已用量"
                                    message:[NSString stringWithFormat:@"手动填「%@」已用了多少 GB。", ssid]
                                currentText:currentText
                                 completion:^(double gigabytes) {
        NSMutableDictionary *dictionary = QuotaLoadDictionary();
        NSMutableDictionary *allProfiles = QuotaMutableWiFiProfiles(dictionary);
        NSDictionary *oldProfile = [allProfiles objectForKey:ssid];
        if (oldProfile) {
            NSMutableDictionary *newProfile = [oldProfile mutableCopy];
            [newProfile setObject:@(gigabytes * _gQuotaGigabyte) forKey:@"used"];
            [allProfiles setObject:newProfile forKey:ssid];
            [dictionary setObject:allProfiles forKey:HUDUserDefaultsKeyWifiQuotaProfiles];
            QuotaSaveDictionary(dictionary);
            notify_post(NOTIFY_RELOAD_HUD);
        }
    }];
}

- (void)presentWiFiDateEditorForSSID:(NSString *)ssid isStart:(BOOL)isStart
{
    UIViewController *presenter = self.presentedViewController ?: self;
    NSMutableDictionary *quota = QuotaLoadDictionary();
    NSDictionary *profiles = [quota objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    NSDictionary *profile = [profiles isKindOfClass:[NSDictionary class]] ? [profiles objectForKey:ssid] : nil;
    id existing = [profile objectForKey:(isStart ? @"startDate" : @"endDate")];
    NSString *current = ([existing isKindOfClass:[NSDate class]] ? QuotaFormattedShortDate((NSDate *)existing) : @"");

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:(isStart ? @"开始计量日" : @"结束计量日")
                                                                   message:@"格式 MM/dd，例如 12/01。留空表示不设置。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"MM/dd";
        textField.text = current;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Save", nil)
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        NSString *text = alert.textFields.firstObject.text ?: @"";
        NSDate *date = QuotaDateFromText(text);
        NSMutableDictionary *dictionary = QuotaLoadDictionary();
        NSMutableDictionary *allProfiles = QuotaMutableWiFiProfiles(dictionary);
        NSDictionary *oldProfile = [allProfiles objectForKey:ssid];
        if (oldProfile) {
            NSMutableDictionary *newProfile = [oldProfile mutableCopy];
            if (date) {
                [newProfile setObject:date forKey:(isStart ? @"startDate" : @"endDate")];
            } else {
                [newProfile removeObjectForKey:(isStart ? @"startDate" : @"endDate")];
            }
            [allProfiles setObject:newProfile forKey:ssid];
            [dictionary setObject:allProfiles forKey:HUDUserDefaultsKeyWifiQuotaProfiles];
            QuotaSaveDictionary(dictionary);
        }
        [self refreshQuotaCards];
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)presentWiFiQuotaManagement
{
    UIViewController *presenter = self.presentedViewController ?: self;
    NSMutableDictionary *quota = QuotaLoadDictionary();
    NSDictionary *profiles = [quota objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    if (![profiles isKindOfClass:[NSDictionary class]]) {
        profiles = @{};
    }
    NSString *currentSSID = QuotaTrimmedSSID(QuotaCurrentWiFiSSIDBestEffort() ?: [quota objectForKey:HUDUserDefaultsKeyCurrentWifiSSID]);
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
        __strong typeof(weakSelf) strongSelf = weakSelf;
        strongSelf->_pendingWiFiSettingsChoice = YES;
        NSArray<NSString *> *candidateURLs = @[@"App-Prefs:root=WIFI", @"prefs:root=WIFI", @"App-Prefs:WIFI"];
        for (NSString *candidate in candidateURLs) {
            NSURL *settingsURL = [NSURL URLWithString:candidate];
            if (settingsURL && [[UIApplication sharedApplication] canOpenURL:settingsURL]) {
                [[UIApplication sharedApplication] openURL:settingsURL options:@{} completionHandler:nil];
                break;
            }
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

- (void)presentClearAllDataConfirmation
{
    UIViewController *presenter = self.presentedViewController ?: self;

    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"清空全部数据？"
                                                                             message:@"将删除 4G/WiFi 配额、已用量与全部 WiFi 设置，此操作不可恢复。"
                                                                      preferredStyle:UIAlertControllerStyleAlert];

    __weak typeof(self) weakSelf = self;

    [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                                        style:UIAlertActionStyleCancel
                                                      handler:nil]];
    [alertController addAction:[UIAlertAction actionWithTitle:@"清空"
                                                        style:UIAlertActionStyleDestructive
                                                      handler:^(UIAlertAction *action) {
        NSMutableDictionary *empty = [NSMutableDictionary dictionary];
        [empty setObject:@(NO) forKey:HUDUserDefaultsKeyUsesDataQuota];
        QuotaSaveDictionary(empty);
        notify_post(NOTIFY_RELOAD_HUD);

        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf refreshPresentedSettingsController:presenter];
    }]];

    [presenter presentViewController:alertController animated:YES completion:nil];
}

- (void)presentBitrateChooser
{
    UIViewController *presenter = self.presentedViewController ?: self;
    BOOL bitrate = [self usesBitrate];

    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"单位"
                                                                             message:nil
                                                                      preferredStyle:UIAlertControllerStyleActionSheet];

    __weak typeof(self) weakSelf = self;

    [alertController addAction:[UIAlertAction actionWithTitle:(bitrate ? @"✓ b/s" : @"b/s")
                                                        style:UIAlertActionStyleDefault
                                                      handler:^(UIAlertAction *action) {
        [weakSelf setUsesBitrate:YES];
        [weakSelf refreshPresentedSettingsController:presenter];
    }]];
    [alertController addAction:[UIAlertAction actionWithTitle:(!bitrate ? @"✓ B/s" : @"B/s")
                                                        style:UIAlertActionStyleDefault
                                                      handler:^(UIAlertAction *action) {
        [weakSelf setUsesBitrate:NO];
        [weakSelf refreshPresentedSettingsController:presenter];
    }]];
    [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                                        style:UIAlertActionStyleCancel
                                                      handler:nil]];

    [presenter presentViewController:alertController animated:YES completion:nil];
}

#pragma mark - Home quota cards

- (void)refreshQuotaCards
{
    NSMutableDictionary *quota = QuotaLoadDictionary();

    double cellularTotal = [[quota objectForKey:HUDUserDefaultsKeyCellularQuotaTotalBytes] doubleValue];
    double cellularUsed = [[quota objectForKey:HUDUserDefaultsKeyCellularQuotaUsedBytes] doubleValue];
    double cellularTodayUsed = [[quota objectForKey:HUDUserDefaultsKeyCellularQuotaTodayUsedBytes] doubleValue];
    id cellularStart = [quota objectForKey:HUDUserDefaultsKeyCellularQuotaStartDate];
    id cellularEnd = [quota objectForKey:HUDUserDefaultsKeyCellularQuotaEndDate];
    NSDate *cellularStartDate = [cellularStart isKindOfClass:[NSDate class]] ? cellularStart : nil;
    NSDate *cellularEndDate = [cellularEnd isKindOfClass:[NSDate class]] ? cellularEnd : nil;
    if (cellularTotal > 0) {
        double remaining = MAX(cellularTotal - cellularUsed, 0.0);
        [_cellularCard updateLevel:(remaining / cellularTotal)
                             value:QuotaFormattedBytes(remaining)
                            detail:[NSString stringWithFormat:@"已用 %@ / 共 %@",
                                    QuotaFormattedBytes(cellularUsed), QuotaFormattedBytes(cellularTotal)]
                             today:QuotaFormattedToday(cellularTodayUsed)
                            period:QuotaFormattedPeriod(cellularStartDate, cellularEndDate)];
    } else {
        [_cellularCard updateLevel:0.0 value:@"未设置" detail:@"点此设置 4G 可用流量" today:@"" period:nil];
    }

    NSDictionary *profiles = [quota objectForKey:HUDUserDefaultsKeyWifiQuotaProfiles];
    double wifiTotal = 0.0;
    double wifiUsed = 0.0;
    double wifiTodayUsed = 0.0;
    NSInteger wifiCount = 0;
    if ([profiles isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in profiles) {
            NSDictionary *profile = [profiles objectForKey:key];
            double total = [[profile objectForKey:@"total"] doubleValue];
            if (total <= 0.0) {
                continue;
            }
            wifiCount++;
            wifiTotal += total;
            wifiUsed += [[profile objectForKey:@"used"] doubleValue];
            wifiTodayUsed += [[profile objectForKey:@"todayUsed"] doubleValue];
        }
    }

    if (wifiTotal > 0) {
        double remaining = MAX(wifiTotal - wifiUsed, 0.0);
        [_wifiCard updateLevel:(remaining / wifiTotal)
                         value:QuotaFormattedBytes(remaining)
                        detail:[NSString stringWithFormat:@"%ld 个 WiFi · 已用 %@",
                                (long)wifiCount, QuotaFormattedBytes(wifiUsed)]
                         today:QuotaFormattedToday(wifiTodayUsed)
                        period:nil];
    } else {
        [_wifiCard updateLevel:0.0 value:@"未设置" detail:@"点此为 WiFi 设置可用量" today:@"" period:nil];
    }
}

- (void)tapCellularCard:(UITapGestureRecognizer *)sender
{
    [self presentCellularCardActions];
}

- (void)tapWiFiCard:(UITapGestureRecognizer *)sender
{
    [self presentWiFiQuotaManagement];
}

- (void)startLiquidAnimation
{
    if (!_liquidDisplayLink) {
        _liquidDisplayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(stepLiquidAnimation)];
        _liquidDisplayLink.preferredFramesPerSecond = 30;
        [_liquidDisplayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }

    if (!_motionManager) {
        _motionManager = [[CMMotionManager alloc] init];
    }
    if (_motionManager.deviceMotionAvailable && !_motionManager.deviceMotionActive) {
        _motionManager.deviceMotionUpdateInterval = 1.0 / 40.0;
        __weak typeof(self) weakSelf = self;
        [_motionManager startDeviceMotionUpdatesToQueue:[NSOperationQueue mainQueue]
                                           withHandler:^(CMDeviceMotion * _Nullable motion, NSError * _Nullable error) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || !motion) {
                return;
            }
            CMAcceleration acceleration = motion.userAcceleration;
            CGFloat magnitude = sqrt(acceleration.x * acceleration.x +
                                     acceleration.y * acceleration.y +
                                     acceleration.z * acceleration.z);
            CGFloat energy = MIN(magnitude * 0.9, 1.0);
            strongSelf->_shakeEnergy = MAX(energy, strongSelf->_shakeEnergy * 0.90);
            strongSelf->_tiltValue = (CGFloat)motion.gravity.x;
        }];
    }
}

- (void)stopLiquidAnimation
{
    [_liquidDisplayLink invalidate];
    _liquidDisplayLink = nil;
    if (_motionManager && _motionManager.deviceMotionActive) {
        [_motionManager stopDeviceMotionUpdates];
    }
}

- (void)stepLiquidAnimation
{
    CGFloat shake = _shakeEnergy;
    _cellularCard.shake = shake;
    _cellularCard.tilt = _tiltValue;
    [_cellularCard stepAnimation];

    _wifiCard.shake = shake;
    _wifiCard.tilt = _tiltValue;
    [_wifiCard stepAnimation];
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
        [_settingsButton setHidden:YES];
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
