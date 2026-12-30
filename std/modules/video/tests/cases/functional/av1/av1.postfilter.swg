#global private

using Core, Core.Math

// The expected sums come from the reference decoder of the format, run on the same draws.

func checkLoopFilter!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 4] u32 = [
        [0x384EF44B, 0xE902E31B, 0xF2ADEE3E, 0x5984196F],
        [0x2BC006D8, 0xC1901B9A, 0x289A7A6F, 0xBAB2F878],
        [0x14DB6439, 0xF9057D6C, 0x3D46D97F, 0xA75ED28D]]
    const Stride = 32_u32
    let maximum = (1_s32 << depth) - 1
    let shift   = depth - 8
    var samples: [Stride * 32] T
    for length in 4_u32
    {
        probe.begin("loop", depth, length, 400 + length)
        for index in 1200_u32
        {
            // Two flat sides with a little noise reach every path.
            let level      = cast(s32, probe.below(cast(u32, maximum + 1)))
            let step       = cast(s32, probe.below(24_u32 << shift)) - (12_s32 << shift)
            let noise      = cast(u32, probe.between(1, (index % 3 ? 5_s32 : 40_s32) << shift))
            let horizontal = (index & 1) != 0
            for row in 32_u32
            {
                for column in 32_u32
                {
                    let after = (horizontal ? row : column) >= 16
                    let value = level + (after ? step : 0) + cast(s32, probe.below(noise))
                    samples[row * Stride + column] = cast(T, clamp(value, 0, maximum))
                }
            }

            let strength   = cast(u32, probe.between(1, 63))
            let sharpness  = probe.below(8)
            let count      = 4 * cast(u32, probe.between(1, 4))
            let thresholds = Av1.loopThresholds(strength, sharpness)
            let origin     = samples.buffer + (horizontal ? 16 * Stride + 8 : 8 * Stride + 16)
            Av1.filterLoopEdge!{T}(origin, horizontal ? Stride : 1_u32, horizontal ? 1_u32 : Stride, count, av1Case!{Av1.LoopFilterLength}((length)), thresholds, depth)
            probe.addSamples!{T}(samples.buffer, Stride, Stride, 32)
        }

        probe.end(Expected[(depth - 8) / 2, length])
    }
}

func checkDirections!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 1] u32 = [
        [0xDB813207],
        [0xC2D7532A],
        [0x481EEED1]]
    let shift = depth - 8
    var samples: [64] T
    probe.begin("direction", depth, 0, 500)
    for index in 600_u32
    {
        probe.fill!{T}(samples.buffer, 64, depth)
        if index % 3
        {
            let acrossStep = probe.between(-3, 3)
            let downStep   = probe.between(-3, 3)
            let scale      = probe.between(1, 20)
            for at in 64_s32
            {
                let value = ((at & 7) * acrossStep + (at >> 3) * downStep) * scale + cast(s32, probe.next() & 3)
                samples[at] = cast(T, (value & 255) << cast(u8, shift))
            }
        }

        let found  = Av1.findDirection!{T}(samples.buffer, 8, depth)
        let result = [found.direction, found.variance]
        probe.add!{u32}(result.buffer, 2)
    }

    probe.end(Expected[(depth - 8) / 2, 0])
}

func checkDirectional!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 4] u32 = [
        [0x131DB509, 0x35992BB7, 0xB3768EED, 0xB5839854],
        [0x1C56E935, 0xB4442D7B, 0xF58521A9, 0x2FD6BBDA],
        [0xFE3DFD78, 0x32A8B147, 0xD5990036, 0xF5236808]]
    const Secondaries: [4] u32 = [0, 1, 2, 4]
    let shift = depth - 8
    var samples: [32 * 32] T
    var output:  [64] T
    for shape in 4_u32
    {
        probe.begin("cdef", depth, shape, 501 + shape)
        let width  = shape & 1 ? 4_u32 : 8_u32
        let height = shape & 2 ? 4_u32 : 8_u32
        for _ in 1500
        {
            probe.fill!{T}(samples.buffer, 32 * 32, depth)
            let sides     = av1Case!{Av1.BlockSides}((probe.below(3) ? 15_u32 : probe.below(16)))
            let primary   = probe.below(3) ? probe.below(16) << shift : 0_u32
            let secondary = Secondaries[probe.below(4)] << shift
            let damping   = cast(u32, probe.between(2, 6)) + shift
            let direction = primary ? probe.below(8) : 0_u32
            Av1.filterDirectional!{T}(output.buffer, 8, samples.buffer + 8 * 32 + 8, 32, width, height, primary, secondary, damping, direction, sides, depth)
            probe.addSamples!{T}(output.buffer, 8, width, height)
        }

        probe.end(Expected[(depth - 8) / 2, shape])
    }
}

