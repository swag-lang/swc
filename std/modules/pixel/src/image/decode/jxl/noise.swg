//! Format: JPEG XL synthetic noise.
//! Role: Regenerates the photon noise described by a frame.

#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd, Core.Math
using Swag, Core

struct NoiseSource
{
    first, second: [8] u64
}

func scramble(value: u64)->u64
{
    var mixed = (value ^ (value >> 30)) * #wrap 0xBF58476D1CE4E5B9_u64
    mixed = (mixed ^ (mixed >> 27)) * #wrap 0x94D049BB133111EB_u64
    return mixed ^ (mixed >> 31)
}

impl NoiseSource
{
    mtd seed(visible, hidden, x, y: u32)
    {
        const Step = 0x9E3779B97F4A7C15_u64
        .first[0]  = scramble(((cast(u64, visible) << 32) + hidden) + #wrap Step)
        .second[0] = scramble(((cast(u64, x) << 32) + y) + #wrap Step)
        for i in 1 until 8
        {
            .first[i]  = scramble(.first[i - 1])
            .second[i] = scramble(.second[i - 1])
        }
    }

    // Produces sixteen values between one and two.
    mtd fill(output: *[16] f32)
    {
        for i in 8
        {
            var a    = .first[i]
            let b    = .second[i]
            let bits = a + #wrap b
            .first[i]                 = b
            a                         ^= a << 23
            .second[i]                = a ^ b ^ (a >> 18) ^ (b >> 5)
            (deref output)[2 * i]     = cast #bit(f32, (cast(u32, bits & 0xFFFF_FFFF) >> 9) | 0x3F80_0000)
            (deref output)[2 * i + 1] = cast #bit(f32, (cast(u32, bits >> 32) >> 9) | 0x3F80_0000)
        }
    }
}

internal struct NoiseWork
{
    colors: *ColorPlanes
    random: ColorPlanes
    levels: [8] f32
    ratios: [2] f32
    side:   u32     // Side of the seeded squares.
    visible, hidden: u32     // Frame counters that seed the generator.
}

func fillNoise(work: *NoiseWork, lane, lanes: u32) fail
{
    let width  = work.random[0].width
    let height = work.random[0].height
    let side   = work.side
    let rows   = divideUp(height, side)
    let count  = rows * divideUp(width, side)
    var index  = lane
    while index < count
    {
        let left   = index / rows * side
        let top    = index % rows * side
        let right  = Math.min(left + side, width)
        let bottom = Math.min(top + side, height)
        var source: NoiseSource
        source.seed(work.visible, work.hidden, left, top)
        for ref plane in work.random
        {
            for y in top until bottom
            {
                let target = plane.row(y)
                var batch: [16] f32
                var x      = left
                while true
                {
                    source.fill(ref batch)
                    let count = Math.min(right - x, 16)
                    Memory.copy(target + x, batch.buffer, cast(u64, count) * #sizeof(f32))
                    x += count
                    if count < 16
                    {
                        break
                    }
                }
            }
        }

        index += lanes
    }
}

func noiseLevel(levels: *const ([8] f32), intensity: f32)->f32
{
    let scaled = Math.max(intensity * 6, 0_f32)
    let index  = Math.min(cast(u32, Math.min(scaled, 6_f32)), 5_u32)
    let share  = Math.min(scaled - cast(f32, index), 1_f32)
    let low    = (deref levels)[index]
    return Math.clamp(low + ((deref levels)[index + 1] - low) * share, 0_f32, 1_f32)
}

func applyNoise(work: *NoiseWork, lane, lanes: u32) fail
{
    const Shared = 0.9921875_f32
    const Own    = 0.0078125_f32
    let width  = (deref work.colors)[0].width
    let height = cast(u64, (deref work.colors)[0].height)
    let start  = cast(u32, height * lane / lanes)
    let end    = cast(u32, height * (lane + 1) / lanes)
    var rings: [3] RowRing
    var lines: [3] Array!{f32}
    for c in 3
    {
        rings[c].open(ref work.random[c], start, end, 2)
        lines[c].reserve(width + 3)
    }

    for y in start until end
    {
        for c in 3
        {
            // Subtract the local average, which leaves only high frequencies.
            rings[c].advance(ref work.random[c], y)
            let line = lines[c].storage()
            var x: u32
            while x < width
            {
                var sum: F32x4
                for dy in -2_s32 to 2
                {
                    let row = rings[c].at(cast(s32, y), dy) + x
                    sum += Simd.load(row - 2) + Simd.load(row - 1) + Simd.load(row) + Simd.load(row + 1) + Simd.load(row + 2)
                }

                let center = Simd.load(rings[c].at(cast(s32, y), 0) + x)
                Simd.store(line + x, (sum * Simd.splat(0.16_f32) - center * Simd.splat(4_f32)) * Simd.splat(0.22_f32))
                x += 4
            }
        }

        let first  = (deref work.colors)[0].row(y)
        let second = (deref work.colors)[1].row(y)
        let third  = (deref work.colors)[2].row(y)
        for x in width
        {
            let shared = lines[2].storage()[x] * Shared
            let red    = noiseLevel(ref work.levels, (second[x] + first[x]) * 0.5) * (lines[0].storage()[x] * Own + shared)
            let green  = noiseLevel(ref work.levels, (second[x] - first[x]) * 0.5) * (lines[1].storage()[x] * Own + shared)
            let sum    = red + green
            first[x]  += red - green + work.ratios[0] * sum
            second[x] += sum
            third[x]  += work.ratios[1] * sum
        }
    }
}

internal func addNoise(work: *NoiseWork) fail
{
    var visible = false
    for level in work.levels
    {
        visible = visible or Math.abs(level) > 1e-3
    }

    if not visible
    {
        return
    }

    let width  = (deref work.colors)[0].width
    let height = (deref work.colors)[0].height
    let lanes  = groupLanes(cast(u64, width) * height, Math.max(height / 16, 1))
    for ref plane in work.random
    {
        deref plane = makePlane(width, height)
    }

    try runLanes(work, lanes, ref fillNoise)
    try runLanes(work, lanes, ref applyNoise)
}
