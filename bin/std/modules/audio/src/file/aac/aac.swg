//! Format: MPEG-4 AAC in an Audio Data Transport Stream.
//! Supported: Native `.aac` files: ADTS frames of Low Complexity and HE-AAC audio, with or without the frame checksum, whose channels the header or a program configuration describes, indexed by walking their headers. ID3 tags and damaged bytes between frames are skipped.
//! Not supported: Audio Data Interchange Format, profiles other than Low Complexity, and writing ADTS.
//! Role: This file owns ADTS traversal, the decoder configuration it implies, and the streamed packet sound it builds.
//
#global namespace Aac
#global internal

using Core, Core.Errors

// Bytes the longest ADTS header spans: seven, or nine with the frame checksum. The walk peeks
// at that many at each frame.
private const HeaderBytes = 9_u64

// Bytes read from a frame to find its program configuration.
private const ProgramProbeBytes = 512_u64

// The sampling frequencies an ADTS header names by index, clause 1.6.2.4.
const AdtsRates: [13] u32 = [
    96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350]

// What one ADTS header says about the frame that follows it.
private struct AdtsHeader
{
    frameBytes:   u64
    headerBytes:  u64
    rateIndex:    u32
    channelIndex: u32
    sampleRate:   u32
    channels:     u32
    blocks:       u32     // Raw data blocks the frame carries, each 1024 sample frames.
}

// Reads one ADTS header, clause 1.A.3.2.1.
private func readAdtsHeader(bytes: [..] const u8)->AdtsHeader fail
{
    if bytes.count < 7
    {
        fail InvalidFormatError{"ADTS header is truncated"}
    }

    if bytes[0] != 0xFF or (bytes[1] & 0xF0) != 0xF0
    {
        fail InvalidFormatError{"ADTS frame has no sync word"}
    }

    let layer = cast(u32, (bytes[1] >> 1)) & 3
    if layer
    {
        fail InvalidFormatError{"ADTS frame states a layer, which the format reserves"}
    }

    var result: #returntype
    result.headerBytes = (bytes[1] & 1) != 0 ? 7 : 9

    let profile = cast(u32, (bytes[2] >> 6)) & 3
    if profile != 1
    {
        fail UnsupportedFormatError{"audio decoder reads AAC Low Complexity only"}
    }

    result.rateIndex = cast(u32, (bytes[2] >> 2)) & 15
    if result.rateIndex >= 13
    {
        fail InvalidFormatError{"ADTS frame states a reserved sampling frequency"}
    }

    if result.rateIndex == 12
    {
        fail UnsupportedFormatError{"AAC decoder does not support a 7350 Hz sampling frequency"}
    }

    result.sampleRate = AdtsRates[cast(u64, result.rateIndex)]

    // Zero leaves the channels to a program configuration inside the frames.
    result.channelIndex = (cast(u32, (bytes[2] & 1)) << 2) | (cast(u32, (bytes[3] >> 6)) & 3)
    result.channels     = configuredChannels(result.channelIndex)

    result.frameBytes = (cast(u64, (bytes[3] & 3)) << 11) | (cast(u64, bytes[4]) << 3) | (cast(u64, bytes[5]) >> 5)
    result.blocks     = (cast(u32, bytes[6]) & 3) + 1
    if result.frameBytes < result.headerBytes
    {
        fail InvalidFormatError{"ADTS frame is shorter than its own header"}
    }

    return result
}

// Returns the configuration that the frame at the start of `bytes` states, whose program is empty when the
// channels are described in another frame.
private func frameConfig(header: AdtsHeader, bytes: [..] const u8)->AudioConfig fail
{
    var result = AudioConfig{rateIndex: header.rateIndex, channelIndex: header.channelIndex}
    if header.channelIndex or header.headerBytes > bytes.count
    {
        return result
    }

    let end    = Math.min(bytes.count, header.frameBytes)
    var reader = BitReader.create(bytes.buffer + header.headerBytes, end - header.headerBytes)
    if reader.get(3) == ProgramElement
    {
        result.program = try Program.read(ref reader, 8 * (end - header.headerBytes))
    }

    return result
}

