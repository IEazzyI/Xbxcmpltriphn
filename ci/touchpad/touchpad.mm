// On-screen gamepad, shown only while no real controller is connected.
#import <GameController/GameController.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#include <dlfcn.h>
#include <mach/mach.h>
#include <os/proc.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>

#include "vpad.h"

static fc3::VirtualPad g_pad;

typedef NS_ENUM(NSInteger, FC3Kind) { FC3Button, FC3Trigger, FC3Stick };

@interface FC3Control : NSObject
@property(nonatomic) FC3Kind kind;
@property(nonatomic) int code;  // SDL button, or 0 left and 1 right
@property(nonatomic) CGPoint center;
@property(nonatomic) CGFloat radius;
@property(nonatomic, strong) CAShapeLayer* shape;
@property(nonatomic, strong) CAShapeLayer* knob;  // sticks only
@property(nonatomic, strong) CATextLayer* label;
@property(nonatomic, strong) UITouch* touch;
@property(nonatomic) CGPoint origin;  // where the thumb landed on a stick
@end
@implementation FC3Control
@end

@interface FC3PadView : UIView
@end

@implementation FC3PadView {
  NSMutableArray<FC3Control*>* _controls;
}

- (instancetype)initWithFrame:(CGRect)frame {
  self = [super initWithFrame:frame];
  self.multipleTouchEnabled = YES;
  self.backgroundColor = UIColor.clearColor;
  self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _controls = [NSMutableArray array];
  [self add:FC3Stick code:0 title:@""];
  [self add:FC3Stick code:1 title:@""];
  [self add:FC3Trigger code:0 title:@"LT"];
  [self add:FC3Trigger code:1 title:@"RT"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_LEFT_SHOULDER title:@"LB"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER title:@"RB"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_SOUTH title:@"A"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_EAST title:@"B"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_WEST title:@"X"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_NORTH title:@"Y"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_DPAD_UP title:@"▲"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_DPAD_DOWN title:@"▼"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_DPAD_LEFT title:@"◀"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_DPAD_RIGHT title:@"▶"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_BACK title:@"BACK"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_START title:@"START"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_LEFT_STICK title:@"L3"];
  [self add:FC3Button code:SDL_GAMEPAD_BUTTON_RIGHT_STICK title:@"R3"];
  return self;
}

- (CAShapeLayer*)circle {
  CAShapeLayer* layer = [CAShapeLayer layer];
  layer.fillColor = [UIColor colorWithWhite:0 alpha:0.25].CGColor;
  layer.strokeColor = [UIColor colorWithWhite:1 alpha:0.45].CGColor;
  layer.lineWidth = 1.5;
  [self.layer addSublayer:layer];
  return layer;
}

- (void)add:(FC3Kind)kind code:(int)code title:(NSString*)title {
  FC3Control* control = [FC3Control new];
  control.kind = kind;
  control.code = code;
  control.shape = [self circle];
  if (kind == FC3Stick) control.knob = [self circle];
  CATextLayer* label = [CATextLayer layer];
  label.string = title;
  label.alignmentMode = kCAAlignmentCenter;
  label.foregroundColor = [UIColor colorWithWhite:1 alpha:0.8].CGColor;
  label.contentsScale = UIScreen.mainScreen.scale;
  [self.layer addSublayer:label];
  control.label = label;
  [_controls addObject:control];
}

