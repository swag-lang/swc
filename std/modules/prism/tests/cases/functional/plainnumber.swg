#global private

using Core, Core.Math, Prism.Vulkan

// Checks the fast readers against `StrConv` on `text`, read at several offsets of a longer text and
// at the very end of one. `isPlain` is whether they must accept it.
func check(text: string, isPlain: bool)
{
    let wide   = assume StrConv.parseF64Invariant(text)
    let narrow = assume StrConv.parseF32Invariant(text)
    var buffer: [64] u8 = '7'_u8
    for start in 5_u64
    {
        for tail in 0 to 20_u64
        {
            Memory.copy(ref buffer[start], text.buffer, text.count)
            Memory.set(ref buffer[start + text.count], ' ', 20)
            let bytes  = buffer[until start + text.count + tail]
            let first  = plainF64(bytes, start)
            let second = plainF32(bytes, start)
            Swag.require(not isPlain or first.end == start + text.count, text)
            if first.end == start + text.count
            {
                Swag.require(cast #bit(u64, first.value) == cast #bit(u64, wide.value), text)
            }

            if second.end == start + text.count
            {
                Swag.require(cast #bit(u32, second.value) == cast #bit(u32, narrow.value), text)
            }
        }
    }
}

// Every number of digits and every place of the decimal point gives the value of `StrConv`.
#test
{
    const Digits: string = "9182736450918273645"
    for count in 1 to 15_u64
    {
        check(Digits[until count], true)
        for point in 0 to count
        {
            var text: String
            text += Digits[until point]
            text += '.'_u8
            text += Digits[point until count]
            check(text, true)
            check(Format.toString("-%", text), true)
            check(Format.toString("%e-3", text), true)
            check(Format.toString("%E+4", text), true)
        }
    }

    // Longer ones are read, or left to `StrConv`.
    for count in 16 to 19_u64
    {
        check(Digits[until count], false)
        check(Format.toString("0.%", Digits[until count]), false)
        check(Format.toString("0.00000%", Digits[until count - 5]), false)
    }
}

// Zeros keep their sign. What is rounded twice, too large or subnormal is refused as an `f32`.
#test
{
    for text in ["0", "-0", "0.0", "-0.000000", "00012", "1e22", "1e-22", "-5.e1", ".5", "9007199254740992", "3.4028234e38", "1.17549435e-38"]
    {
        check(text, false)
    }

    Swag.require(cast #bit(u64, plainF64("-0", 0).value) == 1 << 63)
    Swag.require(plainF64("9007199254740993", 0).end == 0)
    Swag.require(plainF64("1e23", 0).end == 0)

    // Halfway between two `f32` values, and next to it.
    Swag.require(plainF32("16777217", 0).end == 0)
    Swag.require(plainF32("16777217.5", 0).value == 16777218)
    Swag.require(plainF32("4e21", 0).end == 4)
    Swag.require(plainF32("0.0001e-20", 0).end == 0)
    Swag.require(plainF32("1e-22", 0).end == 5)
}

// Texts that are not plain numbers are refused, or end before what does not belong to them.
#test
{
    for text in ["", "-", ".", "-.", "+1", "x", "1e", "1e+", "1e-", "inf", "nan", " 1", "--1", "e5"]
    {
        Swag.require(plainF64(text, 0).end == 0, text)
        Swag.require(plainF32(text, 0).end == 0, text)
        Swag.require(plainF64(text, text.count).end == 0, text)
    }

    Swag.require(plainF64("1.2.3", 0).end == 3)
    Swag.require(plainF64("12,34", 0).end == 2)
    Swag.require(plainF64("12,34", 3).value == 34)
    Swag.require(plainF64("1.5/99999999999999999", 0).value == 1.5)

    // The characters next to the digits in ASCII, at every place of a vector.
    for place in 20_u64
    {
        for other in ['/'_u8, ':'_u8, 0_u8, 0x80_u8, 0xB5_u8]
        {
            var bytes: [24] u8 = '0'_u8
            bytes[place] = other
            Swag.require(plainInteger(bytes, 0).end == (place < 19 ? place : 0))
        }
    }
}

// Integers of up to 18 digits are read, with their sign, and longer ones refused.
#test
{
    const Digits: string = "9876543210123456789"
    var expected = 0_s64
    for count in 1 to 18_u64
    {
        expected = expected * 10 + (Digits[count - 1] - '0')
        for tail in ["", ",", " 123456789012345678901"]
        {
            var text: String = Digits[until count]
            text += tail
            let signed = Format.toString("..-%", text)
            Swag.require(plainInteger(text.toSlice(), 0) == {expected, count})
            Swag.require(plainInteger(signed.toSlice(), 2) == {-expected, count + 3})
        }
    }

    Swag.require(plainInteger(Digits, 0).end == 0)
    Swag.require(plainInteger("", 0).end == 0)
    Swag.require(plainInteger("-", 0).end == 0)
    Swag.require(plainInteger("1.5", 0).end == 1)
}
