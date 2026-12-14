#ifndef C27_LAYOUT_SETTINGS_ACTIONS_H
#define C27_LAYOUT_SETTINGS_ACTIONS_H

#import <Foundation/Foundation.h>

// Same protocol consumed by the 2.0.23 shell. The settings side does not
// write, delete or synthesize the two SpringBoard-owned layout plists.
#define C27LayoutResetNotification "com.ning.ios27.controlcenter27.resetLayout"
#define C27LayoutReloadNotification "com.ning.ios27.controlcenter27.reloadLayout"
FOUNDATION_EXPORT BOOL C27LayoutRequestReset(void);

#endif
