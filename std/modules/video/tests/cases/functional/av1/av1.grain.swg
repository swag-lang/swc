#global private

using Core, Core.Math

// The expected sums come from the reference decoder of the format, run on the same draws.

const PictureStride = 160_u32
const PictureRows   = 120_u32

func drawPoints(probe: *Av1Probe, points: [*] Av1.GrainPoint, count: u32)
{
    var value = probe.below(16)
    for index in count
    {
        points[index].value   = cast(u8, value)
        points[index].scaling = cast(u8, probe.next() & 255)
        value = min(value + cast(u32, probe.between(1, 17)), 255)
    }
}

func checkGrain!{T}(probe: *Av1Probe, depth: u32)
{
    const Expected: [3, 4] u32 = [
        [0x0287FFA4, 0xF8318E67, 0xD3AC700D, 0xA69C76F4],
        [0x467E6EF8, 0xD3C05F2F, 0xC0F85179, 0x27CA95E9],
        [0x4DE8302A, 0x1D83A09C, 0x2ADE6DA7, 0xD382603A]]
    var planes:  [3] Array!{T}
    var scratch: Av1.GrainScratch
    for ref plane in planes
    {
        plane.resize(PictureStride * PictureRows)
    }

    // 4:4:4, 4:2:0, 4:2:2 then monochrome.
    for layout in 4_u32
    {
        probe.begin("grain", depth, layout, 800 + layout)
        let monochrome = layout == 3
        for _ in 40
        {
            var picture: Av1.GrainPicture
            var grain:   Av1.FilmGrain
            picture.width        = 2 * cast(u32, probe.between(8, 75))
            picture.height       = 2 * cast(u32, probe.between(8, 55))
            picture.subsamplingX = layout == 1 or layout == 2 ? 1 : 0
            picture.subsamplingY = layout == 1 ? 1 : 0
            picture.bitDepth     = depth
            for plane in 3
            {
                probe.fill!{T}(planes[plane].storage(), PictureStride * PictureRows, depth)
                picture.strides[plane] = PictureStride
                if not plane or not monochrome
                {
                    picture.planes[plane] = cast([*] u8, planes[plane].storage())
                }
            }

            grain.seed = cast(u16, probe.next() & 0xFFFF)
            grain.chromaFromLuma = not monochrome and probe.below(4) == 0
            for plane in 3_u32
            {
                var count = probe.below(4) ? cast(u32, probe.between(1, plane ? 10 : 14)) : 0_u32
                if plane and (grain.chromaFromLuma or monochrome or layout == 1 and grain.lumaPointCount == 0)
                {
                    count = 0
                }

                if layout == 1 and plane == 2
                {
                    // Both chroma planes have points or none has.
                    count = grain.chroma[0].pointCount ? max(count, 1_u32) : 0_u32
                }

                if plane
                {
                    grain.chroma[plane - 1].pointCount = count
                    drawPoints(probe, grain.chroma[plane - 1].points.buffer, count)
                }
                else
                {
                    grain.lumaPointCount = count
                    drawPoints(probe, grain.lumaPoints.buffer, count)
                }
            }

            grain.scalingShift = cast(u32, probe.between(8, 11))
            grain.lag = probe.below(4)
            let coefficients = 2 * grain.lag * (grain.lag + 1)
            for index in coefficients
            {
                grain.lumaCoefficients[index] = cast(s8, probe.between(-40, 40))
            }

            for plane in 2
            {
                for index in coefficients + 1
                {
                    grain.chroma[plane].coefficients[index] = cast(s8, probe.between(-40, 40))
                }
            }

            grain.coefficientShift = cast(u32, probe.between(6, 9))
            grain.grainShift       = probe.below(4)
            for plane in 2
            {
                grain.chroma[plane].multiplier     = cast(s32, probe.next() & 255) - 128
                grain.chroma[plane].lumaMultiplier = cast(s32, probe.next() & 255) - 128
                grain.chroma[plane].offset         = cast(s32, probe.next() & 511) - 256
            }

            grain.overlap         = probe.below(3) != 0
            grain.restrictedRange = probe.flag()
            grain.identityMatrix  = layout == 0 and probe.below(3) == 0
            Av1.applyFilmGrain!{T}(ref picture, ref grain, ref scratch)
            for plane in monochrome ? 1_u32 : 3_u32
            {
                let width  = plane ? picture.width >> picture.subsamplingX : picture.width
                let height = plane ? picture.height >> picture.subsamplingY : picture.height
                probe.addSamples!{T}(planes[plane].storage(), PictureStride, width, height)
            }
        }

        probe.end(Expected[(depth - 8) / 2, layout])
    }
}

#test
{
    var probe: Av1Probe
    checkGrain!{u8}(ref probe, 8)
    checkGrain!{u16}(ref probe, 10)
    checkGrain!{u16}(ref probe, 12)
    Swag.require(probe.failed == 0)
}
