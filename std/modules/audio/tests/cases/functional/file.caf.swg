#global #[Swag.StrictSafety]
using Swag, Core

private func addBigEndian(bytes: *Array!{u8}, value: u64, size: u32)
{
    for index in size
    {
        bytes.add(Math.byteAt(value, size - 1 - index))
    }
}

private func addChunk(bytes: *Array!{u8}, kind: string, content: [..] const u8)
{
    bytes.add(cast([..] const u8, kind))
    addBigEndian(bytes, content.count, 8)
    bytes.add(content)
}

private struct CafFormat
{
    rate:            f64    = 48_000
    format:          string = "lpcm"
    flags:           u32
    bytesPerPacket:  u32
    framesPerPacket: u32    = 1
    channels:        u32    = 2
    bits:            u32
}

// Returns the header and the description chunk of a file.
private func cafPrologue(format: CafFormat)->Array!{u8}
{
    var result: #returntype
    result.add(cast([..] const u8, "caff"))
    result.add([0_u8, 1, 0, 0])
    var description: Array!{u8}
    addBigEndian(ref description, cast #bit(u64, format.rate), 8)
    description.add(cast([..] const u8, format.format))
    for field in [format.flags, format.bytesPerPacket, format.framesPerPacket, format.channels, format.bits]
    {
        addBigEndian(ref description, field, 4)
    }

    addChunk(ref result, "desc", description.toSlice())
    return result
}

private func addTableNumber(bytes: *Array!{u8}, value: u32)
{
    var shift = 28_u32
    while shift and not (value >> shift)
    {
        shift -= 7
    }

    while shift
    {
        bytes.add(cast(u8, (value >> shift) & 0x7F) | 0x80)
        shift -= 7
    }

    bytes.add(cast(u8, value & 0x7F))
}

// Puts the packets of `source` in a file, with a table that states what `format` leaves open.
private func cafPackets(source: *const SoundFile, format: CafFormat, cookie: [..] const u8, priming, remainder: u32)->Array!{u8}
{
    let stored = expect File.readAllBytes(source.path)
    var table, data: Array!{u8}
    data.add([0_u8, 0, 0, 0])
    addBigEndian(ref table, source.packetCount(), 8)
    addBigEndian(ref table, source.sampleFrameCount(), 8)
    addBigEndian(ref table, priming, 4)
    addBigEndian(ref table, remainder, 4)
    for packet in source.packets
    {
        data.add(stored.toSlice()[packet.sourceOffset until packet.sourceOffset + packet.byteSize])
        if not format.bytesPerPacket
        {
            addTableNumber(ref table, packet.byteSize)
        }

        if not format.framesPerPacket
        {
            addTableNumber(ref table, cast(u32, packet.decodedFrames()))
        }
    }

    var result = cafPrologue(format)
    if cookie.count
    {
        addChunk(ref result, "kuki", cookie)
    }

    addChunk(ref result, "pakt", table.toSlice())
    addChunk(ref result, "data", data.toSlice())
    return result
}

private func loadCaf(bytes: *const Array!{u8}, preloadData = true)->SoundFile fail
{
    let path = audioRunTempPath("caf", "caf")
    expect File.writeAllBytes(path, bytes.toSlice())
    return try SoundFile.load(path, preloadData)
}

// PCM and G.711 keep the bytes of their samples, whichever the byte order, and state their speakers.
#test
{
    defer discard catch File.delete(audioRunTempPath("caf", "caf"))
    let cases = [
        {format: CafFormat{bytesPerPacket: 2, bits: 8},                 encoding: SoundFileEncoding.Pcm8Signed},
        {format: CafFormat{bytesPerPacket: 4, bits: 16},                encoding: SoundFileEncoding.Pcm16Be},
        {format: CafFormat{bytesPerPacket: 4, bits: 16, flags: 2},      encoding: SoundFileEncoding.Pcm16},
        {format: CafFormat{bytesPerPacket: 6, bits: 20},                encoding: SoundFileEncoding.Pcm24Be},
        {format: CafFormat{bytesPerPacket: 6, bits: 24, flags: 2},      encoding: SoundFileEncoding.Pcm24},
        {format: CafFormat{bytesPerPacket: 8, bits: 32, flags: 1},      encoding: SoundFileEncoding.Float32Be},
        {format: CafFormat{bytesPerPacket: 16, bits: 64, flags: 3},     encoding: SoundFileEncoding.Float64},
        {format: CafFormat{bytesPerPacket: 2, bits: 8, format: "alaw"}, encoding: SoundFileEncoding.ALaw},
        {format: CafFormat{bytesPerPacket: 2, format: "ulaw"},          encoding: SoundFileEncoding.MuLaw}]
    for item in cases
    {
        var bytes = cafPrologue(item.format)
        addChunk(ref bytes, "chan", [0_u8, 1, 0, 0, 0, 0, 0, 0x30, 0, 0, 0, 0])
        var data: Array!{u8}
        for index in 4 + 100 * item.format.bytesPerPacket
        {
            data.add(cast(u8, index & 0x3F))
        }

        addChunk(ref bytes, "data", data.toSlice())
        let sound = expect loadCaf(ref bytes)
        Swag.require(sound.sampleEncoding() == item.encoding and sound.sampleFrameCount() == 100)
        Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == 2 and not sound.isIncomplete())
        Swag.require(sound.speakerChannelMask() == 0x0030)
        Swag.require(sound.sampleValidBits() == (item.format.bits ? item.format.bits : 8))
        Swag.require(Slice.equals(sound.data.toSlice(), data.toSlice()[4 until]))
    }
}

