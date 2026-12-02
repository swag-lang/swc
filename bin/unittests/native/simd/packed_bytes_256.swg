#global private

alias RawBytes    = #simd [32] u8
alias SignedBytes = #simd [32] s8
alias Pairs       = #simd [16] s16
alias Sums        = #simd [4] u64
alias Dot         = #simd [8] s32

#[Swag.NoInline]
func accumulate(bytes: const [*] u8, coefficients: const [*] s8,
                sums: [*] u64, pairs: [*] s16, dot: [*] s32)
{
    const Ones = cast(Pairs, [1_s16, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
    let value    = cast(const [*] RawBytes, bytes)[0]
    let weights  = cast(const [*] SignedBytes, coefficients)[0]
    var zero: RawBytes
    let products = Swag.vecMulAddPairsSat(value, weights)
    cast([*] Sums, sums)[0]   = Swag.vecSumAbsDiff(value, zero)
    cast([*] Pairs, pairs)[0] = products
    cast([*] Dot, dot)[0]     = Swag.vecMulAddPairs(products, Ones)
}

#test
{
    var input:   [33] u8
    var weights: [33] s8
    for i in 32
    {
        input[i + 1]   = cast(u8, 255 - i * 2)
        weights[i + 1] = i < 16 ? 127 : -128
    }

    var sums:  [4] u64
    var pairs: [16] s16
    var dot:   [8] s32
    accumulate(input.buffer + 1, weights.buffer + 1, sums.buffer, pairs.buffer, dot.buffer)
    for group in 4
    {
        var scalar: u64
        for lane in 8
        {
            scalar += input[1 + group * 8 + lane]
        }
        Swag.require(sums[group] == scalar)
    }
    for lane in 16
    {
        let offset   = 1 + lane * 2
        let total    = cast(s32, input[offset]) * weights[offset] + cast(s32, input[offset + 1]) * weights[offset + 1]
        let expected = Swag.max(-32768, Swag.min(32767, total))
        Swag.require(pairs[lane] == expected)
    }
    for lane in 8
    {
        Swag.require(dot[lane] == cast(s32, pairs[lane * 2]) + pairs[lane * 2 + 1])
    }
}

#[Swag.NoInline]
func reduceUnsigned(source: const [*] u64)->u64
{
    return Swag.vecReduceAdd(cast(const [*] Sums, source)[0])
}

#[Swag.NoInline]
func reduceSigned(source: const [*] s32)->s32
{
    return Swag.vecReduceAdd(cast(const [*] Dot, source)[0])
}

#test
{
    var unsigned = [0_u64, 0xFFFF_FFFF_FFFF_FFFF, 7, 0, 3]
    var signed   = [0_s32, -1, -2, -3, -4, -5, -6, -7, -8]
    Swag.require(reduceUnsigned(unsigned.buffer + 1) == 9)
    Swag.require(reduceSigned(signed.buffer + 1) == -36)
}
