#global private
#global #[Swag.Safety(.Overflow, false)]

alias Sums       = [2, 16] u32
alias Weights    = [64] s8
alias LiveVector = #simd [4] u64

func scalarSums(input: const [*] u8, weights: const *Weights, groups: u64)->Sums
{
    var result: Sums
    for group in groups
    {
        for lane in 16
        {
            result[1, lane] += 64 * result[0, lane]
            for slot in 4
            {
                let index   = lane * 4 + slot
                let value   = cast(u32, input[group * 64 + index])
                let product = cast(s32, value) * cast(s32, weights[][index])
                result[0, lane] += value
                result[1, lane] += cast #bit(u32, product)
            }
        }
    }

    return result
}

func requireSame(actual, expected: const *Sums)
{
    for row in 2
    {
        for lane in 16
        {
            Swag.require(actual[][row, lane] == expected[][row, lane])
        }
    }
}

#[Swag.Inline]
func sumsWithLiveValues(result: *Sums, input: const [*] u8, weights: const *Weights, groups: u64,
                        source: const *LiveVector, saved: *[6] u64)
{
    let before = source[]
    let first  = result[][0, 5]
    let second = result[][1, 13]
    Swag.vecWeightedByteSums(result, input, weights, groups)
    let after = before ^ source[]
    saved[][0] = after[0]
    saved[][1] = after[1]
    saved[][2] = after[2]
    saved[][3] = after[3]
    saved[][4] = first ^ result[][0, 5]
    saved[][5] = second ^ result[][1, 13]
}

#[Swag.CallingConvention(.C), Swag.NoInline]
func sumsSysV(result: *Sums, input: const [*] u8, weights: const *Weights, groups: u64,
              source: const *LiveVector, saved: *[6] u64)
{
    sumsWithLiveValues(result, input, weights, groups, source, saved)
}

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func sumsWin64(result: *Sums, input: const [*] u8, weights: const *Weights, groups: u64,
               source: const *LiveVector, saved: *[6] u64)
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
            let expected = scalarSums(input.buffer + shift, &weights, groups)
            var actual: Sums
            actual[0, 0] = 0xA57B_FFF0
            actual[1, 0] = 0x28A3_118A
            Swag.vecWeightedByteSums(&actual, input.buffer + shift, &weights, groups)
            requireSame(&actual, &expected)
        }
    }

    var aliasWords: [32] u32
    let aliasRegion = cast([*] u8, aliasWords.buffer)
    for index in #sizeof(aliasWords)
    {
        aliasRegion[index] = cast(u8, 255 - index)
    }
    let aliasResult   = cast(*Sums, aliasRegion)
    let aliasWeights  = cast(const *Weights, aliasRegion + 16)
    let aliasExpected = scalarSums(aliasRegion + 31, aliasWeights, 1)
    Swag.vecWeightedByteSums(aliasResult, aliasRegion + 31, aliasWeights, 1)
    requireSame(aliasResult, &aliasExpected)

    let source   = input.buffer + 31
    let expected = scalarSums(source, &weights, 3)
    var initial: Sums
    for lane in 16
    {
        initial[0, lane] = cast(u32, lane * 3721 + 1121)
        initial[1, lane] = cast(u32, lane * 13163 + 7877)
    }
    let expectedFirst   = cast(const *LiveVector, &initial[0, 0])[] ^ cast(const *LiveVector, &expected[0, 0])[]
    let expectedScalars = [cast(u64, initial[0, 5] ^ expected[0, 5]), cast(u64, initial[1, 13] ^ expected[1, 13])]

    var actualSysV  = initial
    var actualWin64 = initial
    var liveSysV, liveWin64: [6] u64
    sumsSysV(&actualSysV, source, &weights, 3, cast(const *LiveVector, &actualSysV[0, 0]), &liveSysV)
    sumsWin64(&actualWin64, source, &weights, 3, cast(const *LiveVector, &actualWin64[0, 0]), &liveWin64)
    requireSame(&actualSysV, &expected)
    requireSame(&actualWin64, &expected)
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
