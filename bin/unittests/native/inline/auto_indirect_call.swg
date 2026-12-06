#global private

func increment(value: *u32, amount: u32)
{
    deref value += amount
}

#[Swag.NoInline]
func functionAddress(action: func(*u32, u32))->maybe *const void => cast(maybe *const void, action)

func invokeDeferred(value: *u32)
{
    let address = functionAddress(ref increment)
    Swag.assert(address != null)
    let action = cast(func(*u32, u32), address)
    action(value, 3)
    defer
    {
        action(value, 7)
        discard Swag.getContext()
    }
}

#test
{
    var value = 0_u32
    invokeDeferred(ref value)
    Swag.require(value == 10)
}
