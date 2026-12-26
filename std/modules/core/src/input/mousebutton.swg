#global public
#global namespace Input
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Identifies a mouse button.
enum MouseButton
{
    Left         // Left button
    Middle       // Middle button, usually the wheel
    Right        // Right button
    XButton1     // First extra button, usually Back
    XButton2     // Second extra button, usually Forward
}

// Returns the button whose stored enum value matches an index into mouse state arrays.
public func mouseButtonFromStorageIndex(index: u64)->MouseButton
{
    if index >= MouseButton.count
    {
        Swag.panic("invalid mouse button storage index", #curlocation)
    }

    for button in MouseButton where cast(u64, button) == index
    {
        return button
    }

    Swag.panic("mouse button enum values do not match storage indexes", #curlocation)
}
