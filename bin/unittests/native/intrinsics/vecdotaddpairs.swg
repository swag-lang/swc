#global private

alias S16x8  = #simd [8] s16
alias S16x16 = #simd [16] s16
alias S32x4  = #simd [4] s32
alias S32x8  = #simd [8] s32

#[Swag.NoInline]
func dotAdd(accumulator: S32x4, left, right: S16x8)->S32x4
{
    return Swag.vecDotAddPairs(accumulator, left, right)
}

#[Swag.NoInline]
func dotAdd(accumulator: S32x8, left, right: S16x16)->S32x8
{
    return Swag.vecDotAddPairs(accumulator, left, right)
}

#test
{
    #static if #hastag("PackedWordDotRequired")
    {
        Swag.require(Swag.hasCpuFeature(.PackedWordDot))
    }

    let left: [16] s16 = [-32768, -32768, 32767, 32767, -7, 11, 0, 9,
                          15, -9, 0, 0, 1000, -2000, -32768, 32767]
    let right: [16] s16 = [-32768, -32768, 32767, 32767, -13, -17, 7, -11,
                           -5, 4, 32767, -32768, -3000, 4000, 32767, -32768]
    let accumulator: [8] s32 = [0, Swag.S32.Max, -125, 42,
                                -17, Swag.S32.Min, 8080, Swag.S32.Min]
    var expected: [8] s32
    for lane in expected.count
    {
        let first = lane * 2
        let last  = first + 1
        let sum   = cast(s64, accumulator[lane]) +
                    cast(s64, left[first]) * right[first] +
                    cast(s64, left[last]) * right[last]
        expected[lane] = cast #bit(s32, cast(u32, cast #bit(u64, sum) & 0xFFFF_FFFF))
    }

    let wideAcc      = cast(S32x8, accumulator)
    let wideLeft     = cast(S16x16, left)
    let wideRight    = cast(S16x16, right)
    let acc          = Swag.vecHalfLo(wideAcc)
    let a            = Swag.vecHalfLo(wideLeft)
    let b            = Swag.vecHalfLo(wideRight)
    let expectedHalf = Swag.vecHalfLo(cast(S32x8, expected))

    // The fallback remains covered on hosts that can execute both versions.
    Swag.require(cast([8] s32, wideAcc + Swag.vecMulAddPairs(wideLeft, wideRight)) == expected)
    Swag.require(cast([4] s32, acc + Swag.vecMulAddPairs(a, b)) == cast([4] s32, expectedHalf))
    if Swag.hasCpuFeature(.PackedWordDot)
    {
        Swag.require(cast([8] s32, dotAdd(wideAcc, wideLeft, wideRight)) == expected)
        Swag.require(cast([4] s32, dotAdd(acc, a, b)) == cast([4] s32, expectedHalf))
    }
}
