//! Format: MPEG-4 AAC in a low overhead audio stream (LOAS) of multiplex elements (LATM).
//! Supported: Native `.latm` and `.loas` files: synchronized elements of AAC Low Complexity, HE-AAC, Main, and LTP audio, indexed by walking their headers.
//! Not supported: Error-protected and unsynchronized streams, and writing LATM.
//! Role: This file finds the elements of a synchronized stream and builds the streamed packet sound of a file.
//
#global #[Swag.StrictSafety]
#global namespace Aac
#global internal

using Core, Core.Errors

// An element starts with an 11-bit sync word and the 13-bit size of what follows.
private const LoasHeaderBytes = 3_u64

// Bytes of an element read to index it: its header and any configuration in front of the audio.
private const LoasProbeBytes = 512_u64

// Describes the element at the start of `bytes`.
//
// Only some elements carry the configuration. The others leave the sample rate and the channel
// count at zero, and the duration is then a guess. All of them are those of the coded channels, before
// HE-AAC adds to them.
func latmElementaryFrame(bytes: [..] const u8)->ElementaryFrame fail
{
    if bytes.count <= LoasHeaderBytes
    {
        fail InvalidFormatError{"LATM element is truncated"}
    }

    if bytes[0] != 0x56 or (bytes[1] & 0xE0) != 0xE0
    {
        fail InvalidFormatError{"LATM element has no sync word"}
    }

    let size = cast(u32, Math.make16(bytes[1] & 0x1F, bytes[2]))
    if not size
    {
        fail InvalidFormatError{"LATM element carries no audio"}
    }

    var result = ElementaryFrame{
        byteSize: cast(u32, LoasHeaderBytes) + size,
        headerSize: cast(u32, LoasHeaderBytes),
        sampleFrames: 1024}
    let end    = Math.min(bytes.count, result.byteSize)
    var reader = BitReader.create(bytes.buffer + LoasHeaderBytes, end - LoasHeaderBytes)
    if not reader.get1()
    {
        var config: LatmConfig
        try config.parse(ref reader)
        result.sampleRate   = config.audio.coreRate()
        result.channels     = config.audio.coreChannels()
        result.sampleFrames = config.audio.frameSamples
        result.speakerMask  = config.audio.program.speakerMask
    }

    return result
}

// Returns the configuration the packet decoder needs, from an element that carries one.
func latmElementaryConfig(bytes: [..] const u8)->Array!{u8} fail
{
    let frame = try latmElementaryFrame(bytes)
    if not frame.sampleRate
    {
        fail InvalidFormatError{"LATM element carries no configuration"}
    }

    var reader = BitReader.create(bytes.buffer + LoasHeaderBytes, bytes.count - LoasHeaderBytes)
    discard reader.get1()
    var config: LatmConfig
    try config.parse(ref reader)
    return config.audio.toRecord()
}

func matchesLatmFileHeader(bytes: [..] const u8)->bool
{
    let first = catch latmElementaryFrame(bytes) { return false }
    if first.byteSize >= bytes.count
    {
        return first.sampleRate != 0 and first.byteSize == bytes.count
    }

    let next = catch latmElementaryFrame(bytes[first.byteSize until]) { return false }
    return next.byteSize != 0
}

// Opens a synchronized LATM file as a streamed packet sound.
//
// The audio stays in the file. Elements before the first configuration are decoded with it, and
// the sound ends where the configuration changes or an element is cut.
func openLatmFile(path: string)->SoundFile fail
{
    var source     = try ByteSource.openFile(path)
    let fileBytes  = source.size()
    var packets: Array!{SoundPacket}
    var config:  Array!{u8}
    var shape:   ElementaryFrame
    var offset     = 0_u64
    var incomplete = false
    while offset < fileBytes
    {
        if fileBytes - offset <= LoasHeaderBytes
        {
            incomplete = true
            break
        }

        try source.seek(offset)
        let bytes = try source.peek(Math.min(LoasProbeBytes, fileBytes - offset))
        let frame = try latmElementaryFrame(bytes)
        if frame.byteSize > fileBytes - offset
        {
            incomplete = true
            break
        }

        if not shape.sampleRate and frame.sampleRate
        {
            shape  = frame
            config = try latmElementaryConfig(bytes)
        }
        else if frame.sampleRate and (frame.sampleRate != shape.sampleRate or frame.channels != shape.channels)
        {
            incomplete = true
            break
        }

        packets.add({offset + frame.headerSize, frame.byteSize - frame.headerSize, frame.sampleFrames})
        offset += frame.byteSize
    }

    if not shape.sampleRate
    {
        fail InvalidFormatError{"file carries no complete LATM element with a configuration"}
    }

    for ref packet in packets
    {
        packet.sampleFrameCount = shape.sampleFrames
    }

    source.close()
    let frameCount = packets.count * shape.sampleFrames
    var result     = try SoundFile.openPacketStream(path,
                                                    .AacLatm,
                                                    shape.sampleRate,
                                                    shape.channels,
                                                    frameCount,
                                                    packets.toSlice(),
                                                    config.toSlice())
    result.incomplete = incomplete
    return result
}
