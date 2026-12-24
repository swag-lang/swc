#global private

alias MaybePointer = maybe *s32

#[Swag.NoInline, Swag.Optimize(false)]
func zeroOddByteRange(values: [*] u8)
{
    Swag.init(values, 1023)
}

#test
{
    var values: [1026] s32
    for ref value in values
    {
        deref value = 7
    }
    let first = cast([*] s32, ref values[1])

    Swag.init(first, 0)
    for value in values
    {
        Swag.require(value == 7)
    }

    Swag.init(first, 1)
    Swag.require(values[0] == 7 and values[1] == 0 and values[2] == 7)

    values[1] = 7
    Swag.init(first, 1024)
    Swag.require(values[0] == 7 and values[1025] == 7)
    for i in 1024
    {
        Swag.require(values[i + 1] == 0)
    }
}

#test
{
    var values: [1025] u8
    for ref value in values
    {
        deref value = 0xA5
    }

    // The offset and odd byte count exercise both an unaligned base and the final tail.
    let first = cast([*] u8, ref values[1])
    Swag.init(first, 1023)
    Swag.require(values[0] == 0xA5 and values[1024] == 0xA5)
    for i in 1023
    {
        Swag.require(values[i + 1] == 0)
    }
}

#test
{
    var value:    s32 = 17
    var pointers: [4] MaybePointer = [ref value, ref value, ref value, ref value]
    Swag.init(cast([*] MaybePointer, ref pointers[1]), 2)
    Swag.require(pointers[0] == ref value and pointers[3] == ref value)
    Swag.require(pointers[1] == null and pointers[2] == null)
}

#test
{
    var values: [1025] u8
    for ref value in values
    {
        deref value = 0xA5
    }

    zeroOddByteRange(cast([*] u8, ref values[1]))
    Swag.require(values[0] == 0xA5 and values[1024] == 0xA5)
    for i in 1023
    {
        Swag.require(values[i + 1] == 0)
    }
}
