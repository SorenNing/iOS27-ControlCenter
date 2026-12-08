#import "CC27MediaCardView.h"
#import "CC27Assets.h"
#import <AVKit/AVKit.h>
#import <objc/message.h>
#include <dlfcn.h>

// MediaRemote dynamic symbols (loaded safely via dlsym — zero hard link risk)
typedef void (*MRGetNowPlayingInfoFn)(dispatch_queue_t queue, void (^completion)(CFDictionaryRef info));
typedef void (*MRGetIsPlayingFn)(dispatch_queue_t queue, void (^completion)(Boolean isPlaying));
typedef Boolean (*MRSendCommandFn)(uint32_t command, CFDictionaryRef _Nullable options);
typedef void (*MRSetElapsedFn)(double elapsed);

static constexpr uint32_t kCC27MRCommandTogglePlayPause = 2;
static constexpr uint32_t kCC27MRCommandNextTrack       = 4;
static constexpr uint32_t kCC27MRCommandPreviousTrack   = 5;

// Forward declarations
static void * _Nullable CC27MediaRemoteHandle(void);
static void CC27SendMediaRemoteCommand(uint32_t cmd);
static void CC27SetMediaElapsed(double seconds);
static float CC27ReadSystemVolume(void);
static void CC27WriteSystemVolume(float volume);
static NSString *CC27FormatTimeSeconds(double seconds);

static void *CC27MediaRemoteHandle(void) {
    static void *sHandle = nullptr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sHandle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    });
    return sHandle;
}

static void CC27SendMediaRemoteCommand(uint32_t cmd) {
    void *h = CC27MediaRemoteHandle();
    if (!h) return;
    MRSendCommandFn fn = (MRSendCommandFn)dlsym(h, "MRMediaRemoteSendCommand");
    if (fn) {
        fn(cmd, nullptr);
    }
}

static void CC27SetMediaElapsed(double seconds) {
    void *h = CC27MediaRemoteHandle();
    if (!h) return;
    MRSetElapsedFn fn = (MRSetElapsedFn)dlsym(h, "MRMediaRemoteSetElapsedTime");
    if (fn) {
        fn(seconds);
    }
}

static float CC27ReadSystemVolume(void) {
    Class cls = NSClassFromString(@"AVSystemController");
    SEL sharedSel = NSSelectorFromString(@"sharedAVSystemController");
    if (cls && [cls respondsToSelector:sharedSel]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
        SEL getSel = NSSelectorFromString(@"getVolume:forCategory:");
        if (ctrl && [ctrl respondsToSelector:getSel]) {
            float vol = 0.5f;
            BOOL ok = ((BOOL (*)(id, SEL, float *, id))objc_msgSend)(ctrl, getSel, &vol, @"Audio/Video");
            if (ok) return vol;
        }
    }
    return 0.5f;
}

static void CC27WriteSystemVolume(float volume) {
    if (volume < 0.0f) volume = 0.0f;
    if (volume > 1.0f) volume = 1.0f;
    Class cls = NSClassFromString(@"AVSystemController");
    SEL sharedSel = NSSelectorFromString(@"sharedAVSystemController");
    if (cls && [cls respondsToSelector:sharedSel]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
        SEL setSel = NSSelectorFromString(@"setVolumeTo:forCategory:");
        if (ctrl && [ctrl respondsToSelector:setSel]) {
            ((BOOL (*)(id, SEL, float, id))objc_msgSend)(ctrl, setSel, volume, @"Audio/Video");
        }
    }
}

static NSString *CC27FormatTimeSeconds(double seconds) {
    if (!isfinite(seconds) || seconds < 0.0) seconds = 0.0;
    NSInteger total = (NSInteger)llround(seconds);
    NSInteger mins = total / 60;
    NSInteger secs = total % 60;
    return [NSString stringWithFormat:@"%ld:%02ld", (long)mins, (long)secs];
}

