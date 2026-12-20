// Contract test for the simulator only. Never linked into the iPhone artifact.
#import <TargetConditionals.h>
#include <string.h>
#if !TARGET_OS_SIMULATOR
#error This fixture is only for simulator tests
#endif
#import <XenithEmulatorPart.h>
static id<XenithEmulatorHost> observer;
static NSString *item;
static NSURL *gamesURL;
static BOOL active;
@interface XenithXbox360 : NSObject <XenithEmulatorPart>
@end
@implementation XenithXbox360
+ (void)openWithDocuments:(NSURL *)docs library:(NSURL *)data host:(id<XenithEmulatorHost>)host {
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:docs.path],@"missing Documents");
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:data.path],@"missing Library");
    gamesURL = [docs URLByAppendingPathComponent:@"games" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:gamesURL withIntermediateDirectories:YES attributes:nil error:nil];
    observer=host;
}
+ (BOOL)needsJIT { return NO; }
+ (NSArray *)games {
    return item ? @[@{@"path":item,@"title":item.lastPathComponent,@"id":@"00000001",@"discs":@2}] : @[];
}
+ (void)refreshGames:(void (^)(void))done { dispatch_async(dispatch_get_main_queue(),done); }
+ (void)pictureOf:(NSString *)game wide:(BOOL)wide done:(void (^)(UIImage *))done { done(nil); }
+ (BOOL)takesFile:(NSURL *)file {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL folder = NO;
    if (![fm fileExistsAtPath:file.path isDirectory:&folder]) return NO;
    if (folder) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:file.path error:nil])
            if ([name.lowercaseString isEqualToString:@"default.xex"]) return YES;
        return NO;
    }
    if (![file.pathExtension.lowercaseString isEqualToString:@"iso"]) return NO;
    NSData *data = [NSData dataWithContentsOfURL:file];
    return data.length >= 65556 && memcmp((const char *)data.bytes+65536,"MICROSOFT*XBOX*MEDIA",20)==0;
}
+ (void)addFile:(NSURL *)file progress:(void (^)(double))progress done:(void (^)(NSString *))done {
    NSURL *dest = [gamesURL URLByAppendingPathComponent:file.lastPathComponent];
    NSError *error = nil;
    progress(0.5);
    if (![NSFileManager.defaultManager copyItemAtURL:file toURL:dest error:&error]) {
        done(error.localizedDescription);
        return;
    }
    item = dest.path;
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