// A recording that was not closed plays to the end of its file, and a file that was cut to the cut.
#test
{
    defer discard catch File.delete(audioRunTempPath("caf", "caf"))
    for isOpen in [true, false]
    {
        var bytes = cafPrologue({bytesPerPacket: 4, bits: 16})
        bytes.add(cast([..] const u8, "data"))
        addBigEndian(ref bytes, isOpen ? Swag.U64.Max : 4 + 400, 8)
        bytes.add([0_u8, 0, 0, 0, 0x12, 0x34, 0xFF, 0xFE, 0, 1, 0, 2, 9])
        let sound = expect loadCaf(ref bytes, preloadData: false)
        Swag.require(sound.sampleFrameCount() == 2 and sound.isIncomplete() == not isOpen)
        var samples: [4] s16
        expect sound.decodePcm16(0, samples)
        Swag.require(samples == [0x1234_s16, -2, 1, 2])
    }
}

// Compressed packets sound as they do in the container they come from, with their priming and padding.
#test
{
    defer discard catch File.delete(audioRunTempPath("caf", "caf"))

    func requireSame(bytes: Array!{u8}, source: *const SoundFile, first, count: u64)
    {
        let sound = expect loadCaf(ref bytes)
        Swag.require(sound.sampleEncoding() == source.sampleEncoding() and sound.sampleFrameCount() == count)
        Swag.require(sound.numChannels() == source.numChannels() and not sound.isIncomplete())
        let wanted = expect audioDecodeSoundPcm16(source)
        let actual = expect audioDecodeSoundPcm16(ref sound)
        let from   = first * source.numChannels()
        Swag.require(Slice.equals(actual.toSlice(), wanted.toSlice()[from until from + actual.count]))
        let half = count / 2
        var part: Array!{s16}
        part.resize((count - half) * source.numChannels())
        expect sound.decodePcm16(half, part.toSlice())
        Swag.require(Slice.equals(part.toSlice(), actual.toSlice()[half * source.numChannels() until]))
    }

    scope
    {
        // The configuration is inside an elementary stream descriptor, with sizes of one or four bytes.
        let sourcePath = audioGetTestFixturePath("aac-lc-5.1-48000.aac")
        let source = expect SoundFile.load(sourcePath)
        let config = source.decoderConfig.toSlice()
        var cookie: Array!{u8}
        cookie.add([3_u8, 0x80, 0x80, 0x80, cast(u8, 20 + config.count), 0, 0, 0, 4, cast(u8, 15 + config.count), 0x40, 0x14])
        cookie.add([0_u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, cast(u8, config.count)])
        cookie.add(config)
        let format = CafFormat{format: "aac ", framesPerPacket: 1024, channels: 6}
        var bytes  = cafPackets(ref source, format, cookie.toSlice(), 0, 0)
        requireSame(bytes, ref source, 0, source.sampleFrameCount())

        // The table states 2,112 frames of priming, and valid ones that end 1,500 before the last packet does.
        const TableAt = 8 + 12 + 32 + 12
        let tableAt = TableAt + cookie.count + 12
        let valid   = source.sampleFrameCount() - 2112 - 1500
        for index in 8_u32
        {
            bytes[tableAt + 8 + index] = Math.byteAt(valid, 7 - index)
        }

        bytes[tableAt + 18] = 0x08
        bytes[tableAt + 19] = 0x40
        requireSame(bytes, ref source, 2112, valid)
    }

    for isWrapped in [false, true]
    {
        let source = expect audioOpenPackets("alac-stereo16.packets", .Alac, 44_100, 2)
        var cookie: Array!{u8}
        if isWrapped
        {
            cookie.add([0_u8, 0, 0, 12, 'f'_u8, 'r'_u8, 'm'_u8, 'a'_u8, 'a'_u8, 'l'_u8, 'a'_u8, 'c'_u8])
            cookie.add([0_u8, 0, 0, 36, 'a'_u8, 'l'_u8, 'a'_u8, 'c'_u8, 0, 0, 0, 0])
        }

        cookie.add(source.decoderConfig.toSlice())
        let format = CafFormat{rate: 44_100, format: "alac", framesPerPacket: 0}
        requireSame(cafPackets(ref source, format, cookie.toSlice(), 0, 0), ref source, 0, source.sampleFrameCount())
    }

    for isBoxed in [false, true]
    {
        // The last block is shorter than the ones that the description states.
        let sourcePath = audioGetTestFixturePath("flac-stereo-44100.flac")
        let source = expect SoundFile.load(sourcePath)
        let stored = expect File.readAllBytes(source.path)
        var cookie: Array!{u8}
        if isBoxed
        {
            cookie.add([0_u8, 0, 0, 50, 'd'_u8, 'f'_u8, 'L'_u8, 'a'_u8, 0, 0, 0, 0])
        }

        cookie.add([0x80_u8, 0, 0, 34])
        cookie.add(stored.toSlice()[8 until 8 + 34])
        let frames = cast(u32, (expect source.packet(0)).sampleFrameCount)
        Swag.require(source.packetCount() > 1 and source.packets.back().sampleFrameCount < frames)
        let format = CafFormat{rate: 44_100, format: "flac", framesPerPacket: frames}
        requireSame(cafPackets(ref source, format, cookie.toSlice(), 0, 0), ref source, 0, source.sampleFrameCount())
    }

    let ima       = expect audioOpenPackets("imaqt-stereo.packets", .AdpcmImaQt, 44_100, 2)
    let imaFormat = CafFormat{rate: 44_100, format: "ima4", bytesPerPacket: 68, framesPerPacket: 64}
    requireSame(cafPackets(ref ima, imaFormat, [], 0, 0), ref ima, 0, ima.sampleFrameCount())

    let layeredPath = audioGetTestFixturePath("eac3-7.1-48000.eac3")
    let layered       = expect SoundFile.load(layeredPath)
    let layeredFormat = CafFormat{format: "ec-3", framesPerPacket: 1536, channels: 8}
    requireSame(cafPackets(ref layered, layeredFormat, [], 0, 0), ref layered, 0, layered.sampleFrameCount())
}

