// The settings screen shown before the game loads.
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <map>
#include <string>
#include <vector>

#include "launcher.h"
#include "lightprofile.h"
#include "opening.h"

namespace {

struct Row {
  std::string section, key, title, hint;
  std::vector<std::pair<std::string, std::string>> choices;  // value, label
  std::string fast, balanced, memory, original;             // the presets
};

std::string Title(const std::string& name) {
  static const std::map<std::string, std::string> titles = {
      {"ShadowQuality", "Тени"},
      {"VegetationQuality", "Растительность"},
      {"TerrainQuality", "Ландшафт"},
      {"GeometryQuality", "Геометрия"},
      {"TextureQuality", "Текстуры"},
      {"TextureResolutionQuality", "Разрешение текстур"},
      {"WaterQuality", "Вода"},
      {"PostFxQuality", "Постобработка"},
      {"AmbientQuality", "Окружающее освещение"},
      {"DeferredAmbientQuality", "Мягкое затенение"},
      {"EnvironmentQuality", "Окружение"},
      {"Bloom", "Свечение вокруг ярких мест"},
      {"Hdr", "Расширенный диапазон яркости (HDR)"},
      {"ReflectionHdr", "HDR в отражениях"}};
  const auto found = titles.find(name);
  return found == titles.end() ? name : found->second;
}

// The game's names of its quality levels, in Russian.
std::string Level(const std::string& value) {
  static const std::map<std::string, std::string> levels = {
      {"off", "выключено"},       {"low", "низкое"},
      {"medium", "среднее"},      {"high", "высокое"},
      {"veryhigh", "очень высокое"}, {"ultrahigh", "ультра"},
      {"default", "обычное"},     {"console", "консольное"},
      {"xenon", "как на Xbox 360"}, {"xenon_splitscreen", "облегчённое (для двоих)"}};
  const auto found = levels.find(value);
  return found == levels.end() ? value : found->second;
}

std::string Label(const fc3::Option& option, const std::string& value) {
  if (option.name == "Bloom" || option.name == "Hdr" || option.name == "ReflectionHdr") {
    return value == "0" ? "выкл" : "вкл";
  }
  std::string label = Level(value);
  if (value == option.original) label += " · как в игре";
  return label;
}

std::vector<Row> Rows(const std::vector<fc3::Option>& options) {
  const char* general = "Основное";
  const char* picture = "Картинка и плавность";
  const char* world = "Качество мира";
  const char* clean = "Убрать лишнее";
  const char* memory = "Память и загрузка";
  const char* extra = "Ускорение и проверка";
  // section, key, title, hint, choices, fast, balanced, memory, original
  std::vector<Row> rows = {
      // XLanguage ids. The game has it only if its disc does.
      {general, "lang", "Язык игры", "Русский есть, только если он есть на диске",
       {{"12", "русский"}, {"1", "английский"}}, "12", "12", "12", "12"},
      {general, "hud", "Счётчики на экране", "ФПС, память, видеопамять, нагрев",
       {{"1", "показывать"}, {"0", "скрыть"}}, "1", "1", "1", "1"},

      {picture, "framegen", "Генерация кадров ×2 (опыт)", "Плавнее, но может отнять несколько ФПС",
       {{"1", "вкл"}, {"0", "выкл"}}, "0", "0", "0", "0"},
      {picture, "fps", "Ограничение кадров игры", "",
       {{"32258", "30"}, {"41666", "24"}, {"0", "без ограничения"}}, "32258", "32258", "32258",
       "32258"},
      {picture, "res", "Разрешение игры", "960×540 пока не проверено",
       {{"0", "1280×720"}, {"1", "960×540 (вариант 1)"}, {"2", "960×540 (вариант 2)"}},
       "0", "0", "0", "0"},
      {picture, "swap", "Вывод на экран", "1280×720 — проверка: меньше работы, чуть мягче",
       {{"0", "в размер экрана"}, {"1", "1280×720"}}, "0", "0", "0", "0"},
      {picture, "aniso", "Фильтрация текстур", "Чёткость земли и стен вдали",
       {{"-1", "как в игре"}, {"0", "выкл"}, {"3", "4×"}, {"5", "16×"}}, "-1", "-1", "-1", "-1"},
      {picture, "gamma", "Точность цвета", "",
       {{"false", "быстрая"}, {"true", "полная"}}, "false", "false", "false", "true"},
      {picture, "cfg.AlphaToCoverage", "Сглаживание листвы", "MSAA ×2 задаёт сама игра, оно остаётся",
       {{"0", "выкл"}, {"1", "вкл"}}, "0", "0", "0", "1"}};
  for (const auto& option : options) {
    Row row{world,        option.name,  Title(option.name), "",          {},
            option.split, option.split, option.split,       option.original};
    for (const auto& value : option.values) row.choices.push_back({value, Label(option, value)});
    // Split screen has no shadows; the other presets keep them.
    if (option.name == "ShadowQuality") row.balanced = row.memory = option.original;
    rows.push_back(row);
    if (option.name == "ShadowQuality") {
      rows.push_back({world, "shadowsize", "Чёткость теней", "",
                      {{"1", "полная"}, {"2", "половина"}, {"4", "четверть"}}, "4", "2", "4", "1"});
      rows.push_back({world, "shadow.range", "Дальность теней", "Ближе — меньше рисовать",
                      {{"1", "как в игре"}, {"2", "вдвое ближе"}}, "2", "1", "2", "1"});
    }
  }
  const std::vector<Row> rest = {
      {world, "cfg.Quality", "Общий профиль игры", "",
       {{"xenon", "Xbox 360"}, {"high", "высокий"}}, "xenon", "xenon", "xenon", "high"},
      {world, "cfg.MaxFps", "Ограничение внутри игры", "",
       {{"30", "30"}, {"9999", "без ограничения"}}, "30", "30", "30", "9999"},

      {clean, "clean.ao", "Затенение в углах (AO)", "",
       {{"1", "убрать"}, {"0", "оставить"}}, "1", "1", "1", "0"},
      {clean, "clean.decals", "Следы и пятна (декали)", "",
       {{"none", "убрать"}, {"few", "мало"}, {"game", "как в игре"}}, "none", "none", "none", "game"},
      {clean, "clean.small", "Мелкие предметы вдали", "",
       {{"3", "убирать сильно"}, {"2", "убирать"}, {"1", "как в игре"}}, "3", "2", "3", "1"},
      {picture, "fxaa", "Сглаживание краёв (FXAA)", "Без него видны пиксели, особенно на карте",
       {{"1", "вкл"}, {"0", "выкл"}}, "1", "1", "1", "1"},

      {clean, "clean.post", "Размытие в движении и вдали", "Без него картинка резче",
       {{"1", "убрать"}, {"0", "как в игре"}}, "1", "1", "1", "0"},

      {memory, "texmem", "Память под текстуры", "Больше — реже подгрузки, меньше — не вылетает",
       {{"256", "экономно, 256 МБ"}, {"384", "обычно, 384 МБ"}, {"768", "много, 768 МБ"}},
       "384", "384", "256", "384"},
      {memory, "cfg.SkipMips", "Детальность текстур", "Уменьшенная экономит память, но мягче",
       {{"1", "уменьшенная"}, {"0", "полная"}}, "1", "1", "1", "0"},
      {memory, "cfg.DisableMip0Loading", "Самые крупные текстуры", "",
       {{"1", "не загружать"}, {"0", "загружать"}}, "1", "1", "1", "0"},
      {memory, "preload", "Подготовка шейдеров при загрузке", "Меньше — быстрее старт",
       {{"500", "500, по 60 за кадр"}, {"2000", "2000, по 200 за кадр"}},
       "500", "500", "500", "2000"},

      {extra, "hoist", "Ускорение отрисовки", "Если пропадают предметы — выключи",
       {{"1", "вкл"}, {"0", "выкл"}}, "1", "1", "1", "1"},
      {extra, "area", "Пропускать пустую часть кадра", "Картинка та же. Сбои — выключи",
       {{"1", "вкл"}, {"0", "выкл"}}, "1", "1", "1", "1"},
      {extra, "psubmit", "Параллельная отправка команд", "Опыт: может дать пару кадров",
       {{"0", "выкл"}, {"1", "вкл"}}, "0", "0", "0", "0"},
      {extra, "memexport", "Синхронизация с видеочипом", "Быстрая может ломать эффекты",
       {{"true", "точная"}, {"false", "быстрая (опыт)"}}, "true", "true", "true", "true"}};
  rows.insert(rows.end(), rest.begin(), rest.end());
  return rows;
}

NSString* Text(const std::string& text) { return [NSString stringWithUTF8String:text.c_str()] ?: @"?"; }

}  // namespace