func checkUpscale!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 1] u32 = [
        [0xB562D4A7],
        [0x2E4EC091],
        [0xC1DF27A7]]
    var source: [600 * 4] T
    var output: [512 * 4] T
    probe.begin("upscale", depth, 0, 600)
    for _ in 200
    {
        let width       = cast(u32, probe.between(16, 500))
        let denominator = cast(u32, probe.between(9, 16))
        let sourceWidth = (width * 8 + denominator / 2) / denominator
        let codedWidth  = sourceWidth + probe.below(8)
        probe.fill!{T}(source.buffer, 600 * 4, depth)
        Memory.clear(output.buffer, #sizeof(output))
        Av1.upscaleRows!{T}(Slice.asMutableBytes(output[until]), 512, Slice.asBytes(source[20 until]), 600, width, sourceWidth, codedWidth - 1, 3, depth)
        probe.addSamples!{T}(output.buffer, 512, 512, 3)
    }

    probe.end(Expected[(depth - 8) / 2, 0])
}

func checkRestoration!{T}(probe: *Av1Probe, depth: u32, guided: bool)
{
    const Expected: [3, 1] u32 = [
        [0x975E4B5B],
        [0xA3C839E4],
        [0x44DB1F92]]

    const Guided: [3] u32 = [0x73C5AB84, 0x52A3E381, 0x70B6E109]
    const Stride          = 420_u32
    const OutputStride    = 400_u32
    var samples: Array!{T}
    var output:  Array!{T}
    samples.resize(Stride * 80)
    output.resize(OutputStride * 72)
    let scratch = Memory.new!{Av1.RestorationScratch}()
    defer Memory.delete(scratch)
    probe.begin(guided ? "guided" : "wiener", depth, 0, guided ? 701_u32 : 700_u32)
    for index in guided ? 160_u32 : 120_u32
    {
        var stripe: Av1.RestorationStripe
        stripe.width  = cast(u32, probe.between(1, index % 8 ? 80 : 384))
        stripe.height = index % 8 ? 2 * cast(u32, probe.between(1, 32)) : 64_u32
        probe.fill!{T}(samples.storage(), Stride * 80, depth)
        stripe.columnsBefore = probe.below(5)
        stripe.columnsAfter  = probe.below(5)

        let origin = samples.storage() + 3 * Stride + 10
        let end    = origin + stripe.height * Stride
        stripe.samples  = cast([*] const u8, origin)
        stripe.stride   = Stride
        stripe.above[0] = cast([*] const u8, origin - Stride)
        stripe.above[1] = cast([*] const u8, origin - 2 * Stride)
        stripe.below[0] = cast([*] const u8, end)
        stripe.below[1] = cast([*] const u8, end + Stride)
        if guided
        {
            let set    = index & 15
            var first  = probe.between(-96, 31)
            var second = probe.between(-32, 95)
            if set >= 14
            {
                second = clamp(128 - first, -32, 95)
            }
            else if set >= 10
            {
                first = 0
            }

            Av1.restoreGuided!{T}(output.storage(), OutputStride, ref stripe, set, first, second, depth, scratch)
        }
        else
        {
            var filter: Av1.WienerFilter
            for way in 2
            {
                let half = way ? ref filter.horizontal : ref filter.vertical
                (deref half)[0] = probe.below(3) ? cast(s8, probe.between(-5, 10)) : 0
                (deref half)[1] = cast(s8, probe.between(-23, 8))
                (deref half)[2] = cast(s8, probe.between(-17, 46))
            }

            Av1.restoreWiener!{T}(output.storage(), OutputStride, ref stripe, filter, depth, scratch)
        }

        probe.addSamples!{T}(output.storage(), OutputStride, stripe.width, stripe.height)
    }

    probe.end(guided ? Guided[(depth - 8) / 2] : Expected[(depth - 8) / 2, 0])
}

func checkPostFilters!{T}(probe: *Av1Probe, depth: u32)
{
    checkLoopFilter!{T}(probe, depth)
    checkDirections!{T}(probe, depth)
    checkDirectional!{T}(probe, depth)
    checkUpscale!{T}(probe, depth)
    checkRestoration!{T}(probe, depth, false)
    checkRestoration!{T}(probe, depth, true)
}

#test
{
    var probe: Av1Probe
    checkPostFilters!{u8}(ref probe, 8)
    checkPostFilters!{u16}(ref probe, 10)
    checkPostFilters!{u16}(ref probe, 12)
    Swag.require(probe.failed == 0)
}
