#import <UIKit/UIKit.h>
typedef UIContextMenuConfiguration *(^C27PressMenuFactory)(UIContextMenuInteraction *,CGPoint);
FOUNDATION_EXPORT UILongPressGestureRecognizer *C27PressAttach(UIView *view,BOOL(^canBegin)(void),void(^action)(void));
FOUNDATION_EXPORT void C27PressUpdate(UIView *view,BOOL enabled);
FOUNDATION_EXPORT BOOL C27PressPresentMenu(UIView *view,C27PressMenuFactory factory);
