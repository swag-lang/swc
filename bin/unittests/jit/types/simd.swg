#global private
using Swag

const JitS64Min = -9_223_372_036_854_775_807_s64 - 1

// Compile-time execution drives the same packed lowering as the native
// backend: the vector arithmetic below runs inside the compiler.

#[Swag.NoInline]
func horizontalSum(v: #simd [4] s32)->s32
{
    return Swag.vecReduceAdd(v)
}

#[Swag.NoInline]
func sumEight(a, b, c, d, e, f, g, h: #simd [4] s32)->s32
{
    return Swag.vecReduceAdd(a + b + c + d + e + f + g + h)
}

#[Swag.NoInline]
func wideMath()->s64
{
    let a = cast(#simd [2] s64, [JitS64Min, -9_000_000_000])
    let b = cast(#simd [2] s64, [-7, 10_000_000_000])
    return Swag.min(a, b)[0] + Swag.max(a, b)[1] + Swag.abs(a)[1] + (a >> 64)[1]
}

#[Swag.NoInline]
func byteShift()->u8
{
    let bytes = cast(#simd [16] u8, [0x81, 0x7F, 1, 0, 255, 128, 64, 3, 1, 2, 3, 4, 5, 6, 7, 8])
    return (bytes << 1)[0] + (bytes >> 1)[1]
}

#[Swag.NoInline]
func wideMultiply()->u64
{
    let a = cast(#simd [2] u64, [0xFFFF_FFFF_FFFF_FFFF, 0x1_0000_0001])
    let b = cast(#simd [2] u64, [2, 0x1_0000_0001])
    return (a * b)[1]
}

#[Swag.NoInline]
func compute()->s32
{
    let a = cast(#simd [4] s32, [1, 2, 3, 4])
    let b = +a * a + a - 1
    return horizontalSum(b << 1)
}

const Computed = #run compute()
#assert(Computed == (1 + 5 + 11 + 19) * 2)

const FoldedStackArgs = #run sumEight(Swag.vecSplat(1_s32), Swag.vecSplat(2_s32), Swag.vecSplat(3_s32), Swag.vecSplat(4_s32), Swag.vecSplat(5_s32), Swag.vecSplat(6_s32), Swag.vecSplat(7_s32), Swag.vecSplat(8_s32))
#assert(FoldedStackArgs == 144)

const FoldedWideMath = #run wideMath()
#assert(FoldedWideMath == JitS64Min + 18_999_999_999)

const FoldedByteShift = #run byteShift()
#assert(FoldedByteShift == 65)

const FoldedWideMultiply = #run wideMultiply()
#assert(FoldedWideMultiply == 0x2_0000_0001)

#test
{
    let a = cast(#simd [8] s16, [1, 2, 3, 4, 5, 6, 7, 8])
    let m = cast([8] u16, (a > Swag.vecSplat(4_s16)))
    Swag.require(m[0] == 0 and m[3] == 0 and m[4] == 0xFFFF and m[7] == 0xFFFF)

    let f = cast(#simd [4] f32, [2.0, 4.0, 8.0, 16.0])
    let h = cast([4] f32, (f / Swag.vecSplat(2.0_f32)))
    Swag.require(h[0] == 1.0 and h[3] == 8.0)
}

#[Swag.NoInline]
func bitVocabulary()->u64
{
    let bytes = cast(#simd [16] u8, [0, 1, 2, 3, 0x0F, 0x10, 0x55, 0x7F, 0x80, 0xAA, 0xC3, 0xE0, 0xF0, 0xFE, 0xFF, 0x18])
    let quads = cast(#simd [4] u32, [0, 1, 0x1234_5678, 0xFFFF_FFFF])
    let pairs = cast(#simd [2] u64, [0, 0x0102_0304_0506_0708])

    var total = cast(u64, Swag.rol(bytes, 3)[8])
    total += cast(u64, Swag.ror(bytes, 3)[1])
    total += cast(u64, Swag.countOnes(quads)[3])
    total += cast(u64, Swag.trailingZeros(quads)[0])
    total += cast(u64, Swag.leadingZeros(quads)[1])
    total += Swag.byteSwap(pairs)[1] >> 56
    return total
}

// The packed bit vocabulary answers the same at compile time as it does at run
// time, because compile-time execution runs the very same lowering.
const FoldedBitVocabulary = #run bitVocabulary()
#assert(FoldedBitVocabulary == 4 + 0x20 + 32 + 32 + 31 + 8)

// Auto-vectorized rotations also have to load their byte-control mask in JIT code.
#[Swag.NoInline, Swag.Optimize(true)]
func rotateFourWords(values: *[12] u32)
{
    (deref values)[4]  = Swag.rol((deref values)[0], 8)
    (deref values)[5]  = Swag.rol((deref values)[1], 8)
    (deref values)[6]  = Swag.rol((deref values)[2], 8)
    (deref values)[7]  = Swag.rol((deref values)[3], 8)
    (deref values)[8]  = Swag.rol((deref values)[0], 16)
    (deref values)[9]  = Swag.rol((deref values)[1], 16)
    (deref values)[10] = Swag.rol((deref values)[2], 16)
    (deref values)[11] = Swag.rol((deref values)[3], 16)
}

func jitRotateFourWords()->bool
{
    var values: [12] u32 = [0x01234567, 0x89ABCDEF, 0x10203040, 0xFFEEDDCC, 0, 0, 0, 0, 0, 0, 0, 0]
    rotateFourWords(ref values)
    return values[4] == 0x23456701 and values[5] == 0xABCDEF89 and
           values[6] == 0x20304010 and values[7] == 0xEEDDCCFF and
           values[8] == 0x45670123 and values[9] == 0xCDEF89AB and
           values[10] == 0x30401020 and values[11] == 0xDDCCFFEE
}

#assert(#run jitRotateFourWords())

func jitRotateByteLanes()->bool
{
    let words        = cast(#simd [8] u16, [0x1234, 0xABCD, 0x0102, 0xFEED, 0x8001, 0x00FF, 0x5500, 0x7F80])
    let quads        = cast(#simd [4] u32, [0x01234567, 0x89ABCDEF, 0x10203040, 0xFFEEDDCC])
    let pairs        = cast(#simd [2] u64, [0x0123456789ABCDEF, 0xFFEEDDCCBBAA9988])
    let rotatedWords = cast([8] u16, Swag.rol(words, 8))
    let rotatedQuads = cast([4] u32, Swag.rol(quads, 16))
    let rotatedPairs = cast([2] u64, Swag.ror(pairs, 16))
    let halfPairs    = cast([2] u64, Swag.rol(pairs, 32))
    return rotatedWords[0] == 0x3412 and rotatedWords[1] == 0xCDAB and
           rotatedQuads[0] == 0x45670123 and rotatedQuads[1] == 0xCDEF89AB and
           rotatedPairs[0] == 0xCDEF0123456789AB and rotatedPairs[1] == 0x9988FFEEDDCCBBAA and
           halfPairs[0] == 0x89ABCDEF01234567 and halfPairs[1] == 0xBBAA9988FFEEDDCC
}

#assert(#run jitRotateByteLanes())

#[Swag.NoInline, Swag.Optimize(true)]
func xorFourFromFrame(output: *[4] u32, seed: u32)
{
    var input: [4] u32
    if seed != 0
    {
        input = [seed + 1, seed + 10, seed + 20, seed + 30]
    }
    else
    {
        input = [1, 10, 20, 30]
    }
    (deref output)[0] ^= input[0] + 7
    (deref output)[1] ^= input[1] + 7
    (deref output)[2] ^= input[2] + 7
    (deref output)[3] ^= input[3] + 7
}

func jitGroupedXor()->bool
{
    var output: [4] u32 = [100, 200, 300, 400]
    xorFourFromFrame(ref output, 10)
    return output == [100 ^ 18, 200 ^ 27, 300 ^ 37, 400 ^ 47]
}

#assert(#run jitGroupedXor())

#[Swag.NoInline]
func floatMagnitude()->f32
{
    let values = cast(#simd [4] f32, [-1.5, 2.5, -0.0, -8.25])
    let result = Swag.abs(values)
    return result[0] + result[1] + result[2] + result[3]
}

const FoldedFloatMagnitude = #run floatMagnitude()
#assert(FoldedFloatMagnitude == 12.25)
