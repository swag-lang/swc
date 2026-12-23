//! Format: DTS Coherent Acoustics Core elementary streams.
//! Supported: Native `.dts` files containing consecutive 14- or 16-bit big- or little-endian core frames.
//! Not supported: DTS extension substreams, transport wrappers, and writing.
//! Role: This file walks native DTS Core frames and builds the packet index used for streamed decoding.
//
#global namespace Dts
#global internal

using Core, Core.Errors

// Bytes the core frame header spans in its widest packing, fourteen bits per word, which is
// what the walk peeks at each frame.
private const HeaderBytes = 18_u64

internal func matchesFileHeader(bytes: [..] const u8)->bool
{
    if bytes.count < 16
    {
        return false
    }

    let info = catch frameInfo(bytes[until Math.min(HeaderBytes, bytes.count)]) { return false }
    return info.frameBytes > HeaderBytes
}

internal func openElementaryStream(path: string)->SoundFile fail
{
    var source    = try ByteSource.openFile(path)
    let fileBytes = source.size()

    var packets:        Array!{SoundPacket}
    var byteOffset   = 0_u64
    var totalFrames  = 0_u64
    var sampleRate   = 0_u32
    var channelCount = 0_u32
    var speakerMask  = 0_u32
    var window:         [..] const u8 = []
    var windowStart:    u64
    var previousHeader: [HeaderBytes] u8
    var previousSize:   u64
    var info:           FrameInfo
    var incomplete:     bool

    for
    {
        if byteOffset >= fileBytes
        {
            break
        }

        if fileBytes - byteOffset < 16
        {
            incomplete = true
            break
        }

        // Walk the borrowed read-ahead window until a header crosses its end.
        let headerSize = Math.min(HeaderBytes, fileBytes - byteOffset)
        if byteOffset - windowStart + headerSize > window.count
        {
            try source.seek(byteOffset)
            window      = try source.peek(headerSize)
            windowStart = byteOffset
        }

        let headerOffset = byteOffset - windowStart
        let header       = window[headerOffset until headerOffset + headerSize]

        // Repeated core headers carry the same decoded dimensions and packet size.
        // Own the previous bytes so a window refill cannot invalidate the comparison.
        if headerSize != previousSize or Memory.compare(header.buffer, ref previousHeader[0], headerSize) != 0
        {
            info = try frameInfo(header)
            Memory.copy(ref previousHeader[0], header.buffer, headerSize)
            previousSize = headerSize
        }

        if not info.frameBytes
        {
            break
        }

        if info.frameBytes > fileBytes - byteOffset
        {
            incomplete = true
            break
        }

        if not packets.count
        {
            sampleRate   = info.sampleRate
            channelCount = info.channels
            speakerMask  = info.speakerMask
        }
        else if info.sampleRate != sampleRate or
                info.channels != channelCount or
                info.speakerMask != speakerMask
        {
            break
        }

        if info.frameBytes > Swag.U32.Max
        {
            fail InvalidFormatError{"DTS core frame is larger than a packet may be"}
        }

        packets.add(SoundPacket{byteOffset, cast(u32, info.frameBytes), info.frames})
        let frameCount = cast(u64, info.frames)
        if totalFrames > Swag.U64.Max - frameCount
        {
            fail OverflowError{"DTS stream sample count overflows"}
        }

        totalFrames += frameCount
        byteOffset  += info.frameBytes
    }

    if not packets.count
    {
        fail InvalidFormatError{"file carries no DTS core frame"}
    }

    if byteOffset != fileBytes and not incomplete
    {
        fail InvalidFormatError{"DTS elementary stream ends between core frames"}
    }

    source.close()
    var config: Array!{u8}
    var result = try SoundFile.openPacketStream(path,
                                                .Dts,
                                                sampleRate,
                                                channelCount,
                                                totalFrames,
                                                packets.toSlice(),
                                                config.toSlice(),
                                                {speakerMask: speakerMask})
    result.incomplete = incomplete
    return result
}
