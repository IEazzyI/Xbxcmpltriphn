// Contract test for the simulator only. Never linked into the iPhone artifact.
#import <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR
#error This fixture is only for simulator tests
#endif
#import <XenithEmulatorPart.h>
static id<XenithEmulatorHost> observer;
static NSString *item;
static BOOL active;
@interface XenithXbox360 : NSObject <XenithEmulatorPart>
@end
@implementation XenithXbox360
+ (void)openWithDocuments:(NSURL *)docs library:(NSURL *)data host:(id<XenithEmulatorHost>)host {
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:docs.path],@"missing Documents");
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:data.path],@"missing Library");
    observer=host;
}
+ (BOOL)needsJIT { return YES; }
+ (NSArray *)games {
    return item ? @[@{@"path":item,@"title":@"Simulator contract test",@"id":@"00000001",@"discs":@2}] : @[];
}
+ (void)refreshGames:(void (^)(void))done { dispatch_async(dispatch_get_main_queue(),done); }
+ (void)pictureOf:(NSString *)game wide:(BOOL)wide done:(void (^)(UIImage *))done { done(nil); }
+ (BOOL)takesFile:(NSURL *)file { return [file.pathExtension isEqual:@"iso"]; }
+ (void)addFile:(NSURL *)file progress:(void (^)(double))progress done:(void (^)(NSString *))done {
    item = file.path;
    progress(0.5);
    dispatch_async(dispatch_get_main_queue(),^{ progress(1.0); done(nil); });
}
+ (void)play:(NSString *)game {
    NSCAssert(!active && [game isEqual:item],@"bad launch");
    active=YES;
    [observer emulatorGameStarts:game];
    [observer emulatorGame:game status:@"Starting…"];
}
+ (void)quit {
    active=NO;
    [observer emulatorGameEnded:item];
}
+ (BOOL)isRunning { return active; }
+ (UIInterfaceOrientationMask)orientations { return active ? UIInterfaceOrientationMaskLandscape : 0; }
+ (void)openSettingsClosed:(void (^)(void))closed { closed(); }
+ (void)openGame:(NSString *)game closed:(void (^)(void))closed {
    NSCAssert([game isEqual:item],@"bad game settings");
    closed();
}
@end