// The channels of an Opus sound without places are mono streams that the packets hold one after another.
#test
{
    const Frequencies: [4] f64 = [300, 440, 660, 1000]
    let path  = audioGetTestFixturePath("opus-4.0-48000.caf")
    let sound = expect SoundFile.load(path)
    Swag.require(sound.sampleEncoding() == .Opus and
                 sound.numChannels() == 4 and
                 sound.sampleFrameCount() == 9_000)
    let samples = expect audioDecodeSoundPcm16(ref sound)
    for channel in 4
    {
        audioRequireTone(samples.toSlice(), 1000, 4, channel, Frequencies[channel], 0.1 * cast(f64, channel + 1))
    }

    // Packets of another layout are refused when the file opens, and a damaged one when it plays.
    defer discard catch File.delete(audioRunTempPath("caf", "caf"))
    var bytes = expect File.readAllBytes(path)
    let start = (expect sound.packet(0)).sourceOffset
    let later = (expect sound.packet(5)).sourceOffset
    bytes[later] = 0x40
    let damaged = expect loadCaf(ref bytes)
    requireError(try audioDecodeSoundPcm16(ref damaged), Errors.InvalidFormatError, "Opus packet has an invalid stream size")
    bytes[start + 1] += 1
    requireError(try loadCaf(ref bytes), Errors.UnsupportedFormatError, "Core Audio Opus channel layout is not supported")

    // More channels than a decoder plays.
    var endless = cafPrologue({format: "opus", framesPerPacket: 960, channels: 260})
    var table: [24] u8
    addChunk(ref endless, "pakt", table)
    addChunk(ref endless, "data", [0_u8, 0, 0, 0, 1])
    requireError(try loadCaf(ref endless), Errors.UnsupportedFormatError, "Core Audio Opus channel layout is not supported")
}

