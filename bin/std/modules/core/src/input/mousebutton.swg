#global #[Swag.Proven(.BoundCheck)]
#global public
#global namespace Input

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

    let typeEnum = assume cast(*const TypeInfoEnum, #typeof(MouseButton))
    let value    = cast(s32, index)
    for ref caseInfo in typeEnum.values where caseInfo.value
    {
        if deref cast(*const s32, caseInfo.value) == value
        {
            return deref cast(*const MouseButton, caseInfo.value)
        }
    }

    Swag.panic("mouse button enum values do not match storage indexes", #curlocation)
}
