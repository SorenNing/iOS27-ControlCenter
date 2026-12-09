#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface C27SIMLine : NSObject
@property(nonatomic) NSInteger slot;
@property(nonatomic,copy) NSString *name;
@property(nonatomic) BOOL enabled;
@property(nonatomic) BOOL available;
@end

typedef void (^C27SIMReadCompletion)(NSArray<C27SIMLine *> *items, NSString * _Nullable error);
typedef void (^C27SIMActionCompletion)(BOOL accepted, NSString * _Nullable error);

@interface C27SIMService : NSObject
- (void)readItems:(C27SIMReadCompletion)completion;
- (void)setItem:(C27SIMLine *)item enabled:(BOOL)enabled completion:(C27SIMActionCompletion)completion;
@end

@interface C27SIMRow : UIControl
- (void)updateWithItem:(C27SIMLine *)item busy:(BOOL)busy;
@end

NS_ASSUME_NONNULL_END
