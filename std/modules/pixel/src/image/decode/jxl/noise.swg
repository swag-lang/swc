//! Format: JPEG XL synthetic noise.
//! Role: Regenerates the photon noise described by a frame.

#global #[Swag.StrictSafety]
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

internal struct NoiseSettings
{
    levels: [8] f32
    ratios: [2] f32
    side:   u32     // Side of the seeded squares.
    visible, hidden: u32     // Frame counters that seed the generator.
}

// Uniform noise of the three planes. The rows of the planes alternate, so that a square of the picture is one tile.
struct RandomPlanes
{
    samples: Array!{f32}
    stride:  u32
}

func fillNoise(settings: *const NoiseSettings, square: Swag.Tile!{f32}, left, top: u32)
{
    var source: NoiseSource
    source.seed(settings.visible, settings.hidden, left, top)
    for c in 3
    {
        var row = cast(u64, c)
        while row < square.count()
        {
            let target = square[row]
            var batch: [16] f32
            var x:     u64
            while true
            {
                source.fill(ref batch)
                let count = Math.min(target.count - x, 16)
                Slice.copy(target[x until x + count], batch[until count])
                x += count
                if count < 16
                {
                    break
                }
            }

            row += 3
        }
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

struct NoiseWork
{
    #[Swag.View]
    settings: *const NoiseSettings

    #[Swag.View]
    random: *const RandomPlanes
    height: u32
}

impl NoiseWork
{
    internal mtd const runLane(colors: *const ColorRows)
    {
        const Shared = 0.9921875_f32
        const Own    = 0.0078125_f32
        let width    = colors.width
        let settings = .settings
        let stride   = .random.stride
        let samples  = .random.samples.toSlice()
        var rings    = [openRing(samples, 3 * stride, width, .height, colors.start, colors.end, 2),
                        openRing(samples[stride to], 3 * stride, width, .height, colors.start, colors.end, 2),
                        openRing(samples[2 * stride to], 3 * stride, width, .height, colors.start, colors.end, 2)]
        var lines: [3] Array!{f32}
        for ref line in lines
        {
            line.resizeUninitialized(width + 3)
        }

        for y in colors.start until colors.end
        {
            for c in 3_u32
            {
                // Subtract the local average, which leaves only high frequencies.
                rings[c].advance(samples[(cast(u64, colors.start) * 3 + c) * stride to], y)
                let rows = rings[c].window(y)
                let line = lines[c].toSlice()
                var x: u32
                while x < width
                {
                    var sum: F32x4
                    for i in 5
                    {
                        let near = rows[i][x + RingPadding - 2 until x + RingPadding + 6]
                        sum += Slice.loadAt!{F32x4}(near, 0) +
                               Slice.loadAt!{F32x4}(near, 1) +
                               Slice.loadAt!{F32x4}(near, 2) +
                               Slice.loadAt!{F32x4}(near, 3) +
                               Slice.loadAt!{F32x4}(near, 4)
                    }

                    let center = Slice.loadAt!{F32x4}(rows[2], x + RingPadding)
                    Slice.storeAt(line, x, (sum * Simd.splat(0.16_f32) - center * Simd.splat(4_f32)) * Simd.splat(0.22_f32))
                    x += 4
                }
            }

            let first  = colors.row(0, y)
            let second = colors.row(1, y)
            let third  = colors.row(2, y)
            for x in width
            {
                let shared = lines[2][x] * Shared
                let red    = noiseLevel(ref settings.levels, (second[x] + first[x]) * 0.5) * (lines[0][x] * Own + shared)
                let green  = noiseLevel(ref settings.levels, (second[x] - first[x]) * 0.5) * (lines[1][x] * Own + shared)
                let sum    = red + green
                first[x]  += red - green + settings.ratios[0] * sum
                second[x] += sum
                third[x]  += settings.ratios[1] * sum
            }
        }
    }
}

internal func addNoise(settings: *const NoiseSettings, colors: *ColorPlanes)
    where lends colors
{
    var visible = false
    for level in settings.levels
    {
        visible = visible or Math.abs(level) > 1e-3
    }

    if not visible
    {
        return
    }

    let width  = (deref colors)[0].width
    let height = (deref colors)[0].height
    let side   = settings.side
    var random = RandomPlanes{stride: width}
    random.samples.resizeUninitialized(cast(u64, width) * height * 3)
    let across  = divideUp(width, side)
    let squares = Swag.tilesOf(random.samples.toSlice(), width, side, side * 3)
    parallel for |const squares, settings, across, side| index in squares.count()
    {
        let square = cast(u32, index)
        fillNoise(settings, squares[index], square % across * side, square / across * side)
    }

    let work = NoiseWork{settings, ref random, height}
    runColorLanes!{NoiseWork}(ref work, colors, groupLanes(cast(u64, width) * height, Math.max(height / 16, 1)))
}
