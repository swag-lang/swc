#global #[Swag.StrictSafety]
#global private

using Swag, Core, Pixel

// A raw 16x8 translation uses residuals against a shifted reconstructed reference.
// Feeding P1 back from Reader as P2 proves that the local reference has no drift.
#test
{
    let path = videoTempPath("h264-motion-residual-diagonal", "mp4")
    defer discard catch File.delete(path)
    let first = expect h264TexturedFrame(128, 128)
    var moved: Nv12Frame
    moved.setDisplaced(ref first)
    var encoder = expect H264.Encoder.create(128, 128, quantizationQp: 28, sliceCount: 4)
    var writer  = expect Mp4.FragmentedWriter.create(path, 128, 128, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref first, 0, 3_000))
    let shifted = expect encoder.encode(ref moved, 3_000, 3_000)
    Swag.require(shifted.bytes.count < 7_000)
    expect writer.addPacket(shifted)
    expect writer.flush()
    var reconstructed: Nv12Frame
    scope
    {
        var prefix = expect Reader.open(path)
        var picture: PlanarFrame
        expect prefix.decodeFramePlanesInto(ref picture, 1)
        reconstructed.setDecoded(ref picture)
        var squaredError = 0_u64
        let expected     = moved.luma()
        for row in 16_u64 until 128
        {
            for column in 16_u64 until 128
            {
                let at    = row * 128 + column
                let delta = cast(s32, picture.luma[at]) - cast(s32, expected[at])
                squaredError += cast(u64, delta * delta)
            }
        }

        Swag.require(squaredError < 112 * 112 * 400)
    }

    let held = expect encoder.encode(ref reconstructed, 6_000, 3_000)
    Swag.require(held.bytes.count <= 64)
    expect writer.addPacket(held)
    expect writer.end()
    var reader = expect Reader.open(path)
    var p1, p2: PlanarFrame
    expect reader.decodeFramePlanesInto(ref p1, 1)
    expect reader.decodeFramePlanesInto(ref p2, 2)
    Swag.require(isSamePlanarPicture(ref p1, ref p2))
}

// A picture whose sides are not multiples of sixteen codes its last column and row like any other
// macroblock: no raw block is left at the edges, and the picture still decodes at its own size.
#test
{
    let path = videoTempPath("h264-motion-residual-edge", "mp4")
    defer discard catch File.delete(path)
    let first = expect h264TexturedFrame(130, 74)
    var moved: Nv12Frame
    moved.setDisplaced(ref first)
    var encoder = expect H264.Encoder.create(130, 74, quantizationQp: 36, sliceCount: 2)
    var writer  = expect Mp4.FragmentedWriter.create(path, 130, 74, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref first, 0, 3_000))
    let shifted = expect encoder.encode(ref moved, 3_000, 3_000)

    // Nine macroblocks hold the right edge or the bottom one; raw, they alone took 384 bytes each.
    Swag.require(shifted.bytes.count < 13 * 384)
    expect writer.addPacket(shifted)
    expect writer.flush()
    var repeated: Nv12Frame
    scope
    {
        var prefix = expect Reader.open(path)
        var picture: PlanarFrame
        expect prefix.decodeFramePlanesInto(ref picture, 1)
        Swag.require(picture.width == 130 and picture.height == 74)
        repeated.setDecoded(ref picture)
    }

    let held = expect encoder.encode(ref repeated, 6_000, 3_000)
    Swag.require(held.bytes.count <= 64)
    expect writer.addPacket(held)
    expect writer.end()
    var reader = expect Reader.open(path)
    var p1, p2: PlanarFrame
    expect reader.decodeFramePlanesInto(ref p1, 1)
    expect reader.decodeFramePlanesInto(ref p2, 2)
    Swag.require(isSamePlanarPicture(ref p1, ref p2))
}
