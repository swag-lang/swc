#global #[Swag.StrictSafety, Swag.NeverLocks]

// Several of these bit tricks come from https://graphics.stanford.edu/~seander/bithacks.html

#global export
#global namespace Math

using Swag

#[ConstExpr, Safety(.Overflow, false)]
{
    // Returns the smallest power of two greater than or equal to `x`.
    //
    // Both 0 and 1 answer 1. The result must be representable, so `x` must not exceed the largest
    // power of two of its type.
    func roundUpToPowerOf2(x: u32)->u32 => x <= 1 ? 1 : 1_u32 << (32 - Math.leadingZeros(x - 1))
    func roundUpToPowerOf2(x: u64)->u64 => x <= 1 ? 1 : 1_u64 << cast(u32, (64 - Math.leadingZeros(x - 1)))

    // Returns the largest power of two less than or equal to `x`, or 0 when `x` is 0.
    func roundDownToPowerOf2(x: u32)->u32 => x == 0 ? 0 : 1_u32 << (31 - Math.leadingZeros(x))
    func roundDownToPowerOf2(x: u64)->u64 => x == 0 ? 0 : 1_u64 << cast(u32, (63 - Math.leadingZeros(x)))

    // Returns whether `x` is a power of two; 0 is not one.
    func isPowerOf2(x: u8)->bool  => x and not (x & (x - 1))
    func isPowerOf2(x: u16)->bool => x and not (x & (x - 1))
    func isPowerOf2(x: u32)->bool => x and not (x & (x - 1))
    func isPowerOf2(x: u64)->bool => x and not (x & (x - 1))
}