// Describes one ADTS frame to a reader that finds it outside an `.aac` file.
//
// A frame whose channels another one describes leaves the sample rate and the channel count at zero.
internal func elementaryFrame(bytes: [..] const u8)->ElementaryFrame fail
{
    let header = try readAdtsHeader(bytes)
    if header.blocks != 1
    {
        fail UnsupportedFormatError{"ADTS frames with multiple raw data blocks are not supported"}
    }

    if header.frameBytes == header.headerBytes
    {
        fail InvalidFormatError{"ADTS frame carries no audio"}
    }

    let config = try frameConfig(header, bytes)
    return {
        byteSize: cast(u32, header.frameBytes),
        headerSize: cast(u32, header.headerBytes),
        sampleFrames: FrameSamples,
        sampleRate: config.coreChannels() ? header.sampleRate : 0,
        channels: config.coreChannels(),
        speakerMask: config.program.speakerMask}
}

// Returns the configuration the packets of an ADTS stream need, read from one of its headers.
internal func elementaryConfig(bytes: [..] const u8)->Array!{u8} fail
{
    let header = try readAdtsHeader(bytes)
    let config = try frameConfig(header, bytes)
    if not config.coreChannels()
    {
        fail InvalidFormatError{"ADTS frame does not describe its channels"}
    }

    return config.toRecord()
}

internal func matchesFileHeader(file: [..] const u8)->bool
{
    let bytes = file[Math.min(Mp3.audioStart(file), file.count) until]
    if bytes.count < 7 or bytes[0] != 0xFF or (bytes[1] & 0xF6) != 0xF0
    {
        return false
    }

    let first = catch readAdtsHeader(bytes) { return false }
    if first.frameBytes <= first.headerBytes or first.frameBytes >= bytes.count
    {
        return first.frameBytes > first.headerBytes and first.frameBytes == bytes.count
    }

    let next = catch readAdtsHeader(bytes[first.frameBytes until]) { return false }
    return next.frameBytes > next.headerBytes and
           next.sampleRate == first.sampleRate and
           next.channels == first.channels
}

// Builds the decoder configuration an elementary AAC stream implies.
//
// The stream states the profile, the sampling frequency, and the channel configuration in its
// headers; a packet codec expects them once, in the two bytes an `AudioSpecificConfig` holds.
func lowComplexityConfig(rateIndex, channelIndex: u32)->Array!{u8}
{
    var result: #returntype
    let first  = cast(u8, ((2 << 3) | ((rateIndex >> 1) & 7)))
    let second = cast(u8, (((rateIndex & 1) << 7) | ((channelIndex & 15) << 3)))
    result.add(first)
    result.add(second)
    return result
}

private func hasSyncWord(bytes: [..] const u8)->bool => bytes[0] == 0xFF and (bytes[1] & 0xF6) == 0xF0

// Finds the next frame at or after `start`, or returns the size of the file when none is left.
//
// The bits of a sync word also occur inside coded audio, so a frame counts only when another one of
// the same shape, a tag, or the end of the file follows it.
private func findFrame(source: *ByteSource, start: u64)->u64 fail
{
    let fileBytes = source.size()
    var offset    = start
    while fileBytes - offset >= 7
    {
        try source.seek(offset)
        let bytes = try source.peek(Math.min(HeaderBytes, fileBytes - offset))
        var scan  = 0_u64
        while scan < bytes.count and bytes[scan] != 0xFF
        {
            scan += 1
        }

        if scan
        {
            offset += scan
            continue
        }

        let header = catch readAdtsHeader(bytes) orelse AdtsHeader{}
        var left   = fileBytes - offset
        if header.frameBytes and header.frameBytes <= left
        {
            left -= header.frameBytes
            if left < 7
            {
                return offset
            }

            try source.seek(offset + header.frameBytes)
            let after = try source.peek(Math.min(HeaderBytes, left))
            let next  = catch readAdtsHeader(after) orelse AdtsHeader{}
            if (next.sampleRate == header.sampleRate and next.channels == header.channels) or
               after[until 3] == cast([..] const u8, "TAG") or
               after[until 3] == cast([..] const u8, "ID3")
            {
                return offset
            }
        }

        offset += 1
    }

    return fileBytes
}

