#import "Bridge.h"
#import <XenithEmulatorPart.h>
#import <dlfcn.h>

static NSURL *Documents(void) {
    return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                               inDomains:NSUserDomainMask].firstObject;
}

// Resolve stale entries and links before handing a previously scanned path
// to the player. The Files app can rename or remove a game at any time.
static BOOL IsLocalFile(NSString *path) {
    if (!path.isAbsolutePath) return NO;
    NSString *root = Documents().path.stringByResolvingSymlinksInPath;
    NSString *resolved = path.stringByResolvingSymlinksInPath;
    if (!root.length || ![resolved hasPrefix:[root stringByAppendingString:@"/"]]) return NO;
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    return [attrs[NSFileType] isEqualToString:NSFileTypeRegular];
}

@interface XFEngine () <XenithEmulatorHost>
@property(nonatomic,assign) Class<XenithEmulatorPart> part;
@end

@implementation XFEngine
- (NSString *)connect {
    if (self.part) return nil;
    // Only load the component packaged with this app. Game files remain data.
    NSURL *url = [NSBundle.mainBundle.privateFrameworksURL
        URLByAppendingPathComponent:@"XenithXbox360.framework/XenithXbox360"];
    if (!url || !dlopen(url.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL)) {
        const char *reason = dlerror();
        return [NSString stringWithFormat:@"Не удалось загрузить XeniOS. Проверьте подпись приложения и библиотек. %s",
                reason ?: ""];
    }
    Class<XenithEmulatorPart> part = NSClassFromString(@"XenithXbox360");
    if (![part conformsToProtocol:@protocol(XenithEmulatorPart)])
        return @"Неподходящая версия модуля Xbox 360.";
    SEL methods[] = {@selector(openWithDocuments:library:host:), @selector(games),
        @selector(refreshGames:),
        @selector(play:), @selector(quit), @selector(isRunning), @selector(orientations),
        @selector(openSettingsClosed:), @selector(openGame:closed:)};
    for (size_t i=0; i<sizeof(methods)/sizeof(SEL); ++i)
        if (![part respondsToSelector:methods[i]]) return @"Неполный интерфейс модуля Xbox 360.";
    if (![part respondsToSelector:@selector(needsJIT)] || [part needsJIT])
        return @"Для этой сборки нужен модуль PowerPC без JIT.";
    NSFileManager *fm = NSFileManager.defaultManager;
    // Preserve the engine's existing data and games. Its scan starts one
    // level up at the host Documents folder (see Engine/prepare.py).
    NSURL *docs = [Documents() URLByAppendingPathComponent:@"Xbox 360" isDirectory:YES];
    NSURL *data = [[fm URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject
        URLByAppendingPathComponent:@"Xbox 360" isDirectory:YES];
    NSError *error = nil;
    for (NSURL *folder in @[docs,data]) {
        if (![fm createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:&error])
            return error.localizedDescription;
    }
    [part openWithDocuments:docs library:data host:self];
    self.part = part;
    return nil;
}
- (NSArray *)catalog {
    NSMutableArray *local = [NSMutableArray array];
    for (NSDictionary *game in [self.part games]) {
        if (![game[@"external"] boolValue] && IsLocalFile(game[@"path"])) [local addObject:game];
    }
    return local;
}
- (BOOL)active { return [self.part isRunning]; }
- (UIInterfaceOrientationMask)mask { return [self.part orientations]; }
- (void)refresh:(void (^)(void))done {
    if (self.part) [self.part refreshGames:done]; else done();
}
- (BOOL)known:(NSString *)path {
    if (!IsLocalFile(path)) return NO;
    for (NSDictionary *row in [self.part games])
        if (![row[@"external"] boolValue] && [row[@"path"] isEqual:path]) return YES;
    return NO;
}
- (BOOL)startPath:(NSString *)path {
    if (!self.part || self.active || ![self known:path]) return NO;
    [self.part play:path];
    return YES;
}
- (void)stop { if (self.active) [self.part quit]; }
- (void)settingsForPath:(NSString *)path completion:(void (^)(void))done {
    if (!self.part || self.active) { done(); return; }
    if (!path) [self.part openSettingsClosed:done];
    else if ([self known:path]) [self.part openGame:path closed:done];
    else done();
}
- (void)send:(NSString *)kind value:(NSString *)value {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self send:kind value:value]; });
        return;
    }
    if (self.event) self.event(kind,value ?: @"");
}
- (void)emulatorGameStarts:(NSString *)game { [self send:@"starting" value:game]; }
- (void)emulatorGameEnded:(NSString *)game { [self send:@"end" value:game]; }
- (void)emulatorGame:(NSString *)game needsAttention:(NSString *)text { [self send:@"error" value:text]; }
- (void)emulatorGame:(NSString *)game status:(NSString *)status { [self send:@"status" value:status]; }
- (void)emulatorLog:(NSString *)line { [self send:@"log" value:line]; }
- (void)emulatorGamesChanged { [self send:@"changed" value:nil]; }
@end
