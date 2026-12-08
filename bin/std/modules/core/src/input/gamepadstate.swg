#global #[Swag.Proven(.Overflow)]
#global public
#global namespace Input

using Math

#[Swag.EnumFlags]
internal enum RawGamepadButtons
{
    None = 0
    A
    B
    X
    Y
    LeftStick
    RightStick
    Start
    Back
    LeftShoulder
    RightShoulder
    DPadUp
    DPadDown
    DPadLeft
    DPadRight
}

// Target-neutral raw snapshot returned by a gamepad backend.
internal struct RawGamepadState
{
    buttons:      RawGamepadButtons
    leftStickX:   s16
    leftStickY:   s16
    rightStickX:  s16
    rightStickY:  s16
    leftTrigger:  u8
    rightTrigger: u8
}

// Captures the digital and analog state of a gamepad at one update.
struct GamepadState
{
    public readonly
    {
        pressed:  [GamepadButton] bool      // Whether each button or thresholded control is active.
        position: [GamepadButton] Point     // Normalized analog positions: sticks from -1 to 1 on both axes, triggers from 0 to 1 on `y`.
    }
}

impl GamepadState
{
    private func normalizedStick(value: s16)->f32 => Math.max(cast(f32, value) / 32767.0_f32, -1.0_f32)

    private mtd activationThreshold(button: GamepadButton)->f32 => .pressed[button] ? 0.7_f32 : 0.9_f32

    internal mtd update(raw: RawGamepadState)
    {
        using GamepadButton
        .pressed[A]             = raw.buttons.has(.A)
        .pressed[B]             = raw.buttons.has(.B)
        .pressed[X]             = raw.buttons.has(.X)
        .pressed[Y]             = raw.buttons.has(.Y)
        .pressed[LeftStick]     = raw.buttons.has(.LeftStick)
        .pressed[RightStick]    = raw.buttons.has(.RightStick)
        .pressed[Start]         = raw.buttons.has(.Start)
        .pressed[Back]          = raw.buttons.has(.Back)
        .pressed[LeftShoulder]  = raw.buttons.has(.LeftShoulder)
        .pressed[RightShoulder] = raw.buttons.has(.RightShoulder)
        .pressed[DPadUp]        = raw.buttons.has(.DPadUp)
        .pressed[DPadDown]      = raw.buttons.has(.DPadDown)
        .pressed[DPadLeft]      = raw.buttons.has(.DPadLeft)
        .pressed[DPadRight]     = raw.buttons.has(.DPadRight)

        .position[LeftStick]      = Point{normalizedStick(raw.leftStickX), normalizedStick(raw.leftStickY)}
        .position[RightStick]     = Point{normalizedStick(raw.rightStickX), normalizedStick(raw.rightStickY)}
        .position[LeftTrigger].y  = raw.leftTrigger / 255.0_f32
        .position[RightTrigger].y = raw.rightTrigger / 255.0_f32

        .pressed[LeftThumbstickDown]   = .position[LeftStick].y < -activationThreshold(me, LeftThumbstickDown)
        .pressed[LeftThumbstickUp]     = .position[LeftStick].y > .activationThreshold(LeftThumbstickUp)
        .pressed[LeftThumbstickLeft]   = .position[LeftStick].x < -activationThreshold(me, LeftThumbstickLeft)
        .pressed[LeftThumbstickRight]  = .position[LeftStick].x > .activationThreshold(LeftThumbstickRight)
        .pressed[RightThumbstickDown]  = .position[RightStick].y < -activationThreshold(me, RightThumbstickDown)
        .pressed[RightThumbstickUp]    = .position[RightStick].y > .activationThreshold(RightThumbstickUp)
        .pressed[RightThumbstickLeft]  = .position[RightStick].x < -activationThreshold(me, RightThumbstickLeft)
        .pressed[RightThumbstickRight] = .position[RightStick].x > .activationThreshold(RightThumbstickRight)
        .pressed[LeftTrigger]          = .position[LeftTrigger].y > .activationThreshold(LeftTrigger)
        .pressed[RightTrigger]         = .position[RightTrigger].y > .activationThreshold(RightTrigger)
    }

    // Refreshes this state from one backend snapshot.
    //
    // Linux reads evdev key/axis state: X/Y and RX/RY are sticks, Z/RZ are triggers, and HAT0
    // or directional buttons supply the D-pad. Missing optional controls are neutral. Axis
    // ranges are normalized with Y pointing up; device-specific remapping/deadzones are not
    // applied. Separate native key/axis queries are not an atomic hardware packet.
    mtd update(padIndex: u32) fail
    {
        .update(try readRawGamepadState(padIndex))
    }

    internal mtd setPressed(button: GamepadButton, pressed: bool)
    {
        .pressed[button] = pressed
    }

    internal mtd setPosition(control: GamepadButton, position: Point)
    {
        .position[control] = position
    }

    // Releases every button and centers every analog control.
    mtd clear()
    {
        Memory.clear(ref .pressed, #sizeof(.pressed))
        Memory.clear(ref .position, #sizeof(.position))
    }
}
