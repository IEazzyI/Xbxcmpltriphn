// Contract test for the simulator only. Never linked into the iPhone artifact.
#import <TargetConditionals.h>
#include <string.h>
#if !TARGET_OS_SIMULATOR
#error This fixture is only for simulator tests
#endif
#import <XenithEmulatorPart.h>
static id<XenithEmulatorHost> observer;
static NSString *item;
static NSArray *catalog;
static NSURL *gamesURL;
static BOOL active;
@interface XenithXbox360 : NSObject <XenithEmulatorPart>
@end
@implementation XenithXbox360
+ (void)openWithDocuments:(NSURL *)docs library:(NSURL *)data host:(id<XenithEmulatorHost>)host {
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:docs.path],@"missing Documents");
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:data.path],@"missing Library");
    gamesURL = [docs URLByAppendingPathComponent:@"games" isDirectory:YES];
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:gamesURL.path],@"missing games drop folder");
    observer=host;
}
+ (BOOL)needsJIT { return NO; }
+ (NSArray *)games { return catalog ?: @[]; }
+ (void)refreshGames:(void (^)(void))done {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSURL *file in [NSFileManager.defaultManager enumeratorAtURL:gamesURL
         includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil]) {
        NSString *name = file.lastPathComponent.lowercaseString;
        NSURL *game = nil;
        if ([name isEqualToString:@"default.xex"]) game = file.URLByDeletingLastPathComponent;
        if ([name.pathExtension isEqualToString:@"iso"] && [self takesFile:file]) game = file;
        if (game) [rows addObject:@{@"path":game.path,@"title":game.lastPathComponent,
                                    @"id":@"00000001",@"discs":@2}];
    }
    catalog = rows.copy;
    dispatch_async(dispatch_get_main_queue(),done);
}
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
    NSFileHandle *disc = [NSFileHandle fileHandleForReadingFromURL:file error:nil];
    if (!disc) return NO;
    BOOL found = NO;
    for (NSNumber *position in @[@0x10000,@0x2090000,@0xFDA0000,@0x18310000]) {
        if (![disc seekToOffset:position.unsignedLongLongValue error:nil]) continue;
        NSData *magic = [disc readDataUpToLength:20 error:nil];
        if (magic.length == 20 && !memcmp(magic.bytes,"MICROSOFT*XBOX*MEDIA",20)) { found = YES; break; }
    }
    [disc closeFile];
    return found;
}
+ (void)addFile:(NSURL *)file progress:(void (^)(double))progress done:(void (^)(NSString *))done {
    NSURL *dest = [gamesURL URLByAppendingPathComponent:file.lastPathComponent];
    NSError *error = nil;
    progress(0.5);
    if (![NSFileManager.defaultManager copyItemAtURL:file toURL:dest error:&error]) {
        done(error.localizedDescription);
        return;
    }
    dispatch_async(dispatch_get_main_queue(),^{ progress(1.0); done(nil); });
}
+ (void)play:(NSString *)game {
    NSCAssert(!active && [[catalog valueForKey:@"path"] containsObject:game],@"bad launch");
    item = game;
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
    NSCAssert([[catalog valueForKey:@"path"] containsObject:game],@"bad game settings");
    closed();
}
@end
