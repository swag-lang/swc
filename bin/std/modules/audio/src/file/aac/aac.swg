//! Format: MPEG-4 AAC in an Audio Data Transport Stream.
//! Supported: Native `.aac` files: ADTS frames of Low Complexity audio, with or without the frame checksum, indexed by walking their headers.
//! Not supported: Audio Data Interchange Format, profiles other than Low Complexity, and writing ADTS.
//! Role: This file owns ADTS traversal, the decoder configuration it implies, and the streamed packet sound it builds.
//
#global namespace Aac
#global internal

using Core, Core.Errors

// Bytes the longest ADTS header spans: seven, or nine with the frame checksum. The walk peeks
// at that many at each frame.
private const HeaderBytes = 9_u64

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

    result.channelIndex = (cast(u32, (bytes[2] & 1)) << 2) | (cast(u32, (bytes[3] >> 6)) & 3)
    if not result.channelIndex or result.channelIndex > 6
    {
        fail UnsupportedFormatError{"audio decoder supports AAC channel configurations 1 through 6"}
    }

    result.channels = result.channelIndex

    result.frameBytes = (cast(u64, (bytes[3] & 3)) << 11) | (cast(u64, bytes[4]) << 3) | (cast(u64, bytes[5]) >> 5)
    result.blocks     = (cast(u32, bytes[6]) & 3) + 1
    if result.frameBytes < result.headerBytes
    {
        fail InvalidFormatError{"ADTS frame is shorter than its own header"}
    }

    return result
}

// Describes one ADTS frame to a reader that finds it outside an `.aac` file.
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

    return {
        byteSize: cast(u32, header.frameBytes),
        headerSize: cast(u32, header.headerBytes),
        sampleFrames: 1024,
        sampleRate: header.sampleRate,
        channels: header.channels}
}

// Returns the configuration the packets of an ADTS stream need, read from one of its headers.
internal func elementaryConfig(bytes: [..] const u8)->Array!{u8} fail
{
    let header = try readAdtsHeader(bytes)
    return lowComplexityConfig(header.rateIndex, header.channelIndex)
}

internal func matchesFileHeader(bytes: [..] const u8)->bool
{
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

// Opens a native ADTS file as a streamed packet sound.
//
// The audio stays in the file: opening walks the frame headers to build the packet index every
// voice then reads through. Each packet starts past the transport header, which is what the
// codec expects and what a container would have stripped for it.
internal func openFile(path: string)->SoundFile fail
{
    var source    = try ByteSource.openFile(path)
    let fileBytes = source.size()
    if fileBytes < 7
    {
        fail InvalidFormatError{"file carries no ADTS frame"}
    }

    var packets: Array!{SoundPacket}
    var config:  Array!{u8}
    var byteOffset   = 0_u64
    var totalFrames  = 0_u64
    var sampleRate   = 0_u32
    var channelCount = 0_u32
    var windowStart  = 0_u64
    var window       = try source.peek(Math.min(HeaderBytes, fileBytes))

    for
    {
        if byteOffset > fileBytes
        {
            break
        }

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
        let header = try readAdtsHeader(window[offset until offset + length])
        if header.blocks != 1
        {
            fail UnsupportedFormatError{"ADTS frames with multiple raw data blocks are not supported"}
        }

        if header.frameBytes > fileBytes - byteOffset
        {
            break
        }

        if not packets.count
        {
            sampleRate   = header.sampleRate
            channelCount = header.channels
            config       = lowComplexityConfig(header.rateIndex, header.channelIndex)
        }
        else if header.sampleRate != sampleRate or header.channels != channelCount
        {
            break
        }

        if header.frameBytes > Swag.U32.Max
        {
            fail InvalidFormatError{"ADTS frame is larger than a packet may be"}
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

    source.close()
    return try SoundFile.openPacketStream(path,
                                          .AacLc,
                                          sampleRate,
                                          channelCount,
                                          totalFrames,
                                          packets.toSlice(),
                                          config.toSlice())
}
