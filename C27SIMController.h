#import "C27SIMPrivate.h"
#import "C27SIMService.h"

@interface C27SIMController : UIViewController <CCUIContentModuleContentViewController>
@property(nonatomic,strong) CCUIContentModuleContext *moduleContext;
@property(nonatomic,strong) C27SIMService *service;
- (void)openPanel;
- (BOOL)c27PerformLongPress;
@end
