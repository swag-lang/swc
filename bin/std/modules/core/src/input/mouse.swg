#global public
#global namespace Input

using Math

// Tracks mouse position, buttons, transitions, and double-clicks across updates.
struct Mouse
{
    public readonly
    {
        previousState: MouseState     // State captured before the latest update.
        currentState:  MouseState     // State captured by the latest update.
    }

    public doubleClickTimeMs: u32 = 300     // Maximum interval recognized as a double-click.

    internal
    {
        doubleClicked: [MouseButton] bool
    }
}

impl Mouse
{
    // Sets the current button state for an input backend or test harness.
    //
    // The previous state and click timing are left untouched.
    mtd setCurrentButtonState(button: MouseButton, pressed: bool)
    {
        .currentState.setPressed(button, pressed)
    }

    internal mtd setButtonStates(button: MouseButton, previousPressed, currentPressed, doubleClicked: bool)
    {
        .previousState.setPressed(button, previousPressed)
        .currentState.setPressed(button, currentPressed)
        .doubleClicked[button] = doubleClicked
    }

    // Sets the previous and current cursor positions.
    //
    // An input backend or test harness calls this to supply positions directly.
    mtd setPositions(previous, current: Point)
    {
        .previousState.setPosition(previous)
        .currentState.setPosition(current)
    }

    internal mtd setPressMetadata(button: MouseButton, previousTimeMs, currentTimeMs: u64, previousPosition, currentPosition: Point)
    {
        .previousState.setPressMetadata(button, previousTimeMs, previousPosition)
        .currentState.setPressMetadata(button, currentTimeMs, currentPosition)
    }

    // Captures a new state, keeping the previous one, and detects double-clicks.
    mtd update()
    {
        .previousState = .currentState
        .currentState.update()

        // A press is a double-click when it follows the previous press of the same button, at
        // the same position, within 'doubleClickTimeMs'.
        for v in MouseButton
        {
            .doubleClicked[v] = false
            if .currentState.pressed[v] and
               not .previousState.pressed[v] and
               .previousState.pressedTime[v]
            {
                if .currentState.pressedTime[v] - .previousState.pressedTime[v] < .doubleClickTimeMs
                {
                    if .currentState.pressedPos[v] == .previousState.pressedPos[v]
                    {
                        .doubleClicked[v] = true
                    }
                }
            }
        }
    }

    // Resets both states and forgets the detected double-clicks.
    mtd clear()
    {
        .previousState.clear()
        .currentState.clear()
        Memory.clear(ref .doubleClicked, #sizeof(.doubleClicked))
    }

    // Returns whether `button` completed a double-click during the latest update.
    mtd isButtonDoubleClick(button: MouseButton)->bool => .doubleClicked[button]

    // Returns whether `button` is currently pressed according to the operating system.
    func isButtonPressed(button: MouseButton)->bool
    {
        switch #complete button
        {
        case .Left:     return Keyboard.isKeyPressed(Input.Key.LButton)
        case .Middle:   return Keyboard.isKeyPressed(Input.Key.MButton)
        case .Right:    return Keyboard.isKeyPressed(Input.Key.RButton)
        case .XButton1: return Keyboard.isKeyPressed(Input.Key.XButton1)
        case .XButton2: return Keyboard.isKeyPressed(Input.Key.XButton2)
        }
    }

    // Returns whether `button` is pressed in the latest state.
    mtd isButtonPressed(button: MouseButton)->bool => .currentState.pressed[button]

    // Returns whether `button` became pressed during the latest update.
    mtd isButtonJustPressed(button: MouseButton)->bool => .currentState.pressed[button] and not .previousState.pressed[button]

    // Returns whether `button` is released in the latest state.
    mtd isButtonReleased(button: MouseButton)->bool => not .currentState.pressed[button]

    // Returns whether `button` became released during the latest update.
    mtd isButtonJustReleased(button: MouseButton)->bool => not .currentState.pressed[button] and .previousState.pressed[button]

    // Returns the cursor position before the latest update.
    mtd previousPosition()->Point => .previousState.position

    // Returns the current cursor position.
    mtd position()->Point => .currentState.position

    // Returns the cursor movement since the previous update.
    mtd movement()->Point => .currentState.position - .previousState.position
}
