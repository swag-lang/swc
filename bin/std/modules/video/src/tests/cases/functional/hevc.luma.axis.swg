#global if #command == Swag.CompilerCommand.Test
#global private

using Core

#test
{
    const Taps: [3, 8] s32 = [[-1, 4, -10, 58, 17, -5, 1, 0], [-1, 4, -11, 40, 40, -11, 4, -1], [0, 1, -5, 17, 58, -10, 4, -1]]
    const Side   = 32_s32
    const Height = 9_s32
    const Marker = 510_u16

    var sps: Hevc.Sps
    sps.width        = Side
    sps.height       = Side
    sps.bitDepthLuma = 8
    sps.subWidthC = 1
    sps.subHeightC = 1
    var pps: Hevc.Pps
    pps.weightedBipred = true
    var reference, current: Hevc.Frame
    reference.prepare(ref sps, monochrome: true)
    current.prepare(ref sps, monochrome: true)
    for y in Side
    {
        for x in Side
        {
            let bright = ((x / 4 + y / 4) & 1) == 0
            reference.lumaAtMutable(x, y)[0] = bright ? 255_u16 : 0_u16
        }
    }

    reference.extendRows(0, Side)
    reference.extendBorders()
    var decoder: Hevc.Decoder
    decoder.activeSps         = ref sps
    decoder.activePps         = ref pps
    decoder.current           = ref current
    decoder.header.sliceType  = Hevc.SliceTypeB
    decoder.header.hasWeights = true

    var clippedLow, clippedHigh: bool
    for list in Hevc.ListCount
    {
        decoder.refList.frames[list, 0]              = ref reference
        decoder.header.weights[list, 0].lumaWeight   = 1
        for axis in 2_u32
        {
            for fraction in [1_s32, 2, 3]
            {
                // A negative fractional motion uses the padded edge. The last origin requires
                // gathering because it is past the padding.
                for origin in [0_s32, -1, -128]
                {
                    var motion: Hevc.PuMotion
                    motion.predFlags      = cast(u8, (1_u32 << list))
                    motion.refIdx         = [0, 0]
                    motion.mv[list, axis] = cast(s16, (4 * origin + fraction))
                    for width in [3_s32, 4, 8, 12, 16]
                    {
                        for row in Height
                        {
                            current.lumaAtMutable(width, row + 1)[0] = Marker
                        }
                        current.lumaAtMutable(0, Height + 1)[0] = Marker

                        decoder.interPredict(0, 1, width, Height, ref motion)
                        for row in Height
                        {
                            for column in width
                            {
                                var sum = 0_s32
                                for index in 8_u32
                                {
                                    let along = origin + cast(s32, index) - 3
                                    let sx    = Math.clamp(column + (axis == 0 ? along : 0), 0, Side - 1)
                                    let sy    = Math.clamp(row + 1 + (axis == 1 ? along : 0), 0, Side - 1)
                                    let pixel = unwrap reference.lumaAt(sx, sy)
                                    sum += Taps[fraction - 1, index] * cast(s32, pixel[0])
                                }

                                let rounded = (sum + 32) >> 6
                                clippedLow  = clippedLow or rounded < 0
                                clippedHigh = clippedHigh or rounded > 255
                                Swag.require(current.lumaAtMutable(column, row + 1)[0] == cast(u16, Math.clamp(rounded, 0, 255)))
                            }

                            Swag.require(current.lumaAtMutable(width, row + 1)[0] == Marker)
                        }

                        Swag.require(current.lumaAtMutable(0, Height + 1)[0] == Marker)
                    }
                }
            }
        }
    }

    Swag.require(clippedLow and clippedHigh)
}
