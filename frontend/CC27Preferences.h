#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include "../common/CC27Protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CC27SettingsSnapshot {
    BOOL enabled;
    BOOL glassEnabled;
    BOOL autoThermalGovernor;
    BOOL multiPageEnabled;
    BOOL headerControlsEnabled;
    BOOL editResizeEnabled;
    BOOL sheerBackdropEnabled;
    CC27GlassStyle glassStyle;
    CC27PerfTier perfTier;
    float refractionPct;
    float dispersionPct;
    float rimGlowPct;
    float rimShadePct;
    float clarityPct;
    float backdropBlurRadius;
} CC27SettingsSnapshot;

typedef void (^CC27SettingsChangedBlock)(CC27SettingsSnapshot snapshot, BOOL throttled);

void CC27PreferencesBootstrap(void);
CC27SettingsSnapshot CC27CurrentSettings(void);
BOOL CC27IsThermalOrRecordingThrottled(void);
float CC27EffectiveBackdropScale(void);
CC27BackendStatusCode CC27ReadBackendStatus(CC27PerfTier *outTier, uint32_t *outPid);
NSString *CC27ResolveRootPath(NSString *path);
NSString *CC27AssetsBundlePath(void);
void CC27AddSettingsObserver(id owner, CC27SettingsChangedBlock block);
void CC27PostPreferencesChanged(void);

#ifdef __cplusplus
}
#endif
