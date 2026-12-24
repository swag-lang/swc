using Core, Core.Errors

// Decodes every packet of a loaded sound through the codec and returns interleaved PCM16.
//
// The packet table comes from the file reader, so this proves the two halves agree: a frame the
// index closed at the wrong byte does not decode.
private func mp3DecodeAll(sound: *const SoundFile)->Array!{s16} fail
{
    let file  = try File.readAllBytes(sound.sourcePath())
    let bytes = file.toSlice()

    var codec: Mp3.Codec
    let itf:   IPacketCodec = ref codec
    try itf.initialize(sound.decoderConfig.toSlice(), sound.sampleRateHz(), sound.numChannels())

    var block: Array!{u8}
    block.resize(1152 * cast(u64, sound.numChannels()) * #sizeof(s16))

    var result: #returntype
    for index in sound.packetCount()
    {
        let packet  = try sound.packet(index)
        let written = try itf.decodePacket(block.storage(),
                                           block.count,
                                           bytes[packet.sourceOffset until packet.sourceOffset + packet.byteSize])
        let samples = cast([*] const s16, block.storage())
        for sample in written / #sizeof(s16)
        {
            result.add(samples[sample])
        }
    }

    return result
}

private func mp3AssertUsesReservoir(name: string, sampleRate: u32)
{
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.mp3", name).toString()))
    let bytes = expect File.readAllBytes(sound.sourcePath())
    var found = false
    for index in sound.packetCount()
    {
        let packet   = expect sound.packet(index)
        let frame    = bytes.toSlice()[packet.sourceOffset until packet.sourceOffset + packet.byteSize]
        let prepared = expect Mp3.prepareFrame(frame,
                                               cast(u64, packet.sampleFrameCount) * sound.numChannels() * #sizeof(s16),
                                               sampleRate,
                                               sound.numChannels())
        found = found or prepared.mainDataBegin > 0
    }

    Swag.require(found)
}

// A frame header needs all four bytes before the reader can classify it.
#test
{
    const Truncated: [3] u8 = [0xFF, 0xFB, 0x90]
    requireError(try Mp3.readHeader(Swag.makeSlice(ref Truncated[0], Truncated.count)), InvalidFormatError)
}

// A too-small output buffer must not consume the packet or disturb decoder history.
#test
{
    let path                        = audioGetTestFixturePath("mp3-stereo-44100.mp3")
    var sound                       = expect SoundFile.load(path.toString())
    let file                        = expect File.readAllBytes(path.toString())
    let packet                      = expect sound.packet(0)
    let encoded                     = file.toSlice()[packet.sourceOffset until packet.sourceOffset + packet.byteSize]
    var actual:        Mp3.Codec
    var fresh:         Mp3.Codec
    let actualDecoder: IPacketCodec = ref actual
    let freshDecoder:  IPacketCodec = ref fresh
    expect actualDecoder.initialize(sound.decoderConfig.toSlice(), sound.sampleRateHz(), sound.numChannels())
    expect freshDecoder.initialize(sound.decoderConfig.toSlice(), sound.sampleRateHz(), sound.numChannels())

    var undersized: [2_303] s16
    var error:      Swag.Error
    discard catch actualDecoder.decodePacket(cast([*] void, ref undersized[0]),
                                             undersized.count * #sizeof(s16),
                                             encoded) into error
    Swag.require(error.value() is BadParameterError)

    var actualPcm: [2_304] s16
    var freshPcm:  [2_304] s16
    let actualSize = expect actualDecoder.decodePacket(cast([*] void, ref actualPcm[0]),
                                                       actualPcm.count * #sizeof(s16),
                                                       encoded)
    let freshSize = expect freshDecoder.decodePacket(cast([*] void, ref freshPcm[0]),
                                                     freshPcm.count * #sizeof(s16),
                                                     encoded)
    Swag.require(actualSize == freshSize and
                 Slice.equals(Swag.makeSlice(ref actualPcm[0], actualPcm.count),
                              Swag.makeSlice(ref freshPcm[0], freshPcm.count)))
}

// MPEG-1 side information cannot claim more than 288 spectral value pairs per granule.
#test
{
    let sourcePath = audioGetTestFixturePath("mp3-stereo-44100.mp3")
    var bytes      = expect File.readAllBytes(sourcePath.toString())
    var sound      = expect SoundFile.load(sourcePath.toString())
    let packet     = expect sound.packet(0)
    let offset     = packet.sourceOffset
    let header     = expect Mp3.readHeader(bytes.toSlice()[offset to])
    Swag.require(header.isMpeg1 and header.channels == 2)

    // MPEG-1 stereo side information starts with 20 bits before the first part2_3_length;
    // big_values follows its 12 bits, so its nine bits begin at side-information bit 32.
    let bigValuesOffset = offset + 4 + (header.hasCrc ? 2 : 0) + 4
    bytes[bigValuesOffset]     = 0xFF
    bytes[bigValuesOffset + 1] |= 0x80

    let temporary = audioTempPath("mp3-big-values", "mp3")
    defer discard catch File.delete(temporary)
    discard expect File.writeAllBytes(temporary, bytes.toSlice())

    var broken = expect SoundFile.load(temporary.toString())
    requireError(try mp3DecodeAll(ref broken), InvalidFormatError)
}

// Device-independent decoding follows the same audible timeline as playback, including the MP3
// encoder delay that must be removed before frame zero reaches analysis consumers.
#test
{
    var sound = expect SoundFile.load(audioGetTestFixturePath("mp3-stereo-44100.mp3").toString())
    var decoded: Array!{s16}
    expect sound.decodePcm16(func|decoded = ref decoded|(samples: [..] const s16)->bool
    {
        decoded.add(samples)
        return true
    })

    Swag.require(decoded.count == sound.sampleFrameCount() * sound.numChannels())
    var visible: bool
    for sample in decoded where Math.abs(cast(s32, sample)) > 256
    {
        visible = true
        break
    }

    Swag.require(visible)
}

// Packetized MP3 playback advances the same public cursor the player polls for its timeline.
#test
{
    destroyEngine()
    discard expect createNoSoundEngine()
    defer destroyEngine()

    var sound = expect SoundFile.load(audioGetTestFixturePath("mp3-stereo-44100.mp3").toString())
    let voice = expect Voice.create(ref sound)
    defer voice.destroy()
    discard expect voice.play(.Loop)
    discard expect voice.updateNative()
    Swag.require(voice.playbackSampleFrame() > 0 and voice.playbackSampleFrame() < sound.sampleFrameCount())
}

// Playback after a seek has the samples of uninterrupted decoding, although packets borrow main data
// from the ones before them. A frame holds two granules in MPEG-1, and one in the lower versions.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    for name in ["mp3-stereo-44100.mp3", "mp3-transient-44100.mp3", "mp3-mpeg2-stereo-22050.mp3", "mp3-mono-8000.mp3"]
    {
        let sound    = expect SoundFile.load(audioGetTestFixturePath(name), preloadData: false)
        let expected = expect audioDecodeSoundPcm16(ref sound)
        let channels = cast(u64, sound.numChannels())
        let voice    = expect audioCreatePcm16Voice(ref sound)
        defer voice.destroy()
        for step in 40_u64
        {
            let target = step * 7919 % sound.sampleFrameCount()
            expect voice.seekSampleFrame(target)
            let buffer = expect voice.readBuffer()
            let played = Swag.makeSlice(cast([*] const s16, unwrap buffer.buffer), buffer.size / #sizeof(s16))
            Swag.require(played.count != 0)
            Swag.require(Slice.equals(played, expected.toSlice()[target * channels until target * channels + played.count]))
        }
    }
}

// Compares a decode against FFmpeg's, the way the standard's own compliance criterion does.
//
// Layer III is lossy, so two correct decoders differ in the last bits; what a defect produces is
// not a rounding difference but a burst. The measure is therefore the root mean square of the
// difference across the whole stream, against the full scale of the format. The threshold is far
// tighter than the standard's, because two decoders of the same stream really do agree that well.
private func mp3AssertCloseTo(name: string, sampleRate, channels: u32)
{
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.mp3", name).toString()).toString())
    Swag.require(sound.sampleEncoding() == .Mp3)
    Swag.require(sound.sampleRateHz() == sampleRate and sound.numChannels() == channels)

    let decoded = expect mp3DecodeAll(ref sound)
    let wanted  = expect File.readAllBytes(audioGetTestFixturePath(Format.toString("%.pcm", name).toString()).toString())

    // The reader states the priming the encoder added; what a player hears starts after it.
    let skip     = sound.leadingTrim * cast(u64, channels)
    let wantedAt = cast([*] const s16, wanted.storage())
    let tail     = sound.trailingTrim * cast(u64, channels)
    Swag.require(decoded.count == (sound.sampleFrameCount() + sound.leadingTrim + sound.trailingTrim) * channels)
    Swag.require(decoded.count > skip)
    let count = wanted.count / #sizeof(s16)
    Swag.require(decoded.count - skip >= tail)
    Swag.require(decoded.count - skip - tail == count)
    Swag.require(sound.sampleFrameCount() * channels == count)
    Swag.require(count > cast(u64, sampleRate) / 8)

    var energy = 0.0_f64
    var worst  = 0.0_f64
    for index in count
    {
        let difference = cast(f64, decoded[skip + index]) - cast(f64, wantedAt[index])
        energy += difference * difference
        worst  = Math.max(worst, Math.abs(difference))
    }

    let rms = Math.sqrt(energy / cast(f64, count)) / 32768.0_f64
    if rms > 0.001_f64
    {
        Swag.print("mp3 ", name, ": rms ", rms, " over ", count, " samples, worst ", worst, "\n")
    }

    Swag.require(rms <= 0.001_f64)
}

// MPEG-1 Layer III, joint stereo, 44.1 kHz: the shape almost every music file has, with an ID3v2
// prologue, an encoder information frame, and a stated encoder delay.
#test
{
    mp3AssertCloseTo("mp3-stereo-44100", 44_100, 2)
}

// MPEG-2 Layer III at a low sampling frequency, mono, with no tag of any kind: 576 samples a
// frame, nine-bit scalefactor selection, and its own scalefactor band table.
#test
{
    mp3AssertCloseTo("mp3-mono-22050", 22_050, 1)
}

// MPEG-2 stereo uses one 576-sample granule per frame. The channels carry distinct tones
// and transients so stereo reconstruction cannot pass by returning a mono duplicate.
#test
{
    mp3AssertCloseTo("mp3-mpeg2-stereo-22050", 22_050, 2)
}

// Every sampling frequency of the three versions, because each one selects its own scalefactor
// band table and a wrong row is silent about itself.
#test
{
    mp3AssertCloseTo("mp3-mono-48000", 48_000, 1)
    mp3AssertCloseTo("mp3-mono-32000", 32_000, 1)
}

#test
{
    mp3AssertCloseTo("mp3-mono-24000", 24_000, 1)
    mp3AssertCloseTo("mp3-mono-16000", 16_000, 1)
}

// MPEG-2.5, which halves MPEG-2 again. Eight kilohertz has a band table of its own.
#test
{
    mp3AssertCloseTo("mp3-mono-12000", 12_000, 1)
    mp3AssertCloseTo("mp3-mono-11025", 11_025, 1)
    mp3AssertCloseTo("mp3-mono-8000", 8_000, 1)
}

// Clicks over noise at the highest bit rate: this is what makes an encoder switch to short and
// mixed blocks, and what fills the escape-coded Huffman tables with values above fifteen.
#test
{
    mp3AssertCloseTo("mp3-transient-44100", 44_100, 2)
}

// MPEG-2 short blocks use one granule and different scalefactor bands from MPEG-1. Keep a
// transient fixture here so that the mixed/short window path is checked at 22.05 kHz too.
#test
{
    mp3AssertCloseTo("mp3-transient-22050", 22_050, 1)
}

// The reader states what the file says about itself rather than decoding to find out.
#test
{
    var tagged = expect SoundFile.load(audioGetTestFixturePath("mp3-stereo-44100.mp3").toString())
    Swag.require(tagged.isPacketStream() and not tagged.isDataPreloaded())
    Swag.require((expect tagged.packet(0)).sampleFrameCount == 1152)
    Swag.require(tagged.leadingTrim == 1105)
    Swag.require(tagged.speakerChannelMask() == 0x0003)

    var bare = expect SoundFile.load(audioGetTestFixturePath("mp3-mono-22050.mp3").toString())
    Swag.require((expect bare.packet(0)).sampleFrameCount == 576)
    Swag.require(bare.leadingTrim == 0)
}

// MPEG-2.5 Info/LAME metadata carries priming and end padding; both trims leave the exact
// 3,307-frame source presented by FFmpeg. The short stream also uses the bit reservoir.
#test
{
    const Name = "mp3-mpeg25-gapless-11025"
    var sound = expect SoundFile.load(audioGetTestFixturePath(Format.toString("%.mp3", Name).toString()))
    Swag.require(sound.sampleRateHz() == 11_025 and sound.numChannels() == 1)
    Swag.require(sound.sampleFrameCount() == 3_307)
    Swag.require(sound.leadingTrim == 1_105 and sound.trailingTrim == 196)
    let decoded = expect mp3DecodeAll(ref sound)
    Swag.require(decoded.count == 4_608)
    mp3AssertCloseTo(Name, 11_025, 1)

    mp3AssertUsesReservoir("mp3-mono-22050", 22_050)
    mp3AssertUsesReservoir("mp3-mono-11025", 11_025)
    mp3AssertUsesReservoir(Name, 11_025)
}

// Padding longer than the last frame drops the frames it covers and trims the one before them.
#test
{
    let fixture  = audioGetTestFixturePath("mp3-mpeg25-gapless-11025.mp3")
    let original = expect SoundFile.load(fixture.toString())
    let whole    = expect audioDecodeSoundPcm16(ref original)
    var bytes    = expect File.readAllBytes(fixture.toString())

    // The LAME extension starts 120 bytes after the tag; its last three delay bytes hold the padding.
    let tag     = Utf8.indexOf(bytes.toSlice(), "Info")
    let padding = bytes.storage() + tag + 120 + 0x16

    let path = audioTempPath("mp3-long-padding", "mp3")
    defer discard catch File.delete(path.toString())
    for trimmed in [576_u32 + 100, 2 * 576]
    {
        let field = 529 + trimmed
        padding[0] = (padding[0] & 0xF0) | cast(u8, field >> 8)
        padding[1] = cast(u8, field & 0xFF)
        expect File.writeAllBytes(path.toString(), bytes.toSlice())

        let sound = expect SoundFile.load(path.toString())
        Swag.require(sound.packetCount() == original.packetCount() - trimmed / 576)
        Swag.require(sound.trailingTrim == trimmed % 576)
        Swag.require(sound.sampleFrameCount() == original.sampleFrameCount() + original.trailingTrim - trimmed)

        var pcm: Array!{s16}
        pcm.resize(sound.sampleFrameCount())
        expect sound.decodePcm16(0, pcm.toSlice())
        Swag.require(pcm.toSlice() == whole[until pcm.count])
    }
}

// Resynchronization crosses a read window and reuses the prior shape with a changed padding bit.
#test
{
    let fixture = audioGetTestFixturePath("mp3-stereo-44100.mp3")
    let sound   = expect SoundFile.load(fixture.toString())
    let packet  = expect sound.packet(0)
    let source  = expect File.readAllBytes(fixture.toString())
    let frame   = source[packet.sourceOffset until packet.sourceOffset + packet.byteSize]
    const NextOffset = ByteSource.WindowSize - 2
    let padding  = (frame[2] & 2) != 0
    let nextSize = cast(u64, packet.byteSize) + (padding ? 0 : 1) - (padding ? 1 : 0)

    var bytes: Array!{u8}
    bytes.add(frame)
    bytes.resize(NextOffset)
    bytes.add(frame)
    bytes[NextOffset + 2] ^= 3     // Toggle the padding and private bits.
    bytes.resize(NextOffset + nextSize)

    let path = audioTempPath("mp3-index-window", "mp3")
    defer discard catch File.delete(path.toString())
    expect File.writeAllBytes(path.toString(), bytes.toSlice())

    let indexed = expect SoundFile.load(path.toString())
    Swag.require(indexed.packetCount() == 2)
    let first  = expect indexed.packet(0)
    let second = expect indexed.packet(1)
    Swag.require(first.sourceOffset == 0 and first.byteSize == packet.byteSize)
    Swag.require(second.sourceOffset == NextOffset and second.byteSize == nextSize)
    Swag.require(second.sampleFrameCount == packet.sampleFrameCount)
}

// A CRC-protected Xing frame includes the CRC word before its side information.
#test
{
    let sourcePath = audioGetTestFixturePath("mp3-stereo-44100.mp3")
    let source     = expect File.readAllBytes(sourcePath)
    Swag.require(source[0] == 'I' and source[1] == 'D' and source[2] == '3')
    let audioOffset = 10_u64 +
                      (cast(u64, (source[6] & 0x7F)) << 21) +
                      (cast(u64, (source[7] & 0x7F)) << 14) +
                      (cast(u64, (source[8] & 0x7F)) << 7) +
                      cast(u64, (source[9] & 0x7F))
    let header = expect Mp3.readHeader(source[audioOffset to])
    Swag.require(not header.hasCrc and header.frameBytes > 6)

    var protected: Array!{u8}
    protected.add(source[until audioOffset + 4])

    // CRC validation is unsupported; the two-byte word exercises the protected-frame layout.
    protected.add([0_u8, 0])
    protected.add(source[audioOffset + 4 until audioOffset + header.frameBytes - 2])
    protected.add(source[audioOffset + header.frameBytes to])
    protected[audioOffset + 1] &= 0xFE

    let temporary = audioTempPath("mp3-crc", "mp3")
    defer discard catch File.delete(temporary)
    discard expect File.writeAllBytes(temporary, protected.toSlice())

    let original = expect SoundFile.load(sourcePath)
    let decoded  = expect SoundFile.load(temporary)
    Swag.require(decoded.leadingTrim == 1105)
    Swag.require(decoded.packetCount() == original.packetCount())
    Swag.require((expect decoded.packet(0)).sourceOffset == audioOffset + header.frameBytes)
}

// A file that is not one fails on its own terms rather than being decoded into noise.
#test
{
    let path = audioTempPath("mp3", "mp3")
    defer discard catch File.delete(path.toString())

    var bytes: Array!{u8}
    bytes.add("not an elementary stream")
    expect File.writeAllBytes(path.toString(), bytes.toSlice())
    requireError(try SoundFile.load(path.toString()))
}

// A valid later frame cannot silently change the sample rate and truncate the indexed stream.
#test
{
    let sourcePath = audioGetTestFixturePath("mp3-stereo-44100.mp3")
    let original   = expect SoundFile.load(sourcePath.toString())
    let packet     = expect original.packet(1)
    var bytes      = expect File.readAllBytes(sourcePath.toString())
    let header     = expect Mp3.readHeader(bytes.toSlice()[packet.sourceOffset to])
    Swag.require(header.sampleRate == 44_100 and header.channels == 2)

    bytes[packet.sourceOffset + 2] = (bytes[packet.sourceOffset + 2] & 0xF3) | 0x04
    let changed = expect Mp3.readHeader(bytes.toSlice()[packet.sourceOffset to])
    Swag.require(changed.sampleRate == 48_000 and changed.channels == header.channels)

    let temporary = audioTempPath("mp3-rate-change", "mp3")
    defer discard catch File.delete(temporary)
    discard expect File.writeAllBytes(temporary, bytes.toSlice())

    requireError(try SoundFile.load(temporary.toString()), InvalidFormatError)
}

// A valid later frame cannot silently change the channel count and truncate the indexed stream.
#test
{
    let sourcePath = audioGetTestFixturePath("mp3-stereo-44100.mp3")
    let original   = expect SoundFile.load(sourcePath.toString())
    let packet     = expect original.packet(1)
    var bytes      = expect File.readAllBytes(sourcePath.toString())
    let header     = expect Mp3.readHeader(bytes.toSlice()[packet.sourceOffset to])
    Swag.require(header.sampleRate == 44_100 and header.channels == 2)

    bytes[packet.sourceOffset + 3] = (bytes[packet.sourceOffset + 3] & 0x3F) | 0xC0
    let changed = expect Mp3.readHeader(bytes.toSlice()[packet.sourceOffset to])
    Swag.require(changed.sampleRate == header.sampleRate and changed.channels == 1)

    let temporary = audioTempPath("mp3-channel-change", "mp3")
    defer discard catch File.delete(temporary)
    discard expect File.writeAllBytes(temporary, bytes.toSlice())

    requireError(try SoundFile.load(temporary.toString()), InvalidFormatError)
}

// Lookahead must keep the consumed position while seeking and zero-padding truncated input.
#test
{
    const Bytes: [7] u8 = [0xB4, 0x39, 0xC2, 0x67, 0x85, 0xFA, 0x01]
    let payload = Swag.makeSlice(ref Bytes[0], Bytes.count)
    var reader  = Mp3.BitReader.create(payload)
    for start in [3_u64, 31, 5, 53, 57, 16]
    {
        reader.seek(start)
        var position = start
        for width in [0_u32, 9, 24, 7, 1]
        {
            var expected = 0_u32
            for width
            {
                expected <<= 1
                if position < payload.count * 8
                {
                    expected |= cast(u32, payload[position >> 3] >> cast(u32, (7 - (position & 7)))) & 1
                }

                position += 1
            }

            let read = reader.read(width)
            Swag.require(read == expected)
            Swag.require(reader.overran() == (position > payload.count * 8))
        }
    }
}

private func mp3ChunkTestSound(name: string)->SoundFile
{
    let path   = audioGetTestFixturePath(name)
    let source = expect SoundFile.load(path.toString())
    var packets: Array!{SoundPacket}
    var frames = 0_u64
    for index in 174_u64
    {
        var packet = expect source.packet(index % source.packetCount())
        if index == 31 or index == 96
        {
            packet.byteSize = 0
        }

        packets.add(packet)
        frames += packet.sampleFrameCount
    }

    return expect SoundFile.openPacketStream(path.toString(), .Mp3, source.sampleRateHz(), source.numChannels(), frames, packets.toSlice(), source.decoderConfig.toSlice(), {leadingTrimFrames: 123, trailingTrimFrames: 76})
}

private func mp3SerialRange(sound: *const SoundFile, firstFrame, frameCount: u64)->{pcm: Array!{s16}, chunks: Array!{u64}}
{
    let bytes    = expect File.readAllBytes(sound.sourcePath())
    var codec:   Mp3.Codec
    let decoder: IPacketCodec = ref codec
    let channels = sound.numChannels()
    expect decoder.initialize(sound.decoderConfig.toSlice(), sound.sampleRateHz(), channels)
    let first = sound.leadingTrim + firstFrame
    let end   = first + frameCount
    var result: #returntype
    var pcm:    [2304] s16
    var start = 0_u64
    for index in sound.packetCount()
    {
        let packet = expect sound.packet(index)
        if packet.byteSize
        {
            let payload = bytes.toSlice()[packet.sourceOffset until packet.sourceOffset + packet.byteSize]
            let written = expect decoder.decodePacket(ref pcm[0], pcm.count * #sizeof(s16), payload)
            Swag.require(written == cast(u64, packet.sampleFrameCount) * channels * #sizeof(s16))
        }
        else
        {
            Memory.clear(ref pcm[0], pcm.count * #sizeof(s16))
        }

        let next   = start + packet.sampleFrameCount
        let from   = Math.max(first, start)
        let finish = Math.min(end, next)
        if from < finish
        {
            result.pcm.add(pcm[(from - start) * channels until (finish - start) * channels])
            result.chunks.add((finish - from) * channels)
        }

        if next >= end
        {
            break
        }

        start = next
    }

    return result
}

// Cross several seams and timestamp gaps from a nonzero range for MPEG-1 and LSF.
#test
{
    for name in ["mp3-stereo-44100.mp3", "mp3-mono-22050.mp3"]
    {
        let sound  = mp3ChunkTestSound(name)
        let packet = expect sound.packet(0)
        let first  = 23_u64 * packet.sampleFrameCount + 39
        let count  = 147_u64 * packet.sampleFrameCount + 58
        let wanted = mp3SerialRange(ref sound, first, count)
        let caller = Env.Process.currentThreadId()
        for lanes in [2_u64, 4]
        {
            var actual: Array!{s16}
            var sizes:  Array!{u64}
            expect Mp3.decodeChunks!{s16}(ref sound, first, count, lanes, func|ref actual, ref sizes, caller|(part)
            {
                Swag.require(Env.Process.currentThreadId() == caller)
                actual.add(part)
                sizes.add(part.count)
                return true
            })
            Swag.require(Slice.equals(actual.toSlice(), wanted.pcm.toSlice()))
            Swag.require(Slice.equals(sizes.toSlice(), wanted.chunks.toSlice()))
        }

        var actual: Array!{s16}
        expect sound.decodePcm16(first, count, func|ref actual|(part)
        {
            actual.add(part)
            return true
        })
        Swag.require(Slice.equals(actual.toSlice(), wanted.pcm.toSlice()))
    }
}

// A speculative read failure is delivered in order, and is invisible after early cancellation.
#test
{
    var sound = mp3ChunkTestSound("mp3-stereo-44100.mp3")
    sound.packets[65].sourceOffset = 0
    var calls = 0_u64
    expect Mp3.decodeChunks!{s16}(ref sound, 0, sound.sampleFrameCount(), 4, func|ref calls|(_)
    {
        calls += 1
        return false
    })
    Swag.require(calls == 1)

    var error: Swag.Error
    calls = 0
    catch Mp3.decodeChunks!{s16}(ref sound, 0, sound.sampleFrameCount(), 4, func|ref calls|(_)
    {
        calls += 1
        return true
    }) into error
    Swag.require(error.value() is InvalidFormatError and calls == 65)
    let latePacket = expect sound.packet(80)
    let afterError = sound.packetStarts[80] - sound.leadingTrim + latePacket.sampleFrameCount / 2
    calls = 0
    catch Mp3.decodeChunks!{s16}(ref sound, afterError, sound.sampleFrameCount() - afterError, 4, func|ref calls|(_)
    {
        calls += 1
        return true
    }) into error
    Swag.require(error.value() is InvalidFormatError and calls == 0)

    expect sound.decodePcm16(sound.sampleFrameCount(), 0, func|ref calls|(_)
    {
        calls += 1
        return true
    })
    Swag.require(calls == 0)
}
