//! Format: MPEG-1, MPEG-2, and MPEG-2.5 Layer III sound file.
//! Supported: Native `.mp3` files: ID3v2 prologues, an encoder information frame, the LAME encoder delay, and a frame index built by walking the frame headers.
//! Not supported: Free-format streams, ID3v1 trailers as metadata, and writing MP3.
//! Role: This file owns native MP3 file traversal and the streamed packet sound it builds.
//
#global #[Swag.StrictSafety]
#global namespace Mp3
#global internal

using Core, Core.Errors

// The delay a Layer III decoder adds on its own, before any encoder delay.
//
// The filter bank looks back over blocks that did not exist when the stream started, so its first
// 529 samples belong to no input sample. Every player drops them, which is what makes two players
// line up on the same file.
const DecoderDelay = 529_u64

// Bytes a frame header spans, which is what the walk peeks at each frame.
private const HeaderBytes = 4_u64

// Returns where the audio starts, past any ID3v2 prologue at `start`. Some writers leave several.
func skipMetadata(source: *ByteSource, start = 0_u64)->u64 fail
    where ends source.window
{
    let fileBytes = source.size()
    var offset    = start
    while fileBytes - offset >= 10
    {
        try source.seek(offset)
        let tagBytes = tagSize(try source.peek(10))
        if not tagBytes
        {
            break
        }

        offset += Math.min(tagBytes, fileBytes - offset)
    }

    return offset
}

// Returns where the audio starts in the first bytes of a file, which can be past them.
func audioStart(bytes: [..] const u8)->u64
{
    var offset = 0_u64
    while offset < bytes.count
    {
        let tagBytes = tagSize(bytes[offset until])
        if not tagBytes
        {
            break
        }

        offset += tagBytes
    }

    return offset
}

// Returns the size of the ID3v2 tag that starts with `header`, or zero when there is none.
private func tagSize(header: [..] const u8)->u64
{
    if header.count < 10 or header[0] != 'I' or header[1] != 'D' or header[2] != '3'
    {
        return 0
    }

    // The length is four groups of seven bits, most significant first, and excludes the header.
    var length = 0_u64
    for index in 4_u64
    {
        length = (length << 7) | cast(u64, (header[6 + index] & 0x7F))
    }

    // A footer, when the flags announce one, adds ten bytes more.
    if (header[5] & 0x10) != 0
    {
        length += 10
    }

    return 10 + length
}

internal func matchesFileHeader(bytes: [..] const u8)->bool
{
    let start = audioStart(bytes)
    if start >= bytes.count or bytes.count - start < HeaderBytes or bytes[start] != 0xFF
    {
        return false
    }

    let first = catch readHeader(bytes[start until]) { return false }
    let end   = start + first.frameBytes
    if end >= bytes.count
    {
        return end == bytes.count
    }

    let next = catch readHeader(bytes[end until]) { return false }
    return next.sampleRate == first.sampleRate and next.channels == first.channels
}

// What the encoder wrote about its own stream, when it wrote anything.
private struct EncoderInfo
{
    isHeaderFrame: bool     // The first frame carries the tag and decodes to silence.
    delayFrames:   u64      // Priming the encoder added and a player drops.
    paddingFrames: u64      // LAME's padding field, including the decoder synthesis delay.
    packetCount:   u64      // Audio frames the tag declares, or zero when it does not count them.
}