static UIBezierPath* Circle(CGPoint c, CGFloat r) {
  return [UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - r, c.y - r, 2 * r, 2 * r)];
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const UIEdgeInsets safe = self.safeAreaInsets;
  const CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
  const CGFloat s = std::min(w, h) / 390.0;  // designed on a 390 pt tall screen
  const CGFloat l = std::max<CGFloat>(safe.left, 16), r = w - std::max<CGFloat>(safe.right, 16);
  const CGFloat b = h - std::max<CGFloat>(safe.bottom, 12);
  const struct { CGFloat x, y, radius; } at[] = {
      {l + 85 * s, b - 85 * s, 55 * s},    // left stick
      {r - 200 * s, b - 70 * s, 50 * s},   // right stick
      {l + 45 * s, 100 * s, 32 * s},       // LT
      {r - 45 * s, 100 * s, 32 * s},       // RT
      {l + 45 * s, 36 * s, 27 * s},        // LB
      {r - 45 * s, 36 * s, 27 * s},        // RB
      {r - 75 * s, b - 45 * s, 27 * s},    // A
      {r - 28 * s, b - 95 * s, 27 * s},    // B
      {r - 122 * s, b - 95 * s, 27 * s},  // X
      {r - 75 * s, b - 145 * s, 27 * s},   // Y
      {l + 205 * s, b - 108 * s, 20 * s},  // up
      {l + 205 * s, b - 28 * s, 20 * s},   // down
      {l + 165 * s, b - 68 * s, 20 * s},   // left
      {l + 245 * s, b - 68 * s, 20 * s},   // right
      {w / 2 - 45 * s, 28 * s, 22 * s},    // BACK
      {w / 2 + 45 * s, 28 * s, 22 * s},    // START
      {l + 160 * s, b - 160 * s, 24 * s},  // L3
      {r - 282 * s, b - 35 * s, 24 * s},   // R3
  };
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (NSUInteger i = 0; i < _controls.count; ++i) {
    FC3Control* c = _controls[i];
    c.center = CGPointMake(at[i].x, at[i].y);
    c.radius = at[i].radius;
    c.shape.path = Circle(c.center, c.radius).CGPath;
    c.knob.path = Circle(c.center, c.radius * 0.45).CGPath;
    const CGFloat font = std::min<CGFloat>(c.radius * 0.7, 18 * s);
    c.label.fontSize = font;
    c.label.frame = CGRectMake(c.center.x - c.radius, c.center.y - font * 0.6, 2 * c.radius,
                               font * 1.3);
  }
  [CATransaction commit];
}

// The nearest control under the finger; anything else goes through to the game.
- (FC3Control*)controlAt:(CGPoint)p {
  FC3Control* best = nil;
  CGFloat bestScore = 1.25;
  for (FC3Control* c in _controls) {
    const CGFloat score = std::hypot(p.x - c.center.x, p.y - c.center.y) / c.radius;
    if (!c.touch && score < bestScore) {
      best = c;
      bestScore = score;
    }
  }
  return best;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent*)event {
  return [self controlAt:point] != nil;
}

- (void)press:(FC3Control*)c down:(BOOL)down {
  if (c.kind == FC3Button) g_pad.Button(static_cast<SDL_GamepadButton>(c.code), down);
  if (c.kind == FC3Trigger) g_pad.Trigger(c.code == 1, down);
  c.shape.fillColor = [UIColor colorWithWhite:down ? 1 : 0 alpha:down ? 0.4 : 0.25].CGColor;
}

- (void)move:(FC3Control*)c to:(CGPoint)p {
  CGFloat x = (p.x - c.origin.x) / c.radius, y = (p.y - c.origin.y) / c.radius;
  const CGFloat length = std::hypot(x, y);
  if (length > 1) {
    x /= length;
    y /= length;
  }
  g_pad.Stick(c.code == 1, x, y);
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  c.knob.transform = CATransform3DMakeTranslation(x * c.radius, y * c.radius, 0);
  [CATransaction commit];
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  for (UITouch* touch in touches) {
    const CGPoint p = [touch locationInView:self];
    FC3Control* c = [self controlAt:p];
    if (!c) continue;
    c.touch = touch;
    if (c.kind == FC3Stick) {
      c.origin = p;
      [self move:c to:p];
    } else {
      [self press:c down:YES];
    }
  }
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  for (FC3Control* c in _controls) {
    if (c.kind == FC3Stick && c.touch && [touches containsObject:c.touch]) {
      [self move:c to:[c.touch locationInView:self]];
    }
  }
}

- (void)lift:(FC3Control*)c {
  c.touch = nil;
  if (c.kind == FC3Stick) {
    c.origin = CGPointZero;
    [self move:c to:CGPointZero];
  } else {
    [self press:c down:NO];
  }
}

- (void)releaseAll {
  for (FC3Control* c in _controls) {
    if (c.touch) [self lift:c];
  }
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  for (FC3Control* c in _controls) {
    if (c.touch && [touches containsObject:c.touch]) [self lift:c];
  }
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  [self touchesEnded:touches withEvent:event];
}

@end

static FC3PadView* g_view;

// Frames the game drew and frames made between them, counted inside the emulator's graphics
// library (ci/framegen.py). Looked up by name, as that library is not linked here directly.
static std::atomic<uint64_t>* Frames() {
  static auto* frames = static_cast<std::atomic<uint64_t>*>(dlsym(RTLD_DEFAULT, "fc3_frames"));
  static std::atomic<uint64_t> none[2];
  return frames ? frames : none;
}

