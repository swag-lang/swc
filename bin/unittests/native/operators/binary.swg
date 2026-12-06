#global private

#[Swag.Strict]
alias BinaryStrictS32    = s32

#[Swag.Strict]
alias BinaryStrictU32    = u32

#[Swag.Strict]
alias BinaryStrictF32    = f32

#[Swag.Strict]
alias BinaryStrictRune   = rune

#[Swag.Strict]
alias BinaryStrictS32Ptr = [*] s32

// Integer arithmetic operators
#test
{
    let a = 40 + 2
    let b = 84 - 42
    let c = 6 * 7
    let d = 84 / 2
    let e = 212 % 85

    #assert(#typeof(a) == s32)
    #assert(#typeof(b) == s32)
    #assert(#typeof(c) == s32)
    #assert(#typeof(d) == s32)
    #assert(#typeof(e) == s32)

    Swag.require(a == 42)
    Swag.require(b == 42)
    Swag.require(c == 42)
    Swag.require(d == 42)
    Swag.require(e == 42)
}

// Float arithmetic and type promotion
#test
{
    let a = 40 + 2.5_f64
    let b = 84.0_f32 / 2.0_f32
    let c = 10.5_f64 - 2

    #assert(#typeof(a) == f64)
    #assert(#typeof(b) == f32)
    #assert(#typeof(c) == f64)

    Swag.require(a == 42.5_f64)
    Swag.require(b == 42.0_f32)
    Swag.require(c == 8.5_f64)
}

#[Swag.Optimize(false)]
func binaryPromotedFloatAdd(v: f32)->f64
{
    return v + 1.25_f64
}

#[Swag.Optimize(false)]
func binaryNarrowedFloatLiteralMul(v: f32)->f32
{
    return v * 1.4247691104677813
}

#[Swag.Optimize(false)]
func binaryPromotedFloatSource(v: f32)->f32
{
    return v * 0.5_f32
}

#[Swag.Optimize(false)]
func binaryPromotedFloatCallMul(v: f32)->f64
{
    return binaryPromotedFloatSource(v) * 1.4247691104677813_f64
}

#test
{
    let value = binaryPromotedFloatAdd(42.5_f32)

    #assert(#typeof(value) == f64)
    Swag.require(value == 43.75_f64)
}

#test
{
    let value = binaryNarrowedFloatLiteralMul(2.0_f32)

    #assert(#typeof(value) == f32)
    Swag.require(value == 2.0_f32 * 1.4247691104677813_f32)
}

#test
{
    let value = binaryPromotedFloatCallMul(2.5_f32)

    #assert(#typeof(value) == f64)
    Swag.require(value == 1.25_f64 * 1.4247691104677813_f64)
}

// Bitwise AND, OR, XOR on u32
#test
{
    let a = 0x3F_u32 & 0x2A_u32
    let b = 0x20_u32 | 0x0A_u32
    let c = 0x7F_u32 ^ 0x55_u32

    #assert(#typeof(a) == u32)
    #assert(#typeof(b) == u32)
    #assert(#typeof(c) == u32)

    Swag.require(a == 42_u32)
    Swag.require(b == 42_u32)
    Swag.require(c == 42_u32)
}

// Shift left and right on u32 and u64
#test
{
    let a = 21_u32 << 1
    let b = 84_u32 >> 1
    let c = 1_u64 << 40
    let d = c >> 20

    #assert(#typeof(a) == u32)
    #assert(#typeof(b) == u32)
    #assert(#typeof(c) == u64)
    #assert(#typeof(d) == u64)

    Swag.require(a == 42_u32)
    Swag.require(b == 42_u32)
    Swag.require(c == 0x0000_0100_0000_0000_u64)
    Swag.require(d == 0x0000_0000_0010_0000_u64)
}

// The largest valid amount is one below the width, whatever the width of the amount itself.
#[Swag.Optimize(false)]
func wrappedShiftLeftU32(value: u32, count: u32)->u32
{
    return value << #wrap count
}

#[Swag.Optimize(false)]
func shiftRightU32(value: u32, count: u64)->u32
{
    return value >> count
}

#[Swag.Optimize(false)]
func shiftRightS32(value: s32, count: s8)->s32
{
    return value >> count
}

