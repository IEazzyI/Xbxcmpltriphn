// On-screen gamepad, shown only while no real controller is connected.
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>
#include <cstdio>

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
  // Goes to boot-log.txt: a hot phone slows itself down, which looks like a slow game.
  static int ticks = 0;
  if (ticks++ % 20 == 0) {
    NSProcessInfo* process = NSProcessInfo.processInfo;
    std::fprintf(stderr, "perf: thermal=%d lowpower=%d\n", static_cast<int>(process.thermalState),
                 process.lowPowerModeEnabled ? 1 : 0);
    std::fflush(stderr);
  }
  UIWindow* window = GameWindow();
  if (!window || !SDL_WasInit(SDL_INIT_GAMEPAD)) return;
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
