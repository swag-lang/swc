#global private
#global #[Swag.StrictSafety]

using Swag

/**
# Simd Vectors

The '#simd' modifier turns a one-dimensional fixed-size array shape into a
packed vector whose lanes compute element-wise. A vector can use any of the
sized native integer types or 'f32' and 'f64', in 16 bytes, such as '[4] f32',
or in 32 bytes, such as '[8] f32'. The 32-byte shapes run on the x86-64-v3
baseline and accept the same operators and intrinsics.

An operation that moves lanes treats a 32-byte vector as two 16-byte vectors side
by side: narrowing, interleaving, widening, aligning and byte permutes work within
each half. Reductions, masks, lane shuffles and gathers cover the whole vector.

Vectors have value semantics. Both widths align to 16 bytes, which limits
padding when a wide vector is a struct field. Use '#[Swag.Align(32)]' on a
field when its access pattern benefits from stricter alignment.

The Swag calling convention passes and returns a 16-byte vector in a register.
A 32-byte vector uses indirect storage at function boundaries.
*/
#test
{
    var bytes: #simd [16] u8
    var words: #simd [8] s16
    var quads: #simd [4] f32
    Swag.require(#sizeof(bytes) == 16)
    Swag.require(#alignof(words) == 16)
    Swag.require(#sizeof(quads) == 16)

    var lanes: #simd [8] u32
    Swag.require(#sizeof(lanes) == 32)
    Swag.require(#alignof(lanes) == 16)
    Swag.require(lanes[7] == 0)
}

/**
# Short Vectors

Two or three lanes of 32 bits also make a vector: '#simd [2] f32' takes 8 bytes and
'#simd [3] f32' takes 12, with the alignment of one lane. Such a vector is thus the
same in memory as a struct of two or three numbers, and 'cast' turns one into the
other at no cost. Nothing is read past its last lane.

The operators, the comparisons and the functions of this chapter that work on
numbers accept the short vectors. The operations that move lanes between
registers, such as 'Swag.vecInterleaveLo', do not.
*/
#test
{
    struct Position
    {
        x, y, z: f32
    }

    alias F32x3 = #simd [3] f32
    #assert(#sizeof(F32x3) == 12 and #alignof(F32x3) == 4)

    let origin:  F32x3 = [1, 2, 3]
    let forward: F32x3 = [0, 0, 1]
    let position       = cast(Position, origin + forward * 10)
    Swag.require(position.x == 1 and position.z == 13)
}

/**
# Construction

A vector builds from an array literal with one value per lane, or reinterprets
the matching fixed-size array bit for bit; both fold at compile time when their
operands are constant. '#bit' reinterprets a vector as another vector or a
typed fixed-size array of the same size, and can reinterpret that array as a
vector.

A number fills every lane where a vector is expected. Where nothing tells the
vector, 'Swag.vecSplat' takes a scalar and the lane type it carries names it, so a
'u8' fills sixteen lanes and an 'f64' fills two.
'Swag.vecSplatWide' fills the 32-byte vector of the same lane type. Both fold
like the other forms, which is what lets a vector be declared 'const'.
*/
#test
{
    let lanes: #simd [4] s32 = [1, 2, 3, 4]
    let fours = Swag.vecSplat(4_s32)
    let sum   = cast([4] s32, (lanes + fours))
    Swag.require(sum[0] == 5 and sum[3] == 8)

    let halves: #simd [3] f32 = 0.5
    Swag.require(halves[0] == 0.5 and halves[2] == 0.5)

    // A broadcast of a constant is a constant.
    const Ones     = Swag.vecSplat(1_u8)
    const OneLanes = cast([16] u8, Ones)
    #assert(OneLanes[0] == 1 and OneLanes[15] == 1)

    // The wide broadcast fills twice as many lanes.
    const Halves    = Swag.vecSplatWide(0.5_f32)
    const HalfLanes = cast([8] f32, Halves)
    #assert(HalfLanes[0] == 0.5 and HalfLanes[7] == 0.5)

    var raw: [8] u16 = [1, 2, 3, 4, 5, 6, 7, 8]
    let packed       = cast(#simd [8] u16, raw)
    let bytesView    = cast #bit(#simd [16] u8, packed)
    let back         = cast([16] u8, bytesView)
    Swag.require(back[0] == 1 and back[2] == 2)

    let words: [8] u32 = [1, 2, 3, 4, 5, 6, 7, 8]
    let vector         = cast #bit (#simd [8] u32, words)
    let pairs          = cast #bit (#simd [4] u64, vector)
    Swag.require(pairs[3] == 0x0000_0008_0000_0007)
}

/**
An element of the literal can be a vector with the same type of lanes, which gives
all of its lanes. The literal still has one value for each lane of the result.
*/
#test
{
    let color: #simd [3] f32 = [1, 0.5, 0.25]
    let pixel: #simd [4] f32 = [color, 1]
    Swag.require(pixel[1] == 0.5 and pixel[3] == 1)
}

/**
A 'cast' to a vector with as many lanes converts each lane, as the 'cast' of a number
does. '#bit' keeps the bits instead.
*/
#test
{
    let counts: #simd [4] s32 = [1, 2, 3, 4]
    let ratios = cast(#simd [4] f32, counts) / 4
    Swag.require(ratios[0] == 0.25 and ratios[3] == 1)
}

/**
'Swag.vecHalfLo' and 'Swag.vecHalfHi' take the low or high sixteen bytes of a 32-byte
vector, and 'Swag.vecJoin' builds a 32-byte vector from two 16-byte halves. They
connect the two widths without going through memory.
*/
#test
{
    let low:  #simd [4] s32 = [1, 2, 3, 4]
    let high: #simd [4] s32 = [5, 6, 7, 8]
    let whole = Swag.vecJoin(low, high)
    Swag.require(cast([8] s32, whole)[5] == 6)

    let upper = cast([4] s32, Swag.vecHalfHi(whole + 10))
    Swag.require(upper[0] == 15 and upper[3] == 18)
    Swag.require(cast([4] s32, Swag.vecHalfLo(whole))[2] == 3)
}

/**
# Element-Wise Operators

The arithmetic, bitwise and shift operators compute per lane, and a scalar
operand broadcasts over the other side's lanes. Lane arithmetic always wraps:
a vector is machine data, and no overflow guard applies. Signed and unsigned
16- and 32-bit lanes support '/' and '%' with a nonzero integer scalar that
fits the lane type, or with a matching constant vector of nonzero divisors.
The scalar for 16- and 32-bit lanes can be computed at runtime. With 64-bit
lanes, the divisor must be a constant scalar that fits the lane type or a
matching constant vector. Every divisor magnitude must be a power of two.
Division truncates toward zero, and a nonzero signed remainder has the
dividend's sign. For signed lanes, 'Min / -1' wraps to 'Min' and 'Min % -1'
gives zero. The same divisor rules apply to '/=' and '%='. Integer multiply
and shifts without a direct packed instruction use register-only portable
lowerings. Unary '+' is the identity for every vector shape.
*/
#test
{
    let v = cast(#simd [4] s32, [1, 2, 3, 4])
    let w = cast(#simd [4] s32, [10, 20, 30, 40])

    var r = cast([4] s32, (+v))
    Swag.require(r[0] == 1 and r[3] == 4)
    r = cast([4] s32, (v + w))
    Swag.require(r[0] == 11 and r[3] == 44)
    r = cast([4] s32, (w * 2))
    Swag.require(r[0] == 20 and r[3] == 80)
    r = cast([4] s32, (v << 4))
    Swag.require(r[0] == 16 and r[3] == 64)

    let bytes        = cast(#simd [16] u8, [0x81, 0x7F, 1, 0, 255, 128, 64, 3, 1, 2, 3, 4, 5, 6, 7, 8])
    let shiftedBytes = cast([16] u8, (bytes << 1))
    Swag.require(shiftedBytes[0] == 2 and shiftedBytes[1] == 254)

    let wide        = cast(#simd [2] s64, [-8, 0x4000_0000_0000_0000])
    let shiftedWide = cast([2] s64, (wide >> 2))
    Swag.require(shiftedWide[0] == -2 and shiftedWide[1] == 0x1000_0000_0000_0000)

    let factors1 = cast(#simd [2] u64, [0xFFFF_FFFF_FFFF_FFFF, 0x1_0000_0001])
    let factors2 = cast(#simd [2] u64, [2, 0x1_0000_0001])
    let products = cast([2] u64, (factors1 * factors2))
    Swag.require(products[0] == 0xFFFF_FFFF_FFFF_FFFE and products[1] == 0x2_0000_0001)

    let words     = Swag.vecSplat(511_u16)
    let quotient  = cast([8] u16, words / 255_u16)
    let remainder = cast([8] u16, words % 255_u16)
    Swag.require(quotient[0] == 2 and remainder[7] == 1)

    let signedWords     = Swag.vecSplat(-511_s16)
    let signedQuotient  = cast([8] s16, signedWords / -255_s16)
    let signedRemainder = cast([8] s16, signedWords % -255_s16)
    Swag.require(signedQuotient[0] == 2 and signedRemainder[7] == -1)

    const divisors = cast(#simd [8] u16, [1, 2, 3, 5, 7, 15, 255, 511])
    let laneQuotients  = cast([8] u16, words / divisors)
    let laneRemainders = cast([8] u16, words % divisors)
    Swag.require(laneQuotients == [511, 255, 170, 102, 73, 34, 2, 1])
    Swag.require(laneRemainders == [0, 1, 1, 1, 0, 1, 1, 0])

    const dwordDivisors = cast(#simd [4] s32, [1, -3, 7, -9])
    let dwordQuotients  = cast([4] s32, (w / dwordDivisors))
    let dwordRemainders = cast([4] s32, (w % dwordDivisors))
    Swag.require(dwordQuotients == [10, -6, 4, -4])
    Swag.require(dwordRemainders == [0, 2, 2, 4])

    let dwords = cast(#simd [4] u32, [0, 7, 8, 0xFFFF_FFFF])
    Swag.require(cast([4] u32, dwords / 7_u32) == [0, 1, 1, 613_566_756])
    Swag.require(cast([4] u32, dwords % 7_u32) == [0, 0, 1, 3])

    // Lanes wrap by definition.
    let big  = Swag.vecSplat(2_147_483_647_s32)
    let wrap = cast([4] s32, (big + Swag.vecSplat(1_s32)))
    Swag.require(wrap[0] == -2_147_483_648)
}

/**
An array literal beside a vector is a vector of the same type, and the vector can be on
either side. Before '*', an array literal reads as the start of a type, such as
'[2] *u8': write the vector first.
*/
#test
{
    let v: #simd [3] f32 = [1, 2, 3]
    Swag.require((v + [1, 0, 1]).x == 2)
    Swag.require(([1, 1, 1] - v).z == -2)
    Swag.require((v * [2, 1, 1]).x == 2)
}

/**
A number given for a vector to a function also fills its lanes. It does not choose the
function: one that takes the arguments as they are comes first.
*/
#test
{
    alias F32x3 = #simd [3] f32
    func sum(v: F32x3)->f32      => v.x + v.y + v.z
    func largest!{T}(x, y: T)->T => Swag.max(x, y)

    let v: F32x3 = [-1, 2, 3]
    Swag.require(sum(2) == 6)
    Swag.require(sum(largest(v, 0)) == 5)
}

/**
# Comparisons And Masks

An element-wise comparison produces a mask vector, not a bool: unsigned lanes
of the same geometry, all-ones where the compare holds. A scalar compares with
every lane. 'Swag.vecSelect' blends
two vectors through a mask, 'Swag.vecMask' gathers the lane sign bits into an
integer, and 'Swag.vecAny'/'Swag.vecAll' reduce a mask to a bool.
*/
#test
{
    let a = cast(#simd [4] s32, [1, 50, 3, 70])
    let b = cast(#simd [4] s32, [10, 20, 30, 40])

    let mask = a > b
    let m    = cast([4] u32, mask)
    Swag.require(m[0] == 0 and m[1] == 0xFFFF_FFFF)

    let clamped = cast([4] s32, Swag.vecSelect(mask, b, a))
    Swag.require(clamped[0] == 1 and clamped[1] == 20 and clamped[2] == 3 and clamped[3] == 40)

    Swag.require(Swag.vecMask(mask) == 0b1010)
    Swag.require(Swag.vecAny(mask) and not Swag.vecAll(mask))
    Swag.require(Swag.vecAll(a > 0))
}

/**
# Lane Access

Lanes read and write like array elements. A constant index is checked at
compile time against the lane count; a dynamic one is bound-checked at run
time like an array index.
*/
#test
{
    var v = cast(#simd [8] s16, [1, 2, 3, 4, 5, 6, 7, 8])
    Swag.require(v[0] == 1 and v[7] == 8)
    v[3] = 99
    var i: u64 = 3
    Swag.require(v[i] == 99)
}

/**
The lanes of a vector of two to four lanes also have names: 'x', 'y', 'z' and 'w', or
'r', 'g', 'b' and 'a'. Several names of the same family give a vector of these lanes, in
any order and with repetitions.
*/
#test
{
    let v: #simd [4] f32 = [1, 2, 3, 4]
    Swag.require(v.x == 1 and v.a == 4)

    let reversed = v.zyx
    Swag.require(reversed[0] == 3 and reversed[2] == 1)
    let repeated = v.xxyy
    Swag.require(repeated[1] == 1 and repeated[3] == 2)
}

/**
Named lanes can be assigned when none of them is repeated. Lanes that follow each
other are a part of the vector, which has an address. The other ones are read as a
copy, so no pointer can refer to them.
*/
#test
{
    var v: #simd [4] f32 = [1, 2, 3, 4]
    v.xyz *= 10
    Swag.require(v[2] == 30 and v[3] == 4)
    v.xw = v.wx
    Swag.require(v[0] == 4 and v[3] == 10)
}

/**
# Geometry

'Swag.vecDot' is the sum of the products of the lanes of two vectors, 'Swag.vecLength'
the square root of the one of a vector with itself, and 'Swag.vecNormalized' the vector
divided by its length. They accept two to four float lanes. 'Swag.vecCross' is the
cross product of two vectors of three lanes.

These are the plain formulas: a length overflows when the sum of the squares does, and
a zero vector has no direction, so its normalized lanes are not numbers.
*/
#test
{
    let right: #simd [3] f32 = [1, 0, 0]
    let up:    #simd [3] f32 = [0, 1, 0]
    Swag.require(Swag.vecDot(right, up) == 0)
    Swag.require(Swag.vecCross(right, up).z == 1)

    let diagonal: #simd [2] f32 = [3, 4]
    Swag.require(Swag.vecLength(diagonal) == 5)
    Swag.require(Swag.vecNormalized(diagonal).x == 3.0_f32 / 5)
}

/**
# Packed Intrinsics

The 'Swag.vec' intrinsic family carries the operations the operators cannot
express: 'Swag.vecSplat' broadcasts a scalar
into every lane, 'Swag.vecSatAdd' and 'Swag.vecSatSub' clamp instead of wrapping,
'Swag.vecNarrowSatU' and 'Swag.vecNarrowSatS' narrow two vectors with saturation,
'Swag.vecInterleaveLo' and 'Swag.vecInterleaveHi' alternate lanes from the corresponding
input halves,
'Swag.vecWidenLo' and 'Swag.vecWidenHi' extend half the lanes to double width,
'Swag.vecAvgRound' is the rounding average, 'Swag.vecMulAddPairs' multiplies 16-bit pairs into
32-bit sums and 'Swag.vecMulAddPairsSat' does the same for unsigned and signed bytes with
a saturating sum, 'Swag.vecSumAbsDiff' sums groups of eight absolute byte differences,
'Swag.vecTruncToS32' converts four 'f32' lanes to 's32' by truncating
toward zero, 'Swag.vecGather' loads four 's32' values through four '_u32' indices,
and 'Swag.vecPermute' permutes bytes through a dynamic table. NaN and
values outside the 's32' range become 's32.Min'. 'Swag.min',
'Swag.max', 'Swag.abs', 'Swag.sqrt', 'Swag.mulAdd', 'Swag.fusedMulAdd', 'Swag.floor', 'Swag.ceil' and 'Swag.trunc' also accept
vectors and compute per lane, and a number after the first argument stands for a vector
filled with it. So do the other functions on floats, such as 'Swag.pow', 'Swag.sin' or
'Swag.exp', which compute one lane after the other. Integer 'Swag.abs' wraps the minimum lane value back
to itself, like unary minus, while a float lane clears its sign bit, so a NaN
stays that NaN and a negative zero becomes a positive one.
A gather uses 'vpgatherdd' on the supported x86-64-v3 baseline; every index must
designate a readable table element and be at most 's32.Max'.

The 32-byte forms of the pairing, narrowing, widening and byte-sum intrinsics
process each 16-byte half as the 16-byte form would. 'Swag.vecGather' also loads
eight values through eight indices.
*/
#test
{
    let a = Swag.vecSplat(200_u8)
    let b = Swag.vecSplat(100_u8)
    let r = cast([16] u8, Swag.vecSatAdd(a, b))
    Swag.require(r[0] == 255)

    // The classic codec step: 16-bit intermediates narrowed back to bytes,
    // the clamp riding inside the pack.
    let sums = cast(#simd [8] s16, [-20, 0, 128, 300, 255, 256, 64, 1])
    let px   = cast([16] u8, Swag.vecNarrowSatU(sums, sums))
    Swag.require(px[0] == 0 and px[2] == 128 and px[3] == 255 and px[4] == 255)

    let wide = cast([8] u16, Swag.vecWidenLo(a))
    Swag.require(wide[0] == 200)

    let indices = cast(#simd [16] u8, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
    let zipped  = cast([16] u8, Swag.vecInterleaveLo(indices, b))
    Swag.require(zipped[0] == 0 and zipped[1] == 100 and zipped[14] == 7 and zipped[15] == 100)

    let avg = cast([16] u8, Swag.vecAvgRound(a, b))
    Swag.require(avg[0] == 150)

    let quads = cast(#simd [4] s32, [1, 2, 3, 4])
    Swag.require(Swag.vecReduceAdd(quads) == 10)

    let samples = cast(#simd [4] f32, [1.9, -1.9, 32767.9, -32768.9])
    let ints    = cast([4] s32, Swag.vecTruncToS32(samples))
    Swag.require(ints[0] == 1 and ints[1] == -1 and ints[2] == 32767 and ints[3] == -32768)

    var lookup: [5] s32 = [10, 20, 30, 40, 50]
    #[Swag.Trusted("All four gather indices are within the five-element lookup array")]
    {
        let found = cast([4] s32, Swag.vecGather(lookup.buffer, cast(#simd [4] u32, [4, 0, 3, 1])))
        Swag.require(found[0] == 50 and found[1] == 10 and found[2] == 40 and found[3] == 20)
    }
}

/**
# The Other Half Of A Product

'*' answers the low half of a lane product, the bits that fit the lane.
'Swag.vecMulHigh' answers the ones above it, read as the lane type is signed or not.
Together they are the whole product: interleaving them puts each double-width
product back in the lane it belongs to, which is what
'Core.Math.Simd.mulWidenLow' and 'mulWidenHigh' do.

A 16-bit lane has the instruction directly. The other widths compose it: bytes
widen to words where the product is exact, 32-bit lanes take the two widening
products the hardware offers and gather their high halves, and 64-bit lanes add
up the four partial products of their halves.
*/
#test
{
    let x = cast(#simd [8] s16, [-32768, 32767, 1000, -1000, 3, -3, 0, 12345])
    let y = cast(#simd [8] s16, [32767, 32767, -2000, 2000, 5, 5, 12345, -1])

    let low  = cast([8] s16, (x * y))
    let high = cast([8] s16, Swag.vecMulHigh(x, y))

    // 1000 * -2000 is -2000000, which is 0xFFE17B80 over two lanes.
    Swag.require(cast #bit (u16, low[2]) == 0x7B80 and cast #bit (u16, high[2]) == 0xFFE1)

    // Read as unsigned, the same bits give a different half above the lane.
    let unsignedHigh = cast([8] u16, Swag.vecMulHigh(cast #bit (#simd [8] u16, x), cast #bit (#simd [8] u16, y)))
    Swag.require(unsignedHigh[2] == 0x03C9)
}

/**
# Rounded Q15 Products

'Swag.vecMulRoundQ15' multiplies signed 16-bit lanes representing Q15 fixed-point
values. It adds 16384 to each full product, shifts it right arithmetically by
15 bits, and returns the low 16 bits. Ties round toward positive infinity.
The product of two minimum lanes wraps to the minimum lane value. The intrinsic
accepts both eight and sixteen lanes.
*/
#test
{
    let samples = cast(#simd [8] s16, [-32768, 32767, -24, -8, 8, 24, 0, 9])
    let scale   = cast(#simd [8] s16, [-32768, 8192, 2048, 2048, 2048, 2048, 2048, 2048])
    let rounded = cast([8] s16, Swag.vecMulRoundQ15(samples, scale))
    Swag.require(rounded == [-32768, 8192, -1, 0, 1, 2, 0, 1])
}

/**
# Accumulating Signed Word Products

'Swag.vecDotAddPairs' multiplies signed 16-bit lanes and adds each adjacent
pair of products to one signed 32-bit accumulator lane. Each sum wraps modulo
2^32. The 128-bit and 256-bit forms require 'Swag.hasCpuFeature(.PackedWordDot)'.
Use 'accumulator + Swag.vecMulAddPairs(left, right)' on other CPUs.
*/
#test
{
    let accumulator = cast(#simd [4] s32, [10, 20, 30, 40])
    let left        = cast(#simd [8] s16, [1, 2, 3, 4, 5, 6, 7, 8])
    let right       = cast(#simd [8] s16, [-1, 1, -2, 2, -3, 3, -4, 4])
    let result      = Swag.hasCpuFeature(.PackedWordDot) ?
                      Swag.vecDotAddPairs(accumulator, left, right) :
                      accumulator + Swag.vecMulAddPairs(left, right)
    Swag.require(cast([4] s32, result) == [11, 22, 33, 44])
}

/**
# Carry-less Products Across Lanes

The two- and four-lane unsigned multiply-add instructions multiply the low 52 bits of each
factor. 'Swag.vecMultiplyAdd52Low' adds the low 52 product bits to each 64-bit
accumulator lane. 'Swag.vecMultiplyAdd52High' adds the next 52 product bits.
Guard both with 'Swag.hasCpuFeature(.MultiplyAdd52)'.

'Swag.vecCarrylessMul' on two '[4] u64' vectors computes one 128-bit product in
each 16-byte half, with the same constant selector in both halves. Guard this
overload with '.WideCarrylessMultiply'.

'Swag.vecCarrylessMul2XorPair' selects halves of two 32-byte inputs and computes
two carry-less products per 128-bit lane. Each lane is updated with both products
and the matching lane of the addend combined by XOR. Use the runtime
'.WideCarrylessMultiply' feature check before calling it.

'Swag.vecCarrylessMul2XorQuad' works on four lanes in 64 bytes. Guard it with
'.CarrylessMultiply512', which includes the operating system's support for
saving the 512-bit register state.
*/
#test
{
    if Swag.hasCpuFeature(.WideCarrylessMultiply)
    {
        var value:  [4] u64 = [1, 2, 4, 8]
        let factor: [4] u64 = [4, 8, 16, 32]
        let addend: [4] u64 = [1, 2, 3, 4]
        Swag.vecCarrylessMul2XorPair(ref value, ref factor, ref addend, 0x00, 0x11)
        Swag.require(value[0] == (1 ^ 4 ^ 16) and value[1] == 2)
        Swag.require(value[2] == (3 ^ 64 ^ 256) and value[3] == 4)
    }
}

#test
{
    if Swag.hasCpuFeature(.CarrylessMultiply512)
    {
        var value:  [8] u64 = [1, 2, 2, 4, 4, 8, 8, 16]
        let factor: [8] u64 = [2, 4, 2, 4, 2, 4, 2, 4]
        let addend: [8] u64 = [0, 0, 0, 0, 0, 0, 0, 0]
        Swag.vecCarrylessMul2XorQuad(ref value, ref factor, ref addend, 0x00, 0x11)
        for lane in 4
        {
            Swag.require(value[lane * 2] == (10_u64 << lane) and value[lane * 2 + 1] == 0)
        }
    }
}

/**
The resident overload of 'Swag.vecCarrylessMul2XorQuad' with a six-row state folds 256-byte
input groups into four 64-byte states. Rows 0 through 3 contain the states,
row 4 supplies two carry-less multiplication factors per lane, and row 5
supplies the byte shuffle. The four state rows are stored after all input is
read. A zero group count leaves the state untouched. Guard this overload with
'.CarrylessMultiplyShuffle512', which also checks for 512-bit byte shuffles.
*/
#test
{
    if Swag.hasCpuFeature(.CarrylessMultiplyShuffle512)
    {
        var state: [6, 8] u64
        var input: [256] u8
        for lane in 4
        {
            state[4, lane * 2]     = 2
            state[5, lane * 2]     = 0x0809_0A0B_0C0D_0E0F
            state[5, lane * 2 + 1] = 0x0001_0203_0405_0607
        }

        state[0, 0] = 5
        state[3, 6] = 3
        input[15]   = 17
        input[255]  = 19
        #[Swag.Trusted("One group reads exactly 256 bytes from input and writes within the six-row state")]
        {
            Swag.vecCarrylessMul2XorQuad(ref state, input.buffer, 1)
        }
        Swag.require(state[0, 0] == (10 ^ 17))
        Swag.require(state[3, 6] == (6 ^ 19))
    }
}

/**
The resident overload with a five-row state reads input bytes in their original
order. The four state rows and shared factors follow the same layout. Guard
this overload with '.CarrylessMultiply512'.
*/
#test
{
    if Swag.hasCpuFeature(.CarrylessMultiply512)
    {
        var state: [5, 8] u64
        var input: [256] u8
        state[0, 0] = 5
        state[4, 0] = 2
        input[0]    = 17
        #[Swag.Trusted("One group reads exactly 256 bytes from input and writes within the five-row state")]
        {
            Swag.vecCarrylessMul2XorQuad(ref state, input.buffer, 1)
        }
        Swag.require(state[0, 0] == (10 ^ 17))
    }
}

/**
'Swag.vecWeightedByteSums' reads 64-byte groups and writes the byte sums and
weighted prefixes for sixteen four-byte lanes. Each group advances the weighted
prefix by 64 times the previous lane's byte sum. Both output rows wrap modulo
2^32. Guard it with '.WideByteDot'.
*/
#test
{
    if Swag.hasCpuFeature(.WideByteDot)
    {
        var result:  [2, 16] u32
        var input:   [128] u8
        var weights: [64] s8
        input[0]   = 3
        input[64]  = 5
        weights[0] = 2
        #[Swag.Trusted("Two groups read 128 input bytes and 64 weights, and write within the two output rows")]
        {
            Swag.vecWeightedByteSums(ref result, input.buffer, ref weights, 2)
        }
        Swag.require(result[0, 0] == 8)
        Swag.require(result[1, 0] == 208)
    }
}

/**
'Swag.vecRotateRight' rotates every lane by the same constant count, reduced
modulo 32 or 64 for the lane type. It supports both 16-byte and 32-byte
unsigned vectors. Guard the call with '.PackedRotate'. 'Swag.ror' also accepts
runtime counts on systems without that feature.
*/
#test
{
    let input: #simd [8] u32 = [1_u32, 2, 4, 8, 3, 5, 7, 9]
    if Swag.hasCpuFeature(.PackedRotate)
    {
        let rotated = Swag.vecRotateRight(input, 33)
        Swag.require(rotated[0] == 0x80000000_u32)
        Swag.require(rotated[7] == 0x80000004_u32)
    }
}

/**
'Swag.vecCarrylessProductSum16' multiplies sixteen pairs of 128-bit polynomials
and XORs their full products into one 256-bit value. For each 16-byte input
lane, the low four bits of each shuffle byte select an input byte and its high
bit selects zero. The first shuffled lane is XORed with the low two words of
the destination before multiplication. Input, factor, and result ranges may
overlap. Guard it with '.CarrylessMultiply512'.
*/
#test
{
    if Swag.hasCpuFeature(.CarrylessMultiply512)
    {
        var input:   [256] u8
        var factors: [32] u64
        var result:  [4] u64 = [5, 0, 0, 0]
        let shuffle = cast(#simd [16] u8, [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])

        input[0]    = 2
        input[240]  = 8
        factors[0]  = 4
        factors[30] = 2
        Swag.vecCarrylessProductSum16(ref result, ref input, ref factors, shuffle)
        Swag.require(result[0] == (((5 ^ 2) << 2) ^ (8 << 1)))
        Swag.require(result[1] == 0 and result[2] == 0 and result[3] == 0)
    }
}

/**
# Lane Permutation

'Swag.vecShuffle' rearranges the lanes of a vector: result lane 'i' takes the lane
its pattern lane names, the index reduced modulo the lane count so no pattern
is out of range. 'Swag.vecShuffle2' does the same over two vectors, an index below
the lane count reading the first and one above it reading the second at the
index minus that count. 'Swag.vecAlign' takes sixteen bytes of the concatenation of
two vectors starting at a byte offset, and answers zero past the thirty-two.

A pattern the compiler can see selects an immediate form where the target has
one: a permutation of 32-bit lanes is one 'pshufd', a two-source pattern whose
low half comes from one vector and whose high half comes from the other is one
'shufps', and a constant byte offset is one 'palignr'. Everything else becomes
a permute against a constant byte table. A pattern that only exists at run time
keeps the same meaning through the dynamic byte permute, which is what
'Swag.vecPermute' exposes on its own. The 32-byte
'Swag.vecShuffle' and 'Swag.vecShuffle2' overloads with 32-bit or 64-bit lanes
use whole-vector dword permutations and can select across both halves.
The 32-byte 'Swag.vecPermute' overload selects within each sixteen-byte
half independently. It preserves the rule that a control byte with the
high bit set writes zero.
*/
#test
{
    let quads = cast(#simd [4] u32, [10, 20, 30, 40])

    var r = cast([4] u32, Swag.vecShuffle(quads, cast(#simd [4] u32, [3, 2, 1, 0])))
    Swag.require(r[0] == 40 and r[1] == 30 and r[2] == 20 and r[3] == 10)

    // An index past the last lane wraps around instead of reading nothing.
    r = cast([4] u32, Swag.vecShuffle(quads, cast(#simd [4] u32, [4, 5, 6, 7])))
    Swag.require(r[0] == 10 and r[3] == 40)

    let other = cast(#simd [4] u32, [50, 60, 70, 80])
    r = cast([4] u32, Swag.vecShuffle2(quads, other, cast(#simd [4] u32, [0, 2, 5, 7])))
    Swag.require(r[0] == 10 and r[1] == 30 and r[2] == 60 and r[3] == 80)

    let bytes = cast(#simd [16] u8, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
    let next  = cast(#simd [16] u8, [16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31])
    let slid  = cast([16] u8, Swag.vecAlign(bytes, next, 4))
    Swag.require(slid[0] == 4 and slid[11] == 15 and slid[12] == 16 and slid[15] == 19)

    // Past the concatenation there is nothing to read.
    let empty = cast([16] u8, Swag.vecAlign(bytes, next, 32))
    Swag.require(empty[0] == 0 and empty[15] == 0)
}

#test
{
    alias Bytes = #simd [32] u8
    let values: Bytes = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
                         32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47]
    let table: Bytes = [15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0x80,
                        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
                        0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0xFF]
    let permuted = cast([32] u8, Swag.vecPermute(values, table))
    for index in 15
    {
        Swag.require(permuted[index] == 15 - index)
        Swag.require(permuted[index + 16] == 32 + index)
    }

    Swag.require(permuted[15] == 0 and permuted[31] == 0)
}

/**
# Horizontal Reductions

The 'Swag.vecReduce' family combines every lane of a vector into one scalar of the
lane type: 'Swag.vecReduceAdd' sums, 'Swag.vecReduceMin' and 'Swag.vecReduceMax' select,
and 'Swag.vecReduceAnd', 'Swag.vecReduceOr' and 'Swag.vecReduceXor' fold the bits of
integer lanes.

Adjacent lanes combine first and their results after, so the order is a
balanced tree over the lane index; that order is what a float sum observes.
Integer sums wrap like every other lane arithmetic. The float minimum and
maximum follow the element-wise 'Swag.min' and 'Swag.max', which answer their second
operand when either side is a NaN, so a NaN does not propagate out of a
reduction.

Nothing here goes through memory: each step slides the upper half of the
vector down and applies one element-wise operation.
*/
#test
{
    let quads = cast(#simd [4] s32, [1, 2, 3, 4])
    Swag.require(Swag.vecReduceAdd(quads) == 10)
    Swag.require(Swag.vecReduceMin(quads) == 1)
    Swag.require(Swag.vecReduceMax(quads) == 4)

    let bits = cast(#simd [4] u32, [0b1110, 0b1010, 0b1111, 0b0110])
    Swag.require(Swag.vecReduceAnd(bits) == 0b0010)
    Swag.require(Swag.vecReduceOr(bits) == 0b1111)
    Swag.require(Swag.vecReduceXor(bits) == 0b1101)

    // An integer sum wraps, like every other lane arithmetic.
    let edge = cast(#simd [4] s32, [2_147_483_647, 1, 0, 0])
    Swag.require(Swag.vecReduceAdd(edge) == -2_147_483_648)

    let floats = cast(#simd [4] f32, [1.5, -2.5, 8.0, 0.25])
    Swag.require(Swag.vecReduceAdd(floats) == 7.25)
    Swag.require(Swag.vecReduceMin(floats) == -2.5)
    Swag.require(Swag.vecReduceMax(floats) == 8.0)

    // The absolute byte differences of each half land in one 64-bit lane each.
    let left  = cast(#simd [16] u8, [10, 20, 30, 40, 50, 60, 70, 80, 0, 0, 0, 0, 0, 0, 0, 0])
    let right = cast(#simd [16] u8, [1, 2, 3, 4, 5, 6, 7, 8, 255, 0, 0, 0, 0, 0, 0, 0])
    let diffs = cast([2] u64, Swag.vecSumAbsDiff(left, right))
    Swag.require(diffs[0] == 9 + 18 + 27 + 36 + 45 + 54 + 63 + 72 and diffs[1] == 255)
}

/**
# Packed Bit Operations

The bit intrinsics accept vectors of unsigned lanes and answer, for every lane,
what the scalar form answers for one value of that width. 'Swag.rol' and 'Swag.ror'
rotate by a count taken modulo the lane width, so a count of zero or of one
whole width is the identity. 'Swag.countOnes' counts the bits set, 'Swag.trailingZeros'
and 'Swag.leadingZeros' count the zeros below the lowest and above the highest set
bit, and an all-zero lane answers the lane width. 'Swag.byteSwap' reverses the
bytes inside every lane.

None of these has a single packed instruction on the baseline target: a
constant rotation is a shift pair, a variable one reduces its count first, the
counts go through a nibble table, and the byte reversal is one dynamic permute.
*/
#test
{
    let quads = cast(#simd [4] u32, [0, 1, 0x1234_5678, 0xFFFF_FFFF])

    let rotated = cast([4] u32, Swag.rol(quads, 8))
    Swag.require(rotated[1] == 0x100 and rotated[2] == 0x3456_7812)
    let restored = cast([4] u32, Swag.ror(Swag.rol(quads, 8), 8))
    Swag.require(restored[2] == 0x1234_5678)

    // The count reduces modulo the lane width, so a whole turn changes nothing.
    let turned = cast([4] u32, Swag.rol(quads, 32))
    Swag.require(turned[2] == 0x1234_5678)

    let ones = cast([4] u32, Swag.countOnes(quads))
    Swag.require(ones[0] == 0 and ones[1] == 1 and ones[3] == 32)

    // An empty lane answers the lane width for both counts.
    let below = cast([4] u32, Swag.trailingZeros(quads))
    let above = cast([4] u32, Swag.leadingZeros(quads))
    Swag.require(below[0] == 32 and below[1] == 0 and below[2] == 3)
    Swag.require(above[0] == 32 and above[1] == 31 and above[3] == 0)

    let swapped = cast([4] u32, Swag.byteSwap(quads))
    Swag.require(swapped[1] == 0x0100_0000 and swapped[2] == 0x7856_3412)

    let magnitude = cast([4] f32, Swag.abs(cast(#simd [4] f32, [-1.5, 2.5, -0.0, -8.25])))
    Swag.require(magnitude[0] == 1.5 and magnitude[3] == 8.25)
}

#test
{
    alias V = #simd [4] s32
    let state: V = [-1, -2, -3, -4]
    let value    = Swag.abs(state)
    let direct   = [Swag.abs(state), Swag.abs(state)]
    let backed   = [value, value]
    for op in 2
    {
        for lane in 4
        {
            let expected = cast(s32, lane + 1)
            Swag.require(direct[op][lane] == expected)
            Swag.require(backed[op][lane] == expected)
        }
    }
}

/**
# AES Rounds

The AES intrinsics operate on sixteen bytes in AES column order. Check
'Swag.hasCpuFeature(.Aes)' before executing them. 'Swag.vecAesEncryptRound' and
'Swag.vecAesDecryptRound' take a state and a round key. Decryption uses
'Swag.vecAesInverseMixColumns' to transform the intermediate round keys.
'Swag.vecAesEncryptLastRound' and 'Swag.vecAesDecryptLastRound' omit MixColumns
and take the corresponding untransformed round key.

The four round intrinsics also accept '#simd [8] u32' when
'Swag.hasCpuFeature(.WideAes)' succeeds. Each round handles the two
16-byte states independently and takes a separate round key per state.
'Swag.vecAesInverseMixColumns' prepares one intermediate round key at a time.
*/
#test
{
    if not Swag.hasCpuFeature(.Aes)
    {
        return
    }

    let state    = cast(#simd [16] u8, [0x00, 0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80, 0x90, 0xA0, 0xB0, 0xC0, 0xD0, 0xE0, 0xF0])
    let roundKey = cast(#simd [16] u8, [0xD6, 0xAA, 0x74, 0xFD, 0xD2, 0xAF, 0x72, 0xFA, 0xDA, 0xA6, 0x78, 0xF1, 0xD6, 0xAB, 0x76, 0xFE])
    let expected: [16] u8 = [0x89, 0xD8, 0x10, 0xE8, 0x85, 0x5A, 0xCE, 0x68, 0x2D, 0x18, 0x43, 0xD8, 0xCB, 0x12, 0x8F, 0xE4]
    let round    = cast([16] u8, Swag.vecAesEncryptRound(state, roundKey))
    for index in expected.count
    {
        Swag.require(round[index] == expected[index])
    }
}

#test
{
    if not Swag.hasCpuFeature(.WideAes) or not Swag.hasCpuFeature(.Aes)
    {
        return
    }

    alias Block = #simd [16] u8
    alias Pair  = #simd [8] u32
    let state: Pair = [0x0302_0100, 0x0804_4113, 0x0182_4019, 0x1770_B36F, 0x7654_3210, 0xFEDC_BA98, 0x091C_DB1E, 0x90A6_2835]
    let key:   Pair = [0xDDE0_A523, 0x3394_95C6, 0xAC29_BBDE, 0x3821_F1C2, 0x99FE_A41B, 0x2A8D_E67F, 0xF114_F09D, 0x82A2_BD63]
    let states      = cast #bit ([2] Block, state)
    let keys        = cast #bit ([2] Block, key)
    let encrypted   = cast #bit ([2] Block, Swag.vecAesEncryptRound(state, key))
    let final       = cast #bit ([2] Block, Swag.vecAesEncryptLastRound(state, key))
    let decrypted   = cast #bit ([2] Block, Swag.vecAesDecryptRound(state, key))
    let inverse     = cast #bit ([2] Block, Swag.vecAesDecryptLastRound(state, key))
    for lane in 2
    {
        let expected = [Swag.vecAesEncryptRound(states[lane], keys[lane]),
                        Swag.vecAesEncryptLastRound(states[lane], keys[lane]),
                        Swag.vecAesDecryptRound(states[lane], keys[lane]),
                        Swag.vecAesDecryptLastRound(states[lane], keys[lane])]
        let actual = [encrypted[lane], final[lane], decrypted[lane], inverse[lane]]
        for op in 4
        {
            for byte in 16
            {
                Swag.require(actual[op][byte] == expected[op][byte])
            }
        }
    }
}

/**
# SHA Rounds

The SHA extensions process SHA-1 and SHA-256 state in four-word vectors.
Call the operations only when 'Swag.hasCpuFeature(.Sha)' succeeds.
'Swag.vecSha1Rounds4' takes a constant phase number and executes four rounds.
The SHA-1 message word for the earliest round occupies the highest lane.
'Swag.vecSha256Rounds2' takes two packed state halves and a message vector.
Its two lowest lanes hold the message words with their round constants added.
*/
#test
{
    if not Swag.hasCpuFeature(.Sha)
    {
        return
    }

    let abcd  = cast(#simd [4] u32, [0x10325476, 0x98BADCFE, 0xEFCDAB89, 0x67452301])
    let first = cast(#simd [4] u32, [0, 0, 0, 0xC3D2E1F0])
    let sha1  = cast([4] u32, Swag.vecSha1Rounds4(abcd, first, 0))
    Swag.require(sha1[0] == 0xE7ED262C and sha1[1] == 0x1750F8E0)
    Swag.require(sha1[2] == 0x158D3162 and sha1[3] == 0xCDED3AFD)

    let cdgh   = cast(#simd [4] u32, [0x5BE0CD19, 0x1F83D9AB, 0xA54FF53A, 0x3C6EF372])
    let abef   = cast(#simd [4] u32, [0x9B05688C, 0x510E527F, 0xBB67AE85, 0x6A09E667])
    let rounds = cast(#simd [4] u32, [0x428A2F98, 0x71374491, 0, 0])
    let sha256 = cast([4] u32, Swag.vecSha256Rounds2(cdgh, abef, rounds))
    Swag.require(sha256[0] == 0x98C7E2A2 and sha256[1] == 0x9DF1B216)
    Swag.require(sha256[2] == 0xFC08884D and sha256[3] == 0x7AD96290)
}

/**
# Boundaries

A vector crosses module boundaries in the Swag calling convention only: a
'#[Swag.Foreign]' declaration with a C calling convention does not accept a
simd parameter or return type. Inside Swag code a vector behaves like any
value: struct fields, arrays of vectors, and compile-time execution all work.
*/
#test
{
    struct Pixels
    {
        row: #simd [16] u8
    }

    var p: Pixels
    p.row = Swag.vecSplat(7_u8)
    Swag.require(p.row[15] == 7)
}
