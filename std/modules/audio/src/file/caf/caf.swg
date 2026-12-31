//! Format: Apple Core Audio Format, version 1.
//! Supported: Integer and floating-point PCM in both byte orders, G.711, and packets of AAC, ALAC, FLAC, QuickTime IMA ADPCM, Opus, AC-3, E-AC-3, and MPEG Layers II and III, with their priming and padding.
//! Not supported: Other codecs, which are refused by name, Opus packets that code channels of a surround sound together, padded PCM samples, nonintegral rates, and writing.
//! Role: Validates the chunks of the file, and exposes the PCM payload or builds the packet index.
//
#global #[Swag.StrictSafety]
#global namespace Caf

using Core, Core.Errors

internal const ChunkHeaderSize  = 12_u64
private const DescriptionSize   = 32_u64
private const PacketHeaderSize  = 24_u64
private const DataVersionSize   = 4_u64
private const MaxCookieSize     = 64 * 1024_u64
private const MaxLayoutChannels = 64_u64
private const MinPacketBytes    = 8_u32     // No codec with packets of one size has smaller ones.
private const FloatFlag         = 1_u32
private const LittleEndianFlag  = 2_u32

// Packets of constant size are indexed in groups of this many sample frames at least.
private const GroupFrames = 1024_u32

func matchesFileHeader(bytes: [..] const u8)->bool
{
    return bytes.count >= 8 and
           bytes[0 until 4] == cast([..] const u8, "caff") and
           Math.readBigEndian!{u16}(bytes, 4) == 1
}

// The `desc` chunk.
private struct Description
{
    sampleRate:      u32
    format:          [4] u8
    flags:           u32
    bytesPerPacket:  u32     // Zero when the packet table states each size.
    framesPerPacket: u32     // Zero when the packet table states each duration.
    channels:        u32
    bits:            u32     // Meaningful bits of a PCM sample, or zero.
}

// The `pakt` chunk, whose table follows these fields.
private struct PacketTable
{
    packetCount: u64
    validFrames: u64
    priming:     u32
    remainder:   u32
    offset:      u64     // Place of the table in the file.
    size:        u64
}

private struct Chunks
{
    description: Description
    table:       PacketTable
    cookie:      Array!{u8}
    layout:      ChannelLayout
    layoutChunk: Array!{u8}
    dataOffset:  u64
    dataSize:    u64
    isCut:       bool     // The file ends before its sound does.
    hasFormat:   bool
    hasTable:    bool
    hasData:     bool
}

private func readDescription(bytes: [..] const u8)->Description fail
{
    let rate = cast #bit(f64, Math.readBigEndian!{u64}(bytes, 0))
    if not Math.isFinite(rate) or
       rate < 1 or
       rate > cast(f64, Swag.S32.Max) or
       Math.floor(rate) != rate
    {
        fail UnsupportedFormatError{"unsupported Core Audio sample rate"}
    }

    var result: Description
    result.sampleRate = cast(u32, rate)
    Slice.copy(result.format, bytes[8 until 12])
    result.flags           = Math.readBigEndian!{u32}(bytes, 12)
    result.bytesPerPacket  = Math.readBigEndian!{u32}(bytes, 16)
    result.framesPerPacket = Math.readBigEndian!{u32}(bytes, 20)
    result.channels        = Math.readBigEndian!{u32}(bytes, 24)
    result.bits            = Math.readBigEndian!{u32}(bytes, 28)
    if not result.channels or result.channels > Swag.U16.Max
    {
        fail InvalidFormatError{"Core Audio description has an invalid channel count"}
    }

    return result
}

