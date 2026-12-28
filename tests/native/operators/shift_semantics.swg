#global private

func shiftLeftU8ByU64(value: u8, count: u64)->u8  => value << count
func shiftRightU8ByU64(value: u8, count: u64)->u8 => value >> count
func shiftRightS8ByU64(value: s8, count: u64)->s8 => value >> count

func referenceShiftLeftU8(value: u8, count: u64)->u8
{
    var result = value
    for _ in count
    {
        result *= #wrap 2_u8
    }
    return result
}

func referenceShiftRightU8(value: u8, count: u64)->u8
{
    var result = value
    for _ in count
    {
        result /= 2_u8
    }
    return result
}

func referenceShiftRightS8(value: s8, count: u64)->s8
{
    var result = value
    for _ in count
    {
        if result < 0 and result % 2 != 0
        {
            result = result / 2 - 1
        }
        else
        {
            result /= 2
        }
    }

    return result
}

// Exercise every eight-bit value repeatedly with every valid amount, carried in a count far
// wider than the value: the shift must read the amount at its own width, never narrowed to
// the value's type, and the result must keep the value's type and sign.
#test
{
    for _ in 64
    {
        for rawValue in 256_u32
        {
            let unsignedValue = cast(u8, rawValue)
            let signedValue   = cast #wrap (s8, rawValue)

            for count in [0_u64, 1, 2, 3, 4, 5, 6, 7]
            {
                Swag.require(shiftLeftU8ByU64(unsignedValue, count) == referenceShiftLeftU8(unsignedValue, count))
                Swag.require(shiftRightU8ByU64(unsignedValue, count) == referenceShiftRightU8(unsignedValue, count))
                Swag.require(shiftRightS8ByU64(signedValue, count) == referenceShiftRightS8(signedValue, count))
            }
        }
    }
}

// A left shift truncates the bits it pushes out of the width; this is not an overflow.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func truncatingLeft(value: u8, count: u64)->u8 => value << count

    Swag.require(truncatingLeft(0x80_u8, 1_u64) == 0_u8)
    Swag.require(truncatingLeft(0xFF_u8, 4_u64) == 0xF0_u8)
    Swag.require(truncatingLeft(0x81_u8, 7_u64) == 0x80_u8)
}

// The compound forms read the amount at its own width as well.
#test
{
    var left:  u8  = 0x81
    var right: s8  = -128
    let count: u64 = 7

    left  <<= count
    right >>= count

    Swag.require(left == 0x80_u8)
    Swag.require(right == -1_s8)
}
