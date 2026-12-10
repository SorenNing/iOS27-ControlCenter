#import "C27EnableControl.h"
#import <CoreFoundation/CoreFoundation.h>
#import <notify.h>
@implementation C27EnableControl
- (id)readEnabled:(__unused id)specifier {
    CFPreferencesAppSynchronize(CFSTR("com.ning.ios27.controlcenter27"));
    id value=CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("Enabled"),CFSTR("com.ning.ios27.controlcenter27")));
    return [value isKindOfClass:NSNumber.class]?@([value boolValue]):@YES;
}
- (void)setEnabled:(id)value specifier:(__unused id)specifier {
    if(![value isKindOfClass:NSNumber.class])return;
    NSNumber *enabled=@([value boolValue]);
    CFPreferencesSetAppValue(CFSTR("Enabled"),(__bridge CFPropertyListRef)enabled,CFSTR("com.ning.ios27.controlcenter27"));
    if(CFPreferencesAppSynchronize(CFSTR("com.ning.ios27.controlcenter27")))
        notify_post("com.ning.ios27.controlcenter27/prefs");
}
@end