@interface CC27MediaCardView ()
@property (nonatomic, strong) UIView *backdropView;
@property (nonatomic, strong) UIImageView *artworkView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIView *routeContainer;
@property (nonatomic, strong) UISlider *progressSlider;
@property (nonatomic, strong) UILabel *elapsedLabel;
@property (nonatomic, strong) UILabel *remainingLabel;
@property (nonatomic, strong) UIButton *prevButton;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *nextButton;
@property (nonatomic, strong) UIImageView *volMinIcon;
@property (nonatomic, strong) UISlider *volumeSlider;
@property (nonatomic, strong) UIImageView *volMaxIcon;
@property (nonatomic, assign) BOOL isPlaying;
@property (nonatomic, assign) double duration;
@property (nonatomic, assign) BOOL userScrubbing;
@property (nonatomic, assign) BOOL editingActive;
@end

@implementation CC27MediaCardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;

        _backdropView = CC27CreateNativePlatterView();
        [self addSubview:_backdropView];

        _artworkView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _artworkView.contentMode = UIViewContentModeScaleAspectFill;
        _artworkView.clipsToBounds = YES;
        _artworkView.layer.cornerRadius = 14.0;
        _artworkView.layer.cornerCurve = kCACornerCurveContinuous;
        _artworkView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
        _artworkView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.65];
        _artworkView.image = CC27LoadIconImage(@"music.note", nil, 30.0, UIImageSymbolWeightMedium);
        [self addSubview:_artworkView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
        _titleLabel.textColor = UIColor.whiteColor;
        _titleLabel.text = @"未在播放";
        [self addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightRegular];
        _subtitleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.68];
        _subtitleLabel.text = @"iPhone";
        [self addSubview:_subtitleLabel];

        // Native iOS AirPlay Route Picker (real output device selection sheet!)
        _routeContainer = [[UIView alloc] initWithFrame:CGRectZero];
        _routeContainer.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        _routeContainer.layer.cornerRadius = 18.0;
        _routeContainer.clipsToBounds = YES;
        AVRoutePickerView *routePicker = [[AVRoutePickerView alloc] initWithFrame:CGRectMake(0, 0, 36, 36)];
        routePicker.tintColor = UIColor.whiteColor;
        routePicker.activeTintColor = UIColor.systemBlueColor;
        routePicker.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_routeContainer addSubview:routePicker];
        [self addSubview:_routeContainer];

        _progressSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        _progressSlider.minimumValue = 0.0f;
        _progressSlider.maximumValue = 1.0f;
        _progressSlider.minimumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.88];
        _progressSlider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.24];
        UIImage *smallThumb = [UIImage systemImageNamed:@"circle.fill"
                                      withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10.0 weight:UIImageSymbolWeightBold]];
        if (smallThumb) {
            [_progressSlider setThumbImage:smallThumb forState:UIControlStateNormal];
        }
        _progressSlider.tintColor = UIColor.whiteColor;
        [_progressSlider addTarget:self action:@selector(onProgressTouchDown) forControlEvents:UIControlEventTouchDown];
        [_progressSlider addTarget:self action:@selector(onProgressChanged) forControlEvents:UIControlEventValueChanged];
        [_progressSlider addTarget:self action:@selector(onProgressTouchUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self addSubview:_progressSlider];

        _elapsedLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _elapsedLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightMedium];
        _elapsedLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.58];
        _elapsedLabel.text = @"0:00";
        [self addSubview:_elapsedLabel];

        _remainingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _remainingLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightMedium];
        _remainingLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.58];
        _remainingLabel.textAlignment = NSTextAlignmentRight;
        _remainingLabel.text = @"-0:00";
        [self addSubview:_remainingLabel];

        _prevButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _prevButton.tintColor = UIColor.whiteColor;
        [_prevButton setImage:CC27LoadIconImage(@"backward.fill", nil, 24.0, UIImageSymbolWeightBold) forState:UIControlStateNormal];
        [_prevButton addTarget:self action:@selector(onPrevTapped) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_prevButton];

        _playPauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _playPauseButton.tintColor = UIColor.whiteColor;
        [_playPauseButton setImage:CC27LoadIconImage(@"play.fill", nil, 32.0, UIImageSymbolWeightBold) forState:UIControlStateNormal];
        [_playPauseButton addTarget:self action:@selector(onPlayPauseTapped) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_playPauseButton];

        _nextButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _nextButton.tintColor = UIColor.whiteColor;
        [_nextButton setImage:CC27LoadIconImage(@"forward.fill", nil, 24.0, UIImageSymbolWeightBold) forState:UIControlStateNormal];
        [_nextButton addTarget:self action:@selector(onNextTapped) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_nextButton];

        _volMinIcon = [[UIImageView alloc] initWithImage:CC27LoadIconImage(@"speaker.fill", nil, 13.0, UIImageSymbolWeightMedium)];
        _volMinIcon.tintColor = [UIColor colorWithWhite:1.0 alpha:0.65];
        _volMinIcon.contentMode = UIViewContentModeScaleAspectFit;
        [self addSubview:_volMinIcon];

        _volumeSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        _volumeSlider.minimumValue = 0.0f;
        _volumeSlider.maximumValue = 1.0f;
        _volumeSlider.minimumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.88];
        _volumeSlider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.24];
        if (smallThumb) {
            [_volumeSlider setThumbImage:smallThumb forState:UIControlStateNormal];
        }
        _volumeSlider.tintColor = UIColor.whiteColor;
        [_volumeSlider addTarget:self action:@selector(onVolumeChanged) forControlEvents:UIControlEventValueChanged];
        [self addSubview:_volumeSlider];

        _volMaxIcon = [[UIImageView alloc] initWithImage:CC27LoadIconImage(@"speaker.wave.3.fill", nil, 13.0, UIImageSymbolWeightMedium)];
        _volMaxIcon.tintColor = [UIColor colorWithWhite:1.0 alpha:0.65];
        _volMaxIcon.contentMode = UIViewContentModeScaleAspectFit;
        [self addSubview:_volMaxIcon];

        [self refreshNowPlaying];
    }
    return self;
}

