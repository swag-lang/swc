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
    let path = audioTempPath("truncated-lazy", "wav")
    defer discard catch File.delete(path)
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("pcm16-stereo.wav"))
    expect File.writeAllBytes(path, bytes.toSlice())

    var file = expect SoundFile.load(path, preloadData: false)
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
    let path = audioTempPath("pcm-packet-bounds", "bin")
    defer discard catch File.delete(path)

    const Source: [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    expect File.writeAllBytes(path, Source)

    const LastPacket: [1] SoundPacket = [SoundPacket{4, 4, 1}]
    let valid = expect SoundFile.openPcmPacketStream(path, .Pcm16, 48_000, 2, LastPacket)
    let bytes = expect valid.readPayload(0, 4)
    Swag.require(Slice.equals(bytes.toSlice(), Source[4 to]))

    const PastEnd: [1] SoundPacket = [SoundPacket{5, 4, 1}]
    var pastEndError: Swag.Error
    discard catch SoundFile.openPcmPacketStream(path, .Pcm16, 48_000, 2, PastEnd) into pastEndError
    Swag.require(pastEndError.value() is Errors.InvalidFormatError)

    const WrappedOffset: [1] SoundPacket = [SoundPacket{Swag.U64.Max, 4, 1}]
    var wrappedOffsetError: Swag.Error
    discard catch SoundFile.openPcmPacketStream(path, .Pcm16, 48_000, 2, WrappedOffset) into wrappedOffsetError
    Swag.require(wrappedOffsetError.value() is Errors.InvalidFormatError)
}

// A complete PCM frame larger than the normal read window is still delivered to the consumer.
#test
{
    const ChannelCount = 131_073_u32
    const FrameBytes   = ChannelCount * 2
    let path = audioTempPath("pcm-large-frame", "bin")
    defer discard catch File.delete(path)

    var bytes: Array!{u8}
    bytes.resize(FrameBytes)
    bytes.fill(0)
    expect File.writeAllBytes(path, bytes.toSlice())

    const Packet: [1] SoundPacket = [SoundPacket{0, FrameBytes, 1}]
    let sound = expect SoundFile.openPcmPacketStream(path, .Pcm16, 48_000, ChannelCount, Packet)
    var decodedSamples = 0_u64
    expect sound.decodePcm16(func|ref decodedSamples|(samples: [..] const s16)->bool
    {
        decodedSamples += samples.count
        return true
    })
    Swag.require(decodedSamples == ChannelCount)
}

private struct PcmOrderCase
{
    encoding: SoundFileEncoding
    bytes:    [..] const u8
    samples:  [..] const s16
}

// Big-endian and signed 8-bit chunks give the samples of their little-endian counterparts.
#test
{
    let path = audioTempPath("pcm-orders", "bin")
    defer discard catch File.delete(path)
    const Words:   [8] u8  = [0x12, 0x34, 0x56, 0x78, 0x89, 0xAB, 0xCD, 0xEF]
    const Floats:  [12] u8 = [0x3F, 0, 0, 0, 0xBE, 0x80, 0, 0, 0x7F, 0xC0, 0, 0]           // 0.5, -0.25, NaN
    const Doubles: [16] u8 = [0x3F, 0xE0, 0, 0, 0, 0, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0]     // 0.5, -2
    let cases: [5] PcmOrderCase = [{.Pcm8Signed, Words, [0x1200_s16, 0x3400, 0x5600, 0x7800, -0x7700, -0x5500, -0x3300, -0x1100]},
                                   {.Pcm16Be, Words, [0x1234_s16, 0x5678, -0x7655, -0x3211]},
                                   {.Pcm32Be, Words, [0x1234_s16, -0x7655]},
                                   {.Float32Be, Floats, [16_384_s16, -8_192, 0]},
                                   {.Float64Be, Doubles, [16_384_s16, -32_768]}]
    for item in cases
    {
        expect File.writeAllBytes(path, item.bytes)
        let bytes   = cast(u32, item.bytes.count)
        let sound   = expect SoundFile.openPcmPacketStream(path, item.encoding, 8_000, 1, [SoundPacket{0, bytes, cast(u32, item.samples.count)}])
        let decoded = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(Slice.equals(decoded.toSlice(), item.samples))
        Swag.require(sound.sampleStorageBits() * item.samples.count == item.bytes.count * 8)
    }
}

// A chunk without payload is silence, in the code of its encoding, wherever the sound is read.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    let path = audioTempPath("pcm-silence", "bin")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, [0xAA_u8, 0xAA, 0xAA, 0xAA])
    let packets:   [3] SoundPacket       = [SoundPacket{0, 2, 2}, SoundPacket{0, 0, 3}, SoundPacket{2, 2, 2}]
    let encodings: [4] SoundFileEncoding = [.Pcm8, .ALaw, .MuLaw, .Pcm8Signed]
    for encoding in encodings
    {
        let code  = pcmSilence(encoding)
        let sound = expect SoundFile.openPcmPacketStream(path, encoding, 8_000, 1, packets, {timelineStartSeconds: 1.5, language: "fra", speakerMask: 0x0008})
        Swag.require(sound.sampleFrameCount() == 7 and sound.payloadSize() == 7)
        Swag.require(sound.timelineStartSeconds() == 1.5 and
                     sound.language() == "fra" and
                     sound.speakerChannelMask() == 0x0008)
        let payload = expect sound.readPayload(1, 5)
        Swag.require(Slice.equals(payload.toSlice(), [0xAA_u8, code, code, code, 0xAA]))

        let decoded = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(decoded[0] != 0 and decoded[6] == decoded[0] and Math.abs(decoded[3]) <= 8)
        let voice = expect Voice.create(ref sound)
        defer voice.destroy()
        discard expect voice.seekSampleFrame(1)
        let block   = expect voice.readBuffer()
        let samples = decoded.toSlice()[1 until]
        if encoding != .Pcm8
        {
            audioAssertBufferBytes(block.buffer, block.size, Swag.makeSlice(cast([*] const u8, samples.buffer), samples.count * #sizeof(s16)))
        }
    }
}

// A PCM chunk is cut by its container, so nothing is left to trim, and the options are checked.
#test
{
    var path   = audioGetTestFixturePath("pcm16-stereo.wav")
    let refuse = func|ref path|(packet: SoundPacket, options: PacketStreamOptions)->bool
    {
        var outcome: Swag.Error
        discard catch SoundFile.openPcmPacketStream(path, .Pcm16, 44_100, 2, [packet], options) into outcome
        return outcome.value() is Errors.BadParameterError
    }

    let packet = SoundPacket{44, 4, 1}
    Swag.require(not refuse(packet, {}))
    Swag.require(refuse(packet, {leadingTrimFrames: 1}))
    Swag.require(refuse(packet, {trailingTrimFrames: 1}))
    Swag.require(refuse(packet, {speakerMask: 1}))
    Swag.require(refuse(packet, {timelineStartSeconds: -1}))
    Swag.require(refuse({44, 4, 1, 1}, {}))
    Swag.require(refuse({44, 0, 0}, {}))
}
