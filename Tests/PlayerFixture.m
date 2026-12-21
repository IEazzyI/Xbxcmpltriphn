// Contract test for the simulator only. Never linked into the iPhone artifact.
#import <TargetConditionals.h>
#include <string.h>
#if !TARGET_OS_SIMULATOR
#error This fixture is only for simulator tests
#endif
#import <XenithEmulatorPart.h>
#import "../Engine/CPUReport.h"
static id<XenithEmulatorHost> observer;
static NSString *item;
static NSArray *catalog;
static NSURL *documents;
static BOOL active;
@interface XenithXbox360 : NSObject <XenithEmulatorPart>
@end
@implementation XenithXbox360
+ (NSData *)forgeModule:(NSData *)xex {
    if (xex.length != 0x11000) return nil;
    return [xex subdataWithRange:NSMakeRange(0x1000, 65536)];
}
+ (BOOL)forgeInstall:(const void *)data length:(NSUInteger)size {
    if (size!=268435456 || !data) return NO;
    const uint32_t *code = data;
    if (code[0]!=0x58464131 || code[1]!=1 || code[10]!=1 || code[11]!=2) return NO;
    uint32_t offset=code[17]>>4;
    if (offset!=code[8] || offset>=code[9] || code[9]>size/4) return NO;
    typedef uint64_t (*Block)(uint64_t*,uint64_t*,uint64_t*,uint32_t,uint32_t,uint32_t);
    Block test=(Block)(code+offset);
    uint64_t regs[32]={}, lr=0x82008000, ctr=7;
    uint64_t value=test(regs,&lr,&ctr,0x12345678,0,0x82000008);
    if (value!=0x1234567882008000ULL || regs[3]!=55 || ctr!=7) return NO;
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    return [@"PASS reinstalled AOT IPA executed ARM64 in the simulator" writeToURL:
            [docs URLByAppendingPathComponent:@"static.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
+ (void)openWithDocuments:(NSURL *)docs library:(NSURL *)data host:(id<XenithEmulatorHost>)host {
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:docs.path],@"missing Documents");
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:data.path],@"missing Library");
    documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSCAssert([docs.path isEqual:[documents.path stringByAppendingPathComponent:@"Xbox 360"]],@"engine data moved");
    NSString *report = ForgeCPUMessage(0x83d93cfc,0x1be4fff5,"Проверка команды VMX128");
    NSCAssert([report isEqualToString:@"PowerPC • Проверка команды VMX128\nPC 83D93CFC • 1BE4FFF5"],
              @"Invalid CPU diagnostic encoding");
    NSString *store = ForgeCPUMessage(0x8384c6d0,0x7d2a592e,
        "Запись 4 Б • A0001034\nСтраница только для чтения\nr10 A0001000 + r11 00000034\nLR 82000040");
    NSCAssert([store containsString:@"Запись 4 Б • A0001034"] &&
              [store hasSuffix:@"PC 8384C6D0 • 7D2A592E"], @"Missing guest memory diagnostic");
    NSString *trace = ForgeCPUMessage(0x8384c6d0,0x7d2a592e,
        "Запись 4 Б • 00000000\nИгра не обработала исключение\n\nCR 12345678");
    NSCAssert([trace hasSuffix:@"PC 8384C6D0 • 7D2A592E\n\nCR 12345678"],@"Missing trace separator");
    observer=host;
}
+ (BOOL)needsJIT { return NO; }
+ (NSArray *)games { return catalog ?: @[]; }
+ (void)refreshGames:(void (^)(void))done {
    NSMutableArray *rows = [NSMutableArray array];
    NSDirectoryEnumerator<NSURL *> *files = [NSFileManager.defaultManager enumeratorAtURL:documents
        includingPropertiesForKeys:@[NSURLIsDirectoryKey,NSURLIsSymbolicLinkKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil];
    for (NSURL *file in files) {
        NSString *name = file.lastPathComponent.lowercaseString;
        NSNumber *directory = nil, *link = nil;
        [file getResourceValue:&link forKey:NSURLIsSymbolicLinkKey error:nil];
        [file getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil];
        if (link.boolValue) continue;
        if (directory.boolValue) {
            if ([@[@"part",@"data"] containsObject:name.pathExtension] ||
                [@[@"cache",@"cache_host"] containsObject:name]) [files skipDescendants];
            continue;
        }
        BOOL extracted = [name isEqualToString:@"default.xex"];
        if (!extracted && ![name.pathExtension isEqualToString:@"iso"] &&
            ![name.pathExtension isEqualToString:@"zar"]) continue;
        NSString *title = extracted ? file.URLByDeletingLastPathComponent.lastPathComponent : file.lastPathComponent;
        [rows addObject:@{@"path":file.path,@"title":title,@"id":@"00000001",@"discs":@2}];
    }
    catalog = rows.copy;
    dispatch_async(dispatch_get_main_queue(),done);
}
+ (void)pictureOf:(NSString *)game wide:(BOOL)wide done:(void (^)(UIImage *))done { done(nil); }
+ (BOOL)takesFile:(NSURL *)file { return NO; }
+ (void)addFile:(NSURL *)file progress:(void (^)(double))progress done:(void (^)(NSString *))done {
    [NSException raise:@"UnexpectedImport" format:@"Local games must run in place"];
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
