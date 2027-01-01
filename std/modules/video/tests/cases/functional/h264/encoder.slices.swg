#global private

using Swag, Core, Core.Errors, Pixel

func sliceTestFrame(width, height: s32, mode: u32)->Nv12Frame fail
{
    let colorAt = func|mode|(x, y: u64)->Color
    {
        let value = mode != 0 ? cast(u8, 30 + (x / 4 * 17 + y / 4 * 31) % 160 + mode - 1) : 72_u8
        return Color.fromRgb(value, value, value)
    }

    return try h264TestFrame(width, height, colorAt)
}

func sliceTestFirstMb(nal: [..] const u8)->u32
{
    Swag.require(nal.count >= 2)
    var bitPosition = 0_u64
    var zeroCount   = 0_u32
    for
    {
        Swag.require(1 + bitPosition / 8 < nal.count)
        let bit = (nal[1 + bitPosition / 8] >> cast(u8, 7 - bitPosition % 8)) & 1
        bitPosition += 1
        if bit
        {
            break
        }

        zeroCount += 1
        Swag.require(zeroCount < 32)
    }

    var result = 0_u32
    for _ in zeroCount
    {
        Swag.require(1 + bitPosition / 8 < nal.count)
        result      = (result << 1) | cast(u32, (nal[1 + bitPosition / 8] >> cast(u8, 7 - bitPosition % 8)) & 1)
        bitPosition += 1
    }

    return result + (1_u32 << zeroCount) - 1
}

func sliceTestPacket(packet: [..] const u8, count, mbWidth, mbHeight: u32, key: bool)
{
    var offset = 0_u64
    for index in count
    {
        Swag.require(offset + 5 <= packet.count)
        let size = (cast(u64, packet[offset]) << 24) |
                   (cast(u64, packet[offset + 1]) << 16) |
                   (cast(u64, packet[offset + 2]) << 8) |
                   cast(u64, packet[offset + 3])
        offset += 4
        Swag.require(size > 1 and size <= packet.count - offset)
        let nal = packet[offset until offset + size]
        Swag.require(nal[0] == (key ? 0x65_u8 : 0x41_u8))
        Swag.require(sliceTestFirstMb(nal) == (index * mbHeight / count) * mbWidth)
        offset += size
    }

    Swag.require(offset == packet.count)
}

// Separate slices preserve exact pixels across flat boundaries, P-skip runs and a new IDR.
#test
{
    for count in [1_u32, 2, 4]
    {
        let path = videoTempPath("h264-encoder-slices", "mp4")
        defer discard catch File.delete(path)
        let flat         = expect sliceTestFrame(66, 70, 0)
        let patterned    = expect sliceTestFrame(66, 70, 1)
        let shifted      = expect sliceTestFrame(66, 70, 2)
        var encoder      = expect H264.Encoder.create(66, 70, keyInterval: 4, sliceCount: count)
        var duplicate    = expect H264.Encoder.create(66, 70, keyInterval: 4, sliceCount: count)
        var writer       = expect Mp4.FragmentedWriter.create(path, 66, 70, 90_000, encoder.decoderConfig())
        let frames: [5] *const Nv12Frame = [ref flat, ref patterned, ref shifted, ref shifted, ref flat]
        var previousSize = 0_u64
        for index in 5_u64
        {
            let packet   = expect encoder.encode(frames[index], index * 3_000, 3_000)
            let matching = expect duplicate.encode(frames[index], index * 3_000, 3_000)
            Swag.require(packet.bytes.count == matching.bytes.count)
            Swag.require(Memory.compare(packet.bytes.buffer, matching.bytes.buffer, packet.bytes.count) == 0)
            sliceTestPacket(packet.bytes, count, 5, 5, index == 0 or index == 4)
            if index == 1
            {
                previousSize = packet.bytes.count
            }

            if index == 2
            {
                Swag.require(packet.bytes.count < previousSize)
            }

            expect writer.addPacket(packet)
        }

        expect writer.end()
        var reader = expect Reader.open(path)
        Swag.require(reader.frameCount() == 5)
        var decoded: PlanarFrame
        for index in 5_u64
        {
            expect reader.decodeFramePlanesInto(ref decoded, index)
            requireEncodedSamples(frames[index], ref decoded)
        }
    }
}

