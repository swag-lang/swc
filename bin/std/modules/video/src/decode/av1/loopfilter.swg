//! Format: AV1 loop filter.
//! Role: Smooths the samples on both sides of a transform edge.
//
#global namespace Av1
#global internal

using Core, Core.Math

// How many samples a filter reads on both sides of an edge together.
enum LoopFilterLength: u8
{
    Taps4      // Sides of 4 samples.
    Taps6      // Chroma, sides of 8 samples or more.
    Taps8      // Luma, sides of 8 samples.
    Taps14     // Luma, sides of 16 samples or more.
}

// What an edge filter level allows, in samples of eight bits.
struct LoopThresholds
{
    inside: u8     // Between neighbours on one side.
    edge:   u8     // Across the edge.
    high:   u8     // Above it, only the nearest samples change.
}

func loopThresholds(level, sharpness: u32)->LoopThresholds
{
    let reduced = level >> (sharpness > 4 ? 2_u8 : (sharpness > 0 ? 1_u8 : 0_u8))
    let inside  = max(1_u32, sharpness ? min(reduced, 9 - sharpness) : reduced)
    return {inside: cast(u8, inside), edge: cast(u8, 2 * (level + 2) + inside), high: cast(u8, level >> 4)}
}

// Filters `count` lines across an edge, a multiple of 4.
//
// `samples` addresses the first sample after the edge. `across` leads away from the edge to the next
// sample of a line and `along` to the next line: 1 and the stride for a vertical edge, the stride and
// 1 for a horizontal one.
func filterLoopEdge!{T}(samples: [*] T, across, along: u32, count: u32, length: LoopFilterLength, thresholds: LoopThresholds, bitDepth: u32)
{
    const Reaches: [4] s32 = [2, 3, 4, 7]
    let unit    = 1_s32 << (bitDepth - 8)
    let inside  = thresholds.inside * unit
    let edge    = thresholds.edge * unit
    let high    = thresholds.high * unit
    let reach   = Reaches[cast(u32, length)]
    let half    = 128 * unit
    let highest = half - 1
    var at: [14] s32
    for line in count
    {
        let origin = samples + cast(u64, line) * along

        // The edge lies between the entries 6 and 7.
        #[Swag.Inline]
        func distance(at: *const ([14] s32), first, second: u32)->s32 => abs((deref at)[first] - (deref at)[second])

        for index in -reach until reach
        {
            at[index + 7] = (origin + cast(s64, index) * across)[0]
        }

        var rough = max(distance(ref at, 5, 6), distance(ref at, 7, 8))
        let sharp = rough > high
        var flat  = rough
        if reach >= 3
        {
            rough = max(rough, max(distance(ref at, 4, 5), distance(ref at, 8, 9)))
            flat  = max(flat, max(distance(ref at, 4, 6), distance(ref at, 7, 9)))
        }

        if reach >= 4
        {
            rough = max(rough, max(distance(ref at, 3, 4), distance(ref at, 9, 10)))
            flat  = max(flat, max(distance(ref at, 3, 6), distance(ref at, 7, 10)))
        }

        if rough > inside or distance(ref at, 6, 7) * 2 + distance(ref at, 5, 8) / 2 > edge
        {
            continue
        }

        if reach == 2 or flat > unit
        {
            let p1     = at[5] - half
            let p0     = at[6] - half
            let q0     = at[7] - half
            let q1     = at[8] - half
            let base   = clamp((sharp ? clamp(p1 - q1, -half, highest) : 0_s32) + 3 * (q0 - p0), -half, highest)
            let first  = min(base + 4, highest) >> 3
            let second = min(base + 3, highest) >> 3
            origin[0] = cast(T, clamp(q0 - first, -half, highest) + half)
            (origin - across)[0] = cast(T, clamp(p0 + second, -half, highest) + half)
            if not sharp
            {
                let outer = (first + 1) >> 1
                origin[across] = cast(T, clamp(q1 - outer, -half, highest) + half)
                (origin - 2 * across)[0] = cast(T, clamp(p1 + outer, -half, highest) + half)
            }

            continue
        }

        // Samples outside of the filter repeat its outermost ones.
        var taps  = reach == 3 ? 2_s32 : 3_s32
        var twice = reach == 3 ? 1_s32 : 0_s32
        var shift = 3_u8
        if reach == 7
        {
            var wide = 0_s32
            for index in 3_u32
            {
                wide = max(wide, max(distance(ref at, index, 6), distance(ref at, 7, 13 - index)))
            }

            if wide <= unit
            {
                taps  = 6
                twice = 1
                shift = 4
            }
        }

        for index in -taps until taps
        {
            var sum = 1_s32 << (shift - 1)
            for tap in -taps until taps + 1
            {
                sum += at[clamp(index + tap, -taps - 1, taps) + 7] * (abs(tap) <= twice ? 2 : 1)
            }

            (origin + cast(s64, index) * across)[0] = cast(T, sum >> shift)
        }
    }
}
