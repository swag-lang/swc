//! Format: Dolby Digital (AC-3) and Dolby Digital Plus (E-AC-3) elementary streams.
//! Supported: Native `.ac3` and `.eac3` files: a sequence of sync frames, indexed by walking their headers, with the dependent substreams of their first program.
//! Not supported: Further programs, which are left out, transport-stream and IEC 61937 wrappers, and writing either format.
//! Role: This file owns native Dolby elementary stream traversal and the streamed packet sound it builds.
//
#global namespace Dolby
#global internal

using Core, Core.Errors

// Bytes the walk peeks at each frame: the sync frame fields both formats state their shape in.
private const HeaderBytes = 8_u64

// Bytes that a frame and its dependent substreams can have. There are eight of them at most.
private const MaxPacketBytes = 9 * 4096_u32

internal func matchesAc3FileHeader(bytes: [..] const u8)->bool => matchesFileHeader(bytes, ref ac3FrameInfo, enhanced: false)

internal func matchesEac3FileHeader(bytes: [..] const u8)->bool => matchesFileHeader(bytes, ref eac3FrameInfo, enhanced: true)

private func matchesFileHeader(bytes: [..] const u8,
                               readFrame: func([..] const u8)->FrameInfo fail,
                               enhanced: bool)->bool
{
    func hasIdentifier(header: [..] const u8, enhanced: bool)->bool
    {
        if header.count < HeaderBytes or header[0] != 0x0B or header[1] != 0x77
        {
            return false
        }

        let id = header[5] >> 3
        return enhanced ? id >= 11 and id <= 16 and (header[2] >> 6) == 0 : id <= 10
    }

    if not hasIdentifier(bytes, enhanced)
    {
        return false
    }

    let first = catch readFrame(bytes) { return false }
    if first.frameBytes < HeaderBytes or first.frameBytes >= bytes.count
    {
        return first.frameBytes >= HeaderBytes and first.frameBytes == bytes.count
    }

    var offset = first.frameBytes
    while offset + HeaderBytes <= bytes.count and isSideFrame(bytes[offset until])
    {
        offset += (catch eac3FrameInfo(bytes[offset until]) { return false }).frameBytes
    }

    if offset >= bytes.count
    {
        return true
    }

    let remaining = bytes[offset until]
    if not hasIdentifier(remaining, enhanced)
    {
        return false
    }

    let next = catch readFrame(remaining) { return false }
    return next.sampleRate == first.sampleRate and
           next.channels == first.channels and
           next.speakerMask == first.speakerMask
}

private func isEnhancedFrame(header: [..] const u8)->bool => header[5] >> 3 > 10

// Returns whether a frame belongs to a dependent substream or to another program than the first.
private func isSideFrame(header: [..] const u8)->bool => header[0] == 0x0B and
                                                         header[1] == 0x77 and
                                                         isEnhancedFrame(header) and
                                                         ((header[2] >> 6) == 1 or (header[2] & 0x38) != 0)

// Returns whether a side frame is a substream of another program than the first.
private func startsOtherProgram(header: [..] const u8)->bool => (header[2] >> 6) != 1

// Reads the shape of the frame at `header`, whose identifier tells its format.
private func readFrameInfo(header: [..] const u8)->FrameInfo fail => isEnhancedFrame(header) ? try eac3FrameInfo(header) : try ac3FrameInfo(header)

// Finds the next frame at or after `start`, or returns the size of the file when none is left.
//
// The sync word also occurs inside coded audio: a frame counts only when another one, or the end
// of the file, follows it.
private func findFrame(source: *ByteSource, start: u64)->u64 fail
{
    let fileBytes = source.size()
    var offset    = start
    while fileBytes - offset >= HeaderBytes
    {
        try source.seek(offset)
        let bytes = try source.peek(HeaderBytes)
        var scan  = 0_u64
        while scan < bytes.count and bytes[scan] != 0x0B
        {
            scan += 1
        }

        if scan
        {
            offset += scan
            continue
        }

        let info = catch readFrameInfo(bytes) orelse FrameInfo{}
        var left = fileBytes - offset
        if info.frameBytes >= HeaderBytes and info.frameBytes <= left
        {
            left -= info.frameBytes
            if left < HeaderBytes
            {
                return offset
            }

            try source.seek(offset + info.frameBytes)
            let next = catch readFrameInfo(try source.peek(HeaderBytes)) orelse FrameInfo{}
            if next.frameBytes
            {
                return offset
            }
        }

        offset += 1
    }

    return fileBytes
}

