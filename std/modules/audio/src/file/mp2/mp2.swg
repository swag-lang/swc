//! Format: MPEG-1 and MPEG-2 Layer II sound file.
//! Supported: Native `.mp2` files: an ID3v2 prologue, then consecutive frames of one shape.
//! Not supported: Layer I, free-format streams, and writing.
//! Role: This file walks native Layer II frames and builds the packet index used for streamed decoding.
//
#global #[Swag.StrictSafety]
#global namespace Mp2
#global internal

using Core, Core.Errors

private const HeaderBytes = 4_u64

func matchesFileHeader(bytes: [..] const u8)->bool
{
    let start = Mp3.audioStart(bytes)
    if start >= bytes.count
    {
        return false
    }

    let first = catch readHeader(bytes[start until]) { return false }
    let end   = start + first.frameBytes
    if end >= bytes.count
    {
        return end == bytes.count
    }

    // Another frame right behind this one confirms it.
    let next = catch readHeader(bytes[end until]) { return false }
    return next.sampleRate == first.sampleRate and next.channels == first.channels
}

// Opens a native Layer II file as a streamed packet sound.
//
// What follows the last whole frame, such as an ID3v1 trailer or a cut frame, is not sound.
func openFile(path: string)->SoundFile fail
{
    var source = try ByteSource.openFile(path)
    var offset = try Mp3.skipMetadata(ref source)
    var packets:    Array!{SoundPacket}
    var sampleRate, channels: u32
    var incomplete: bool
    while offset < source.size() and source.size() - offset >= HeaderBytes
    {
        try source.seek(offset)
        let bytes  = try source.peek(HeaderBytes)
        let header = catch readHeader(bytes[until HeaderBytes]) { break }

        if header.frameBytes > source.size() - offset
        {
            incomplete = true
            break
        }

        if packets.isEmpty()
        {
            sampleRate = header.sampleRate
            channels   = header.channels
        }
        else if header.sampleRate != sampleRate or header.channels != channels
        {
            fail InvalidFormatError{"MPEG Layer II frame changes sample rate or channel count"}
        }

        packets.add(SoundPacket{offset, cast(u32, header.frameBytes), FrameSamples})
        offset += header.frameBytes
    }

    if packets.isEmpty()
    {
        fail InvalidFormatError{"file carries no MPEG Layer II frame"}
    }

    source.close()
    var result = try SoundFile.openPacketStream(path,
                                                .Mp2,
                                                sampleRate,
                                                channels,
                                                packets.count * FrameSamples,
                                                packets.toSlice(),
                                                [])
    result.incomplete = incomplete
    return result
}
