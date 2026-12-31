#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Samples at the two ends of their range: whole macroblocks first, whose transform gathers the
// largest levels there are, then noise, which no prediction and no transform makes smaller.
func rawMacroblockPicture(width, height: s32, random: *Random.MersenneTwister64, noise: bool)->Nv12Frame
{
    let columns = cast(u64, width)
    let rows    = cast(u64, height)
    var values: Array!{u8}
    values.resize(columns * rows * 3 / 2)
    for row in rows * 3 / 2
    {
        let blockRows = row < rows ? 16_u64 : 8_u64
        for column in columns
        {
            // Interleaved chroma repeats the sample two bytes back, luma the one before it.
            let back   = row < rows ? 1_u64 : 2_u64
            let at     = row * columns + column
            let repeat = (row - (row < rows ? 0 : rows)) % blockRows
            if not noise and column % 16 >= back
            {
                values[at] = values[at - back]
            }
            else if not noise and repeat
            {
                values[at] = values[at - columns]
            }
            else
            {
                values[at] = random.nextU64() & 1 ? 255 : 0
            }
        }
    }

    var result: #returntype
    result.copyPacked(width, height, values.toSlice())
    return result
}

// A fine quantizer meets levels the profile's CAVLC cannot write and noise that costs more coded
// than stored. Those macroblocks are stored, so every stream decodes to the encoder's own picture
// and no packet outgrows the samples it stands for, whatever the quantizer.
#test
{
    const Width  = 96
    const Height = 64
    for qp in [1_u32, 4, 7, 24, 51]
    {
        var random: Random.MersenneTwister64
        random.seedU64(7)
        var encoder = expect H264.Encoder.create(Width, Height, keyInterval: 4, quantizationQp: qp, sliceCount: 2)
        var stream  = EncodedStreamCheck.create(ref encoder)
        var stored  = 0_u32
        for index in 7_u64
        {
            let picture = rawMacroblockPicture(Width, Height, ref random, index & 1 != 0)
            let packet  = expect encoder.encode(ref picture, index * 3_000, 3_000)

            // Black samples are zero bytes, which take up to one escape byte for two of them.
            Swag.require(packet.bytes.count <= picture.bytes.count * 3 / 2 + picture.bytes.count / 32)
            stream.add(ref encoder, packet)
            for ref mb in encoder.lossy.mbs where mb.qp == 0
            {
                stored += 1
            }
        }

        Swag.require((stored > 0) == (qp < 24))
        expect stream.verify()
    }
}

// Consecutive IDR pictures carry different identifiers, or a parser of the bare stream takes
// their slices for one picture.
#test
{
    var random: Random.MersenneTwister64
    random.seedU64(11)
    var encoder = expect H264.Encoder.create(32, 32, keyInterval: 1, quantizationQp: 30)
    var stream  = EncodedStreamCheck.create(ref encoder)
    for index in 4_u64
    {
        let picture = rawMacroblockPicture(32, 32, ref random, true)
        let packet  = expect encoder.encode(ref picture, index * 3_000, 3_000)
        Swag.require(packet.isKeyFrame)
        stream.add(ref encoder, packet)
    }

    expect stream.verify()
}
