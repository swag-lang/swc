#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

private impl Nv12Frame
{
    mtd fillPIntraPattern(width, height: s32)
    {
        .width  = width
        .height = height
        let count = cast(u64, width) * cast(u64, height)
        .bytes.resize(count + count / 2)
        for y in cast(u64, height)
        {
            for x in cast(u64, width)
            {
                .bytes[y * cast(u64, width) + x] = cast(u8, (x * 7 + y * 13 + x * y) & 255)
            }
        }

        for y in cast(u64, height) / 2
        {
            for x in cast(u64, width) / 2
            {
                let at = count + y * cast(u64, width) + x * 2
                .bytes[at]     = cast(u8, (x * 5 + y * 3) & 255)
                .bytes[at + 1] = cast(u8, (x * 11 + y * 17) & 255)
            }
        }
    }

    mtd fillPIntraFlat(width, height: s32, valueY, valueU, valueV: u8)
    {
        .width  = width
        .height = height
        let count = cast(u64, width) * cast(u64, height)
        .bytes.resize(count + count / 2)
        for index in count
        {
            .bytes[index] = valueY
        }

        for index in count / 4
        {
            .bytes[count + index * 2]     = valueU
            .bytes[count + index * 2 + 1] = valueV
        }
    }

    mtd setPIntraDecoded(frame: *const PlanarFrame)
    {
        .width  = frame.width
        .height = frame.height
        let lumaSize = cast(u64, .width) * cast(u64, .height)
        .bytes.resize(lumaSize + lumaSize / 2)
        Memory.copy(.bytes.storage(), frame.luma.storage(), lumaSize)
        for pixel in lumaSize / 4
        {
            .bytes[lumaSize + pixel * 2]     = frame.chromaB[pixel]
            .bytes[lumaSize + pixel * 2 + 1] = frame.chromaR[pixel]
        }
    }
}

private func samePIntraPicture(a, b: *const PlanarFrame)->bool
{
    return a.width == b.width and
           a.height == b.height and
           Memory.compare(a.luma.storage(), b.luma.storage(), a.luma.count) == 0 and
           Memory.compare(a.chromaB.storage(), b.chromaB.storage(), a.chromaB.count) == 0 and
           Memory.compare(a.chromaR.storage(), b.chromaR.storage(), a.chromaR.count) == 0
}

// A flat P input follows a textured IDR whose lossy reconstructed boundaries do not
// match the source. Repeating raw input and then the Reader's P1 both hold the
// reconstructed P1; P4 changes the flat source again.
#test
{
    let path = videoTempPath("h264-quantized-p-intra-flat", "mp4")
    defer discard catch File.delete(path)
    var key, flat, changed: Nv12Frame
    key.fillPIntraPattern(64, 64)
    flat.fillPIntraFlat(64, 64, 83, 117, 141)
    changed.fillPIntraFlat(64, 64, 91, 121, 137)
    var encoder = expect H264.Encoder.create(64, 64, 60, 28, 2)
    var writer  = expect Mp4.FragmentedWriter.create(path, 64, 64, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref key, 0, 3_000))
    let first = expect encoder.encode(ref flat, 3_000, 3_000)
    Swag.require(first.bytes.count <= 512)
    expect writer.addPacket(first)
    expect writer.flush()
    var decodedSource: Nv12Frame
    scope
    {
        var prefix = expect Reader.open(path)
        var decoded: PlanarFrame
        expect prefix.decodeFramePlanesInto(ref decoded, 1)
        decodedSource.setPIntraDecoded(ref decoded)
    }

    let held = expect encoder.encode(ref flat, 6_000, 3_000)
    Swag.require(held.bytes.count <= 32)
    expect writer.addPacket(held)
    let decodedHeld = expect encoder.encode(ref decodedSource, 9_000, 3_000)
    Swag.require(decodedHeld.bytes.count <= 32)
    expect writer.addPacket(decodedHeld)
    expect writer.addPacket(expect encoder.encode(ref changed, 12_000, 3_000))
    expect writer.end()
    var reader = expect Reader.open(path)
    var p1, p2, p3, p4: PlanarFrame
    expect reader.decodeFramePlanesInto(ref p1, 1)
    expect reader.decodeFramePlanesInto(ref p2, 2)
    expect reader.decodeFramePlanesInto(ref p3, 3)
    expect reader.decodeFramePlanesInto(ref p4, 4)
    Swag.require(samePIntraPicture(ref p1, ref p2))
    Swag.require(samePIntraPicture(ref p1, ref p3))
    Swag.require(not samePIntraPicture(ref p3, ref p4))
}