// Opens a native ADTS file as a streamed packet sound.
//
// The audio stays in the file: opening walks the frame headers to build the packet index every
// voice then reads through. Each packet starts past the transport header, which is what the
// codec expects and what a container would have stripped for it. Joined recordings leave tags
// between frames, and a recording taken from a broadcast can start inside one.
internal func openFile(path: string)->SoundFile fail
{
    var source    = try ByteSource.openFile(path)
    let fileBytes = source.size()
    if fileBytes < 7
    {
        fail InvalidFormatError{"file carries no ADTS frame"}
    }

    var packets:    Array!{SoundPacket}
    var config:     Array!{u8}
    var byteOffset   = 0_u64
    var totalFrames  = 0_u64
    var sampleRate   = 0_u32
    var channelCount = 0_u32
    var channelIndex = 0_u32
    var windowStart  = 0_u64
    var window:     [..] const u8 = []
    var incomplete: bool

    for
    {
        if fileBytes - byteOffset < 7
        {
            break
        }

        let length = Math.min(HeaderBytes, fileBytes - byteOffset)
        if byteOffset - windowStart + length > window.count
        {
            windowStart = byteOffset
            try source.seek(windowStart)
            window = try source.peek(length)
        }

        let offset = byteOffset - windowStart
        let bytes  = window[offset until offset + length]
        if not hasSyncWord(bytes)
        {
            let tagEnd = try Mp3.skipMetadata(ref source, byteOffset)
            byteOffset = tagEnd != byteOffset ? tagEnd : try findFrame(ref source, byteOffset + 1)
            window     = []
            continue
        }

        let header = try readAdtsHeader(bytes)
        if header.blocks != 1
        {
            fail UnsupportedFormatError{"ADTS frames with multiple raw data blocks are not supported"}
        }

        if header.frameBytes > fileBytes - byteOffset
        {
            incomplete = true
            break
        }

        if not packets.count
        {
            sampleRate   = header.sampleRate
            channelIndex = header.channelIndex
            if channelIndex
            {
                channelCount = header.channels
                config       = lowComplexityConfig(header.rateIndex, header.channelIndex)
            }
        }
        else if header.sampleRate != sampleRate or header.channelIndex != channelIndex
        {
            incomplete = true
            break
        }

        if header.frameBytes > Swag.U32.Max
        {
            fail InvalidFormatError{"ADTS frame is larger than a packet may be"}
        }

        // Not all frames repeat the program configuration. The decoder needs the first one from the start.
        if not channelCount
        {
            try source.seek(byteOffset)
            window      = try source.peek(Math.min(ProgramProbeBytes, header.frameBytes))
            windowStart = byteOffset
            let found = try frameConfig(header, window)
            if found.coreChannels()
            {
                channelCount = found.coreChannels()
                config       = found.toRecord()
            }
        }

        // The transport header belongs to the file, not to the access unit: the codec is handed
        // the raw audio the same way a container hands it over.
        let payload = header.frameBytes - header.headerBytes
        if not payload
        {
            fail InvalidFormatError{"ADTS frame carries no audio"}
        }

        packets.add(SoundPacket{byteOffset + header.headerBytes, cast(u32, payload), header.blocks * 1024})
        let frameCount = cast(u64, header.blocks) * 1024
        if totalFrames > Swag.U64.Max - frameCount
        {
            fail OverflowError{"ADTS stream sample count overflows"}
        }

        totalFrames += frameCount
        byteOffset  += header.frameBytes
    }

    if not packets.count
    {
        fail InvalidFormatError{"file carries no ADTS frame"}
    }

    if not channelCount
    {
        fail InvalidFormatError{"ADTS stream does not describe its channels"}
    }

    source.close()
    var result = try SoundFile.openPacketStream(path,
                                                .AacLc,
                                                sampleRate,
                                                channelCount,
                                                totalFrames,
                                                packets.toSlice(),
                                                config.toSlice())
    result.incomplete = incomplete
    return result
}