// Reads the Xing or Info tag a first frame may carry, clause-free and encoder-specific.
private func readEncoderInfo(frame: [..] const u8, header: *const FrameHeader)->EncoderInfo
{
    var result: #returntype

    // A protected frame places its CRC word between the header and side information.
    let tagOffset = header.sideInfoBytes + 4 + (header.hasCrc ? 2_u64 : 0)
    if tagOffset + 8 > frame.count
    {
        return result
    }

    let isXing = frame[tagOffset] == 'X' and
                 frame[tagOffset + 1] == 'i' and
                 frame[tagOffset + 2] == 'n' and
                 frame[tagOffset + 3] == 'g'
    let isInfo = frame[tagOffset] == 'I' and
                 frame[tagOffset + 1] == 'n' and
                 frame[tagOffset + 2] == 'f' and
                 frame[tagOffset + 3] == 'o'
    if not isXing and not isInfo
    {
        return result
    }

    result.isHeaderFrame = true
    if tagOffset + 12 <= frame.count and (frame[tagOffset + 7] & 1) != 0
    {
        let count = frame[tagOffset + 8 until]
        result.packetCount = Math.make32(count[0], count[1], count[2], count[3])
    }

    // The LAME extension follows the tag at a fixed distance and states the priming.
    let extensionOffset = tagOffset + 120
    if extensionOffset + 24 > frame.count
    {
        return result
    }

    let encoderDelay = (cast(u64, frame[extensionOffset + 0x15]) << 4) |
                       (cast(u64, frame[extensionOffset + 0x16]) >> 4)
    let encoderPadding = ((cast(u64, frame[extensionOffset + 0x16]) & 0x0F) << 8) |
                         cast(u64, frame[extensionOffset + 0x17])
    if encoderDelay
    {
        result.delayFrames = encoderDelay + DecoderDelay
    }

    result.paddingFrames = encoderPadding

    return result
}

// Walks the frames of a file and records where each one starts and how long it plays.
//
// Only the read window of the source is held at a time, so indexing a long recording costs its
// index and not its audio. `cut` tells whether the file ends inside a frame, which is left out.
private func readFrameIndex(source: *ByteSource,
                            audioOffset: u64,
                            packets: *Array!{SoundPacket},
                            encoderInfo: *EncoderInfo,
                            firstHeader: *FrameHeader,
                            cut: *bool)->u64 fail
    where ends source.window
    where ends packets
{
    var found:    Array!{SoundPacket}
    let fileBytes     = source.size()
    var byteOffset    = audioOffset
    var totalFrames   = 0_u64
    var hasFirstFrame = false
    var skippedJunk   = false
    var previousKey   = 0_u32
    var previous: FrameHeader
    var windowStart   = audioOffset
    try source.seek(windowStart)
    var window = try source.peek(Math.min(HeaderBytes, fileBytes - windowStart))

    for
    {
        if byteOffset > fileBytes
        {
            break
        }

        if fileBytes - byteOffset < HeaderBytes
        {
            break
        }

        if byteOffset - windowStart + HeaderBytes > window.count
        {
            windowStart = byteOffset
            try source.seek(windowStart)
            window = try source.peek(HeaderBytes)
        }

        let offset = byteOffset - windowStart
        let bytes  = window[offset until offset + HeaderBytes]

        // A run often repeats the header fields used by the index.
        // Packet padding changes the length by a byte and is applied separately.
        // Copyright, original, emphasis and private bits are outside the shape.
        let word = Math.readLittleEndian!{u32}(bytes, 0)
        let key  = word & 0xF0FC_FFFF
        var header: FrameHeader
        if key and key == previousKey
        {
            header = previous
            header.frameBytes += (word >> 17) & 1
        }
        else
        {
            header = catch readHeader(bytes)
            {
                // Resynchronize within this window without parsing non-marker bytes.
                skippedJunk = true
                var scan = offset + 1
                let end  = window.count - HeaderBytes + 1
                while scan < end and window[scan] != 0xFF
                {
                    scan += 1
                }

                byteOffset = windowStart + scan
                continue
            }

            previousKey         = key
            previous            = header
            previous.frameBytes -= (word >> 17) & 1
        }

        if header.frameBytes > fileBytes - byteOffset
        {
            // Bytes found while looking for a frame again can pass for a header.
            deref cut = not skippedJunk
            break
        }

        if not hasFirstFrame
        {
            hasFirstFrame     = true
            deref firstHeader = header
            if offset + header.frameBytes > window.count
            {
                windowStart = byteOffset
                try source.seek(windowStart)
                window = try source.peek(header.frameBytes)
            }

            let frameOffset = byteOffset - windowStart
            deref encoderInfo = readEncoderInfo(window[frameOffset until frameOffset + header.frameBytes], ref header)
            if encoderInfo.isHeaderFrame
            {
                // The tag frame decodes to silence and belongs to no sample.
                byteOffset  += header.frameBytes
                skippedJunk = false
                continue
            }
        }
        else if header.sampleRate != firstHeader.sampleRate or header.channels != firstHeader.channels
        {
            fail InvalidFormatError{"MP3 frame changes sample rate or channel count"}
        }

        if header.frameBytes > Swag.U32.Max
        {
            fail InvalidFormatError{"MP3 frame is larger than a packet may be"}
        }

        found.add(SoundPacket{byteOffset, cast(u32, header.frameBytes), header.frameSamples})
        let frameCount = cast(u64, header.frameSamples)
        if totalFrames > Swag.U64.Max - frameCount
        {
            fail OverflowError{"MP3 stream sample count overflows"}
        }

        totalFrames += frameCount
        byteOffset  += header.frameBytes
        skippedJunk = false
    }

    if not hasFirstFrame
    {
        fail InvalidFormatError{"file carries no MP3 frame"}
    }

    deref packets = #move found
    return totalFrames
}

