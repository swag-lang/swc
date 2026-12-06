#global private

func increment(value: *u32, amount: u32)
{
    deref value += amount
}

#[Swag.NoInline]
func functionAddress()->*const void => cast(*const void, ref increment)

#[Swag.NoInline]
func forwardedFunctionAddress()->*const void => functionAddress()

struct CallbackAddress
{
    address: *const void
}

#[Swag.NoInline]
func wrappedFunctionAddress()->CallbackAddress => CallbackAddress{cast(*const void, ref increment)}

#[Swag.NoInline]
func invokeDeferred(value: *u32)
{
    let action = cast(func(*u32, u32), functionAddress())
    action(value, 3)
    defer action(value, 7)
}

// The address must belong to the loaded executable, including when it is hidden in
// an aggregate or returned through another otherwise constant-foldable function.
#test
{
    var value = 0_u32
    invokeDeferred(ref value)
    Swag.require(value == 10)

    let forwarded = cast(func(*u32, u32), forwardedFunctionAddress())
    forwarded(ref value, 5)
    Swag.require(value == 15)

    let wrapped = wrappedFunctionAddress()
    let action  = cast(func(*u32, u32), wrapped.address)
    action(ref value, 9)
    Swag.require(value == 24)
}
