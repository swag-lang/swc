private alias U64x2 = #simd [2] u64

#test
{
    if not Swag.hasCpuFeature(.MultiplyAdd52)
    {
        return

    }
    const Base = 1_u64 << 52
    let left        = cast(U64x2, [Base + 3, Swag.U64.Max])
    let right       = cast(U64x2, [2_u64, Base - 1])
    let accumulator = cast(U64x2, [Swag.U64.Max - 1, 4_u64])
    let low         = cast([2] u64, Swag.vecMultiplyAdd52Low(accumulator, left, right))
    let high        = cast([2] u64, Swag.vecMultiplyAdd52High(accumulator, left, right))
    Swag.require(low[0] == 4 and low[1] == 5)
    Swag.require(high[0] == Swag.U64.Max - 1 and high[1] == Base + 2)
}

private alias U64x4 = #simd [4] u64

#[Swag.NoInline]
private func multiplyAdd52Four(accumulator, left, right: U64x4, high: bool)->U64x4
{
    return high ? Swag.vecMultiplyAdd52High(accumulator, left, right) :
           Swag.vecMultiplyAdd52Low(accumulator, left, right)
}

#test
{
    if not Swag.hasCpuFeature(.MultiplyAdd52)
    {
        return
    }

    const Base = 1_u64 << 52
    var left:        [4] u64 = [Base + 3, Swag.U64.Max, Base >> 1, 17]
    var right:       [4] u64 = [2, Base - 1, 3, Base + 5]
    var accumulator: [4] u64 = [Swag.U64.Max - 1, 4, 9, Swag.U64.Max - 4]
    let a                    = deref cast(*const U64x4, ref accumulator)
    let b                    = deref cast(*const U64x4, ref left)
    let c                    = deref cast(*const U64x4, ref right)
    var low, high:   [4] u64
    deref cast(*U64x4, ref low)  = multiplyAdd52Four(a, b, c, false)
    deref cast(*U64x4, ref high) = multiplyAdd52Four(a, b, c, true)
    Swag.require(low[0] == 4 and low[1] == 5 and low[2] == (Base >> 1) + 9 and low[3] == 80)
    Swag.require(high[0] == Swag.U64.Max - 1 and
                 high[1] == Base + 2 and
                 high[2] == 10 and
                 high[3] == Swag.U64.Max - 4)
}