private func readChunks(source: *ByteSource)->Chunks fail
{
    var result: #returntype
    var offset = 8_u64
    while source.size() - offset >= ChunkHeaderSize
    {
        var header: [ChunkHeaderSize] u8
        try source.seek(offset)
        try source.readExact(header)
        offset += ChunkHeaderSize
        let kind      = cast(string, header[until 4])
        let stated    = Math.readBigEndian!{u64}(header, 4)
        let available = source.size() - offset

        // The sound of a recording that was not closed goes to the end of the file.
        let isOpen = kind == "data" and stated == Swag.U64.Max
        let isCut  = not isOpen and stated > available
        let size   = Math.min(stated, available)
        if isCut and kind != "data"
        {
            if result.hasData
            {
                break
            }

            fail InvalidFormatError{"Core Audio chunk exceeds the file"}
        }

        switch kind
        {
        case "desc":
            if result.hasFormat or size < DescriptionSize
            {
                fail InvalidFormatError{"invalid Core Audio description chunk"}
            }

            var bytes: [DescriptionSize] u8
            try source.readExact(bytes)
            result.description = try readDescription(bytes)
            result.hasFormat   = true

        case "chan":
            if size < 12 or size > 12 + 20 * MaxLayoutChannels
            {
                break
            }

            result.layoutChunk.resize(size)
            try source.readExact(result.layoutChunk.toSlice())

        case "kuki":
            if size > MaxCookieSize
            {
                fail InvalidFormatError{"Core Audio codec configuration is too large"}
            }

            result.cookie.resize(size)
            try source.readExact(result.cookie.toSlice())

        case "pakt":
            if result.hasTable or size < PacketHeaderSize
            {
                fail InvalidFormatError{"invalid Core Audio packet table"}
            }

            var bytes: [PacketHeaderSize] u8
            try source.readExact(bytes)
            result.table = {
                packetCount: Math.readBigEndian!{u64}(bytes, 0),
                validFrames: Math.readBigEndian!{u64}(bytes, 8),
                priming: Math.readBigEndian!{u32}(bytes, 16),
                remainder: Math.readBigEndian!{u32}(bytes, 20),
                offset: offset + PacketHeaderSize,
                size: size - PacketHeaderSize}
            if result.table.validFrames > Swag.S64.Max or
               result.table.priming > Swag.S32.Max or
               result.table.remainder > Swag.S32.Max
            {
                fail InvalidFormatError{"Core Audio packet table has a negative duration"}
            }

            result.hasTable = true

        case "data":
            if result.hasData or size < DataVersionSize
            {
                fail InvalidFormatError{"invalid Core Audio data chunk"}
            }

            result.dataOffset = offset + DataVersionSize
            result.dataSize   = size - DataVersionSize
            result.isCut      = isCut
            result.hasData    = true
        }

        offset += size
    }

    if not result.hasFormat or not result.hasData
    {
        fail InvalidFormatError{"Core Audio file has no sound"}
    }

    result.layout = coreAudioLayout(result.layoutChunk.toSlice(), result.description.channels)
    return result
}

private func isPcm(description: *const Description)->bool
{
    let format = cast(string, description.format[to])
    return format == "lpcm" or format == "alaw" or format == "ulaw"
}

private func pcmEncoding(description: *const Description)->SoundFileEncoding fail
{
    switch cast(string, description.format[to])
    {
    case "alaw":
        return .ALaw

    case "ulaw":
        return .MuLaw

    default:
        let isLittleEndian = (description.flags & LittleEndianFlag) != 0
        if description.flags & FloatFlag
        {
            switch description.bits
            {
            case 32: return isLittleEndian ? .Float32 : .Float32Be
            case 64: return isLittleEndian ? .Float64 : .Float64Be
            }
        }
        else
        {
            switch (description.bits + 7) / 8
            {
            case 1: return .Pcm8Signed
            case 2: return isLittleEndian ? .Pcm16 : .Pcm16Be
            case 3: return isLittleEndian ? .Pcm24 : .Pcm24Be
            case 4: return isLittleEndian ? .Pcm32 : .Pcm32Be
            }
        }

        fail UnsupportedFormatError{"unsupported Core Audio PCM sample width"}
    }
}

