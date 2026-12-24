#global private

using Swag, Core, Core.Errors, Pixel

private impl Nv12Frame
{
    // Replaces the chroma plane with the Cb and Cr samples `sampleAt` gives for each column and row.
    mtd setChroma(sampleAt: func||(u64, u64)->(u8, u8))
    {
        let width = cast(u64, .width)
        var at    = width * cast(u64, .height)
        for y in cast(u64, .height) / 2
        {
            for x in width / 2
            {
                let (cb, cr) = sampleAt(x, y)
                .bytes[at]     = cb
                .bytes[at + 1] = cr
                at             += 2
            }
        }
    }
}

// Compares a decoded picture with what was encoded, sample by sample, within `tolerance`.
private func requireQuantizedFrameNear(expected: *const Nv12Frame, actual: *const PlanarFrame, tolerance: s32)
{
    Swag.require(expected.width == actual.width and expected.height == actual.height)
    let luma = expected.luma()
    for pixel in actual.luma.count
    {
        Swag.require(Math.abs(cast(s32, luma[pixel]) - cast(s32, actual.luma[pixel])) <= tolerance)
    }
}

// A lossy P picture becomes the exact reference of the next P. Feeding its decoded
// samples back must produce a tiny skip, then a copied 16x16 tile costs a vector and no
// residual: only the deblocking filter touches the seam the copy leaves.
#test
{
    let path = videoTempPath("h264-encoder-quantized-reference", "mp4")
    defer discard catch File.delete(path)
    let first   = expect h264ScrolledFrame(64, 64, 0, 0)
    let changed = expect h264ScrolledFrame(64, 64, 1, 1)
    var encoder = expect H264.Encoder.create(64, 64, quantizationQp: 28)
    var writer  = expect Mp4.FragmentedWriter.create(path, 64, 64, 90_000, encoder.decoderConfig())
    let key     = expect encoder.encode(ref first, 0, 3_000)
    expect writer.addPacket(key)
    let lossy = expect encoder.encode(ref changed, 3_000, 3_000)
    Swag.require(lossy.bytes.count < 64 * 64 * 3 / 2)
    expect writer.addPacket(lossy)
    expect writer.flush()

    var repeated: Nv12Frame
    scope
    {
        var prefix = expect Reader.open(path)
        var decoded: PlanarFrame
        expect prefix.decodeFramePlanesInto(ref decoded, 0)
        Swag.require(decoded.width == first.width and decoded.height == first.height)
        expect prefix.decodeFramePlanesInto(ref decoded, 1)
        repeated.setDecoded(ref decoded)
        Swag.require(Memory.compare(repeated.bytes.storage(), changed.bytes.storage(), changed.bytes.count) != 0)
    }

    let skipped = expect encoder.encode(ref repeated, 6_000, 3_000)
    Swag.require(skipped.bytes.count <= 20)
    expect writer.addPacket(skipped)

    var moved = repeated

    // Copy one complete tile leftward from the decoded reference, including its UV samples.
    for row in 16_u64
    {
        Memory.copy(moved.bytes.storage() + (16 + row) * 64 + 16,
                    repeated.bytes.storage() + (16 + row) * 64 + 32,
                    16)
    }

    let uvStart = 64_u64 * 64
    for row in 8_u64
    {
        Memory.copy(moved.bytes.storage() + uvStart + (8 + row) * 64 + 16,
                    repeated.bytes.storage() + uvStart + (8 + row) * 64 + 32,
                    16)
    }

    let motion = expect encoder.encode(ref moved, 9_000, 3_000)
    Swag.require(motion.bytes.count < 256)
    expect writer.addPacket(motion)
    expect writer.end()

    var reader = expect Reader.open(path)
    Swag.require(reader.frameCount() == 4)
    var decoded: PlanarFrame
    expect reader.decodeFramePlanesInto(ref decoded, 1)
    requireEncodedSamples(ref repeated, ref decoded)
    expect reader.decodeFramePlanesInto(ref decoded, 2)
    requireEncodedSamples(ref repeated, ref decoded)
    expect reader.decodeFramePlanesInto(ref decoded, 3)
    requireQuantizedFrameNear(ref moved, ref decoded, 12)
}

// A static raw source after lossy P1 must hold P1's reconstructed pixels, rather than
// repeatedly quantizing the source against them or inserting unencoded source pixels.
#test
{
    let path = videoTempPath("h264-encoder-quantized-static-source", "mp4")
    defer discard catch File.delete(path)
    let first   = expect h264ScrolledFrame(64, 64, 0, 0)
    let changed = expect h264ScrolledFrame(64, 64, 1, 1)
    var encoder = expect H264.Encoder.create(64, 64, quantizationQp: 28)
    var writer  = expect Mp4.FragmentedWriter.create(path, 64, 64, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref first, 0, 3_000))
    expect writer.addPacket(expect encoder.encode(ref changed, 3_000, 3_000))
    for frame in 2_u64 until 5
    {
        let held = expect encoder.encode(ref changed, frame * 3_000, 3_000)
        Swag.require(held.bytes.count <= 20)
        expect writer.addPacket(held)
    }

    expect writer.end()
    var reader = expect Reader.open(path)
    var decoded: PlanarFrame
    expect reader.decodeFramePlanesInto(ref decoded, 1)
    var held: Nv12Frame
    held.setDecoded(ref decoded)
    Swag.require(Memory.compare(held.bytes.storage(), changed.bytes.storage(), changed.bytes.count) != 0)
    for frame in 2_u64 until 5
    {
        expect reader.decodeFramePlanesInto(ref decoded, frame)
        requireEncodedSamples(ref held, ref decoded)
    }
}

