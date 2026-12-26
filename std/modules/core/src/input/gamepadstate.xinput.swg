#global if WINDOWS
#global namespace Input
#global #[Swag.StrictSafety]

using Win32, Win32.XInput, Core.Errors

private func rawButtons(buttons: u16)->RawGamepadButtons
{
    let masks = [XINPUT_GAMEPAD_A, XINPUT_GAMEPAD_B, XINPUT_GAMEPAD_X,
                 XINPUT_GAMEPAD_Y, XINPUT_GAMEPAD_LEFT_THUMB, XINPUT_GAMEPAD_RIGHT_THUMB,
                 XINPUT_GAMEPAD_START, XINPUT_GAMEPAD_BACK, XINPUT_GAMEPAD_LEFT_SHOULDER,
                 XINPUT_GAMEPAD_RIGHT_SHOULDER, XINPUT_GAMEPAD_DPAD_UP, XINPUT_GAMEPAD_DPAD_DOWN,
                 XINPUT_GAMEPAD_DPAD_LEFT, XINPUT_GAMEPAD_DPAD_RIGHT]
    let controls: [14] RawGamepadButtons = [.A, .B, .X, .Y, .LeftStick, .RightStick,
                                            .Start, .Back, .LeftShoulder, .RightShoulder, .DPadUp, .DPadDown,
                                            .DPadLeft, .DPadRight]
    var result: #returntype
    for mask, index in masks where buttons & mask
    {
        result |= controls[index]
    }

    return result
}

func readRawGamepadState(padIndex: u32)->RawGamepadState fail
{
    var state:  XINPUT_STATE
    var status: DWORD
    #[Swag.Trusted("The system writes one state")]
    {
        status = XInputGetState(padIndex, ref state)
    }

    switch status
    {
    case ERROR_SUCCESS: break
    case ERROR_DEVICE_NOT_CONNECTED: fail Swag.SystemError{"not connected"}
    default: try Win32.failWinError(status)
    }

    return RawGamepadState{rawButtons(state.Gamepad.wButtons),
                           state.Gamepad.sThumbLX,
                           state.Gamepad.sThumbLY,
                           state.Gamepad.sThumbRX,
                           state.Gamepad.sThumbRY,
                           state.Gamepad.bLeftTrigger,
                           state.Gamepad.bRightTrigger}
}