// Opens samples whose channels are not in WAVE order, as a stream of packets that puts them in it.
private func openReorderedPcm(path: string, chunks: *const Chunks, encoding: SoundFileEncoding, frames: u64, bytesPerFrame: u32)->SoundFile fail
{
    const PacketFrames = 16 * 1024_u32
    let description = ref chunks.description
    var packets: Array!{SoundPacket}
    var first       = 0_u64
    packets.reserve(frames / PacketFrames + 1)
    while first < frames
    {
        let count = cast(u32, Math.min(frames - first, cast(u64, PacketFrames)))
        packets.add({chunks.dataOffset + first * bytesPerFrame, count * bytesPerFrame, count})
        first += count
    }

    let options = PacketStreamOptions{speakerMask: chunks.layout.speakerMask, channelOrder: chunks.layout.order.toSlice()}
    var result  = try SoundFile.openPcmPacketStream(path, encoding, description.sampleRate, description.channels, packets.toSlice(), options)
    result.incomplete = chunks.isCut
    if cast(string, description.format[to]) == "lpcm"
    {
        result.validBitsPerSample = cast(u16, description.bits)
    }

    return result
}

private func openPcm(source: *ByteSource, path: string, chunks: *const Chunks, encoding: SoundFileEncoding, preloadData: bool)->SoundFile fail
{
    let description   = ref chunks.description
    let sampleBits    = pcmSampleBits(encoding)
    let bytesPerFrame = cast(u64, description.channels) * (sampleBits / 8)
    if description.framesPerPacket != 1 or description.bytesPerPacket != bytesPerFrame
    {
        fail UnsupportedFormatError{"Core Audio PCM samples do not fill their bytes"}
    }

    let frames = chunks.dataSize / bytesPerFrame
    if frames and not chunks.layout.order.isEmpty()
    {
        return try openReorderedPcm(path, chunks, encoding, frames, cast(u32, bytesPerFrame))
    }

    var result: #returntype
    result.path               = path
    result.encoding           = encoding
    result.sampleRate         = description.sampleRate
    result.channelCount       = description.channels
    result.waveSpeakerMask    = chunks.layout.speakerMask
    result.unmappedLayout     = chunks.layout.isUnmapped
    result.bitsPerSample      = sampleBits
    result.validBitsPerSample = cast(string, description.format[to]) == "lpcm" ? cast(u16, description.bits) : cast(u16, sampleBits)
    result.frameCount         = frames
    result.dataOffset         = chunks.dataOffset
    result.dataSize           = frames * bytesPerFrame
    result.incomplete         = chunks.isCut
    result.durationSeconds    = cast(f32, cast(f64, frames) / cast(f64, description.sampleRate))
    result.availableFields    = .Format |
                                .SampleRate |
                                .ChannelCount |
                                .BitsPerSample |
                                .ValidBitsPerSample |
                                .FrameCount |
                                .Data |
                                .Duration
    if chunks.layout.speakerMask
    {
        result.availableFields |= .SpeakerMask
    }

    if preloadData and result.dataSize
    {
        result.data.resize(result.dataSize)
        try source.seek(result.dataOffset)
        try source.readExact(result.data.toSlice())
    }

    return result
}

// Returns the identification header that Ogg would give this Opus stream.
//
// The priming is trimmed by the sound file, so the header states none.
private func opusHeader(channels: u32)->Array!{u8}
{
    var result: #returntype
    result.add(cast([..] const u8, "OpusHead"))
    result.add([1_u8, cast(u8, channels), 0, 0, 0x80, 0xBB, 0, 0, 0, 0, 0])
    return result
}

// Returns the metadata blocks of a FLAC configuration, which come in a box as MP4 has them.
private func flacBlocks(cookie: [..] const u8)->[..] const u8
{
    const BoxHeaderSize = 12_u64
    let isBoxed = cookie.count > BoxHeaderSize and cast(string, cookie[4 until 8]) == "dfLa"
    return isBoxed ? cookie[BoxHeaderSize until] : cookie
}

