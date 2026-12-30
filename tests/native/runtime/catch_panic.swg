#global #[Swag.StrictSafety]
#global private

#[Swag.NoReturn]
func stopWith(message: string)
{
    Swag.panic(message, #curlocation)
}

// A panic raised inside the call is caught with its message, and the hook in place before the
// call is back afterwards.
#test
{
    let before = Swag.getContext().panic
    let caught = Swag.catchPanic(func() { stopWith("inner stop") })
    Swag.require(caught.raised)
    Swag.require(caught.message() == "inner stop")
    Swag.require(Swag.getContext().panic == before)
}

// A call that returns reports nothing.
#test
{
    var ran    = false
    let caught = Swag.catchPanic(func|ref ran|() { ran = true })
    Swag.require(ran)
    Swag.require(not caught.raised and caught.message() == "")
}

// Catches nest: the inner one takes the panic, and the outer one sees its call return.
#test
{
    var innerRaised = false
    let outer       = Swag.catchPanic(func|ref innerRaised|() { innerRaised = Swag.catchPanic(func() { stopWith("nested") }).raised })
    Swag.require(innerRaised)
    Swag.require(not outer.raised)
}

// A message longer than the report keeps is cut, not overflowed.
#test
{
    var long: [300] u8
    for i in long.count
    {
        long[i] = 'x'
    }

    let message = cast(string, long[0 to])
    let caught  = Swag.catchPanic(func|message|() { stopWith(message) })
    Swag.require(caught.raised and caught.message().count == 256)
}

// The cut keeps whole characters: a two-byte 'e' with an acute accent straddling byte 256 is dropped
// with its continuation byte.
#test
{
    var long: [300] u8
    for i in long.count
    {
        long[i] = 'x'
    }

    long[255] = 0xC3
    long[256] = 0xA9
    let message = cast(string, long[0 to])
    let caught  = Swag.catchPanic(func|message|() { stopWith(message) })
    Swag.require(caught.raised and caught.message().count == 255)
    Swag.require(caught.message()[254] == 'x')
}

// A character that ends exactly at the buffer's bound still fits.
#test
{
    var long: [300] u8 = 'x'
    long[254] = 0xC3
    long[255] = 0xA9
    let message = cast(string, long[0 to])
    let caught  = Swag.catchPanic(func|message|() { stopWith(message) })
    let text    = caught.message()
    Swag.require(caught.raised and text.count == 256)
    Swag.require(text[254] == 0xC3 and text[255] == 0xA9)
}