@interface FC3Launcher : UIViewController
@property(nonatomic) BOOL play;
- (instancetype)initWithRows:(std::vector<Row>)rows warning:(NSString*)warning;
- (std::map<std::string, std::string>)chosen;
@end

@implementation FC3Launcher {
  std::vector<Row> _rows;
  std::map<std::string, std::string> _chosen;
  NSMutableArray<UIButton*>* _buttons;
  NSString* _warning;
  UIButton* _playButton;
}

- (instancetype)initWithRows:(std::vector<Row>)rows warning:(NSString*)warning {
  if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
  _rows = std::move(rows);
  _warning = warning;
  _buttons = [NSMutableArray array];
  NSDictionary* saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"fc3.launcher"];
  // Phones with 4 GB (iPhone 13 and alike) start with the choices that save memory.
  const BOOL small = NSProcessInfo.processInfo.physicalMemory < 5000000000ull;
  for (const Row& row : _rows) {
    _chosen[row.key] = small ? row.memory : row.balanced;
    NSString* value = saved[Text(row.key)];
    for (const auto& choice : row.choices) {
      if ([value isKindOfClass:NSString.class] && choice.first == value.UTF8String) {
        _chosen[row.key] = choice.first;
      }
    }
  }
  return self;
}

- (std::map<std::string, std::string>)chosen { return _chosen; }

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
  return UIInterfaceOrientationMaskLandscape;
}

