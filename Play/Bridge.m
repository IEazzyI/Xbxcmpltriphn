#import "Bridge.h"
#import <XenithEmulatorPart.h>
#import <dlfcn.h>
#import <sys/clonefile.h>
#import <sys/stat.h>
#import <errno.h>

static NSURL *GamesFolder(void) {
    NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                       inDomains:NSUserDomainMask].firstObject;
    return [documents URLByAppendingPathComponent:@"Xbox 360/games" isDirectory:YES];
}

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
    for (NSURL *folder in @[docs,data,GamesFolder()]) {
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
// Use the original scoped URL, including when the chosen item is an iCloud
// placeholder. Only narrow a folder to an unambiguous game inside it.
static NSString *Canonical(NSURL *url) {
    return url.URLByResolvingSymlinksInPath.standardizedURL.path;
}
static BOOL Contains(NSString *parent, NSString *item) {
    return [parent isEqualToString:item] || [item hasPrefix:[parent stringByAppendingString:@"/"]];
}

static NSURL *GameFolderSearch(NSURL *folder, NSString **problem) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *library = Canonical(GamesFolder());
    NSString *selected = Canonical(folder);
    if (Contains(selected,library)) {
        *problem = @"Выберите отдельную папку игры. В этой папке находится сама библиотека XboxForge.";
        return nil;
    }
    if (Contains(library,selected)) {
        *problem = @"Эта папка уже в библиотеке. Нажмите «Найти игры в games».";
        return nil;
    }
    for (NSUInteger level=0; level<4; ++level) {
        NSError *error = nil;
        NSArray<NSURL *> *children = [fm contentsOfDirectoryAtURL:folder
            includingPropertiesForKeys:@[NSURLIsDirectoryKey,NSURLIsSymbolicLinkKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles error:&error];
        if (!children) {
            *problem = [@"Не удалось прочитать папку. " stringByAppendingString:error.localizedDescription ?: @""];
            return nil;
        }
        NSMutableArray<NSURL *> *dirs = [NSMutableArray array];
        NSMutableArray<NSURL *> *images = [NSMutableArray array];
        NSMutableSet<NSString *> *containers = [NSMutableSet set];
        NSMutableSet<NSString *> *sidecars = [NSMutableSet set];
        for (NSURL *child in children) {
            NSNumber *directory = nil, *link = nil;
            if (![child getResourceValue:&link forKey:NSURLIsSymbolicLinkKey error:nil] || link.boolValue ||
                ![child getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil]) continue;
            NSString *name = child.lastPathComponent.lowercaseString;
            if (directory.boolValue) {
                if ([name.pathExtension isEqualToString:@"data"]) {
                    [sidecars addObject:name.stringByDeletingPathExtension];
                } else {
                    [dirs addObject:child];
                }
            } else {
                if ([name isEqualToString:@"default.xex"]) return folder;
                if ([name.pathExtension isEqualToString:@"iso"] || [name.pathExtension isEqualToString:@"zar"])
                    [images addObject:child];
                [containers addObject:name];
            }
        }
        if ([containers intersectsSet:sidecars]) return folder;
        if (images.count == 1) return images.firstObject;
        if (images.count > 1) {
            *problem = @"В папке несколько образов. Выберите нужный через «Выбрать ISO или файл игры».";
            return nil;
        }
        if (dirs.count != 1 || !Contains(selected,Canonical(dirs.firstObject))) break;
        folder = dirs.firstObject;
    }
    *problem = @"В папке нет игры. Выберите папку с одним ISO, с default.xex или с пакетом GOD и его каталогом .data.";
    return nil;
}

- (NSURL *)checkedSource:(NSURL *)url folder:(BOOL)expectFolder failure:(NSString **)problem {
    BOOL directory = NO;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:url.path isDirectory:&directory]) {
        *problem = @"Нет доступа к выбранному объекту. Скачайте его на iPhone и выберите ещё раз.";
        return nil;
    }
    if (directory != expectFolder) {
        *problem = directory ? @"Для папки используйте «Выбрать папку игры»." : @"Выберите папку целиком.";
        return nil;
    }
    if (directory) {
        url = GameFolderSearch(url,problem);
        if (!url) return nil;
    } else if ([url.lastPathComponent.lowercaseString isEqualToString:@"default.xex"]) {
        *problem = @"Выберите папку игры целиком. Рядом с default.xex должны быть данные игры.";
        return nil;
    }
    if (Contains(Canonical(GamesFolder()),Canonical(url))) {
        *problem = @"Игра уже в games. Нажмите «Найти игры в games».";
        return nil;
    }
    if (![self.part takesFile:url]) {
        *problem = [url.pathExtension.lowercaseString isEqualToString:@"iso"]
            ? @"Не удалось прочитать раздел Xbox в ISO. Проверьте, что образ скачан полностью и относится к Xbox 360."
            : @"Формат не распознан. Выберите ISO для Xbox 360, ZAR, пакет или папку с игрой.";
        return nil;
    }
    return url;
}

