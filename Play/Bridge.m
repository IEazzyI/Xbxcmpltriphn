#import "Bridge.h"
#import <XenithEmulatorPart.h>
#import <dlfcn.h>

@interface XFEngine () <XenithEmulatorHost>
@property(nonatomic,assign) Class<XenithEmulatorPart> part;
@end

@implementation XFEngine
- (NSString *)connect {
    if (self.part) return nil;
    // Only load the component packaged with this app. Imported files are data.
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
        @selector(refreshGames:), @selector(takesFile:), @selector(addFile:progress:done:),
        @selector(play:), @selector(quit), @selector(isRunning), @selector(orientations),
        @selector(openSettingsClosed:), @selector(openGame:closed:)};
    for (size_t i=0; i<sizeof(methods)/sizeof(SEL); ++i)
        if (![part respondsToSelector:methods[i]]) return @"Неполный интерфейс модуля Xbox 360.";
    if (![part respondsToSelector:@selector(needsJIT)] || [part needsJIT])
        return @"Для этой сборки нужен модуль PowerPC без JIT.";
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *docs = [[fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject
        URLByAppendingPathComponent:@"Xbox 360" isDirectory:YES];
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
- (NSArray *)catalog { return [self.part games] ?: @[]; }
- (BOOL)active { return [self.part isRunning]; }
- (UIInterfaceOrientationMask)mask { return [self.part orientations]; }
- (void)refresh:(void (^)(void))done {
    if (self.part) [self.part refreshGames:done]; else done();
}
- (void)importURL:(NSURL *)url progress:(void (^)(double))progress
       completion:(void (^)(NSString *))completion {
    if (!self.part || !url.isFileURL || self.active) {
        completion(@"Импорт сейчас недоступен.");
        return;
    }
    // Keep the security scope until the asynchronous copy has actually ended.
    BOOL scoped = [url startAccessingSecurityScopedResource];
    void (^finish)(NSString *) = ^(NSString *problem) {
        if (scoped) [url stopAccessingSecurityScopedResource];
        completion(problem);
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        BOOL folder = NO;
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *failure = nil;
        if (![fm fileExistsAtPath:url.path isDirectory:&folder])
            failure = @"Файл недоступен. Скачайте его на устройство.";
        else if (!folder && [url.lastPathComponent.lowercaseString isEqualToString:@"default.xex"])
            failure = @"Выберите папку игры целиком. Рядом с default.xex должны быть данные игры.";
        else if (folder) {
            // Do not recursively import the app's own Documents folder, shared
            // directories or a parent of the destination.
            NSString *source = url.URLByResolvingSymlinksInPath.standardizedURL.path;
            NSString *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject
                .URLByResolvingSymlinksInPath.standardizedURL.path;
            NSString *s = [source stringByAppendingString:@"/"];
            NSString *d = [docs stringByAppendingString:@"/"];
            if ([d hasPrefix:s] || [s hasPrefix:d]) {
                failure = @"Папку внутри XboxForge добавлять повторно не нужно. Обновите библиотеку.";
            } else {
                NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:source error:nil];
                BOOL found = NO;
                for (NSString *item in files) {
                    if ([item.lowercaseString isEqualToString:@"default.xex"] ||
                        [item.pathExtension.lowercaseString isEqualToString:@"data"]) {
                        found = YES;
                        break;
                    }
                }
                if (!found) failure = @"Выберите одну папку с default.xex или пакетом GOD и его папкой .data.";
            }
        }
        if (!failure && ![self.part takesFile:url])
            failure = @"Формат не распознан. Выберите ISO для Xbox 360, ZAR, пакет или папку с игрой.";
        dispatch_async(dispatch_get_main_queue(), ^{
            if (failure) finish(failure);
            else [self.part addFile:url progress:progress done:finish];
        });
    });
}
- (BOOL)known:(NSString *)path {
    for (NSDictionary *row in self.catalog)
        if ([row[@"path"] isEqual:path]) return YES;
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