// Returns the encoding of the packets, and puts what its decoder needs in `config`.
private func packetEncoding(chunks: *const Chunks, config: *Array!{u8})->SoundFileEncoding fail
{
    let cookie = chunks.cookie.toSlice()
    let format = cast(string, chunks.description.format[to])
    switch format
    {
    case "ima4":
        return .AdpcmImaQt

    case "ac-3":
        return .Ac3

    case "ec-3":
        return .Eac3

    case ".mp2":
        return .Mp2

    case ".mp3":
        return .Mp3

    case "aac ":
        deref config = (try readElementaryStreamDescriptor(cookie)).decoderConfig
        if config.isEmpty()
        {
            fail UnsupportedFormatError{"Core Audio file states AAC but describes another codec"}
        }

        return .AacLc

    case "alac":
        config.add(try Alac.findConfig(cookie))
        return .Alac

    case "opus":
        if chunks.description.channels > Opus.MaxChannels
        {
            fail UnsupportedFormatError{"Core Audio Opus channel layout is not supported"}
        }

        deref config = chunks.description.channels > 2 ? Opus.sizedStreamsConfig(chunks.description.channels) : opusHeader(chunks.description.channels)
        return .Opus

    case "flac":
        config.add(flacBlocks(cookie))
        return .Flac

    default:
        for byte in chunks.description.format where byte < 0x20 or byte > 0x7E
        {
            fail UnsupportedFormatError{"unsupported Core Audio codec"}
        }

        let message = Format.toString("unsupported Core Audio codec '%'", format)
        fail UnsupportedFormatError{Errors.mkString(message.toString())}
    }
}

// Reads a number of the packet table: seven bits in each byte, the highest first.
private func readTableNumber(source: *ByteSource, left: *u64)->u32 fail
{
    var result = 0_u64
    for _ in 5
    {
        if not deref left
        {
            fail InvalidFormatError{"Core Audio packet table is truncated"}
        }

        var byte: [1] u8
        try source.readExact(byte)
        deref left -= 1
        result     = (result << 7) | (byte[0] & 0x7F)
        if not (byte[0] & 0x80)
        {
            if result > Swag.U32.Max
            {
                break
            }

            return cast(u32, result)
        }
    }

    fail InvalidFormatError{"Core Audio packet table has an invalid number"}
}

// Indexes packets that all have the size of the description.
private func indexConstantPackets(chunks: *const Chunks, packets: *Array!{SoundPacket})
{
    let description = ref chunks.description
    let groupLimit  = Math.max(1_u32, Swag.U32.Max / Math.max(description.bytesPerPacket, description.framesPerPacket))
    let group       = Math.clamp(GroupFrames / description.framesPerPacket, 1_u32, groupLimit)
    let count       = chunks.dataSize / description.bytesPerPacket
    let isGrouped   = cast(string, description.format[to]) == "ima4"
    var index       = 0_u64
    while index < count
    {
        let taken = isGrouped ? cast(u32, Math.min(cast(u64, group), count - index)) : 1_u32
        packets.add({
            chunks.dataOffset + index * description.bytesPerPacket,
            taken * description.bytesPerPacket,
            taken * description.framesPerPacket})
        index += taken
    }
}

// Indexes the packets of the table. Returns whether all of them are in the file.
private func indexTable(source: *ByteSource, chunks: *const Chunks, packets: *Array!{SoundPacket})->bool fail
{
    let description = ref chunks.description
    let table       = ref chunks.table
    let numbers     = (description.bytesPerPacket ? 0_u64 : 1) + (description.framesPerPacket ? 0_u64 : 1)
    if table.packetCount > table.size / numbers
    {
        fail InvalidFormatError{"Core Audio packet table is truncated"}
    }

    var left   = table.size
    var offset = 0_u64
    try source.seek(table.offset)
    packets.reserve(table.packetCount)
    for _ in table.packetCount
    {
        let byteSize = description.bytesPerPacket ? description.bytesPerPacket : try readTableNumber(source, ref left)
        let frames   = description.framesPerPacket ? description.framesPerPacket : try readTableNumber(source, ref left)
        if byteSize > chunks.dataSize - offset
        {
            return false
        }

        if byteSize and frames
        {
            packets.add({chunks.dataOffset + offset, byteSize, frames})
        }

        offset += byteSize
    }

    return true
}

