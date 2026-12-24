//! Format: DTS Coherent Acoustics Core elementary streams.
//! Supported: Native `.dts` files containing consecutive 14- or 16-bit big- or little-endian core frames, and `.dtshd` files, whose chunks surround the same stream. The extension substreams after a frame are in its packet, and make one alone in a stream without a core.
//! Not supported: Transport wrappers, and writing.
//! Role: This file walks native DTS Core frames and builds the packet index used for streamed decoding.
//
#global namespace Dts
#global internal

using Core, Core.Errors

// Bytes the core frame header spans in its widest packing, fourteen bits per word, which is
// what the walk peeks at each frame.
private const HeaderBytes = 18_u64

// Chunks of a `.dtshd` file, whose sizes are eight bytes behind their names.
private const HeaderChunk     = "DTSHDHDR"
private const StreamChunk     = "STRMDATA"
private const ChunkHeaderSize = 16_u64

// Finds the DTS stream of a file: all of it, or the content of one chunk of a `.dtshd` file.
private func findStream(source: *ByteSource)->{start: u64, end: u64, isCut: bool} fail
{
    var offset  = 0_u64
    var isFirst = true
    while source.size() - offset >= ChunkHeaderSize
    {
        var header: [ChunkHeaderSize] u8
        try source.seek(offset)
        try source.readExact(header)
        let name = cast(string, header[until 8])
        if isFirst and name != HeaderChunk
        {
            return {0, source.size(), false}
        }

        isFirst = false
        offset  += ChunkHeaderSize
        let size      = Math.readBigEndian!{u64}(header, 8)
        let available = source.size() - offset
        if name == StreamChunk
        {
            return {offset, offset + Math.min(size, available), size > available}
        }

        if size > available
        {
            break
        }

        offset += size
    }

    if isFirst
    {
        return {0, source.size(), false}
    }

    fail InvalidFormatError{"DTS-HD file has no stream"}
}

internal func matchesFileHeader(bytes: [..] const u8)->bool
{
    if bytes.count < 16
    {
        return false
    }

    if bytes[until 8] == cast([..] const u8, HeaderChunk)
    {
        return true
    }

    let info = catch frameInfo(bytes[until Math.min(HeaderBytes, bytes.count)]) { return false }
    return info.frameBytes > HeaderBytes
}

internal func openElementaryStream(path: string)->SoundFile fail
{
    var source    = try ByteSource.openFile(path)
    let stream    = try findStream(ref source)
    let fileBytes = stream.end

    var packets:        Array!{SoundPacket}
    var byteOffset   = stream.start
    var totalFrames  = 0_u64
    var sampleRate   = 0_u32
    var channelCount = 0_u32
    var speakerMask  = 0_u32
    var window:         [..] const u8 = []
    var windowStart:    u64
    var previousHeader: [HeaderBytes] u8
    var previousSize:   u64
    var info:           FrameInfo
    var isAlone      = false     // The stream has extension substreams without a core.
    var incomplete   = stream.isCut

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

        let extensionBytes = extensionSubstreamBytes(header)
        if extensionBytes
        {
            if extensionBytes > fileBytes - byteOffset
            {
                incomplete = true
                break
            }

            if not packets.count or isAlone
            {
                try source.seek(byteOffset)
                let whole = try source.peek(extensionBytes)
                info         = try extensionFrameInfo(whole[until extensionBytes])
                previousSize = 0
                window       = []
                windowStart  = byteOffset
            }

            // A substream completes the access unit of the core before it, or is one without a core.
            if packets.count and not isAlone
            {
                let packet = packets.backPtr()
                if packet.byteSize > Swag.U32.Max - extensionBytes
                {
                    fail InvalidFormatError{"DTS access unit is larger than a packet may be"}
                }

                packet.byteSize += cast(u32, extensionBytes)
                byteOffset      += extensionBytes
                continue
            }

            isAlone = true
        }
        // The last chunk size of a file can count the bytes that align the stream.
        else if byteOffset and packets.count and stream.start and not Math.readBigEndian!{u32}(header, 0)
        {
            byteOffset = fileBytes
            break
        }
        // Repeated core headers carry the same decoded dimensions and packet size.
        // Own the previous bytes so a window refill cannot invalidate the comparison.
        else if headerSize != previousSize or Memory.compare(header.buffer, ref previousHeader[0], headerSize) != 0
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
        fail InvalidFormatError{"file carries no DTS frame"}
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