// Quantized IDR and P slices reconstruct one reference and retain it across repeated raw input.
#test
{
    for count in [1_u32, 2, 4]
    {
        let path = videoTempPath("h264-encoder-slices-qp", "mp4")
        defer discard catch File.delete(path)
        let first     = expect h264ScrolledFrame(64, 64, 0)
        let changed   = expect h264ScrolledFrame(64, 64, 1)
        var encoder   = expect H264.Encoder.create(64, 64, quantizationQp: 28, sliceCount: count)
        var duplicate = expect H264.Encoder.create(64, 64, quantizationQp: 28, sliceCount: count)
        var writer    = expect Mp4.FragmentedWriter.create(path, 64, 64, 90_000, encoder.decoderConfig())
        let frames: [3] *const Nv12Frame = [ref first, ref changed, ref changed]
        for index in 3_u64
        {
            let packet   = expect encoder.encode(frames[index], index * 3_000, 3_000)
            let matching = expect duplicate.encode(frames[index], index * 3_000, 3_000)
            Swag.require(packet.bytes.count == matching.bytes.count)
            Swag.require(Memory.compare(packet.bytes.buffer, matching.bytes.buffer, packet.bytes.count) == 0)
            sliceTestPacket(packet.bytes, count, 4, 4, index == 0)
            expect writer.addPacket(packet)
        }

        expect writer.end()
        var reader = expect Reader.open(path)
        Swag.require(reader.frameCount() == 3)
        var decoded: PlanarFrame
        expect reader.decodeFramePlanesInto(ref decoded, 0)
        Swag.require(decoded.width == first.width and decoded.height == first.height)
        expect reader.decodeFramePlanesInto(ref decoded, 1)
        var reference: PlanarFrame = decoded
        expect reader.decodeFramePlanesInto(ref decoded, 2)
        Swag.require(isSamePlanarPicture(ref reference, ref decoded))
    }
}