#test
{
    Swag.require(wrappedShiftLeftU32(1_u32, 31_u32) == 0x8000_0000_u32)
    Swag.require(wrappedShiftLeftU32(3_u32, 31_u32) == 0x8000_0000_u32)
    Swag.require(shiftRightU32(0x8000_0000_u32, 31_u64) == 1_u32)
    Swag.require(shiftRightS32(-16, 31_s8) == -1)
    Swag.require(shiftRightS32(16, 4_s8) == 1)
}

// Operator precedence and parentheses
#test
{
    let a = 6 + 8 * 5 - 4
    let b = (6 + 8) * (5 - 2)

    Swag.require(a == 42)
    Swag.require(b == 42)
}

// 64-bit integer arithmetic
#test
{
    let a = 10000000000_s64 + 42_s64
    let b = 7_u64 * 6_u64

    #assert(#typeof(a) == s64)
    #assert(#typeof(b) == u64)

    Swag.require(a == 10000000042_s64)
    Swag.require(b == 42_u64)
}

// Rune bitwise and shift operators behave like int-like unsigned values
#test
{
    let r = 'A'_rune
    let a = r & 0x7F
    let b = r | 0x20
    let c = r << 1
    let d = c >> 1

    #assert(#typeof(a) == rune)
    #assert(#typeof(b) == rune)
    #assert(#typeof(c) == rune)
    #assert(#typeof(d) == rune)

    Swag.require(a == 'A'_rune)
    Swag.require(b == 'a'_rune)
    Swag.require(c == cast(rune, 130_u32))
    Swag.require(d == 'A'_rune)
}

#test
{
    var r    = 'A'_rune
    let next = r + #wrap 1
    r += #wrap 1

    #assert(#typeof(next) == rune)
    Swag.require(next == 'B'_rune)
    Swag.require(r == 'B'_rune)
}

func binaryStrictAdd(a, b: BinaryStrictS32)->BinaryStrictS32
{
    return a + b
}

func binaryStrictSub(a, b: BinaryStrictS32)->BinaryStrictS32
{
    return a - b
}

func binaryStrictMul(a, b: BinaryStrictS32)->BinaryStrictS32
{
    return a * b
}

func binaryStrictDiv(a, b: BinaryStrictS32)->BinaryStrictS32
{
    return a / b
}

func binaryStrictMod(a, b: BinaryStrictS32)->BinaryStrictS32
{
    return a % b
}

func binaryStrictFloatAdd(a, b: BinaryStrictF32)->BinaryStrictF32
{
    return a + b
}

func binaryStrictBitAnd(a, b: BinaryStrictU32)->BinaryStrictU32
{
    return a & b
}

func binaryStrictBitOr(a, b: BinaryStrictU32)->BinaryStrictU32
{
    return a | b
}

func binaryStrictBitXor(a, b: BinaryStrictU32)->BinaryStrictU32
{
    return a ^ b
}

func binaryStrictShiftLeft(a: BinaryStrictU32, count: BinaryStrictS32)->BinaryStrictU32
{
    return a << count
}

func binaryStrictShiftRight(a: BinaryStrictU32, count: BinaryStrictS32)->BinaryStrictU32
{
    return a >> count
}

func binaryStrictWrapAdd(a, b: BinaryStrictS32)->BinaryStrictS32
{
    return a + #wrap b
}

func binaryStrictPointerOffset(ptr: BinaryStrictS32Ptr, offset: BinaryStrictS32)->BinaryStrictS32Ptr
{
    return ptr + offset
}

func binaryStrictPointerDiff(left, right: BinaryStrictS32Ptr)->s64
{
    return left - right
}

