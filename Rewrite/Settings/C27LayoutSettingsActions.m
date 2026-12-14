#import "C27LayoutSettingsActions.h"
#include <notify.h>

BOOL C27LayoutRequestReset(void) {
    return notify_post(C27LayoutResetNotification) == NOTIFY_STATUS_OK;
}
