#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Builds a two-chunk PCM stream whose playback order differs from its file layout.
func audioPcmPacketSound()->SoundFile fail
{
    let path   = audioGetTestFixturePath("pcm16-stereo.wav")
    let source = try SoundFile.load(path, preloadData: false)
    let packets: [2] SoundPacket = [SoundPacket{source.dataOffset + 4, 4, 1},
                                    SoundPacket{source.dataOffset, 4, 1}]
    return try SoundFile.openPcmPacketStream(path, .Pcm16, 44_100, 2, packets)
}

#test
{
    var file = expect audioPcmPacketSound()
    Swag.require(file.sampleEncoding() == .Pcm16 and file.sampleFrameCount() == 2 and file.payloadSize() == 8)
    Swag.require(file.isPacketStream() and file.packetCount() == 2 and not file.isDataPreloaded())

    let payload = expect file.readPayload(0, 8)
    Swag.require(Slice.equals(payload.toSlice(), [0x00_u8, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0xFF, 0xFF]))

    var destination: [4] s16
    expect file.decodePcm16(0, destination)
    Swag.require(Slice.equals(destination, [0_s16, Swag.S16.Max, Swag.S16.Min, -1_s16]))

    var voice: Voice
    voice.file = ref file
    voice.requestedEncoding = .Pcm16
    let decoded = expect voice.readBuffer()
    audioAssertBufferBytes(decoded.buffer, decoded.size, payload.toSlice())
    Swag.require(voice.streamCurSeek == file.payloadSize())

    let first = expect file.packet(0)
    let malformed:        [1] SoundPacket = [SoundPacket{first.sourceOffset, 3, 1}]
    var chunkSizeOutcome: Swag.Error
    discard catch SoundFile.openPcmPacketStream(file.sourcePath(), .Pcm16, 44_100, 2, malformed) into chunkSizeOutcome
    let chunkSize = chunkSizeOutcome.value()
    Swag.require((chunkSize is Errors.InvalidFormatError))
}

#test
{
    var file = expect audioPcmPacketSound()
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect Voice.create(ref file)
    defer voice.destroy()

    discard expect voice.seekSampleFrame(1)
    let decoded = expect voice.readBuffer()
    audioAssertBufferBytes(decoded.buffer, decoded.size, [0x00_u8, 0x80, 0xFF, 0xFF])
    Swag.require(voice.streamCurSeek == file.payloadSize())
}

#test
{
    var file = expect SoundFile.load(audioGetTestFixturePath("pcm16-stereo.wav"))
    var voice: Voice
    voice.file = ref file
    voice.requestedEncoding = .Pcm16

    let {buffer: buffer0, size: size0} = expect voice.readBuffer()
    audioAssertBufferBytes(buffer0, size0, [0x00, 0x80, 0xFF, 0xFF, 0x00, 0x00, 0xFF, 0x7F])
    Swag.require(voice.streamCurSeek == file.dataSize)

    let {size: size1} = expect voice.readBuffer()
    Swag.require(size1 == 0)

    voice.playFlags = .Loop
    let {buffer: buffer2, size: size2} = expect voice.readBuffer()
    audioAssertBufferBytes(buffer2, size2, [0x00, 0x80, 0xFF, 0xFF, 0x00, 0x00, 0xFF, 0x7F])
    Swag.require(voice.streamCurSeek == file.dataSize)
}

#test
{
    var file = expect SoundFile.load(audioGetTestFixturePath("pcm8-mono-odd.wav"))
    var voice: Voice
    voice.file = ref file
    voice.requestedEncoding = .Pcm16

    var decoded: [6] u8
    let size = expect voice.decodeData(ref decoded[0], decoded.count)
    Swag.require(size == decoded.count)
    Swag.require(voice.streamCurSeek == file.dataSize)
    audioAssertSamples(decoded, [-32768_s16, 0_s16, 32512_s16])

    let empty = expect voice.decodeData(ref decoded[0], decoded.count)
    Swag.require(empty == 0)
}

