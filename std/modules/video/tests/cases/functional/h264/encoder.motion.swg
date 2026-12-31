#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Smooth texture whose value depends on both coordinates, so that one displacement fits.
func motionTexture(x, y: s32)->u8
{
    let wave = Math.sin(cast(f64, x) * 0.35) * 40 + Math.sin(cast(f64, y) * 0.27 + cast(f64, x) * 0.05) * 45
    return cast(u8, 128 + wave)
}

// Checkerboard of tiles sliding in opposite directions, so that parts of a macroblock move apart.
func motionPicture(width, height, tileWidth, tileHeight, step: s32)->Nv12Frame
{
    let columns = cast(u64, width)
    var values: Array!{u8}
    values.resize(columns * cast(u64, height) * 3 / 2)
    for ref value in values
    {
        deref value = 128
    }

    for y in height
    {
        for x in width
        {
            let odd   = ((x / tileWidth) + (y / tileHeight)) & 1 != 0
            let shift = odd ? step * 2 : -step * 3
            values[cast(u64, y) * columns + cast(u64, x)] = motionTexture(x + shift + (odd ? 400 : 0), y + (odd ? step : 0))
        }
    }

    var result: #returntype
    result.copyPacked(width, height, values.toSlice())
    return result
}

// A macroblock whose halves or quarters move apart is cut in parts with their own vectors, and
// decodes to the encoder's own picture, deblocking between the parts included.
#test
{
    const Width  = 96
    const Height = 80
    const Tiles: [3, 2] s32 = [[8, 8], [48, 8], [8, 40]]
    for tile in 3_u64
    {
        for qp in [12_u32, 26, 38]
        {
            var encoder = expect H264.Encoder.create(Width, Height, keyInterval: 60, quantizationQp: qp, sliceCount: 2)
            var stream  = EncodedStreamCheck.create(ref encoder)
            var cut     = 0_u32
            for index in 6
            {
                let picture = motionPicture(Width, Height, Tiles[tile, 0], Tiles[tile, 1], index)
                let packet  = expect encoder.encode(ref picture, cast(u64, index) * 3_000, 3_000)
                stream.add(ref encoder, packet)
                for ref mb in encoder.lossy.mbs where mb.inter
                {
                    if not (mb.motion[0] == mb.motion[1]) or
                       not (mb.motion[0] == mb.motion[2]) or
                       not (mb.motion[0] == mb.motion[3])
                    {
                        cut += 1
                    }
                }
            }

            Swag.require(cut > 0)
            expect stream.verify()
        }
    }
}

// The bits a block is weighed with are the ones it is then written with.
#test
{
    var random: Random.MersenneTwister64
    random.seedU64(23)
    for round in 2_000_u64
    {
        // From nearly empty blocks of unit levels to full blocks of large ones.
        var levels: [16] s16
        let density = random.nextU64() % 16
        let range   = 1_u64 << (random.nextU64() % 11)
        for ref level in levels
        {
            if random.nextU64() % 16 <= density
            {
                deref level = cast(s16, cast(s64, random.nextU64() % (range * 2 + 1)) - cast(s64, range))
            }
        }

        let first   = cast(u32, round & 1)
        let context = cast(u32, random.nextU64() % 17)
        var bits: H264.EncoderBits
        let start   = bits.mark()
        let written = first ? bits.residual15(levels[1 until], context) : bits.residual4(levels, context)
        Swag.require(written)
        Swag.require(H264.EncoderBits.residualBitCount(levels, first, context) == bits.bitCountSince(start))
    }
}