// Clone only ordinary ISO files on a compatible volume. clonefile creates an
// independent file without overwriting a destination or duplicating all its
// blocks. Other volumes use the original coordinated, streaming importer.
static BOOL CloneImage(NSURL *file, NSString **problem) {
    if (![file.pathExtension.lowercaseString isEqualToString:@"iso"]) return NO;
    struct stat info;
    if (lstat(file.fileSystemRepresentation,&info) != 0 || !S_ISREG(info.st_mode)) return NO;
    NSURL *root = GamesFolder();
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *error = nil;
    if (![fm createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:&error]) {
        *problem = error.localizedDescription;
        return NO;
    }
    NSURL *dest = [root URLByAppendingPathComponent:file.lastPathComponent isDirectory:NO];
    if (clonefile(file.fileSystemRepresentation,dest.fileSystemRepresentation,
                  CLONE_NOFOLLOW | CLONE_NOOWNERCOPY) == 0) return YES;
    if (errno == EEXIST) {
        *problem = @"Образ с таким именем уже есть в games. Проверьте список игр или переименуйте новый ISO.";
        return NO;
    }
    // Only check free space when a full second copy is actually necessary.
    NSNumber *available = nil;
    if ([root getResourceValue:&available forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil]
        && available && available.longLongValue < info.st_size) {
        NSString *size = [NSByteCountFormatter stringFromByteCount:info.st_size
                                                       countStyle:NSByteCountFormatterCountStyleFile];
        *problem = [NSString stringWithFormat:@"Не хватает места для копии (%@). Переместите ISO в XboxForge Play → Xbox 360 → games и нажмите «Найти игры в games».",size];
    }
    return NO;
}

- (void)importURL:(NSURL *)url folder:(BOOL)expectFolder progress:(void (^)(double))progress
       completion:(void (^)(NSString *))completion {
    if (!self.part || !url.isFileURL || self.active) {
        completion(@"Импорт сейчас недоступен.");
        return;
    }
    // XboxSource holds the security scope until the transfer completion.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSFileCoordinator *reader = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        NSError *coordinationError = nil;
        __block NSString *failure = nil;
        __block NSURL *source = nil;
        __block BOOL cloned = NO;
        // Materialize provider files before Xenith checks the disc signature.
        // The transfer has its own coordinated read. Never nest the two.
        [reader coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges
            error:&coordinationError byAccessor:^(NSURL *readURL) {
                NSString *reason = nil;
                NSURL *resolved = [self checkedSource:readURL folder:expectFolder failure:&reason];
                if (resolved && !reason) cloned = CloneImage(resolved,&reason);
                failure = reason;
                if (resolved && !cloned && !failure) {
                    // Keep the original security-scoped path when the provider
                    // returned a temporary path valid only inside its accessor.
                    source = url;
                    if (expectFolder && ![resolved.path isEqualToString:readURL.path]) {
                        NSUInteger prefix = readURL.pathComponents.count;
                        for (NSUInteger i=prefix; i<resolved.pathComponents.count; ++i)
                            source = [source URLByAppendingPathComponent:resolved.pathComponents[i]];
                    }
                }
            }];
        if (!cloned && !source && !failure) {
            failure = coordinationError.localizedDescription ?: @"Файлы не предоставили доступ к игре.";
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (cloned) { progress(1); completion(nil); }
            else if (!source) completion(failure);
            else [self.part addFile:source progress:progress done:completion];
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