private func openPackets(source: *ByteSource, path: string, chunks: *const Chunks)->SoundFile fail
{
    let description = ref chunks.description
    var config: Array!{u8}
    let encoding    = try packetEncoding(chunks, ref config)

    var packets: Array!{SoundPacket}
    var isWhole = not chunks.isCut
    if description.bytesPerPacket and description.framesPerPacket
    {
        if description.bytesPerPacket < MinPacketBytes
        {
            fail InvalidFormatError{"Core Audio packets are too small for their codec"}
        }

        indexConstantPackets(chunks, ref packets)
    }
    else if chunks.hasTable
    {
        isWhole = try indexTable(source, chunks, ref packets) and isWhole
    }
    else
    {
        fail InvalidFormatError{"Core Audio file has no packet table"}
    }

    if packets.count and encoding == .Opus and description.channels > 2
    {
        let first = packets[0]
        try source.seek(first.sourceOffset)
        var bytes: Array!{u8}
        bytes.resize(first.byteSize)
        try source.readExact(bytes.toSlice())
        if not Opus.isSizedStreams(bytes.toSlice(), description.channels)
        {
            fail UnsupportedFormatError{"Core Audio Opus channel layout is not supported"}
        }
    }

    // The description states one duration, and the last packet of a lossless sound can have less.
    if packets.count and (encoding == .Flac or encoding == .Alac)
    {
        const HeaderSize = 32_u64
        var probe: PacketDurationProbe
        try probe.initialize(encoding, config.toSlice())
        let last = packets.backPtr()
        try source.seek(last.sourceOffset)
        let size = Math.min(cast(u64, last.byteSize), HeaderSize)
        last.sampleFrameCount = Math.min(last.sampleFrameCount, try probe.frames((try source.peek(size))[until size]))
    }

    var frameCount = 0_u64
    for packet in packets
    {
        frameCount += packet.sampleFrameCount
    }

    var options = PacketStreamOptions{speakerMask: chunks.layout.decodedMask()}
    if encoding == .AdpcmImaQt
    {
        options.speakerMask       = chunks.layout.speakerMask
        options.channelOrder      = chunks.layout.order.toSlice()
        options.hasUnmappedLayout = chunks.layout.isUnmapped
    }

    if chunks.hasTable
    {
        options.leadingTrimFrames = chunks.table.priming
        if isWhole and frameCount > chunks.table.priming
        {
            // The padding is what the valid frames leave, whatever the table states for it.
            let audible  = frameCount - chunks.table.priming
            let valid    = chunks.table.validFrames
            var trailing = valid and valid < audible ? audible - valid : 0
            while trailing and trailing >= packets.back().sampleFrameCount
            {
                let frames = packets.popBack().sampleFrameCount
                trailing   -= frames
                frameCount -= frames
            }

            options.trailingTrimFrames = trailing
        }
    }

    var result = try SoundFile.openPacketStream(path, encoding, description.sampleRate, description.channels, frameCount, packets.toSlice(), config.toSlice(), options)
    result.incomplete = not isWhole
    return result
}

func openFile(path: string, preloadData: bool)->SoundFile fail
{
    var source = try ByteSource.openFile(path, .ReadWrite)
    var header: [8] u8
    if source.size() < header.count
    {
        fail InvalidFormatError{"truncated Core Audio file"}
    }

    try source.readExact(header)
    if not matchesFileHeader(header)
    {
        fail InvalidFormatError{"invalid Core Audio header"}
    }

    let chunks = try readChunks(ref source)
    if not isPcm(ref chunks.description)
    {
        return try openPackets(ref source, path, ref chunks)
    }

    return try openPcm(ref source, path, ref chunks, try pcmEncoding(ref chunks.description), preloadData)
}
