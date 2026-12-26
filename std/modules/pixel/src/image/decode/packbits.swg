#global #[Swag.StrictSafety]
#global namespace PackedPixel

using Core, Core.Errors

// Expands one byte-oriented PackBits row into the caller’s preallocated storage.
func decodePackBits(destination: [..] u8, source: [..] const u8) fail
{
    var input    = 0_u64
    var output   = 0_u64
    let expected = destination.count
    while input < source.count and output < expected
    {
        let control = cast #bit (s8, source[input])
        input += 1
        if control >= 0
        {
            let count = cast(u64, control) + 1
            if count > source.count - input or count > expected - output
            {
                fail InvalidFormatError{"PackBits literal exceeds its row"}
            }

            Slice.copy(destination[output until output + count], source[input until input + count])
            input  += count
            output += count
        }
        else if control != -128
        {
            let count = cast(u64, (1 - cast(s32, control)))
            if input >= source.count or count > expected - output
            {
                fail InvalidFormatError{"PackBits run exceeds its row"}
            }

            Slice.fill(destination[output until output + count], source[input])
            input  += 1
            output += count
        }
    }

    // The no-op control can also follow the last pixel, where some encoders write it to end a row.
    while input < source.count and source[input] == 0x80
    {
        input += 1
    }

    if output != expected or input != source.count
    {
        fail InvalidFormatError{"PackBits row has an invalid decoded length"}
    }
}
