//! Format: AC-3 and DTS frames in the samples of a PCM16 stereo WAVE file.
//! Supported: IEC 61937 bursts of AC-3 and DTS types I to III, and the bare DTS Core frames of a DTS music disc, both in little-endian words.
//! Not supported: E-AC-3, DTS-HD, AAC and MPEG bursts, which play as the PCM that the file states.
//! Role: This file tells coded frames from sound and indexes them as packets.
//
#global #[Swag.StrictSafety]
#global namespace Wav
#global internal

using Core, Core.Errors

// A disc or a recorder of a digital output stores a coded frame in the place of the samples that it
// decodes to, and leaves the rest of that place empty.
private const BytesPerFrame = 4_u64

// The two sync words, the data type, and the size of what follows.
private const BurstHeaderBytes = 8_u64

// A burst header and the longest frame header after it.
private const ProbeBytes = 32_u64

// The first frame is looked for in this much of the sound. A disc track can start in the middle of one.
private const SearchBytes = ByteSource.WindowSize

// One coded frame and what its header states. `frames` is zero where there is none.
private struct CodedFrame
{
    encoding:     SoundFileEncoding
    payloadStart: u64     // Bytes of the burst header in front.
    payloadBytes: u64
    sampleRate:   u32
    channels:     u32
    speakerMask:  u32
    frames:       u32
}

private impl CodedFrame
{
    // Reads the frame that starts with `bytes`.
    func read(bytes: [..] const u8)->CodedFrame
    {
        if bytes.count < ProbeBytes
        {
            return {}
        }

        var result: #returntype
        var type = 0_u8
        if Math.readLittleEndian!{u32}(bytes, 0) == 0x4E1F_F872
        {
            type = bytes[4] & 0x1F
            result.payloadStart = BurstHeaderBytes
        }

        let payload = bytes[result.payloadStart until ProbeBytes]
        switch type
        {
        case 1:
            var header: [BurstHeaderBytes] u8
            for index in header.count
            {
                header[index] = payload[index ^ 1]
            }

            let info = catch Dolby.ac3FrameInfo(header) { return {} }
            result.encoding     = .Ac3
            result.payloadBytes = info.frameBytes
            result.sampleRate   = info.sampleRate
            result.channels     = info.channels
            result.speakerMask  = info.speakerMask
            result.frames       = info.frames

        case 0, 11, 12, 13:

            // Sixteen or fourteen bits of the stream in each word.
            let word = Math.readLittleEndian!{u16}(payload, 0)
            if word != 0x7FFE and word != 0x1FFF
            {
                return {}
            }

            let info = catch Dts.frameInfo(payload) { return {} }
            result.encoding     = .Dts
            result.payloadBytes = info.frameBytes
            result.sampleRate   = info.sampleRate
            result.channels     = info.channels
            result.speakerMask  = info.speakerMask
            result.frames       = info.frames

        default:
            return {}
        }

        if not result.payloadBytes or result.payloadStart + result.payloadBytes > result.storedBytes()
        {
            return {}
        }

        return result
    }

    // Returns the size of the samples the frame stands for.
    mtd const storedBytes()->u64 => .frames * BytesPerFrame

    mtd const hasShapeOf(other: CodedFrame)->bool
    {
        return .encoding == other.encoding and
               .sampleRate == other.sampleRate and
               .channels == other.channels and
               .speakerMask == other.speakerMask
    }
}

private func readFrameAt(source: *ByteSource, offset, end: u64)->CodedFrame fail
{
    if end - offset < ProbeBytes
    {
        return {}
    }

    try source.seek(offset)
    return CodedFrame.read(try source.peek(ProbeBytes))
}

// Finds the first coded frame at or after `offset` and before `limit`, or returns `limit`.
//
// A word of the sound can look like a sync word. A frame counts only when another one of the same shape
// follows it.
private func findFrame(source: *ByteSource, start, limit, end: u64)->u64 fail
{
    var offset = start
    while offset < limit and end - offset >= ProbeBytes
    {
        try source.seek(offset)
        let window = try source.peek(ProbeBytes)
        var at     = 0_u64
        while at + ProbeBytes <= window.count and offset + at < limit
        {
            let word = Math.readLittleEndian!{u16}(window, at)
            if word == 0xF872 or word == 0x7FFE or word == 0x1FFF
            {
                break
            }

            at += 2
        }

        offset += at
        if at + ProbeBytes > window.count or offset >= limit
        {
            continue
        }

        let frame = CodedFrame.read(window[at until])
        if frame.frames and frame.storedBytes() < end - offset
        {
            let next = try readFrameAt(source, offset + frame.storedBytes(), end)
            if next.frames and next.hasShapeOf(frame)
            {
                return offset
            }
        }

        offset += 2
    }

    return limit
}

// Opens the coded frames that a PCM16 stereo `data` chunk holds in place of samples.
//
// Returns false for a chunk that holds sound, and leaves `result` alone. A place without a frame is
// silent when more of them follow, and the sound ends where their shape changes.
func tryOpenCodedFrames(path: string, dataOffset, dataSize: u64, result: *SoundFile)->bool fail
    where ends result
{
    var source = try ByteSource.openFile(path)
    let end    = dataOffset + dataSize
    let limit  = Math.min(end, dataOffset + SearchBytes)
    var offset = try findFrame(ref source, dataOffset, limit, end)
    if offset == limit
    {
        return false
    }

    let shape = try readFrameAt(ref source, offset, end)
    var packets:     Array!{SoundPacket}
    var totalFrames: u64
    var incomplete:  bool
    while offset < end
    {
        let frame = try readFrameAt(ref source, offset, end)
        if not frame.frames
        {
            let next         = try findFrame(ref source, offset, end, end)
            let silentFrames = (next - offset) / BytesPerFrame
            if next == end or silentFrames > Swag.U32.Max
            {
                incomplete = next != end
                break
            }

            if silentFrames
            {
                packets.add({sampleFrameCount: cast(u32, silentFrames)})
                totalFrames += silentFrames
            }

            offset = next
            continue
        }

        if not frame.hasShapeOf(shape) or frame.payloadStart + frame.payloadBytes > end - offset
        {
            incomplete = true
            break
        }

        packets.add({offset + frame.payloadStart, cast(u32, frame.payloadBytes), frame.frames})
        totalFrames += frame.frames
        offset      += Math.min(frame.storedBytes(), end - offset)
    }

    source.close()
    deref result = try SoundFile.openPacketStream(path,
                                                  shape.encoding,
                                                  shape.sampleRate,
                                                  shape.channels,
                                                  totalFrames,
                                                  packets.toSlice(),
                                                  [],
                                                  {speakerMask: shape.speakerMask})
    result.incomplete = incomplete
    return true
}
