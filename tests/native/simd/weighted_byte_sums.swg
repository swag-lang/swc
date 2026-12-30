#global private
#global #[Swag.Safety(.Overflow, false)]

alias Sums       = [2, 16] u32
alias Weights    = [64] s8
alias LiveVector = #simd [4] u64

func scalarSums(input: [*] const u8, weights: *const Weights, groups: u64)->Sums
{
    var result: Sums
    for group in groups
    {
        for lane in 16_u32
        {
            result[1, lane] += 64 * result[0, lane]
            for slot in 4_u32
            {
                let index   = lane * 4 + slot
                let value   = cast(u32, input[group * 64 + index])
                let product = cast(s32, value) * cast(s32, (deref weights)[index])
                result[0, lane] += value
                result[1, lane] += cast #bit(u32, product)
            }
        }
    }

    return result
}

func requireSame(actual, expected: *const Sums)
{
    for row in 2
    {
        for lane in 16
        {
            Swag.require((deref actual)[row, lane] == (deref expected)[row, lane])
        }
    }
}

#[Swag.Inline]
func sumsWithLiveValues(result: *Sums, input: [*] const u8, weights: *const Weights, groups: u64,
                        source: *const LiveVector, saved: *[6] u64)
{
    let before = deref source
    let first  = (deref result)[0, 5]
    let second = (deref result)[1, 13]
    Swag.vecWeightedByteSums(result, input, weights, groups)
    let after = before ^ deref source
    (deref saved)[0] = after[0]
    (deref saved)[1] = after[1]
    (deref saved)[2] = after[2]
    (deref saved)[3] = after[3]
    (deref saved)[4] = first ^ (deref result)[0, 5]
    (deref saved)[5] = second ^ (deref result)[1, 13]
}

#[Swag.CallingConvention(.C), Swag.NoInline]
func sumsSysV(result: *Sums, input: [*] const u8, weights: *const Weights, groups: u64,
              source: *const LiveVector, saved: *[6] u64)
{
    sumsWithLiveValues(result, input, weights, groups, source, saved)
}

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func sumsWin64(result: *Sums, input: [*] const u8, weights: *const Weights, groups: u64,
               source: *const LiveVector, saved: *[6] u64)
{
    sumsWithLiveValues(result, input, weights, groups, source, saved)
}

#test
{
    #static if #hastag("WideByteDotRequired")
    {
        Swag.require(Swag.hasCpuFeature(.WideByteDot))
    }
    if not Swag.hasCpuFeature(.WideByteDot)
    {
        return
    }

    var weights: Weights
    for index in weights.count
    {
        weights[index] = cast(s8, cast(s32, (index * 109 + 7) & 255) - 128)
    }
    weights[1] = -128
    weights[2] = 127

    var input: [86 * 64 + 64] u8
    for index in input.count
    {
        input[index] = cast(u8, (index * 117 + (index >> 6) * 17 + 3) & 255)
    }

    for groups in [0_u64, 1, 2, 3, 7, 86]
    {
        for shift in [0_u64, 1, 31, 63]
        {
            let expected = scalarSums(input.buffer + shift, ref weights, groups)
            var actual: Sums
            actual[0, 0] = 0xA57B_FFF0
            actual[1, 0] = 0x28A3_118A
            Swag.vecWeightedByteSums(ref actual, input.buffer + shift, ref weights, groups)
            requireSame(ref actual, ref expected)
        }
    }

    var aliasWords: [32] u32
    let aliasRegion = cast([*] u8, aliasWords.buffer)
    for index in #sizeof(aliasWords)
    {
        aliasRegion[index] = cast(u8, 255 - index)
    }
    let aliasResult   = cast(*Sums, aliasRegion)
    let aliasWeights  = cast(*const Weights, aliasRegion + 16)
    let aliasExpected = scalarSums(aliasRegion + 31, aliasWeights, 1)
    Swag.vecWeightedByteSums(aliasResult, aliasRegion + 31, aliasWeights, 1)
    requireSame(aliasResult, ref aliasExpected)

    let source   = input.buffer + 31
    let expected = scalarSums(source, ref weights, 3)
    var initial: Sums
    for lane in 16
    {
        initial[0, lane] = cast(u32, lane * 3721 + 1121)
        initial[1, lane] = cast(u32, lane * 13163 + 7877)
    }
    let expectedFirst   = deref cast(*const LiveVector, ref initial[0, 0]) ^ deref cast(*const LiveVector, ref expected[0, 0])
    let expectedScalars = [cast(u64, initial[0, 5] ^ expected[0, 5]), cast(u64, initial[1, 13] ^ expected[1, 13])]

    var actualSysV  = initial
    var actualWin64 = initial
    var liveSysV, liveWin64: [6] u64
    sumsSysV(ref actualSysV, source, ref weights, 3, cast(*const LiveVector, ref actualSysV[0, 0]), ref liveSysV)
    sumsWin64(ref actualWin64, source, ref weights, 3, cast(*const LiveVector, ref actualWin64[0, 0]), ref liveWin64)
    requireSame(ref actualSysV, ref expected)
    requireSame(ref actualWin64, ref expected)
    for lane in 4
    {
        Swag.require(liveSysV[lane] == expectedFirst[lane])
        Swag.require(liveWin64[lane] == expectedFirst[lane])
    }
    for lane in 2
    {
        Swag.require(liveSysV[4 + lane] == expectedScalars[lane])
        Swag.require(liveWin64[4 + lane] == expectedScalars[lane])
    }
}
