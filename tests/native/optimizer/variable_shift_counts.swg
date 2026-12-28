#global private

// A shift reads the low byte of its count, so widening the count first is
// dropped. Counts that come from bytes, words and dwords, in both directions
// and with rotations, must still shift by the right amount.

#[Swag.Optimize(true), Swag.NoInline]
func lowMask(n: u32)->u64 => (1_u64 << n) - 1

#[Swag.Optimize(true), Swag.NoInline]
func shiftDown(x: u64, n: u8)->u64 => x >> n

#[Swag.Optimize(true), Swag.NoInline]
func shiftSigned(x: s64, n: u16)->s64 => x >> n

#[Swag.Optimize(true), Swag.NoInline]
func shiftDword(x: u32, n: u64)->u32 => x << n

#[Swag.Optimize(true), Swag.NoInline]
func shiftSum(x: u64, a, b: u8)->u64 => x << (a + b)

func slowShiftLeft(x: u64, n: u32)->u64
{
    var result = x
    for _ in 0 until n
    {
        result = result * #wrap 2
    }
    return result
}

#test
{
    let pattern = 0xF00D_CAFE_1234_5679_u64
    for v in 0 until 64
    {
        let n = cast(u32, v)
        Swag.require(lowMask(n) == slowShiftLeft(1, n) - 1)
        Swag.require(shiftDown(pattern, cast(u8, v)) == pattern / slowShiftLeft(1, n))
        Swag.require(shiftSigned(-1, cast(u16, v)) == -1)
        Swag.require(shiftSum(pattern, cast(u8, (v / 2)), cast(u8, (v - v / 2))) == slowShiftLeft(pattern, n))
        if v < 32
        {
            Swag.require(shiftDword(0x8765_4321, cast(u64, v)) == cast #wrap (u32, slowShiftLeft(0x8765_4321, n)))
        }
    }
    Swag.require(shiftSigned(-64, 3) == -8)
}