- (void)setEditingActive:(BOOL)editing {
    _editingActive = editing;
    BOOL interactive = !editing;
    self.routeContainer.userInteractionEnabled = interactive;
    self.progressSlider.userInteractionEnabled = interactive;
    self.prevButton.userInteractionEnabled = interactive;
    self.playPauseButton.userInteractionEnabled = interactive;
    self.nextButton.userInteractionEnabled = interactive;
    self.volumeSlider.userInteractionEnabled = interactive;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    self.backdropView.frame = b;

    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    BOOL fullHeight = (h >= 240.0);
    BOOL mediumHeight = (h >= 150.0 && !fullHeight);

    CGFloat pad = fullHeight ? 22.0 : 14.0;
    CGFloat artSize = fullHeight ? 68.0 : (mediumHeight ? 52.0 : 40.0);

    self.artworkView.frame = CGRectMake(pad, pad, artSize, artSize);
    CGFloat routeSize = fullHeight ? 36.0 : 30.0;
    self.routeContainer.frame = CGRectMake(w - pad - routeSize, pad + (artSize - routeSize) * 0.5, routeSize, routeSize);
    self.routeContainer.layer.cornerRadius = routeSize * 0.5;

    CGFloat textX = CGRectGetMaxX(self.artworkView.frame) + 12.0;
    CGFloat textW = MAX(40.0, CGRectGetMinX(self.routeContainer.frame) - textX - 10.0);
    self.titleLabel.frame = CGRectMake(textX, pad + (artSize - 42.0) * 0.5, textW, 22.0);
    self.subtitleLabel.frame = CGRectMake(textX, CGRectGetMaxY(self.titleLabel.frame) + 2.0, textW, 18.0);

    self.progressSlider.hidden = !fullHeight;
    self.elapsedLabel.hidden = !fullHeight;
    self.remainingLabel.hidden = !fullHeight;
    self.volMinIcon.hidden = !fullHeight;
    self.volumeSlider.hidden = !fullHeight;
    self.volMaxIcon.hidden = !fullHeight;

    if (fullHeight) {
        CGFloat progY = CGRectGetMaxY(self.artworkView.frame) + 22.0;
        self.progressSlider.frame = CGRectMake(pad, progY, w - pad * 2.0, 22.0);
        self.elapsedLabel.frame = CGRectMake(pad, CGRectGetMaxY(self.progressSlider.frame) + 2.0, 64.0, 14.0);
        self.remainingLabel.frame = CGRectMake(w - pad - 64.0, CGRectGetMaxY(self.progressSlider.frame) + 2.0, 64.0, 14.0);

        CGFloat volY = h - pad - 24.0;
        self.volMinIcon.frame = CGRectMake(pad, volY + 4.0, 16.0, 16.0);
        self.volMaxIcon.frame = CGRectMake(w - pad - 18.0, volY + 4.0, 18.0, 16.0);
        self.volumeSlider.frame = CGRectMake(CGRectGetMaxX(self.volMinIcon.frame) + 10.0, volY,
                                             CGRectGetMinX(self.volMaxIcon.frame) - CGRectGetMaxX(self.volMinIcon.frame) - 20.0, 24.0);

        CGFloat btnCenterY = (CGRectGetMaxY(self.elapsedLabel.frame) + volY) * 0.5;
        CGFloat btnSize = 48.0;
        self.playPauseButton.frame = CGRectMake((w - btnSize) * 0.5, btnCenterY - btnSize * 0.5, btnSize, btnSize);
        self.prevButton.frame = CGRectMake(CGRectGetMinX(self.playPauseButton.frame) - 66.0, btnCenterY - btnSize * 0.5, btnSize, btnSize);
        self.nextButton.frame = CGRectMake(CGRectGetMaxX(self.playPauseButton.frame) + 18.0, btnCenterY - btnSize * 0.5, btnSize, btnSize);
    } else {
        CGFloat btnY = h - pad - 40.0;
        CGFloat btnSize = 40.0;
        CGFloat spacing = MIN(52.0, (w - pad * 2.0 - btnSize * 3.0) * 0.5);
        CGFloat totalW = btnSize * 3.0 + MAX(0.0, spacing) * 2.0;
        CGFloat startX = (w - totalW) * 0.5;
        self.prevButton.frame = CGRectMake(startX, btnY, btnSize, btnSize);
        self.playPauseButton.frame = CGRectMake(startX + btnSize + MAX(0.0, spacing), btnY, btnSize, btnSize);
        self.nextButton.frame = CGRectMake(startX + (btnSize + MAX(0.0, spacing)) * 2.0, btnY, btnSize, btnSize);
    }
}