static UIColor* Accent() { return [UIColor colorWithRed:0.96 green:0.55 blue:0.13 alpha:1]; }

static UILabel* Words(NSString* text, CGFloat size, UIFontWeight weight, UIColor* color) {
  UILabel* label = [[UILabel alloc] init];
  label.text = text;
  label.font = [UIFont systemFontOfSize:size weight:weight];
  label.textColor = color;
  label.numberOfLines = 0;
  return label;
}

static UIStackView* Stack(UILayoutConstraintAxis axis, CGFloat spacing, NSArray<UIView*>* views) {
  UIStackView* stack = [[UIStackView alloc] initWithArrangedSubviews:views];
  stack.axis = axis;
  stack.spacing = spacing;
  return stack;
}

- (UIButton*)button:(NSString*)title action:(void (^)(void))action {
  UIButtonConfiguration* look = UIButtonConfiguration.tintedButtonConfiguration;
  look.title = title;
  look.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  look.baseForegroundColor = Accent();
  look.baseBackgroundColor = Accent();
  return [UIButton buttonWithConfiguration:look
                             primaryAction:[UIAction actionWithHandler:^(UIAction*) { action(); }]];
}

- (void)refresh {
  for (size_t i = 0; i < _rows.size(); ++i) {
    const Row& row = _rows[i];
    NSMutableArray<UIAction*>* actions = [NSMutableArray array];
    NSString* current = @"?";
    for (const auto& choice : row.choices) {
      const std::string key = row.key, value = choice.first;
      __weak FC3Launcher* weak = self;
      UIAction* action = [UIAction actionWithTitle:Text(choice.second)
                                             image:nil
                                        identifier:nil
                                           handler:^(UIAction*) { [weak choose:value forKey:key]; }];
      if (_chosen[row.key] == value) {
        action.state = UIMenuElementStateOn;
        current = Text(choice.second);
      }
      [actions addObject:action];
    }
    UIButtonConfiguration* look = _buttons[i].configuration;
    look.title = current;
    _buttons[i].configuration = look;
    _buttons[i].menu = [UIMenu menuWithChildren:actions];
  }
}

- (void)choose:(const std::string&)value forKey:(const std::string&)key {
  _chosen[key] = value;
  [self refresh];
}

