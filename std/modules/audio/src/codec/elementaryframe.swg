//! Format: Frames of elementary sound streams.
//! Supported: Finding and confirming the self-delimited frames of AAC, AC-3, E-AC-3, DTS Core, and MPEG Layers II and III, and reading the speakers of a packet.
//! Not supported: Encodings without self-delimited frames, and decoding.
//! Role: This file owns what a demultiplexer needs to synchronize with a sound stream that has no packet table.
//
#global #[Swag.StrictSafety]
#global public

using Core

// The bytes every frame of an encoding starts with, and the bits that count in the second one.
private func syncBytes(encoding: SoundFileEncoding)->struct { first, second, mask: u8 }
{
    switch encoding
    {
    case .AacLc:     return {0xFF, 0xF0, 0xF6}
    case .AacLatm:   return {0x56, 0xE0, 0xE0}
    case .Mp3, .Mp2: return {0xFF, 0xE0, 0xE0}
    case .Dts:       return {0x7F, 0xFE, 0xFF}
    default:         return {0x0B, 0x77, 0xFF}
    }
}

// Reports whether `bytes` can start with a frame of `encoding`, from its synchronization bytes alone.
//
// Other data shows these bytes by accident: [[Audio.elementaryFrame]] checks the header, and
// [[Audio.continuesElementaryStream]] what comes after the frame. DTS frames are recognized in their
// 16-bit big-endian form, which transport streams carry, and so are the extension substreams of DTS-HD.
func startsLikeElementaryFrame(encoding: SoundFileEncoding, bytes: [..] const u8)->bool
{
    // An extension substream of DTS-HD can have a sound without a core.
    if encoding == .Dts and bytes.count and bytes[0] == 0x64
    {
        return bytes.count < 2 or bytes[1] == 0x58
    }

    let sync = syncBytes(encoding)
    return bytes.count != 0 and
           bytes[0] == sync.first and
           (bytes.count < 2 or (bytes[1] & sync.mask) == sync.second)
}

// Returns the offset of the first byte of `bytes` that can start a frame of `encoding`, or the
// number of bytes when there is none.
//
// Only the first synchronization byte is compared, so [[Audio.startsLikeElementaryFrame]] can still
// refuse the place.
func findElementaryFrameStart(encoding: SoundFileEncoding, bytes: [..] const u8)->u64
{
    let found = Math.min(Slice.findLinear(bytes, syncBytes(encoding).first), bytes.count)
    return encoding == .Dts ? Math.min(Slice.findLinear(bytes[until found], 0x64), found) : found
}

// Reports whether `bytes`, which come right after `frame` in a stream of `encoding`, continue that stream.
//
// They do when another frame of the same sample rate and channel count starts there, or the lossless
// extension that follows a core frame of DTS-HD.
func continuesElementaryStream(encoding: SoundFileEncoding, frame: ElementaryFrame, bytes: [..] const u8)->bool
{
    const DtsExtensionSync = 0x6458_2025_u32
    if encoding == .Dts and
       bytes.count >= 4 and
       Math.make32(bytes[0], bytes[1], bytes[2], bytes[3]) == DtsExtensionSync
    {
        return true
    }

    let next = catch elementaryFrame(encoding, bytes) orelse {}
    return next.byteSize != 0 and
           (not next.sampleFrames or
            not frame.sampleFrames or
            not next.sampleRate or
            not frame.sampleRate or
            (next.sampleRate == frame.sampleRate and next.channels == frame.channels))
}

// Returns the WAVE speaker mask a packet of `encoding` states, or zero when it states none.
//
// AC-3, E-AC-3, and DTS packets state their speakers. Every other encoding does so in its decoder
// configuration, or not at all, and so does a packet whose header cannot be read. The first
// [[Audio.ElementaryFrameHeaderBytes]] bytes of the packet are enough.
func packetSpeakerMask(encoding: SoundFileEncoding, packet: [..] const u8)->u32
{
    const BackSpeakers = 0x0030_u32
    const SideSpeakers = 0x0600_u32
    switch encoding
    {
    case .Ac3, .Eac3, .Dts:
        let mask = (catch elementaryFrame(encoding, packet) orelse {}).speakerMask

        // Dolby places the surround pair of five channels at the sides. The masks a sound gets from its
        // channel count place it at the back, and one layout keeps one mask whatever container has it.
        return (mask & SideSpeakers) != 0 and (mask & BackSpeakers) == 0 ? (mask & ~SideSpeakers) | BackSpeakers : mask

    default:
        return 0
    }
}
