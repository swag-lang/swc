//! Format: H.264 blocks with eight luma samples per row.
//! Role: Packs pairs of rows into vectors and compares blocks below a distance bound.
//
#global #[Swag.StrictSafety]
#global namespace H264
#global internal

using Core, Core.Math

// Two eight-sample rows in one vector.
#[Swag.Inline]
func loadLossyPair(samples: [..] const u8, first, second: u64)->Simd.U8x16
{
    let low  = Simd.splat(Core.Slice.loadAt!{u64}(samples, first))
    let high = Simd.splat(Core.Slice.loadAt!{u64}(samples, second))
    return cast #bit(Simd.U8x16, Simd.interleaveLow(low, high))
}

// Exact SAD of an 8-wide block of a multiple of four rows below `bound`, or at least the bound.
func lossySad8Below(a: [..] const u8, aStride: u64, b: [..] const u8, bStride: u64, rows: u64, bound: u32)->u32
{
    var sum = 0_u32
    for band in rows / 4
    {
        let lineA = band * 4 * aStride
        let lineB = band * 4 * bStride
        let upper = Swag.vecSumAbsDiff(loadLossyPair(a, lineA, lineA + aStride), loadLossyPair(b, lineB, lineB + bStride))
        let lower = Swag.vecSumAbsDiff(loadLossyPair(a, lineA + 2 * aStride, lineA + 3 * aStride), loadLossyPair(b, lineB + 2 * bStride, lineB + 3 * bStride))
        sum += cast(u32, Swag.vecReduceAdd(upper + lower))
        if sum >= bound
        {
            return bound
        }
    }

    return sum
}
