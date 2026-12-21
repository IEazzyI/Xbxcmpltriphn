#import <UIKit/UIKit.h>
#import "../Core/Forge.h"
#import "../Runtime/Entry.h"

NS_ASSUME_NONNULL_BEGIN
uint32_t forge_interpret(const uint8_t *code, uint32_t length, uint64_t *registers, uint8_t *ram);

// Swift-facing API. Paths for play/details must come from the current catalog.
@interface XFEngine : NSObject
+ (nullable NSData *)moduleForXEX:(NSData *)data NS_SWIFT_NAME(module(_:));
+ (NSString *)buildXEX:(NSData *)xex image:(NSData *)image profile:(NSData *)profile
              output:(NSURL *)output NS_SWIFT_NAME(build(_:image:profile:output:));
@property(nonatomic,copy,nullable) void (^event)(NSString *kind, NSString *value);
@property(nonatomic,readonly) NSArray<NSDictionary<NSString *,id> *> *catalog;
@property(nonatomic,readonly) BOOL active;
@property(nonatomic,readonly) UIInterfaceOrientationMask mask;
- (nullable NSString *)connect;
- (void)refresh:(void (^)(void))completion NS_SWIFT_NAME(scan(_:));
- (BOOL)startPath:(NSString *)path NS_SWIFT_NAME(start(_:));
- (void)stop;
- (void)settingsForPath:(nullable NSString *)path
             completion:(void (^)(void))completion NS_SWIFT_NAME(settings(_:completion:));
@end
NS_ASSUME_NONNULL_END