// A cropped picture fed back from the decoder is held as it is: its edge macroblocks match on
// the samples the picture shows, whatever pads them to whole blocks.
#test
{
    let path = videoTempPath("h264-encoder-quantized-edge", "mp4")
    defer discard catch File.delete(path)
    let first   = expect h264ScrolledFrame(34, 18, 0, 0)
    let changed = expect h264ScrolledFrame(34, 18, 1, 1)
    var encoder = expect H264.Encoder.create(34, 18, quantizationQp: 36)
    var writer  = expect Mp4.FragmentedWriter.create(path, 34, 18, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref first, 0, 3_000))
    expect writer.addPacket(expect encoder.encode(ref changed, 3_000, 3_000))
    expect writer.flush()
    var repeated: Nv12Frame
    scope
    {
        var prefix = expect Reader.open(path)
        var decoded: PlanarFrame
        expect prefix.decodeFramePlanesInto(ref decoded, 1)
        repeated.setDecoded(ref decoded)
    }

    expect writer.addPacket(expect encoder.encode(ref repeated, 6_000, 3_000))
    expect writer.end()
    var reader = expect Reader.open(path)
    var decoded: PlanarFrame
    expect reader.decodeFramePlanesInto(ref decoded, 2)
    requireEncodedSamples(ref repeated, ref decoded)
}

// Strong 4x4 chroma AC at the smallest and largest lossy QPs stays decodable through
// successive P pictures whose sources are not copied from the decoder between calls.
#test
{
    const Qps: [2] u32 = [1, 51]
    for qp in Qps
    {
        let path = videoTempPath("h264-encoder-quantized-chroma", "mp4")
        defer discard catch File.delete(path)
        var base   = expect h264ScrolledFrame(32, 32)
        var phaseA = base
        var phaseB = base
        base.setChroma(func(_, _)->(u8, u8) => (128, 128))
        phaseA.setChroma(func(x, y)->(u8, u8) => (x + y) % 2 == 0 ? (255, 0) : (0, 255))
        phaseB.setChroma(func(x, y)->(u8, u8) => (x + y) % 2 == 0 ? (0, 255) : (255, 0))

        var encoder = expect H264.Encoder.create(32, 32, quantizationQp: qp)
        var writer  = expect Mp4.FragmentedWriter.create(path, 32, 32, 90_000, encoder.decoderConfig())
        expect writer.addPacket(expect encoder.encode(ref base, 0, 3_000))
        for index in 4_u64
        {
            let next = index % 2 == 0 ? ref phaseA : ref phaseB
            expect writer.addPacket(expect encoder.encode(next, (index + 1) * 3_000, 3_000))
        }

        expect writer.end()
        var reader = expect Reader.open(path)
        Swag.require(reader.frameCount() == 5)
        var decoded: PlanarFrame
        expect reader.decodeFramePlanesInto(ref decoded, 0)
        Swag.require(decoded.width == base.width and decoded.height == base.height)
        expect reader.decodeFramePlanesInto(ref decoded, 1)
        let firstCb = decoded.chromaB[0]
        let firstCr = decoded.chromaR[0]
        expect reader.decodeFramePlanesInto(ref decoded, 2)
        Swag.require(decoded.chromaB[0] != firstCb and decoded.chromaR[0] != firstCr)
        expect reader.decodeFramePlanesInto(ref decoded, 3)
        expect reader.decodeFramePlanesInto(ref decoded, 4)
    }
}

// Explicit QP zero retains the byte-exact legacy mode and rejects out-of-range QP.
#test
{
    let first       = expect h264ScrolledFrame(32, 32, 0, 0)
    let changed     = expect h264ScrolledFrame(32, 32, 1, 1)
    var exact       = expect H264.Encoder.create(32, 32, quantizationQp: 0)
    var defaultMode = expect H264.Encoder.create(32, 32)
    let exactKey    = expect exact.encode(ref first, 0, 3_000)
    let defaultKey  = expect defaultMode.encode(ref first, 0, 3_000)
    Swag.require(Memory.compare(exactKey.bytes.buffer, defaultKey.bytes.buffer, exactKey.bytes.count) == 0)
    let exactP   = expect exact.encode(ref changed, 3_000, 3_000)
    let defaultP = expect defaultMode.encode(ref changed, 3_000, 3_000)
    Swag.require(exactP.bytes.count == defaultP.bytes.count and
                 Memory.compare(exactP.bytes.buffer, defaultP.bytes.buffer, exactP.bytes.count) == 0)
    requireError(try H264.Encoder.create(32, 32, quantizationQp: 52), BadParameterError)
}
