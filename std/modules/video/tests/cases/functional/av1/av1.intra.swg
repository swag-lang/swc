#global #[Swag.StrictSafety]

#global private

using Core, Core.Math

// The expected sums come from the reference decoder of the format, run on the same draws.

func checkIntra!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 19] u32 = [
        [0xF56C6860, 0xD115F4D8, 0x29E79C09, 0x3EF0B59A, 0x8A1C8C0E, 0x6CF1283F, 0x717D9D83, 0xA9246AF3,
         0xA69EACF6, 0xE09CE37A, 0xCA055ADD, 0x73AD5CFA, 0x4153570C, 0x66CC0FD5, 0x7E36AF8B, 0x0B7705BF,
         0x3AA4B8D9, 0x1A1CB8C8, 0x35672040],
        [0x3384E4EE, 0x26A78D85, 0x0E91A8EE, 0xCD7E990B, 0x9C23D90B, 0x717061DC, 0xD2A21075, 0xF9CF3E23,
         0x1062AB4A, 0xFD5CEB28, 0xA029BA8A, 0x1F0C210E, 0xE73C7385, 0xED8565DA, 0x5B1D7612, 0xED7E7890,
         0x6F8A6861, 0x5681BBFA, 0x98633661],
        [0xE88335BC, 0x782BB425, 0xE763851F, 0xFB40FC68, 0xE18529B7, 0xF1B199DC, 0x0AAE8E35, 0x169FDFF8,
         0xC67F074B, 0x90516B1B, 0x4177A04F, 0x3ED37DE1, 0xC064F8A8, 0xAF9175F4, 0x349568D0, 0x913AC8A5,
         0x44DE5500, 0xF2D65693, 0xA477A9D2]]
    const Stride = 200_u32
    var samples: Array!{T}
    var scratch: Av1.IntraScratch
    samples.resize(Stride * Stride)
    let picture = samples.toSlice()
    for size in 19_u32
    {
        probe.begin("intra", depth, size, 200 + size)
        let widthLog2  = cast(u32, Av1.TransformWidthLog2[size])
        let heightLog2 = cast(u32, Av1.TransformHeightLog2[size])
        for mode in 18_u32
        {
            // The last five are the recursive ones.
            if mode >= 13 and max(widthLog2, heightLog2) == 6
            {
                continue
            }

            let directional = mode >= 1 and mode <= 8
            for _ in directional ? 24_u32 : 6_u32
            {
                probe.fill!{T}(picture.buffer, Stride * Stride, depth)
                var block: Av1.IntraBlock
                block.widthLog2       = widthLog2
                block.heightLog2      = heightLog2
                block.bitDepth        = depth
                block.recursive       = mode >= 13
                block.recursiveMode   = mode >= 13 ? cast(u8, mode - 13) : 0
                block.mode            = mode >= 13 ? .Dc : av1Case!{Av1.IntraMode}((mode))
                block.column          = cast(u32, probe.between(1, 4)) * 4
                block.row             = cast(u32, probe.between(1, 4)) * 4
                block.haveAbove       = probe.below(4) != 0
                block.haveLeft        = probe.below(4) != 0
                block.haveAboveRight  = block.haveAbove and probe.flag()
                block.haveBelowLeft   = block.haveLeft and probe.flag()
                block.lastColumn      = block.column - 1 + 4 * cast(u32, probe.between(1, 1_s32 << (widthLog2 - 1)))
                block.lastRow         = block.row - 1 + 4 * cast(u32, probe.between(1, 1_s32 << (heightLog2 - 1)))
                block.filterEdges     = probe.below(4) != 0
                block.smoothNeighbour = probe.flag()
                block.angleDelta      = cast(s8, probe.between(-3, 3))
                Av1.predictIntra!{T}(picture.buffer, Stride, ref block, ref scratch)
                let width  = 1_u32 << widthLog2
                let height = 1_u32 << heightLog2
                let start  = block.row * Stride + block.column
                let region = picture[start until start + (height - 1) * Stride + width]
                probe.addSamples!{T}(region.buffer, Stride, width, height)
            }
        }

        probe.end(Expected[(depth - 8) / 2, size])
    }
}

#test
{
    var probe: Av1Probe
    checkIntra!{u8}(ref probe, 8)
    checkIntra!{u16}(ref probe, 10)
    checkIntra!{u16}(ref probe, 12)
    Swag.require(probe.failed == 0)
}

func checkChromaFromLuma!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 3] u32 = [
        [0xA5581B9F, 0xBA35095C, 0xC6A81953],
        [0xB5D90F98, 0x11608B72, 0x2147112B],
        [0xD81E4023, 0x1CA7E6E4, 0xAB4331D7]]
    var luma:   [64 * 64] T
    var chroma: [32 * 32] T
    var detail: Av1.LumaDetail
    for layout in 3_u32
    {
        probe.begin("cfl", depth, layout, 300 + layout)
        let subsamplingX = layout > 0 ? 1_u32 : 0_u32
        let subsamplingY = layout > 1 ? 1_u32 : 0_u32
        for size in 19_u32
        {
            let width  = 1_u32 << Av1.TransformWidthLog2[size]
            let height = 1_u32 << Av1.TransformHeightLog2[size]
            if max(width, height) > 32
            {
                continue
            }

            for _ in 8
            {
                probe.fill!{T}(luma.buffer, 64 * 64, depth)
                probe.fill!{T}(chroma.buffer, 1, depth)
                Av1.fillSamples!{T}(chroma[until 32 * height], chroma[0])
                let lumaWidth   = width << subsamplingX
                let lumaHeight  = height << subsamplingY
                let knownWidth  = min(8 * cast(u32, probe.between(1, max(cast(s32, lumaWidth / 8), 1))), lumaWidth)
                let knownHeight = min(8 * cast(u32, probe.between(1, max(cast(s32, lumaHeight / 8), 1))), lumaHeight)
                let alpha       = probe.between(-16, 16)
                Av1.gatherLumaDetail!{T}(ref detail, luma.buffer, 64, knownWidth, knownHeight, width, height, subsamplingX, subsamplingY)
                Av1.addChromaFromLuma!{T}(chroma.buffer, 32, ref detail, width, height, alpha, depth)
                probe.addSamples!{T}(chroma.buffer, 32, 32, height)
            }
        }

        probe.end(Expected[(depth - 8) / 2, layout])
    }
}

#test
{
    var probe: Av1Probe
    checkChromaFromLuma!{u8}(ref probe, 8)
    checkChromaFromLuma!{u16}(ref probe, 10)
    checkChromaFromLuma!{u16}(ref probe, 12)
    Swag.require(probe.failed == 0)
}