// The monitor in the top left: frame rate, memory, heat. Also written to boot-log.txt.
static void Monitor(UIWindow* window) {
  static UILabel* label;
  static uint64_t lastGame, lastMade;
  static CFTimeInterval lastTime;
  static int reports;
  const CFTimeInterval now = CACurrentMediaTime();
  if (now - lastTime < 1.0) {
    if (label) [window bringSubviewToFront:label];
    return;
  }
  const uint64_t game = Frames()[0].load(), made = Frames()[1].load();
  const double gameRate = (game - lastGame) / (now - lastTime);
  const double madeRate = (made - lastMade) / (now - lastTime);
  lastGame = game;
  lastMade = made;
  lastTime = now;

  task_vm_info_data_t info = {};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  double used = 0;
  if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) ==
      KERN_SUCCESS) {
    used = info.phys_footprint / 1048576.0;
  }
  const double left = os_proc_available_memory() / 1048576.0;
  static id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  const double video = device.currentAllocatedSize / 1048576.0;
  NSProcessInfo* process = NSProcessInfo.processInfo;
  const int heat = static_cast<int>(process.thermalState);
  if (reports++ % 10 == 0) {
    std::fprintf(stderr,
                 "perf: fps=%.1f made=%.1f ram=%.0fMB free=%.0fMB gpumem=%.0fMB thermal=%d "
                 "lowpower=%d\n",
                 gameRate, madeRate, used, left, video, heat, process.lowPowerModeEnabled ? 1 : 0);
    std::fflush(stderr);
  }

  const char* wanted = std::getenv("FC3_HUD");
  if (!wanted || wanted[0] != '1') return;
  if (!label) {
    label = [[UILabel alloc] init];
    label.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    label.textColor = UIColor.whiteColor;
    label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
    label.numberOfLines = 0;
    label.userInteractionEnabled = NO;
    label.layer.cornerRadius = 6;
    label.clipsToBounds = YES;
  }
  if (label.superview != window) [window addSubview:label];
  NSArray<NSString*>* heats = @[ @"норма", @"тёплый", @"горячий", @"перегрев" ];
  NSString* rate = madeRate > 0.5 ? [NSString stringWithFormat:@"ФПС %.0f  (на экране %.0f)",
                                                               gameRate, gameRate + madeRate]
                                  : [NSString stringWithFormat:@"ФПС %.0f", gameRate];
  label.text = [NSString stringWithFormat:@" %@ \n ОЗУ %.0f МБ, свободно %.0f \n Видеопамять %.0f МБ \n Нагрев: %@%@ ",
                                          rate, used, left, video, heats[std::clamp(heat, 0, 3)],
                                          process.lowPowerModeEnabled ? @", энергосбережение!" : @""];
  [label sizeToFit];
  label.frame = CGRectMake(window.safeAreaInsets.left + 90, 6, label.frame.size.width + 4,
                           label.frame.size.height + 4);
  [window bringSubviewToFront:label];
}

static UIWindow* GameWindow() {
  int count = 0;
  SDL_Window** windows = SDL_GetWindows(&count);
  UIWindow* found = nil;
  for (int i = 0; windows && i < count && !found; ++i) {
    found = (__bridge UIWindow*)SDL_GetPointerProperty(SDL_GetWindowProperties(windows[i]),
                                                       SDL_PROP_WINDOW_UIKIT_WINDOW_POINTER, nullptr);
  }
  SDL_free(windows);
  return found;
}

// Polled, so it does not matter in which order the game, SDL and iOS come up.
static void Update() {
  UIWindow* window = GameWindow();
  if (!window) return;
  Monitor(window);
  if (!SDL_WasInit(SDL_INIT_GAMEPAD)) return;
  if (GCController.controllers.count > 0) {
    [g_view releaseAll];
    g_view.hidden = YES;
    g_pad.Detach();
    return;
  }
  if (!g_pad.Attach()) return;
  if (!g_view) g_view = [[FC3PadView alloc] initWithFrame:window.bounds];
  if (g_view.superview != window) [window addSubview:g_view];
  g_view.hidden = NO;
  [window bringSubviewToFront:g_view];
}

extern "C" void FC3_StartTouchPad() {
  dispatch_async(dispatch_get_main_queue(), ^{
    static NSTimer* timer;
    if (timer) return;
    timer = [NSTimer timerWithTimeInterval:0.5
                                   repeats:YES
                                     block:^(NSTimer*) {
                                       Update();
                                     }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
  });
}
