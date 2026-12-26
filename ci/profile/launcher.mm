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

namespace {

struct Row {
  std::string key, title;
  std::vector<std::pair<std::string, std::string>> choices;  // value, label
  std::string fast, balanced, original;                     // the three presets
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
      {"Bloom", "Свечение (Bloom)"},
      {"Hdr", "HDR"},
      {"ReflectionHdr", "HDR отражений"}};
  const auto found = titles.find(name);
  return found == titles.end() ? name : found->second;
}

std::string Label(const fc3::Option& option, const std::string& value) {
  if (option.name == "Bloom" || option.name == "Hdr" || option.name == "ReflectionHdr") {
    return value == "0" ? "выкл" : "вкл";
  }
  std::string label = value == "off" ? "выкл" : value;
  if (value == option.original) label += " (как в игре)";
  else if (value == option.split) label += " (облегчённое)";
  return label;
}

std::vector<Row> Rows(const std::vector<fc3::Option>& options) {
  std::vector<Row> rows = {
      // XLanguage ids. The game has it only if its disc does.
      {"lang", "Язык игры", {{"12", "русский"}, {"1", "английский"}}, "12", "12", "12"},
      {"hoist", "Ускорение отрисовки (опыт)", {{"1", "вкл"}, {"0", "выкл"}}, "1", "1", "1"},
      {"res", "Разрешение",
       {{"0", "1280×720"}, {"1", "960×540 (опыт 1)"}, {"2", "960×540 (опыт 2)"}}, "0", "0", "0"},
      {"fps", "Ограничение FPS",
       {{"32258", "30"}, {"41666", "24"}, {"0", "без ограничения"}}, "32258", "32258", "32258"}};
  for (const auto& option : options) {
    Row row{option.name, Title(option.name), {}, option.split, option.split, option.original};
    for (const auto& value : option.values) row.choices.push_back({value, Label(option, value)});
    // Split screen has no shadows; the balanced preset keeps them.
    if (option.name == "ShadowQuality") row.balanced = option.original;
    rows.push_back(row);
    if (option.name == "ShadowQuality") {
      rows.push_back({"shadowsize", "Чёткость теней",
                      {{"1", "полная"}, {"2", "половина"}, {"4", "четверть"}}, "4", "2", "1"});
    }
  }
  // Clean-up: things that change the look, not the game.
  rows.push_back({"clean.ao", "Затенение (AO)", {{"1", "убрать"}, {"0", "оставить"}}, "1", "1", "0"});
  rows.push_back({"clean.decals", "Декали (следы, пятна)",
                  {{"none", "убрать"}, {"few", "мало"}, {"game", "как в игре"}}, "none", "none", "game"});
  rows.push_back({"clean.small", "Мелкие объекты вдали",
                  {{"3", "убирать сильно"}, {"2", "убирать"}, {"1", "как в игре"}}, "3", "2", "1"});
  rows.push_back({"clean.post", "Размытие и сглаживание", {{"1", "убрать"}, {"0", "как в игре"}},
                  "1", "1", "0"});
  rows.push_back({"aniso", "Фильтрация текстур",
                  {{"-1", "как в игре"}, {"0", "выкл"}, {"3", "4x"}, {"5", "16x"}}, "-1", "-1", "-1"});
  rows.push_back({"gamma", "Точность цвета",
                  {{"false", "быстрая"}, {"true", "полная"}}, "false", "false", "true"});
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
  for (const Row& row : _rows) {
    _chosen[row.key] = row.balanced;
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

- (UIButton*)button:(NSString*)title action:(void (^)(void))action {
  UIButtonConfiguration* look = UIButtonConfiguration.grayButtonConfiguration;
  look.title = title;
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
    if (row.key == "lang" || row.key == "hoist") continue;  // not a graphics setting
    _chosen[row.key] = which == 0 ? row.fast : which == 1 ? row.balanced : row.original;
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

- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.systemBackgroundColor;
  self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  __weak FC3Launcher* weak = self;

  UIStackView* presets = [[UIStackView alloc] initWithArrangedSubviews:@[
    [self button:@"Быстро" action:^{ [weak preset:0]; }],
    [self button:@"Баланс" action:^{ [weak preset:1]; }],
    [self button:@"Как в игре" action:^{ [weak preset:2]; }]
  ]];
  presets.distribution = UIStackViewDistributionFillEqually;
  presets.spacing = 8;

  UIStackView* list = [[UIStackView alloc] init];
  list.axis = UILayoutConstraintAxisVertical;
  list.spacing = 6;
  if (_warning.length) {
    UILabel* label = [[UILabel alloc] init];
    label.text = _warning;
    label.textColor = UIColor.systemOrangeColor;
    label.numberOfLines = 0;
    [list addArrangedSubview:label];
  }
  for (const Row& row : _rows) {
    UILabel* label = [[UILabel alloc] init];
    label.text = Text(row.title);
    UIButton* button = [self button:@"" action:^{}];
    button.showsMenuAsPrimaryAction = YES;
    [button setContentHuggingPriority:UILayoutPriorityRequired
                              forAxis:UILayoutConstraintAxisHorizontal];
    [_buttons addObject:button];
    UIStackView* line = [[UIStackView alloc] initWithArrangedSubviews:@[ label, button ]];
    line.alignment = UIStackViewAlignmentCenter;
    line.spacing = 12;
    [list addArrangedSubview:line];
  }

  UIButtonConfiguration* look = UIButtonConfiguration.filledButtonConfiguration;
  look.title = @"Играть";
  _playButton = [UIButton buttonWithConfiguration:look
                                    primaryAction:[UIAction actionWithHandler:^(UIAction*) {
                                      [weak start];
                                    }]];

  UIScrollView* scroll = [[UIScrollView alloc] init];
  for (UIView* view in @[ presets, scroll, _playButton, list ]) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
  }
  [self.view addSubview:presets];
  [self.view addSubview:scroll];
  [self.view addSubview:_playButton];
  [scroll addSubview:list];
  UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [presets.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
    [presets.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
    [presets.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
    [scroll.topAnchor constraintEqualToAnchor:presets.bottomAnchor constant:8],
    [scroll.leadingAnchor constraintEqualToAnchor:presets.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:presets.trailingAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:_playButton.topAnchor constant:-8],
    [_playButton.leadingAnchor constraintEqualToAnchor:presets.leadingAnchor],
    [_playButton.trailingAnchor constraintEqualToAnchor:presets.trailingAnchor],
    [_playButton.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
    [list.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
    [list.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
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
  setenv("FC3_RES", chosen["res"].c_str(), 1);
  setenv("FC3_FRAME_US", chosen["fps"].c_str(), 1);
  std::ofstream(overrides, std::ios::trunc)
      << "[gpu]\nvsync = false\nanisotropic_override = " << chosen["aniso"]
      << "\n\n[kernel]\nuser_language = " << chosen["lang"] << "\n\n[gpu.xenos]\ngamma_render_target_as_unorm16 = " << chosen["gamma"] << "\n";

  std::map<std::string, std::string> graphics;
  bool changed = chosen["shadowsize"] != "1" && !chosen["shadowsize"].empty();
  for (const Option& option : options) {
    graphics[option.name] = chosen[option.name];
    changed = changed || chosen[option.name] != option.original;
  }
  for (const auto& [key, off] :
       {std::pair{"clean.ao", "0"}, {"clean.decals", "game"}, {"clean.small", "1"}, {"clean.post", "0"}}) {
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
