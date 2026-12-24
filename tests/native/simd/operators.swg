#global private
using Swag

const OperatorS64Min = -9_223_372_036_854_775_807_s64 - 1

// Element-wise '#simd' operators, checked lane by lane against scalar
// arithmetic on every shape the operator supports.

#[Swag.NoInline]
func makeS32(a, b, c, d: s32)->#simd [4] s32
{
    var lanes: [4] s32 = [a, b, c, d]
    return cast(#simd [4] s32, lanes)
}

#[Swag.NoInline]
func lanesOf(v: #simd [4] s32)->[4] s32 => cast([4] s32, v)

#test
{
    // Construction, copies, parameters and returns ride one xmm register.
    let a   = makeS32(1, 2, 3, 4)
    let b   = makeS32(10, 20, 30, 40)
    let c   = a
    var sum = lanesOf(a + b)
    Swag.require(sum[0] == 11 and sum[1] == 22 and sum[2] == 33 and sum[3] == 44)
    sum = lanesOf(b - c)
    Swag.require(sum[0] == 9 and sum[1] == 18 and sum[2] == 27 and sum[3] == 36)
    sum = lanesOf(a * b)
    Swag.require(sum[0] == 10 and sum[1] == 40 and sum[2] == 90 and sum[3] == 160)
}

#test
{
    // Wrapping is the definition, not an error: no overflow guard fires.
    let big  = Swag.vecSplat(2_147_483_647_s32)
    let one  = Swag.vecSplat(1_s32)
    let wrap = lanesOf(big + one)
    Swag.require(wrap[0] == -2_147_483_648)
    Swag.require(wrap[3] == -2_147_483_648)
}

#test
{
    // Scalar broadcast on either side, and the compound forms.
    var v = makeS32(1, 2, 3, 4)
    var r = lanesOf(v + 100)
    Swag.require(r[0] == 101 and r[3] == 104)
    r = lanesOf(1000 - v)
    Swag.require(r[0] == 999 and r[3] == 996)
    v += 5
    r = lanesOf(v)
    Swag.require(r[0] == 6 and r[3] == 9)
    v *= 2
    r = lanesOf(v)
    Swag.require(r[0] == 12 and r[3] == 18)
}

#test
{
    // Bitwise operators and unary forms.
    let a = makeS32(0b1100, 0b1010, -1, 0)
    let b = makeS32(0b1010, 0b0110, 0, -1)
    var r = lanesOf(a & b)
    Swag.require(r[0] == 0b1000 and r[1] == 0b0010 and r[2] == 0 and r[3] == 0)
    r = lanesOf(a | b)
    Swag.require(r[0] == 0b1110 and r[1] == 0b1110 and r[2] == -1 and r[3] == -1)
    r = lanesOf(a ^ b)
    Swag.require(r[0] == 0b0110 and r[1] == 0b1100 and r[2] == -1 and r[3] == -1)
    r = lanesOf(~a)
    Swag.require(r[0] == -13 and r[2] == 0 and r[3] == -1)
    r = lanesOf(+a)
    Swag.require(r[0] == 12 and r[1] == 10 and r[2] == -1 and r[3] == 0)
    r = lanesOf(-a)
    Swag.require(r[0] == -12 and r[2] == 1 and r[3] == 0)
}

#test
{
    // The same unary forms on a compile-time constant vector. A vector never folds:
    // the lanes are computed by the hardware here exactly as they are on a runtime
    // value, and the constant operand takes the same path.
    const Lanes: #simd [4] s32 = [0b1100, 0b1010, -1, 0]
    var r = lanesOf(-Lanes)
    Swag.require(r[0] == -12 and r[2] == 1 and r[3] == 0)
    r = lanesOf(+Lanes)
    Swag.require(r[0] == 12 and r[1] == 10 and r[2] == -1 and r[3] == 0)
    r = lanesOf(~Lanes)
    Swag.require(r[0] == -13 and r[2] == 0 and r[3] == -1)

    // A splat is a constant too, and so is the result of a constant cast.
    let splat = Swag.vecSplat(5_s32)
    r = lanesOf(-splat)
    Swag.require(r[0] == -5 and r[3] == -5)

    let literal: #simd [4] s32 = [1, 2, 3, 4]
    r = lanesOf(~literal)
    Swag.require(r[0] == -2 and r[3] == -5)
}

#test
{
    // Shifts by a constant and by a runtime count.
    let v = makeS32(1, 2, -4, 256)
    var r = lanesOf(v << 4)
    Swag.require(r[0] == 16 and r[1] == 32 and r[3] == 4096)
    r = lanesOf(v >> 1)
    Swag.require(r[0] == 0 and r[1] == 1 and r[2] == -2 and r[3] == 128)

    var count: u32 = 2
    r = lanesOf(v << count)
    Swag.require(r[0] == 4 and r[1] == 8 and r[3] == 1024)

    // Unsigned lanes shift logically.
    let u  = cast(#simd [4] u32, [0x8000_0000, 4, 2, 1])
    let ru = cast([4] u32, (u >> 1))
    Swag.require(ru[0] == 0x4000_0000 and ru[1] == 2)

    // Byte lanes widen and repack in registers.
    let bytes      = cast(#simd [16] u8, [0x81, 0x7F, 1, 0, 255, 128, 64, 3, 1, 2, 3, 4, 5, 6, 7, 8])
    let bytesLeft  = cast([16] u8, (bytes << 1))
    let bytesRight = cast([16] u8, (bytes >> 1))
    Swag.require(bytesLeft[0] == 2 and bytesLeft[1] == 254 and bytesLeft[4] == 254)
    Swag.require(bytesRight[0] == 0x40 and bytesRight[1] == 0x3F and bytesRight[4] == 127)

    let signedBytes = cast(#simd [16] s8, [-128, -3, 127, 1, -1, 0, 2, -2, 1, 2, 3, 4, 5, 6, 7, 8])
    let signedRight = cast([16] s8, (signedBytes >> 1))
    Swag.require(signedRight[0] == -64 and signedRight[1] == -2 and signedRight[2] == 63 and signedRight[3] == 0)

    count = 8
    let bytesGone = cast([16] u8, (bytes << count))
    let signsOnly = cast([16] s8, (signedBytes >> count))
    Swag.require(bytesGone[0] == 0 and bytesGone[15] == 0)
    Swag.require(signsOnly[0] == -1 and signsOnly[1] == -1 and signsOnly[2] == 0)

    let wide      = cast(#simd [2] s64, [-8, 0x4000_0000_0000_0000])
    let wideRight = cast([2] s64, (wide >> 2))
    Swag.require(wideRight[0] == -2 and wideRight[1] == 0x1000_0000_0000_0000)

    count = 64
    let wideSigns = cast([2] s64, (wide >> count))
    Swag.require(wideSigns[0] == -1 and wideSigns[1] == 0)
}

#test
{
    // A constant count rides in the instruction on every lane width that has
    // the form: word and dword lanes both ways, qword lanes logically, byte
    // lanes through the word shift and a mask.
    let words      = cast(#simd [8] s16, [-32768, -3, 32767, 1, -1, 0, 2, -2])
    let wordsRight = cast([8] s16, (words >> 3))
    let wordsLeft  = cast([8] s16, (words << 3))
    Swag.require(wordsRight[0] == -4096 and wordsRight[1] == -1 and wordsRight[2] == 4095 and wordsRight[3] == 0)
    Swag.require(wordsLeft[0] == 0 and wordsLeft[1] == -24 and wordsLeft[2] == -8 and wordsLeft[3] == 8)

    let uwords      = cast(#simd [8] u16, [0x8000, 3, 0xFFFF, 1, 0, 0, 0, 0])
    let uwordsRight = cast([8] u16, (uwords >> 3))
    let uwordsLeft  = cast([8] u16, (uwords << 15))
    Swag.require(uwordsRight[0] == 0x1000 and uwordsRight[1] == 0 and uwordsRight[2] == 0x1FFF)
    Swag.require(uwordsLeft[0] == 0 and uwordsLeft[1] == 0x8000 and uwordsLeft[2] == 0x8000)

    let quads      = cast(#simd [2] u64, [0x8000_0000_0000_0000, 0xFFFF_FFFF_FFFF_FFFF])
    let quadsRight = cast([2] u64, (quads >> 63))
    let quadsLeft  = cast([2] u64, (quads << 4))
    Swag.require(quadsRight[0] == 1 and quadsRight[1] == 1)
    Swag.require(quadsLeft[0] == 0 and quadsLeft[1] == 0xFFFF_FFFF_FFFF_FFF0)

    let signedQuads     = cast(#simd [2] s64, [-8, 1])
    let signedQuadsLeft = cast([2] s64, (signedQuads << 60))
    Swag.require(signedQuadsLeft[0] == OperatorS64Min and signedQuadsLeft[1] == 0x1000_0000_0000_0000)

    let bytes      = cast(#simd [16] u8, [0x81, 0x7F, 1, 0, 255, 128, 64, 3, 1, 2, 3, 4, 5, 6, 7, 8])
    let bytesRight = cast([16] u8, (bytes >> 7))
    let bytesLeft  = cast([16] u8, (bytes << 7))
    Swag.require(bytesRight[0] == 1 and bytesRight[1] == 0 and bytesRight[4] == 1 and bytesRight[6] == 0)
    Swag.require(bytesLeft[0] == 128 and
                 bytesLeft[1] == 128 and
                 bytesLeft[2] == 128 and
                 bytesLeft[3] == 0 and
                 bytesLeft[6] == 0)

    // The compound forms take the same route.
    var acc = cast(#simd [8] s16, [-32768, -3, 32767, 1, -1, 0, 2, -2])
    acc >>= 3
    var lanes = cast([8] s16, acc)
    Swag.require(lanes[0] == -4096 and lanes[1] == -1 and lanes[2] == 4095)
    acc   <<= 2
    lanes = cast([8] s16, acc)
    Swag.require(lanes[0] == -16384 and lanes[1] == -4 and lanes[2] == 16380)

    var uacc = cast(#simd [4] u32, [0x8000_0000, 4, 2, 1])
    uacc >>= 31
    let ulanes = cast([4] u32, uacc)
    Swag.require(ulanes[0] == 1 and ulanes[1] == 0)
}

#test
{
    // Sixteen u8 lanes and eight s16 lanes.
    let a8 = Swag.vecSplat(200_u8)
    let b8 = Swag.vecSplat(100_u8)
    let r8 = cast([16] u8, (a8 + b8))
    Swag.require(r8[0] == 44 and r8[15] == 44)

    let mul8a = cast(#simd [16] u8, [200, 255, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16])
    let mul8  = cast([16] u8, (mul8a * Swag.vecSplat(2_u8)))
    Swag.require(mul8[0] == 144 and mul8[1] == 254 and mul8[15] == 32)

    let signedMul8a = cast(#simd [16] s8, [-100, -128, -3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16])
    let signedMul8  = cast([16] s8, (signedMul8a * Swag.vecSplat(3_s8)))
    Swag.require(signedMul8[0] == -44 and signedMul8[1] == -128 and signedMul8[2] == -9)

    let a16 = cast(#simd [8] s16, [1, -2, 3, -4, 5, -6, 7, -8])
    let b16 = Swag.vecSplat(10_s16)
    let r16 = cast([8] s16, (a16 * b16))
    Swag.require(r16[0] == 10 and r16[1] == -20 and r16[7] == -80)

    let u64a  = cast(#simd [2] u64, [0xFFFF_FFFF_FFFF_FFFF, 0x1_0000_0001])
    let u64b  = cast(#simd [2] u64, [2, 0x1_0000_0001])
    let mul64 = cast([2] u64, (u64a * u64b))
    Swag.require(mul64[0] == 0xFFFF_FFFF_FFFF_FFFE and mul64[1] == 0x2_0000_0001)

    let signedMul64a = cast(#simd [2] s64, [-3, OperatorS64Min])
    let signedMul64b = cast(#simd [2] s64, [-7, 3])
    let signedMul64  = cast([2] s64, (signedMul64a * signedMul64b))
    Swag.require(signedMul64[0] == 21 and signedMul64[1] == OperatorS64Min)
}

#test
{
    // Float lanes: the four arithmetic operators.
    let a = cast(#simd [4] f32, [1.0, 2.0, 3.0, 4.0])
    let b = Swag.vecSplat(2.0_f32)
    var r = cast([4] f32, (a * b))
    Swag.require(r[0] == 2.0 and r[3] == 8.0)
    r = cast([4] f32, (a / b))
    Swag.require(r[0] == 0.5 and r[3] == 2.0)
    r = cast([4] f32, (a + b))
    Swag.require(r[1] == 4.0)
    r = cast([4] f32, (a - b))
    Swag.require(r[2] == 1.0)

    let d  = cast(#simd [2] f64, [1.5, -2.5])
    let rd = cast([2] f64, (d + d))
    Swag.require(rd[0] == 3.0 and rd[1] == -5.0)
}

#test
{
    // Comparisons produce unsigned masks: all-ones where the compare holds.
    let a = makeS32(1, 5, 3, -7)
    let b = makeS32(2, 5, 1, 7)
    var m = cast([4] u32, (a == b))
    Swag.require(m[0] == 0 and m[1] == 0xFFFF_FFFF and m[2] == 0 and m[3] == 0)
    m = cast([4] u32, (a != b))
    Swag.require(m[0] == 0xFFFF_FFFF and m[1] == 0)
    m = cast([4] u32, (a < b))
    Swag.require(m[0] == 0xFFFF_FFFF and m[1] == 0 and m[2] == 0 and m[3] == 0xFFFF_FFFF)
    m = cast([4] u32, (a >= b))
    Swag.require(m[0] == 0 and m[1] == 0xFFFF_FFFF and m[2] == 0xFFFF_FFFF and m[3] == 0)

    // Unsigned ordering goes through the sign-bias lowering.
    let ua = cast(#simd [4] u32, [0xFFFF_FFFF, 1, 0x8000_0000, 0])
    let ub = cast(#simd [4] u32, [1, 0xFFFF_FFFF, 0x7FFF_FFFF, 0])
    m = cast([4] u32, (ua > ub))
    Swag.require(m[0] == 0xFFFF_FFFF and m[1] == 0 and m[2] == 0xFFFF_FFFF and m[3] == 0)

    // The or-equal forms of 8-, 16- and 32-bit lanes compare with the lane bound, and must hold
    // across the sign boundary for unsigned lanes and at both extremes for signed ones.
    m = cast([4] u32, (ua >= ub))
    Swag.require(m[0] == 0xFFFF_FFFF and m[1] == 0 and m[2] == 0xFFFF_FFFF and m[3] == 0xFFFF_FFFF)
    m = cast([4] u32, (ua <= ub))
    Swag.require(m[0] == 0 and m[1] == 0xFFFF_FFFF and m[2] == 0 and m[3] == 0xFFFF_FFFF)
    m = cast([4] u32, (a <= b))
    Swag.require(m[0] == 0xFFFF_FFFF and m[1] == 0xFFFF_FFFF and m[2] == 0 and m[3] == 0xFFFF_FFFF)

    var ubytes: [16] u8
    var sbytes: [16] s8
    var uwords: [8] u16
    var swords: [8] s16
    for i in 16
    {
        ubytes[i] = cast(u8, i * 17)
        sbytes[i] = cast #wrap(s8, i * 17)
    }

    for i in 8
    {
        uwords[i] = cast #wrap(u16, i * 0x2493)
        swords[i] = cast #wrap(s16, i * 0x2493)
    }

    let ubyteBound = Swag.vecSplat(0x88_u8)
    let sbyteBound = Swag.vecSplat(-0x78_s8)
    let uwordBound = Swag.vecSplat(0x924C_u16)
    let swordBound = Swag.vecSplat(-0x4921_s16)
    let ubyteAbove = cast([16] u8, cast(#simd [16] u8, ubytes) >= ubyteBound)
    let ubyteBelow = cast([16] u8, cast(#simd [16] u8, ubytes) <= ubyteBound)
    let sbyteAbove = cast([16] u8, cast(#simd [16] s8, sbytes) >= sbyteBound)
    let sbyteBelow = cast([16] u8, cast(#simd [16] s8, sbytes) <= sbyteBound)
    for i in 16
    {
        Swag.require((ubyteAbove[i] == 0xFF) == (ubytes[i] >= 0x88))
        Swag.require((ubyteBelow[i] == 0xFF) == (ubytes[i] <= 0x88))
        Swag.require((sbyteAbove[i] == 0xFF) == (sbytes[i] >= -0x78))
        Swag.require((sbyteBelow[i] == 0xFF) == (sbytes[i] <= -0x78))
    }

    let uwordAbove = cast([8] u16, cast(#simd [8] u16, uwords) >= uwordBound)
    let swordBelow = cast([8] u16, cast(#simd [8] s16, swords) <= swordBound)
    for i in 8
    {
        Swag.require((uwordAbove[i] == 0xFFFF) == (uwords[i] >= 0x924C))
        Swag.require((swordBelow[i] == 0xFFFF) == (swords[i] <= -0x4921))
    }

    // Float compares use the hardware predicates.
    let fa = cast(#simd [4] f32, [1.0, 2.0, 3.0, 4.0])
    let fb = Swag.vecSplat(2.5_f32)
    m = cast([4] u32, (fa < fb))
    Swag.require(m[0] == 0xFFFF_FFFF and m[1] == 0xFFFF_FFFF and m[2] == 0 and m[3] == 0)
}

#test
{
    // Lane access: constant and dynamic indices, reads and writes.
    var v = makeS32(10, 20, 30, 40)
    Swag.require(v[0] == 10 and v[3] == 40)
    v[1] = 99
    Swag.require(v[1] == 99)

    var idx: u64 = 2
    Swag.require(v[idx] == 30)
    v[idx] = -5
    Swag.require(v[2] == -5)

    // Lane access on an rvalue goes through the spill slot.
    Swag.require((v + v)[1] == 198)
}

#test
{
    // Reinterpretations: '#bit' between shapes, and the array round trip.
    let v  = cast(#simd [4] u32, [0x04030201, 0x08070605, 0x0C0B0A09, 0x100F0E0D])
    let b  = cast #bit(#simd [16] u8, v)
    let rb = cast([16] u8, b)
    Swag.require(rb[0] == 1 and rb[1] == 2 and rb[15] == 16)

    var arr: [4] u32 = [5, 6, 7, 8]
    let w            = cast(#simd [4] u32, arr)
    let back         = cast([4] u32, w)
    Swag.require(back[0] == 5 and back[3] == 8)
}

// A vector crossing a Swag-convention module boundary is exercised by the
// workspace suite; here the same convention drives a plain local call chain.
#[Swag.NoInline]
func addAll(a, b, c: #simd [4] s32)->#simd [4] s32 => a + b + c

#[Swag.NoInline]
func addEight(a, b, c, d, e, f, g, h: #simd [4] s32)->#simd [4] s32 => a + b + c + d + e + f + g + h

#test
{
    let r = lanesOf(addAll(makeS32(1, 2, 3, 4), makeS32(10, 20, 30, 40), makeS32(100, 200, 300, 400)))
    Swag.require(r[0] == 111 and r[1] == 222 and r[2] == 333 and r[3] == 444)

    let one   = Swag.vecSplat(1_s32)
    let two   = Swag.vecSplat(2_s32)
    let three = Swag.vecSplat(3_s32)
    let four  = Swag.vecSplat(4_s32)
    let five  = Swag.vecSplat(5_s32)
    let six   = Swag.vecSplat(6_s32)
    let seven = Swag.vecSplat(7_s32)
    let eight = Swag.vecSplat(8_s32)
    let many  = lanesOf(addEight(one, two, three, four, five, six, seven, eight))
    Swag.require(many[0] == 36 and many[1] == 36 and many[2] == 36 and many[3] == 36)
}

// Global vectors live in aligned storage and are readable at startup.
var g_Vector = cast(#simd [4] s32, [7, 8, 9, 10])

#test
{
    Swag.require(g_Vector[0] == 7)
    g_Vector += 1
    Swag.require(g_Vector[3] == 11)
}

#test
{
    const LowWords: #simd [2] u64 = [0xFFFF_FFFF, 0xFFFF]
    const HighWord: #simd [2] u64 = [0x1_FFFF_FFFF, 0xFFFF_FFFF]
    let a = cast(#simd [2] u64, [0xCAFE_BABE_FFFF_FFFF, 0x00AB_1234_0000_FFFF])
    let b = cast(#simd [2] u64, [0xFEED_BABE_FFFF_FFFF, 0xCAFE_5678_0000_8001])

    let narrow = cast([2] u64, ((LowWords & a) * (b & LowWords)))
    Swag.require(narrow[0] == 0xFFFF_FFFE_0000_0001 and narrow[1] == 0x8000_7FFF)

    let wide = cast([2] u64, ((HighWord & a) * (b & LowWords)))
    Swag.require(wide[0] == narrow[0] and wide[1] == narrow[1])
    let highA = cast(#simd [2] u64, [0x1_0000_0002, 0])
    let high  = cast([2] u64, ((HighWord & highA) * (b & LowWords)))
    Swag.require(high[0] == 0xFFFF_FFFE and high[1] == 0)
}

struct MaskedPair
{
    value: #simd [2] u64
}

impl MaskedPair
{
    #[Swag.NoInline]
    mtd const opBinary!{op: Swag.Operator}(_: #simd [2] u64)->MaskedPair
        where op == .BitAnd
    {
        return deref me
    }

    #[Swag.Implicit, Swag.NoInline]
    mtd const opCast()->#simd [2] u64 => .value
}

#test
{
    const LowWords: #simd [2] u64 = [0xFFFF_FFFF, 0xFFFF_FFFF]
    let left    = MaskedPair{[0x1_0000_0002, 2]}
    let right   = MaskedPair{[0xFFFF_FFFF, 3]}
    let product = cast([2] u64, (cast(#simd [2] u64, left & LowWords) * (right.value & LowWords)))
    Swag.require(product[0] == 0xFFFF_FFFE and product[1] == 6)
}

#[Swag.NoInline]
func replaceProductOperand(value: *#simd [2] u64)->#simd [2] u64
{
    deref value = [0xFFF0_0000_0000_0002, 3]
    return [0xF000_0000_0000_000D, 0xE000_0000_0000_0011]
}

#test
{
    const LowWords: #simd [2] u64 = [0xFFFF_FFFF, 0xFFFF_FFFF]
    var operand = cast(#simd [2] u64, [0xABCD_0123_0000_0007, 0x1122_3344_0000_000B])
    let product = cast([2] u64, ((operand & LowWords) * (LowWords & replaceProductOperand(ref operand))))
    Swag.require(product[0] == 91 and product[1] == 187)
    Swag.require((cast([2] u64, operand))[1] == 3)

    const Partial: #simd [2] u64 = [0xFF, 0xFFFF]
    let source  = cast(#simd [2] u64, [0xABCD_0000_0001_2345, 0xEF00_0000_0003_012C])
    let factor  = cast(#simd [2] u64, [0xBCDE_0000_0000_000D, 0xFED0_0000_0000_0011])
    let partial = cast([2] u64, ((Partial & source) * (factor & LowWords)))
    Swag.require(partial[0] == 897 and partial[1] == 5100)
}