- (void)preset:(int)which {
  for (const Row& row : _rows) {
    // Not graphics settings.
    if (row.key == "lang" || row.key == "hud" || row.key == "hoist" || row.key == "psubmit" ||
        row.key == "area")
      continue;
    _chosen[row.key] = which == 0   ? row.fast
                       : which == 1 ? row.balanced
                       : which == 2 ? row.memory
                       : which == 4 ? row.fast
                                    : row.original;
  }
  // Against heat: the fast choices, fewer frames and fewer pixels on the way to the screen.
  if (which == 4) {
    _chosen["fps"] = "41666";
    _chosen["swap"] = "1";
  }
  [self refresh];
}

- (void)start {
  NSMutableDictionary* saved = [NSMutableDictionary dictionary];
  for (const auto& [key, value] : _chosen) saved[Text(key)] = Text(value);
  [NSUserDefaults.standardUserDefaults setObject:saved forKey:@"fc3.launcher"];
  UIButtonConfiguration* look = _playButton.configuration;
  look.title = @"Подготовка…";
  _playButton.configuration = look;
  _playButton.enabled = NO;
  self.play = YES;
}

- (UIView*)line:(const Row&)row {
  UIStackView* words = Stack(UILayoutConstraintAxisVertical, 1, @[
    Words(Text(row.title), 15, UIFontWeightMedium, UIColor.whiteColor)
  ]);
  if (!row.hint.empty()) {
    [words addArrangedSubview:Words(Text(row.hint), 11, UIFontWeightRegular,
                                    [UIColor colorWithWhite:1 alpha:0.5])];
  }
  UIButton* button = [self button:@"" action:^{}];
  button.showsMenuAsPrimaryAction = YES;
  [button setContentHuggingPriority:UILayoutPriorityRequired
                            forAxis:UILayoutConstraintAxisHorizontal];
  [button setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh + 1
                                          forAxis:UILayoutConstraintAxisHorizontal];
  [_buttons addObject:button];
  UIStackView* line = Stack(UILayoutConstraintAxisHorizontal, 10, @[ words, button ]);
  line.alignment = UIStackViewAlignmentCenter;
  return line;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.08 alpha:1];
  self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  __weak FC3Launcher* weak = self;

  UILabel* title = Words(@"FAR CRY 3", 24, UIFontWeightHeavy, Accent());
  UILabel* subtitle = Words(@"Настройки перед запуском", 13, UIFontWeightRegular,
                            [UIColor colorWithWhite:1 alpha:0.6]);
  UIStackView* presets = Stack(UILayoutConstraintAxisHorizontal, 8, @[
    [self button:@"Быстро" action:^{ [weak preset:0]; }],
    [self button:@"Баланс" action:^{ [weak preset:1]; }],
    [self button:@"Мало памяти" action:^{ [weak preset:2]; }],
    [self button:@"Меньше нагрев" action:^{ [weak preset:4]; }],
    [self button:@"Как в игре" action:^{ [weak preset:3]; }]
  ]);
  presets.distribution = UIStackViewDistributionFillProportionally;

  UIStackView* list = Stack(UILayoutConstraintAxisVertical, 6, @[]);
  if (_warning.length) {
    [list addArrangedSubview:Words(_warning, 14, UIFontWeightMedium, UIColor.systemOrangeColor)];
  }
  // One card per section, in the order the sections first appear.
  std::vector<std::string> sections;
  std::map<std::string, UIStackView*> cards;
  for (const Row& row : _rows) {
    if (!cards.count(row.section)) {
      sections.push_back(row.section);
      cards[row.section] = Stack(UILayoutConstraintAxisVertical, 10, @[]);
    }
  }
  // The buttons are matched to the rows by position.
  for (const Row& row : _rows) [cards[row.section] addArrangedSubview:[self line:row]];
  for (const std::string& section : sections) {
    UIStackView* card = cards[section];
    card.layoutMarginsRelativeArrangement = YES;
    card.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 14, 12, 14);
    card.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
    card.layer.cornerRadius = 14;
    UILabel* header = Words(Text(section), 13, UIFontWeightBold, Accent());
    [list addArrangedSubview:header];
    [list addArrangedSubview:card];
    [list setCustomSpacing:14 afterView:card];
  }

  UIButtonConfiguration* look = UIButtonConfiguration.filledButtonConfiguration;
  look.title = @"Играть";
  look.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  look.baseBackgroundColor = Accent();
  look.baseForegroundColor = UIColor.blackColor;
  look.contentInsets = NSDirectionalEdgeInsetsMake(12, 24, 12, 24);
  _playButton = [UIButton buttonWithConfiguration:look
                                    primaryAction:[UIAction actionWithHandler:^(UIAction*) {
                                      [weak start];
                                    }]];

  // Title, presets and "Play" on the left; the settings scroll on the right.
  UIStackView* side = Stack(UILayoutConstraintAxisVertical, 4, @[ title, subtitle ]);
  presets.axis = UILayoutConstraintAxisVertical;
  presets.distribution = UIStackViewDistributionFill;
  UIScrollView* scroll = [[UIScrollView alloc] init];
  for (UIView* view in @[ side, presets, scroll, _playButton, list ]) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
  }
  [self.view addSubview:side];
  [self.view addSubview:presets];
  [self.view addSubview:scroll];
  [self.view addSubview:_playButton];
  [scroll addSubview:list];
  UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [side.topAnchor constraintEqualToAnchor:safe.topAnchor constant:14],
    [side.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
    [side.widthAnchor constraintEqualToConstant:180],
    [presets.topAnchor constraintEqualToAnchor:side.bottomAnchor constant:8],
    [presets.leadingAnchor constraintEqualToAnchor:side.leadingAnchor],
    [presets.widthAnchor constraintEqualToAnchor:side.widthAnchor],
    [_playButton.leadingAnchor constraintEqualToAnchor:side.leadingAnchor],
    [_playButton.widthAnchor constraintEqualToAnchor:side.widthAnchor],
    [_playButton.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
    [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
    [scroll.leadingAnchor constraintEqualToAnchor:side.trailingAnchor constant:16],
    [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
    [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    [list.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
    [list.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],
    [list.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
    [list.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
    [list.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]
  ]];
  [self refresh];
}
@end

namespace {

// Runs on the main thread, keeping its run loop going until "Play".
std::map<std::string, std::string> Ask(const std::vector<fc3::Option>& options, NSString* warning) {
  FC3Launcher* screen = [[FC3Launcher alloc] initWithRows:Rows(options) warning:warning];
  UIWindowScene* scene = nil;
  for (UIScene* candidate in UIApplication.sharedApplication.connectedScenes) {
    if ([candidate isKindOfClass:UIWindowScene.class]) scene = (UIWindowScene*)candidate;
  }
  UIWindow* window = scene ? [[UIWindow alloc] initWithWindowScene:scene]
                           : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
  window.windowLevel = UIWindowLevelAlert;
  window.rootViewController = screen;
  [window makeKeyAndVisible];
  while (!screen.play) {
    @autoreleasepool {
      [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
  }
  // Let "preparing" appear before the work starts.
  [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
  const auto chosen = screen.chosen;
  window.hidden = YES;
  return chosen;
}

}  // namespace

namespace fc3 {

std::filesystem::path Launch(const std::filesystem::path& game, const std::filesystem::path& cache,
                             const std::filesystem::path& overrides) {
  const std::vector<Option> options = ReadOptions(game);
  NSString* warning = options.empty()
                          ? @"Настройки игры не прочитаны: проверь, что папка game на месте."
                          : @"";
  __block std::map<std::string, std::string> chosen;
  const std::vector<Option>* list = &options;
  if (NSThread.isMainThread) {
    chosen = Ask(*list, warning);
  } else {
    dispatch_sync(dispatch_get_main_queue(), ^{ chosen = Ask(*list, warning); });
  }
  for (const auto& [key, value] : chosen) {
    std::fprintf(stderr, "launcher: %s = %s\n", key.c_str(), value.c_str());
  }
  setenv("FC3_HOIST", chosen["hoist"].c_str(), 1);
  setenv("FC3_AREA", chosen["area"].c_str(), 1);
  // MoltenVK turns the commands into Metal ones on the submitting thread unless told otherwise.
  // Read when the Vulkan instance is made, which is after this.
  setenv("MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS", chosen["psubmit"] == "1" ? "0" : "1", 1);
  setenv("FC3_FRAMEGEN", chosen["framegen"].c_str(), 1);
  setenv("FC3_SWAP720", chosen["swap"].c_str(), 1);
  setenv("FC3_HUD", chosen["hud"].c_str(), 1);
  __block long hz = 60;
  if (NSThread.isMainThread) {
    hz = UIScreen.mainScreen.maximumFramesPerSecond;
  } else {
    dispatch_sync(dispatch_get_main_queue(), ^{ hz = UIScreen.mainScreen.maximumFramesPerSecond; });
  }
  setenv("FC3_HZ", std::to_string(hz).c_str(), 1);
  setenv("FC3_RES", chosen["res"].c_str(), 1);
  setenv("FC3_FRAME_US", chosen["fps"].c_str(), 1);
  // The music of the opening film, cut from the game's files once. No voice track is mixed in.
  const auto sound = cache.parent_path() / "fc3-opening.pcm";
  if (PrepareOpening(game, sound, -1)) {
    setenv("FC3_OPENING", sound.c_str(), 1);
  }

  // Texture cache: the soft limit, twice that as the hard one, and how long unused ones stay.
  const int soft = std::max(128, std::atoi(chosen["texmem"].c_str()));
  const int lifetime = soft < 384 ? 10 : soft > 384 ? 120 : 30;
  std::ofstream(overrides, std::ios::trunc)
      << "[gpu]\nvsync = false\nanisotropic_override = " << chosen["aniso"]
      << "\n\n[kernel]\nuser_language = " << chosen["lang"]
      << "\n\n[gpu.xenos]\ngamma_render_target_as_unorm16 = " << chosen["gamma"]
      << "\nreadback_memexport = " << chosen["memexport"]
      << "\ntexture_cache_memory_limit_soft = " << soft
      << "\ntexture_cache_memory_limit_hard = " << soft * 2
      << "\ntexture_cache_memory_limit_soft_lifetime = " << lifetime << "\n";

  std::map<std::string, std::string> graphics;
  bool changed = chosen["shadowsize"] != "1" && !chosen["shadowsize"].empty();
  for (const Option& option : options) {
    graphics[option.name] = chosen[option.name];
    changed = changed || chosen[option.name] != option.original;
  }
  const std::string preload = chosen["preload"];
  chosen["cfg.MaxShadersToPreload"] = preload;
  chosen["cfg.MaxShadersToPreloadPerFrame"] = preload == "500" ? "60" : "200";
  // The second value of each pair is what the game itself has.
  for (const auto& [key, off] : {std::pair{"clean.ao", "0"},
                                 {"clean.decals", "game"},
                                 {"clean.small", "1"},
                                 {"clean.post", "0"},
                                 {"shadow.range", "1"},
                                 {"fxaa", "1"},
                                 {"cfg.Quality", "high"},
                                 {"cfg.MaxFps", "9999"},
                                 {"cfg.MaxShadersToPreload", "2000"},
                                 {"cfg.MaxShadersToPreloadPerFrame", "200"},
                                 {"cfg.DisableMip0Loading", "0"},
                                 {"cfg.SkipMips", "0"},
                                 {"cfg.AlphaToCoverage", "1"}}) {
    graphics[key] = chosen[key];
    changed = changed || chosen[key] != off;
  }
  if (!changed) return game;
  return ApplyProfile(game, cache, graphics, std::max(1, std::atoi(chosen["shadowsize"].c_str())));
}

}  // namespace fc3

// Called by the title's device setup (ci/lowres.py). Mode 1 lowers all three of its sizes,
// mode 2 leaves the back buffer at 1280x720.
extern "C" int fc3_dimension(int pair, int original) {
  static const int mode = [] {
    const char* chosen = std::getenv("FC3_RES");
    return chosen ? std::atoi(chosen) : 0;
  }();
  if (mode == 0 || (mode == 2 && pair == 1)) return original;
  return original == 1280 ? 960 : 540;
}