#test
{
    var file = expect SoundFile.load(audioGetTestFixturePath("pcm16-stereo.wav"), preloadData: false)
    var voice: Voice
    voice.file = ref file
    voice.requestedEncoding = .Pcm16

    var buffer: [4] u8
    let size0 = expect voice.decodeData(ref buffer[0], buffer.count)
    Swag.require(size0 == 4)
    Swag.require(Slice.equals(buffer, [0x00, 0x80, 0xFF, 0xFF]))
    Swag.require(voice.streamCurSeek == 4)

    let size1 = expect voice.decodeData(ref buffer[0], buffer.count)
    Swag.require(size1 == 4)
    Swag.require(Slice.equals(buffer, [0x00, 0x00, 0xFF, 0x7F]))
    Swag.require(voice.streamCurSeek == 8)

    let size2 = expect voice.decodeData(ref buffer[0], buffer.count)
    Swag.require(size2 == 0)

    voice.closeBuffer()
    Swag.require(voice.streamCurSeek == 0)
    Swag.require(not voice.stream.isOpen())
}

// Streamed PCM readers reject a source that was truncated after indexing it.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("audio-truncated-lazy-%.wav", Guid128.random()))
    defer discard catch File.delete(path)
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("pcm16-stereo.wav"))
    expect File.writeAllBytes(path, bytes.toSlice())

    var file = expect SoundFile.load(path.toString(), preloadData: false)
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect Voice.create(ref file)
    defer voice.destroy()

    expect File.writeAllBytes(path, bytes.toSlice()[0 until file.dataOffset + 1])

    var rejected: Swag.Error
    discard catch file.readPayload(0, file.dataSize) into rejected
    Swag.require(rejected.value() is Errors.InvalidFormatError)
    discard catch voice.readBuffer() into rejected
    Swag.require(rejected.value() is Errors.InvalidFormatError)
    var destination: [4] s16
    catch file.decodePcm16(0, destination) into rejected
    Swag.require(rejected.value() is Errors.InvalidFormatError)
}

// PCM packet ranges accept an exact end boundary and reject overflow or a one-byte overrun.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("audio-pcm-packet-bounds-%.bin", Guid128.random()))
    defer discard catch File.delete(path)

    const Source: [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    expect File.writeAllBytes(path.toString(), Source)

    const LastPacket: [1] SoundPacket = [SoundPacket{4, 4, 1}]
    let valid = expect SoundFile.openPcmPacketStream(path.toString(), .Pcm16, 48_000, 2, LastPacket)
    let bytes = expect valid.readPayload(0, 4)
    Swag.require(Slice.equals(bytes.toSlice(), Source[4 to]))

    const PastEnd: [1] SoundPacket = [SoundPacket{5, 4, 1}]
    var pastEndError: Swag.Error
    discard catch SoundFile.openPcmPacketStream(path.toString(), .Pcm16, 48_000, 2, PastEnd) into pastEndError
    Swag.require(pastEndError.value() is Errors.InvalidFormatError)

    const WrappedOffset: [1] SoundPacket = [SoundPacket{Swag.U64.Max, 4, 1}]
    var wrappedOffsetError: Swag.Error
    discard catch SoundFile.openPcmPacketStream(path.toString(), .Pcm16, 48_000, 2, WrappedOffset) into wrappedOffsetError
    Swag.require(wrappedOffsetError.value() is Errors.InvalidFormatError)
}

// A complete PCM frame larger than the normal read window is still delivered to the consumer.
#test
{
    const ChannelCount = 131_073_u32
    const FrameBytes   = ChannelCount * 2
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("audio-pcm-large-frame-%.bin", Guid128.random()))
    defer discard catch File.delete(path)

    var bytes: Array!{u8}
    bytes.resize(FrameBytes)
    bytes.fill(0)
    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    const Packet: [1] SoundPacket = [SoundPacket{0, FrameBytes, 1}]
    let sound = expect SoundFile.openPcmPacketStream(path.toString(), .Pcm16, 48_000, ChannelCount, Packet)
    var decodedSamples = 0_u64
    expect sound.decodePcm16(func|ref decodedSamples|(samples: [..] const s16)->bool
    {
        decodedSamples += samples.count
        return true
    })
    Swag.require(decodedSamples == ChannelCount)
}