- (void)refreshNowPlaying {
    self.volumeSlider.value = CC27ReadSystemVolume();

    void *h = CC27MediaRemoteHandle();
    if (!h) return;

    MRGetIsPlayingFn isPlayingFn = (MRGetIsPlayingFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    if (isPlayingFn) {
        __weak __typeof__(self) weakSelf = self;
        isPlayingFn(dispatch_get_main_queue(), ^(Boolean playing) {
            __strong __typeof__(weakSelf) s = weakSelf;
            if (!s) return;
            s.isPlaying = playing ? YES : NO;
            NSString *icon = s.isPlaying ? @"pause.fill" : @"play.fill";
            [s.playPauseButton setImage:CC27LoadIconImage(icon, nil, 32.0, UIImageSymbolWeightBold) forState:UIControlStateNormal];
        });
    }

    MRGetNowPlayingInfoFn infoFn = (MRGetNowPlayingInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    if (infoFn) {
        __weak __typeof__(self) weakSelf = self;
        infoFn(dispatch_get_main_queue(), ^(CFDictionaryRef rawInfo) {
            __strong __typeof__(weakSelf) s = weakSelf;
            if (!s) return;
            NSDictionary *info = (__bridge NSDictionary *)rawInfo;
            if (![info isKindOfClass:NSDictionary.class] || info.count == 0) {
                s.titleLabel.text = @"未在播放";
                s.subtitleLabel.text = @"iPhone";
                s.artworkView.image = CC27LoadIconImage(@"music.note", nil, 30.0, UIImageSymbolWeightMedium);
                s.artworkView.contentMode = UIViewContentModeCenter;
                s.duration = 0.0;
                if (!s.userScrubbing) {
                    s.progressSlider.value = 0.0f;
                    s.elapsedLabel.text = @"0:00";
                    s.remainingLabel.text = @"-0:00";
                }
                return;
            }

            NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
            NSString *artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
            NSString *album = info[@"kMRMediaRemoteNowPlayingInfoAlbum"];
            s.titleLabel.text = ([title isKindOfClass:NSString.class] && title.length) ? title : @"正在播放";
            if ([artist isKindOfClass:NSString.class] && artist.length) {
                s.subtitleLabel.text = artist;
            } else if ([album isKindOfClass:NSString.class] && album.length) {
                s.subtitleLabel.text = album;
            } else {
                s.subtitleLabel.text = @"iPhone";
            }

            NSData *artData = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
            if ([artData isKindOfClass:NSData.class] && artData.length > 0) {
                UIImage *art = [UIImage imageWithData:artData];
                if (art) {
                    s.artworkView.image = art;
                    s.artworkView.contentMode = UIViewContentModeScaleAspectFill;
                }
            } else {
                s.artworkView.image = CC27LoadIconImage(@"music.note", nil, 30.0, UIImageSymbolWeightMedium);
                s.artworkView.contentMode = UIViewContentModeCenter;
            }

            double dur = [info[@"kMRMediaRemoteNowPlayingInfoDuration"] doubleValue];
            double el = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
            s.duration = MAX(0.0, dur);
            if (!s.userScrubbing) {
                if (dur > 0.01) {
                    float frac = (float)fmax(0.0, fmin(1.0, el / dur));
                    s.progressSlider.value = frac;
                    s.elapsedLabel.text = CC27FormatTimeSeconds(el);
                    s.remainingLabel.text = [NSString stringWithFormat:@"-%@", CC27FormatTimeSeconds(MAX(0.0, dur - el))];
                } else {
                    s.progressSlider.value = 0.0f;
                    s.elapsedLabel.text = @"0:00";
                    s.remainingLabel.text = @"-0:00";
                }
            }
        });
    }
}

- (void)onProgressTouchDown {
    self.userScrubbing = YES;
}

- (void)onProgressChanged {
    if (self.duration > 0.01) {
        double target = self.duration * (double)self.progressSlider.value;
        self.elapsedLabel.text = CC27FormatTimeSeconds(target);
        self.remainingLabel.text = [NSString stringWithFormat:@"-%@", CC27FormatTimeSeconds(MAX(0.0, self.duration - target))];
    }
}

- (void)onProgressTouchUp {
    self.userScrubbing = NO;
    if (self.duration > 0.01) {
        double target = self.duration * (double)self.progressSlider.value;
        CC27SetMediaElapsed(target);
    }
}

- (void)onPrevTapped {
    CC27SendMediaRemoteCommand(kCC27MRCommandPreviousTrack);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self refreshNowPlaying];
    });
}

- (void)onPlayPauseTapped {
    CC27SendMediaRemoteCommand(kCC27MRCommandTogglePlayPause);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self refreshNowPlaying];
    });
}

- (void)onNextTapped {
    CC27SendMediaRemoteCommand(kCC27MRCommandNextTrack);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self refreshNowPlaying];
    });
}

- (void)onVolumeChanged {
    CC27WriteSystemVolume(self.volumeSlider.value);
}

@end
