#global private

using Swag, Core, Pixel

private func intraKeyFixture(width, height: s32)->Nv12Frame fail
{
    let colorAt = func(x, y: u64)->Color
    {
        return Color.fromRgb(cast(u8, (x * 7 + y * 3 + x * y) & 255),
                             cast(u8, (x * 13 + y * 17) & 255),
                             cast(u8, (x * 23 + y * 11) & 255))
    }

    return try h264TestFrame(width, height, colorAt)
}

private impl Nv12Frame
{
    mtd shiftIntraLuma()
    {
        for index in cast(u64, .width) * cast(u64, .height)
        {
            .bytes[index] = cast(u8, (cast(u32, .bytes[index]) + 31) & 255)
        }
    }
}

// A decoded IDR fed back as P1 must skip against the encoder's own reconstructed
// reference. P2 then changes the raw source again, exercising prediction after skip.
#test
{
    let path = videoTempPath("h264-quantized-idr-reference", "mp4")
    defer discard catch File.delete(path)
    let source  = expect intraKeyFixture(64, 64)
    var encoder = expect H264.Encoder.create(64, 64, quantizationQp: 36)
    var writer  = expect Mp4.FragmentedWriter.create(path, 64, 64, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref source, 0, 3_000))
    expect writer.flush()
    var decodedSource: Nv12Frame
    scope
    {
        var prefix = expect Reader.open(path)
        var picture: PlanarFrame
        expect prefix.decodeFramePlanesInto(ref picture, 0)
        decodedSource.setDecoded(ref picture)
        Swag.require(Memory.compare(decodedSource.bytes.storage(), source.bytes.storage(), source.bytes.count) != 0)
    }

    let held = expect encoder.encode(ref decodedSource, 3_000, 3_000)
    Swag.require(held.bytes.count <= 20)
    expect writer.addPacket(held)
    expect writer.addPacket(expect encoder.encode(ref source, 6_000, 3_000))
    expect writer.end()
    var reader = expect Reader.open(path)
    var keyFrame, heldFrame, changedFrame: PlanarFrame
    expect reader.decodeFramePlanesInto(ref keyFrame, 0)
    expect reader.decodeFramePlanesInto(ref heldFrame, 1)
    Swag.require(isSamePlanarPicture(ref keyFrame, ref heldFrame))
    expect reader.decodeFramePlanesInto(ref changedFrame, 2)
    Swag.require(changedFrame.width == 64 and changedFrame.height == 64)
}

// A textured IDR is coded smaller than raw PCM, and a repeated source preserves its
// reconstructed picture without another transform pass.
#test
{
    let path = videoTempPath("h264-quantized-idr", "mp4")
    defer discard catch File.delete(path)
    let source  = expect intraKeyFixture(64, 64)
    var legacy  = expect H264.Encoder.create(64, 64, quantizationQp: 0)
    let pcm     = expect legacy.encode(ref source, 0, 3_000)
    var encoder = expect H264.Encoder.create(64, 64, quantizationQp: 36)
    var writer  = expect Mp4.FragmentedWriter.create(path, 64, 64, 90_000, encoder.decoderConfig())
    let key     = expect encoder.encode(ref source, 0, 3_000)
    Swag.require(key.isKeyFrame and key.bytes.count < pcm.bytes.count / 2)
    expect writer.addPacket(key)
    for index in 1_u64 until 4
    {
        let held = expect encoder.encode(ref source, index * 3_000, 3_000)
        Swag.require(held.bytes.count <= 20)
        expect writer.addPacket(held)
    }

    expect writer.end()
    var reader = expect Reader.open(path)
    Swag.require(reader.frameCount() == 4)
    var keyFrame, heldFrame: PlanarFrame
    expect reader.decodeFramePlanesInto(ref keyFrame, 0)
    var squaredError = 0_u64
    for index in keyFrame.luma.count
    {
        let delta = cast(s32, keyFrame.luma[index]) - cast(s32, source.luma()[index])
        squaredError += cast(u64, delta * delta)
    }

    Swag.require(squaredError > 0 and squaredError < keyFrame.luma.count * 1_000)
    for index in 1_u64 until 4
    {
        expect reader.decodeFramePlanesInto(ref heldFrame, index)
        Swag.require(isSamePlanarPicture(ref keyFrame, ref heldFrame))
    }
}

// Cropped edges remain decodable when only whole interior macroblocks take intra residuals.
#test
{
    let path = videoTempPath("h264-quantized-idr-edge", "mp4")
    defer discard catch File.delete(path)
    let source  = expect intraKeyFixture(34, 18)
    var encoder = expect H264.Encoder.create(34, 18, quantizationQp: 36)
    var writer  = expect Mp4.FragmentedWriter.create(path, 34, 18, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref source, 0, 3_000))
    expect writer.addPacket(expect encoder.encode(ref source, 3_000, 3_000))
    expect writer.end()
    var reader = expect Reader.open(path)
    var first, held: PlanarFrame
    expect reader.decodeFramePlanesInto(ref first, 0)
    expect reader.decodeFramePlanesInto(ref held, 1)
    Swag.require(isSamePlanarPicture(ref first, ref held))
}

// Each slice starts its own prediction and CAVLC contexts, including at a new IDR
// after two P pictures. The extreme QPs exercise different luma/chroma level ranges.
#test
{
    const Qps: [2] u32 = [1, 51]
    for qp in Qps
    {
        let path = videoTempPath("h264-quantized-idr-slices", "mp4")
        defer discard catch File.delete(path)
        let initial = expect intraKeyFixture(64, 64)
        var shifted = initial
        shifted.shiftIntraLuma()
        var encoder = expect H264.Encoder.create(64, 64, 3, qp, 2)
        var writer  = expect Mp4.FragmentedWriter.create(path, 64, 64, 90_000, encoder.decoderConfig())
        expect writer.addPacket(expect encoder.encode(ref initial, 0, 3_000))
        expect writer.addPacket(expect encoder.encode(ref shifted, 3_000, 3_000))
        let held = expect encoder.encode(ref shifted, 6_000, 3_000)
        Swag.require(held.bytes.count <= 32)
        expect writer.addPacket(held)
        expect writer.addPacket(expect encoder.encode(ref shifted, 9_000, 3_000))
        expect writer.addPacket(expect encoder.encode(ref shifted, 12_000, 3_000))
        expect writer.end()
        var reader = expect Reader.open(path)
        Swag.require(reader.frameCount() == 5)
        var beforeKey, heldFrame, afterKey, afterHeld: PlanarFrame
        expect reader.decodeFramePlanesInto(ref beforeKey, 1)
        expect reader.decodeFramePlanesInto(ref heldFrame, 2)
        Swag.require(isSamePlanarPicture(ref beforeKey, ref heldFrame))
        expect reader.decodeFramePlanesInto(ref afterKey, 3)
        expect reader.decodeFramePlanesInto(ref afterHeld, 4)
        Swag.require(isSamePlanarPicture(ref afterKey, ref afterHeld))
    }
}