// Opens a native AC-3 or E-AC-3 elementary stream as a streamed packet sound.
//
// The two formats share a sync word, and the first frame tells which one the file holds: the core of
// an E-AC-3 stream can be AC-3. A recording taken from a broadcast can start inside a frame. A stream
// that needs a coding tool the decoder lacks is refused here rather than while it plays.
//
// The dependent substreams of a frame belong to its packet, and the sound has their channels too.
internal func openElementaryStream(path: string)->SoundFile fail
{
    var source    = try ByteSource.openFile(path)
    let fileBytes = source.size()

    var packets:     Array!{SoundPacket}
    var window:      [..] const u8 = []
    var windowStart: u64
    var byteOffset   = 0_u64
    var totalFrames  = 0_u64
    var sampleRate   = 0_u32
    var channelCount = 0_u32
    var speakerMask  = 0_u32
    var incomplete   = false
    var enhanced     = false
    var isLayered    = false     // The dependent substreams play.
    var isAttached   = false     // A dependent substream that comes next extends the last packet.

    for
    {
        if byteOffset > fileBytes
        {
            fail InvalidFormatError{"Dolby frame offset exceeds the file size"}
        }

        if byteOffset == fileBytes
        {
            break
        }

        let remainingBytes = fileBytes - byteOffset
        if remainingBytes < HeaderBytes
        {
            incomplete = true
            break
        }

        if byteOffset - windowStart + HeaderBytes > window.count
        {
            try source.seek(byteOffset)
            window      = try source.peek(HeaderBytes)
            windowStart = byteOffset
        }

        let header = byteOffset - windowStart
        let probe  = window[header until header + HeaderBytes]
        if probe[0] != 0x0B or probe[1] != 0x77
        {
            isAttached = false
            byteOffset = try findFrame(ref source, byteOffset + 1)
            window     = []
            continue
        }

        let info = try readFrameInfo(probe)
        if info.frameBytes < HeaderBytes
        {
            fail InvalidFormatError{"Dolby sync frame has an invalid size"}
        }

        if info.frameBytes > remainingBytes
        {
            incomplete = true
            break
        }

        if isSideFrame(probe)
        {
            isAttached = isAttached and
                         not startsOtherProgram(probe) and
                         packets.back().byteSize + info.frameBytes <= MaxPacketBytes
            if isAttached and not isLayered and packets.count <= ProbedPackets
            {
                // The first of them decides whether the decoder can place the channels.
                let packet = packets.back()
                let whole  = SoundPacket{packet.sourceOffset, packet.byteSize + cast(u32, info.frameBytes), packet.sampleFrameCount}
                isLayered = AccessUnit.findLayered(ref source, [whole]).layerCount != 0
                window    = []
            }

            if isAttached and isLayered
            {
                packets.backPtr().byteSize += cast(u32, info.frameBytes)
            }

            byteOffset += info.frameBytes
            continue
        }

        if not packets.count
        {
            enhanced     = isEnhancedFrame(probe)
            sampleRate   = info.sampleRate
            channelCount = info.channels
            speakerMask  = info.speakerMask
        }
        else if isEnhancedFrame(probe) != enhanced or
                info.sampleRate != sampleRate or
                info.channels != channelCount or
                info.speakerMask != speakerMask
        {
            fail InvalidFormatError{"Dolby elementary stream changes shape between sync frames"}
        }

        if enhanced
        {
            if byteOffset - windowStart + info.frameBytes > window.count
            {
                try source.seek(byteOffset)
                window      = try source.peek(info.frameBytes)
                windowStart = byteOffset
            }

            let frame = byteOffset - windowStart
            try checkEac3Tools(window[frame until frame + info.frameBytes])
        }

        packets.add(SoundPacket{byteOffset, cast(u32, info.frameBytes), info.frames})
        isAttached = true
        let frameCount = cast(u64, info.frames)
        if totalFrames > Swag.U64.Max - frameCount
        {
            fail OverflowError{"Dolby stream sample count overflows"}
        }

        totalFrames += frameCount
        byteOffset  += info.frameBytes
    }

    if not packets.count
    {
        fail InvalidFormatError{"file carries no Dolby sync frame"}
    }

    source.close()
    var config: Array!{u8}
    var result = try SoundFile.openPacketStream(path,
                                                enhanced or isLayered ? SoundFileEncoding.Eac3 : SoundFileEncoding.Ac3,
                                                sampleRate,
                                                channelCount,
                                                totalFrames,
                                                packets.toSlice(),
                                                config.toSlice(),
                                                {speakerMask: speakerMask})
    result.incomplete = incomplete
    return result
}