// QP 36 also uses flat P intra when it is smaller than inter. A repeated raw
// source and the decoded P picture must both retain the reconstructed P1.
#test
{
    let path = videoTempPath("h264-quantized-p-intra-qp36", "mp4")
    defer discard catch File.delete(path)
    var key, flat: Nv12Frame
    key.fillPIntraPattern(64, 64)
    flat.fillPIntraFlat(64, 64, 83, 117, 141)
    var encoder = expect H264.Encoder.create(64, 64, 60, 36, 2)
    var writer  = expect Mp4.FragmentedWriter.create(path, 64, 64, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref key, 0, 3_000))
    let first = expect encoder.encode(ref flat, 3_000, 3_000)
    Swag.require(first.bytes.count < 1_000)
    expect writer.addPacket(first)
    expect writer.flush()
    var decodedSource: Nv12Frame
    scope
    {
        var prefix = expect Reader.open(path)
        var decoded: PlanarFrame
        expect prefix.decodeFramePlanesInto(ref decoded, 1)
        decodedSource.setPIntraDecoded(ref decoded)
    }

    let held = expect encoder.encode(ref flat, 6_000, 3_000)
    Swag.require(held.bytes.count <= 32)
    expect writer.addPacket(held)
    let decodedHeld = expect encoder.encode(ref decodedSource, 9_000, 3_000)
    Swag.require(decodedHeld.bytes.count <= 32)
    expect writer.addPacket(decodedHeld)
    expect writer.end()
    var reader = expect Reader.open(path)
    var p1, p2, p3: PlanarFrame
    expect reader.decodeFramePlanesInto(ref p1, 1)
    expect reader.decodeFramePlanesInto(ref p2, 2)
    expect reader.decodeFramePlanesInto(ref p3, 3)
    Swag.require(samePIntraPicture(ref p1, ref p2))
    Swag.require(samePIntraPicture(ref p1, ref p3))
    var squaredError = 0_u64
    for index in p1.luma.count
    {
        let delta = cast(s32, p1.luma[index]) - cast(s32, flat.luma()[index])
        squaredError += cast(u64, delta * delta)
    }

    Swag.require(squaredError < p1.luma.count * 64)
}

// Cropped PCM edges and slice starts stay decodable next to quantized flat interiors.
#test
{
    let path = videoTempPath("h264-quantized-p-intra-edge", "mp4")
    defer discard catch File.delete(path)
    var key, flat: Nv12Frame
    key.fillPIntraPattern(130, 74)
    flat.fillPIntraFlat(130, 74, 83, 117, 141)
    var encoder = expect H264.Encoder.create(130, 74, 60, 28, 2)
    var writer  = expect Mp4.FragmentedWriter.create(path, 130, 74, 90_000, encoder.decoderConfig())
    expect writer.addPacket(expect encoder.encode(ref key, 0, 3_000))
    expect writer.addPacket(expect encoder.encode(ref flat, 3_000, 3_000))
    expect writer.addPacket(expect encoder.encode(ref flat, 6_000, 3_000))
    expect writer.end()
    var reader = expect Reader.open(path)
    var p1, p2: PlanarFrame
    expect reader.decodeFramePlanesInto(ref p1, 1)
    expect reader.decodeFramePlanesInto(ref p2, 2)
    Swag.require(samePIntraPicture(ref p1, ref p2))
}
