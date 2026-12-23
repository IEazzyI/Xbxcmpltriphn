// The on-screen controls appear to the game as an ordinary SDL gamepad.
#pragma once
#include <SDL3/SDL.h>

namespace fc3 {

class VirtualPad {
 public:
  bool attached() const { return joystick_ != nullptr; }

  bool Attach() {
    if (joystick_) return true;
    SDL_VirtualJoystickDesc desc;
    SDL_INIT_INTERFACE(&desc);
    desc.type = SDL_JOYSTICK_TYPE_GAMEPAD;
    desc.name = "FC3 Touch Controls";
    desc.naxes = SDL_GAMEPAD_AXIS_COUNT;
    desc.nbuttons = SDL_GAMEPAD_BUTTON_DPAD_RIGHT + 1;
    id_ = SDL_AttachVirtualJoystick(&desc);
    if (!id_) return false;
    joystick_ = SDL_OpenJoystick(id_);
    if (!joystick_) {
      SDL_DetachVirtualJoystick(id_);
      return false;
    }
    // A virtual trigger rests at the bottom of its range, not in the middle.
    Trigger(false, false);
    Trigger(true, false);
    return true;
  }

  void Detach() {
    if (!joystick_) return;
    SDL_CloseJoystick(joystick_);
    SDL_DetachVirtualJoystick(id_);
    joystick_ = nullptr;
  }

  void Button(SDL_GamepadButton button, bool down) {
    if (!joystick_) return;
    SDL_SetJoystickVirtualButton(joystick_, button, down);
    SDL_UpdateJoysticks();  // so that a quick tap is not lost
  }

  void Trigger(bool right, bool down) {
    if (!joystick_) return;
    SDL_SetJoystickVirtualAxis(joystick_, right ? SDL_GAMEPAD_AXIS_RIGHT_TRIGGER
                                                : SDL_GAMEPAD_AXIS_LEFT_TRIGGER,
                               down ? SDL_JOYSTICK_AXIS_MAX : SDL_JOYSTICK_AXIS_MIN);
    SDL_UpdateJoysticks();
  }

  // x and y are -1..1, y pointing down as on the screen.
  void Stick(bool right, float x, float y) {
    if (!joystick_) return;
    SDL_SetJoystickVirtualAxis(joystick_, right ? SDL_GAMEPAD_AXIS_RIGHTX : SDL_GAMEPAD_AXIS_LEFTX,
                               static_cast<Sint16>(x * SDL_JOYSTICK_AXIS_MAX));
    SDL_SetJoystickVirtualAxis(joystick_, right ? SDL_GAMEPAD_AXIS_RIGHTY : SDL_GAMEPAD_AXIS_LEFTY,
                               static_cast<Sint16>(y * SDL_JOYSTICK_AXIS_MAX));
    SDL_UpdateJoysticks();
  }

 private:
  SDL_Joystick* joystick_ = nullptr;
  SDL_JoystickID id_ = 0;
};

}  // namespace fc3