// Ordering prepared slices by row may change when a block is reconstructed. The pixels and
// the requirement to cover every macroblock apply to either slice order.
#[Swag.TestTag("stress")]
#test
{
    const Width  = 2560_s32
    const Height = 1440_s32
    let source  = expect sliceTestFrame(Width, Height, 0)
    var encoder = expect H264.Encoder.create(Width, Height, sliceCount: 3)
    let packet  = expect encoder.encode(ref source, 0, 3_000)
    let bytes   = packet.bytes
    var slices: Array!{#type [..] const u8}
    var offset  = 0_u64
    for _ in 3
    {
        let size = (cast(u64, bytes[offset]) << 24) |
                   (cast(u64, bytes[offset + 1]) << 16) |
                   (cast(u64, bytes[offset + 2]) << 8) |
                   cast(u64, bytes[offset + 3])
        slices.add(bytes[offset until offset + 4 + size])
        offset += 4 + size
    }

    var reordered: Array!{u8}
    reordered.add(slices[0])
    reordered.add(slices[2])
    reordered.add(slices[1])

    // The same frame lane switches between compact raster contexts and complete grids.
    var lane: H264.Decoder
    expect lane.configure(encoder.decoderConfig())
    let samples: [3] [..] const u8 = [bytes, reordered.toSlice(), bytes]
    for sample, index in samples
    {
        Swag.require(expect lane.prepareAccessUnit(sample))
        let raster = index != 1
        Swag.require(lane.inlineRecon == raster)
        let blocks = raster ? Math.roundUpToPowerOf2(cast(u64, Width) * 3) : cast(u64, Width * Height / 16)
        Swag.require(lane.directFlags.count == blocks)
        Swag.require(lane.motionL0.count == blocks and
                     lane.motionL1.count == blocks and
                     lane.codedLuma.count == blocks)
        Swag.require(lane.mvdL0.count == blocks * 2 and lane.mvdL1.count == blocks * 2)
        let frame = unwrap (expect lane.decodePreparedAccessUnit())
        defer lane.releaseFrame(frame)
        var decoded: PlanarFrame
        frame.copyPlanes(ref decoded)
        requireEncodedSamples(ref source, ref decoded)
    }

    // Slice 2 starts on a later row, but slice 0 stops before that row begins.
    let incomplete = reordered.toSlice()[until slices[0].count + slices[2].count]
    var decoder: H264.Decoder
    expect decoder.configure(encoder.decoderConfig())
    Swag.require(expect decoder.prepareAccessUnit(incomplete))
    Swag.require(decoder.inlineRecon)
    requireError(try decoder.decodePreparedAccessUnit(), InvalidFormatError)
    let unfinished = unwrap decoder.current
    Swag.require(Atomic.get(ref unfinished.parseProgress) < unfinished.progressComplete())
    Swag.require(Atomic.get(ref unfinished.progressRows) < unfinished.progressComplete())
    decoder.failPreparedAccessUnit()

    if Swag.workerCount() > 1
    {
        var next: H264.Decoder
        expect next.configure(encoder.decoderConfig())
        Swag.require(expect next.prepareAccessUnit(bytes))
        let reference = unwrap (expect next.decodePreparedAccessUnit())
        defer next.releaseFrame(reference)

        let repeated = expect encoder.repeatPrevious(3_000, 3_000)
        Swag.require(expect next.prepareAccessUnit(repeated.bytes))
        Swag.require(next.inlineRecon)

        // The P-skip run samples reference zero. Its other listed reference announced its
        // metadata, then failed during pixel work. The ordered picture must fail as well.
        let failed = Memory.new!{H264.Frame}()
        next.pool.add(failed)
        failed.prepare(Width / 16, Height / 16, 1)
        failed.publishParsedRows(failed.progressComplete())
        failed.publishProgress(H264.FrameProgressFailed)
        for ref slice in next.pictureSlices
        {
            Swag.require(slice.header.type == H264.SliceTypeP and slice.refCount[0] == 1)
            slice.refs[0, 1].frame = failed
            slice.refCount[0]      = 2
            discard Atomic.add(ref failed.reconstructionHolds, 1)
        }

        requireError(try next.decodePreparedAccessUnit(), InvalidFormatError)
        Swag.require(next.decodedMbs == cast(u64, (Width / 16) * (Height / 16)))
        let picture = unwrap next.current
        Swag.require(Atomic.get(ref picture.parseProgress) < picture.progressComplete())
        Swag.require(Atomic.get(ref picture.progressRows) < picture.progressComplete())
        next.failPreparedAccessUnit()
        Swag.require(Atomic.get(ref failed.reconstructionHolds) == 0)
    }
}

// Slice counts must fit the picture and the bounded encoder contract.
#test
{
    let frame           = expect sliceTestFrame(64, 64, 1)
    var defaultEncoder  = expect H264.Encoder.create(64, 64)
    var explicitEncoder = expect H264.Encoder.create(64, 64, sliceCount: 1)
    let defaultPacket   = expect defaultEncoder.encode(ref frame, 0, 3_000)
    let explicitPacket  = expect explicitEncoder.encode(ref frame, 0, 3_000)
    Swag.require(defaultPacket.bytes.count == explicitPacket.bytes.count)
    Swag.require(Memory.compare(defaultPacket.bytes.buffer, explicitPacket.bytes.buffer, defaultPacket.bytes.count) == 0)

    requireError(try H264.Encoder.create(64, 64, sliceCount: 0), BadParameterError)
    requireError(try H264.Encoder.create(64, 64, sliceCount: 5), BadParameterError)
    requireError(try H264.Encoder.create(64, 64, sliceCount: 9), BadParameterError)

    let tallerFrame   = expect sliceTestFrame(64, 144, 1)
    var tallerEncoder = expect H264.Encoder.create(64, 144, sliceCount: 9)
    Swag.require(tallerEncoder.decoderConfig().count > 0)
    let tallerPacket = expect tallerEncoder.encode(ref tallerFrame, 0, 3_000)
    sliceTestPacket(tallerPacket.bytes, 9, 4, 9, key: true)
}