// Returns whether any byte of `v` is zero.
#[ConstExpr, Inline, Safety(.Overflow, false)]
func hasZeroByte(v: u16)->bool
{
    let v32 = cast(u32, v)
    return cast(bool, ((v32 - #wrap 0x0101_u32) & ~v32 & 0x8080_u32))
}

#[ConstExpr, Inline, Safety(.Overflow, false)]
func hasZeroByte(v: u32)->bool => cast(bool, ((v - #wrap 0x01010101) & ~v & 0x80808080))

#[ConstExpr, Inline, Safety(.Overflow, false)]
func hasZeroByte(v: u64)->bool => cast(bool, ((v - #wrap 0x01010101_01010101) & ~v & 0x80808080_80808080))

// Returns a 16-bit value holding `v` in each of its two bytes.
//
// For example, 0x20 gives 0x2020.
#[ConstExpr, Inline]
func makeRepeat16(v: u8)->u16 => (~0_u16 / 255_u16 * cast(u16, v))

// Returns a 32-bit value holding `v` in each of its four bytes.
//
// For example, 0x20 gives 0x20202020.
#[ConstExpr, Inline]
func makeRepeat32(v: u8)->u32 => (~0_u32 / 255 * v)

// Returns a 64-bit value holding `v` in each of its eight bytes.
//
// For example, 0x20 gives 0x20202020_20202020.
#[ConstExpr, Inline]
func makeRepeat64(v: u8)->u64 => (~0_u64 / 255 * v)

// Returns the 16-bit value whose high byte is `high` and low byte is `low`.
//
// Byte significance is independent of the target's byte order. For example,
// `Math.make16(0x12, 0x34)` returns `0x1234`.
#[ConstExpr, Inline]
func make16(high, low: u8)->u16 => (cast(u16, high) << 8) | low

// Returns the 32-bit value whose upper half is `high` and lower half is `low`.
//
// Like [[Core.Math.make16]], this combines significance rather than native memory order.
#[ConstExpr, Inline]
func make32(high, low: u16)->u32 => (cast(u32, high) << 16) | low

// Returns a 32-bit value assembled from four bytes, most significant first.
//
// `Math.make32(0x12, 0x34, 0x56, 0x78)` returns `0x12345678` on every target.
// Pass file bytes in their stored order for big-endian input, in reverse order for little-endian.
#[ConstExpr, Inline]
func make32(byte3, byte2, byte1, byte0: u8)->u32 => make32(make16(byte3, byte2), make16(byte1, byte0))

// Returns the 64-bit value whose upper half is `high` and lower half is `low`.
#[ConstExpr, Inline]
func make64(high, low: u32)->u64 => (cast(u64, high) << 32) | low

// Returns byte `index` of an unsigned integer, counting from its least significant byte.
//
// Accepts `u8`, `u16`, `u32`, and `u64`. `index` must be less than the value's byte width;
// the bound-check safety category checks this precondition. The result depends on significance,
// not native memory order.
//
// ```swag
// let word = Math.make32(0x12, 0x34, 0x56, 0x78)
// Swag.assert(Math.byteAt(word, 0) == 0x78)
// Swag.assert(Math.byteAt(word, 3) == 0x12)
// ```
#[ConstExpr, Inline]
func byteAt!{T}(value: T, index: u64)->u8
    when T == u8 or T == u16 or T == u32 or T == u64
{
    Debug.safetyBoundCheck(index < #sizeof(T), "byte index is out of range")
    return cast(u8, ((value >> (index * 8)) & 0xFF))
}

// Returns whether any byte of `value` equals `byte`.
#[ConstExpr, Inline]
func hasByte(value: u16, byte: u8)->bool => hasZeroByte(value ^ makeRepeat16(byte))

#[ConstExpr, Inline]
func hasByte(value: u32, byte: u8)->bool => hasZeroByte(value ^ makeRepeat32(byte))

#[ConstExpr, Inline]
func hasByte(value: u64, byte: u8)->bool => hasZeroByte(value ^ makeRepeat64(byte))

#[ConstExpr, Inline]
{
    // Returns the sign of `x`: -1 when negative, 1 when positive, and 0 for zero.
    func sign(x: s8)->s8   => cast(s8, (x > 0)) - cast(s8, (x < 0))
    func sign(x: s16)->s16 => cast(s16, (x > 0)) - cast(s16, (x < 0))
    func sign(x: s32)->s32 => cast(s32, (x > 0)) - cast(s32, (x < 0))
    func sign(x: s64)->s64 => cast(s64, (x > 0)) - cast(s64, (x < 0))
}

#[ConstExpr, Inline]
{
    // Returns the smaller of `x` and `y`.
    func min(x, y: s8)->s8   => Swag.min(x, y)
    func min(x, y: s16)->s16 => Swag.min(x, y)
    func min(x, y: s32)->s32 => Swag.min(x, y)
    func min(x, y: s64)->s64 => Swag.min(x, y)

    // Returns the larger of `x` and `y`.
    func max(x, y: s8)->s8   => Swag.max(x, y)
    func max(x, y: s16)->s16 => Swag.max(x, y)
    func max(x, y: s32)->s32 => Swag.max(x, y)
    func max(x, y: s64)->s64 => Swag.max(x, y)

    func min(x, y: u8)->u8   => Swag.min(x, y)
    func min(x, y: u16)->u16 => Swag.min(x, y)
    func min(x, y: u32)->u32 => Swag.min(x, y)
    func min(x, y: u64)->u64
        where never writes => Swag.min(x, y)

    func max(x, y: u8)->u8   => Swag.max(x, y)
    func max(x, y: u16)->u16 => Swag.max(x, y)
    func max(x, y: u32)->u32 => Swag.max(x, y)
    func max(x, y: u64)->u64 => Swag.max(x, y)

    // Returns the absolute value of `x`.
    func abs(x: s8)->s8   => Swag.abs(x)
    func abs(x: s16)->s16 => Swag.abs(x)
    func abs(x: s32)->s32 => Swag.abs(x)
    func abs(x: s64)->s64 => Swag.abs(x)
}

// Returns the greatest common divisor of `a` and `b`.
//
// The result is never negative, and `gcd(0, 0)` is 0. Fails with [[Core.Errors.OverflowError]]
// when the result is 2^63 and cannot fit in an `s64`.
#[ConstExpr]
func gcd(a, b: s64)->s64 fail
{
    var x = a
    var y = b
    while y != 0
    {
        // `S64.Min % -1` overflows even though the remainder and gcd are both representable.
        if y == -1
        {
            return 1
        }

        let remainder = x % y
        x = y
        y = remainder
    }

    if x == Swag.S64.Min
    {
        fail Errors.OverflowError{"greatest common divisor does not fit in s64"}
    }

    return abs(x)
}

// Returns the least common multiple of `a` and `b`, or 0 when either is 0.
//
// The result is never negative. Fails with [[Core.Errors.OverflowError]] when the result does not
// fit in an `s64`.
#[ConstExpr]
func lcm(a, b: s64)->s64 fail
{
    if a == 0 or b == 0
    {
        return 0
    }

    let divisor = cast(u64, try gcd(a, b))
    let left    = magnitude(a) / divisor
    let right   = magnitude(b)
    if left > cast(u64, Swag.S64.Max) / right
    {
        fail Errors.OverflowError{"least common multiple does not fit in s64"}
    }

    return cast(s64, left * right)
}

// Returns the distance of `value` from zero, which an unsigned integer always holds.
//
// The smallest `s64` has no positive counterpart of its own type, so `abs` cannot answer it.
#[ConstExpr]
func magnitude(value: s64)->u64 => value < 0 ? cast(u64, -(value + 1)) + 1 : cast(u64, value)