// A packet table that ends early, sizes past the file, and codecs without a decoder are refused or cut.
#test
{
    defer discard catch File.delete(audioRunTempPath("caf", "caf"))
    let sourcePath = audioGetTestFixturePath("eac3-stereo-48000.eac3")
    let source = expect SoundFile.load(sourcePath)
    let bytes  = cafPackets(ref source, {format: "ec-3", framesPerPacket: 1536}, [], 0, 0)

    // The last packet of a cut file goes with the cut.
    var cut: Array!{u8}
    cut.add(bytes.toSlice()[until bytes.count - 10])
    let sound = expect loadCaf(ref cut)
    Swag.require(sound.isIncomplete() and sound.packetCount() == source.packetCount() - 1)

    const TableAt = 8 + 12 + 32 + 12
    for change in 4
    {
        var changed: Array!{u8}
        changed.add(bytes.toSlice())
        switch change
        {
        case 0:
            changed[TableAt + 7] = 0xFF     // More packets than the table has.

        case 1:
            Slice.fill(changed.toSlice()[TableAt + 24 until TableAt + 30], 0xFF)     // A number of six bytes.

        case 2:
            changed[TableAt - 1] = 20     // A short table.

        case 3:
            changed[8 + 4] = 0x40     // A chunk of an absurd size.
        }

        requireError(try loadCaf(ref changed), Errors.InvalidFormatError)
    }

    // A packet of a day of sound.
    let endless = cafPackets(ref source, {format: "ec-3", framesPerPacket: 0xFFFF0000}, [], 0, 0)
    requireError(try loadCaf(ref endless), Errors.InvalidFormatError, "sound packet states more sample frames than its codec can decode")

    var named = cafPrologue({format: "ilbc", bytesPerPacket: 50, framesPerPacket: 240})
    addChunk(ref named, "data", [0_u8, 0, 0, 0])
    requireError(try loadCaf(ref named), Errors.UnsupportedFormatError, "unsupported Core Audio codec 'ilbc'")

    var extension = ""
    Swag.require(SoundFile.tryDetectFormat(named.toSlice(), ref extension) and extension == ".caf")
}