// Opens a native MP3 file as a streamed packet sound.
//
// The audio stays in the file: opening walks the frame headers to build the packet index every
// voice then reads through, exactly as a container reader does for a Layer III track it carries.
internal func openFile(path: string)->SoundFile fail
{
    var source      = try ByteSource.openFile(path)
    let audioOffset = try skipMetadata(ref source)

    var packets:     Array!{SoundPacket}
    var encoderInfo: EncoderInfo
    var firstHeader: FrameHeader
    var cut:         bool
    let totalFrames = try readFrameIndex(ref source, audioOffset, ref packets, ref encoderInfo, ref firstHeader, ref cut)
    if not packets.count
    {
        fail InvalidFormatError{"MP3 file carries no audio frame"}
    }

    // A file with no encoder tag still has the decoder's own priming to drop.
    var trimFrames = encoderInfo.delayFrames
    if not trimFrames and encoderInfo.isHeaderFrame
    {
        trimFrames = DecoderDelay
    }

    if trimFrames >= totalFrames
    {
        trimFrames = 0
    }

    // Some encoders count the information frame itself, so one missing frame proves nothing.
    let incomplete = cut or encoderInfo.packetCount > packets.count + 1

    // LAME's end padding includes the decoder's 529-sample synthesis delay. Remove that
    // baseline before exposing the padding that belongs to the audio stream. A file that is cut
    // lost its end, and the padding with it.
    var paddingFrames = incomplete ? 0 : encoderInfo.paddingFrames
    if paddingFrames > DecoderDelay
    {
        paddingFrames -= DecoderDelay
    }
    else
    {
        paddingFrames = 0
    }

    if paddingFrames >= totalFrames - trimFrames
    {
        paddingFrames = 0
    }

    // The padding can cover whole frames, which then hold nothing to play.
    var audibleEnd = totalFrames
    while paddingFrames >= packets.back().sampleFrameCount
    {
        let frameCount = cast(u64, packets.popBack().sampleFrameCount)
        paddingFrames -= frameCount
        audibleEnd    -= frameCount
    }

    let options = PacketStreamOptions{leadingTrimFrames: trimFrames,
                                      trailingTrimFrames: paddingFrames}
    source.close()
    var config: Array!{u8}
    var result = try SoundFile.openPacketStream(path,
                                                .Mp3,
                                                firstHeader.sampleRate,
                                                firstHeader.channels,
                                                audibleEnd,
                                                packets.toSlice(),
                                                config.toSlice(),
                                                options)
    result.incomplete = incomplete
    return result
}