#test
{
    let a  = cast(BinaryStrictS32, 40)
    let b  = cast(BinaryStrictS32, 2)
    let u0 = cast(BinaryStrictU32, 0x3F_u32)
    let u1 = cast(BinaryStrictU32, 0x2A_u32)

    let add  = binaryStrictAdd(a, b)
    let sub  = binaryStrictSub(cast(BinaryStrictS32, 84), cast(BinaryStrictS32, 42))
    let mul  = binaryStrictMul(cast(BinaryStrictS32, 6), cast(BinaryStrictS32, 7))
    let div  = binaryStrictDiv(cast(BinaryStrictS32, 84), b)
    let mod  = binaryStrictMod(cast(BinaryStrictS32, 212), cast(BinaryStrictS32, 85))
    let fadd = binaryStrictFloatAdd(cast(BinaryStrictF32, 1.5), cast(BinaryStrictF32, 2.5))
    let band = binaryStrictBitAnd(u0, u1)
    let bor  = binaryStrictBitOr(cast(BinaryStrictU32, 0x20_u32), cast(BinaryStrictU32, 0x0A_u32))
    let bxor = binaryStrictBitXor(cast(BinaryStrictU32, 0x7F_u32), cast(BinaryStrictU32, 0x55_u32))
    let shl  = binaryStrictShiftLeft(cast(BinaryStrictU32, 21_u32), cast(BinaryStrictS32, 1))
    let shr  = binaryStrictShiftRight(cast(BinaryStrictU32, 84_u32), cast(BinaryStrictS32, 1))

    #assert(#typeof(add) == BinaryStrictS32)
    #assert(#typeof(sub) == BinaryStrictS32)
    #assert(#typeof(mul) == BinaryStrictS32)
    #assert(#typeof(div) == BinaryStrictS32)
    #assert(#typeof(mod) == BinaryStrictS32)
    #assert(#typeof(fadd) == BinaryStrictF32)
    #assert(#typeof(band) == BinaryStrictU32)
    #assert(#typeof(bor) == BinaryStrictU32)
    #assert(#typeof(bxor) == BinaryStrictU32)
    #assert(#typeof(shl) == BinaryStrictU32)
    #assert(#typeof(shr) == BinaryStrictU32)

    Swag.require(add == cast(BinaryStrictS32, 42))
    Swag.require(sub == cast(BinaryStrictS32, 42))
    Swag.require(mul == cast(BinaryStrictS32, 42))
    Swag.require(div == cast(BinaryStrictS32, 42))
    Swag.require(mod == cast(BinaryStrictS32, 42))
    Swag.require(fadd == cast(BinaryStrictF32, 4.0))
    Swag.require(band == cast(BinaryStrictU32, 42_u32))
    Swag.require(bor == cast(BinaryStrictU32, 42_u32))
    Swag.require(bxor == cast(BinaryStrictU32, 42_u32))
    Swag.require(shl == cast(BinaryStrictU32, 42_u32))
    Swag.require(shr == cast(BinaryStrictU32, 42_u32))
}

#test
{
    const add  = cast(BinaryStrictS32, 40) + cast(BinaryStrictS32, 2)
    const fadd = cast(BinaryStrictF32, 1.5) + cast(BinaryStrictF32, 2.5)
    const band = cast(BinaryStrictU32, 0x3F_u32) & cast(BinaryStrictU32, 0x2A_u32)
    const shl  = cast(BinaryStrictU32, 21_u32) << cast(BinaryStrictS32, 1)

    #assert(#typeof(add) == BinaryStrictS32)
    #assert(#typeof(fadd) == BinaryStrictF32)
    #assert(#typeof(band) == BinaryStrictU32)
    #assert(#typeof(shl) == BinaryStrictU32)

    Swag.require(add == cast(BinaryStrictS32, 42))
    Swag.require(fadd == cast(BinaryStrictF32, 4.0))
    Swag.require(band == cast(BinaryStrictU32, 42_u32))
    Swag.require(shl == cast(BinaryStrictU32, 42_u32))
}

#test
{
    let wrapped = binaryStrictWrapAdd(cast(BinaryStrictS32, 0x7FFF_FFFF), cast(BinaryStrictS32, 1))
    let r       = cast(BinaryStrictRune, 'A'_rune)
    let next    = r + #wrap cast(BinaryStrictRune, 1)

    #assert(#typeof(wrapped) == BinaryStrictS32)
    #assert(#typeof(next) == BinaryStrictRune)
    Swag.require(wrapped == cast(BinaryStrictS32, -2147483648))
    Swag.require(next == cast(BinaryStrictRune, 'B'_rune))
}

#test
{
    var data: [3] s32 = [10, 20, 30]
    let base = cast(BinaryStrictS32Ptr, ref data[0])
    let one  = cast(BinaryStrictS32, 1)
    let next = binaryStrictPointerOffset(base, one)

    #assert(#typeof(next) == BinaryStrictS32Ptr)
    Swag.require(deref next == 20)
    Swag.require(binaryStrictPointerDiff(next, base) == 1)
}
