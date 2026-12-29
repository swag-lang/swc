#global #[Swag.StrictSafety]
#global private

using Swag, Core

enum Packing
{
    Burst         // IEC 61937: a header in front of each frame.
    Bare          // The frames alone, as a DTS music disc has them.
    Bare14Bit     // The same with fourteen bits in each word, which sounds quieter to a player of PCM.
}

// Spreads a DTS frame over the low bits of longer little-endian words, with their sign above.
//
// The frame grows to a number of bytes that fills whole words, as an encoder makes it, and its header says so.
func addFourteenBitWords(stored: *Array!{u8}, core: [..] const u8)
{
    var frame: Array!{u8}
    frame.add(core)
    while frame.count % 7
    {
        frame.add(0)
    }

    let size = frame.count - 1
    frame[5] = cast(u8, (frame[5] & 0xFC) | (size >> 12))
    frame[6] = Math.byteAt(size >> 4, 0)
    frame[7] = cast(u8, (frame[7] & 0x0F) | ((size & 15) << 4))

    var bits:  u32
    var count: u32
    var at:    u64
    for _ in (frame.count * 8 + 13) / 14
    {
        while count < 14
        {
            bits  = (bits << 8) | (at < frame.count ? frame[at] : 0)
            at    += 1
            count += 8
        }

        count -= 14
        let word = (bits >> count) & 0x3FFF
        stored.add([Math.byteAt(word, 0), Math.byteAt(word, 1) | (word & 0x2000 ? 0xC0_u8 : 0)])
        bits &= (1_u32 << count) - 1
    }
}

// Returns a PCM16 stereo WAVE file with `lead` in front of the packets of `sound` in place of samples.
func wrapPackets(sound: *const SoundFile, packing: Packing, lead: [..] const u8 = [])->Array!{u8}
{
    var stored: Array!{u8}
    stored.add(lead)
    let coded  = expect sound.readPayload(0, sound.payloadSize())
    var offset = 0_u64
    for index in sound.packetCount()
    {
        let packet = expect sound.packet(index)
        let start  = stored.count
        if packing == .Burst
        {
            let type = sound.sampleEncoding() == .Ac3 ? 1_u8 : packet.sampleFrameCount == 512 ? 11_u8 : 12_u8
            let bits = packet.byteSize * 8
            stored.add([0x72_u8, 0xF8, 0x1F, 0x4E, type, 0, Math.byteAt(bits, 0), Math.byteAt(bits, 1)])
        }

        let frame = coded.toSlice()[offset until offset + packet.byteSize]
        if packing == .Bare14Bit
        {
            addFourteenBitWords(ref stored, frame)
        }
        else
        {
            for at in frame.count
            {
                stored.add(frame[at ^ 1])
            }
        }

        offset += packet.byteSize
        while stored.count < start + packet.sampleFrameCount * 4
        {
            stored.add(0)
        }
    }

    return waveFile(sound.sampleRateHz(), stored.toSlice())
}

func waveFile(sampleRate: u32, samples: [..] const u8)->Array!{u8}
{
    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBytes(cast([..] const u8, "RIFF"))
    writer.writeLittleEndian(cast(u32, 36 + samples.count))
    writer.writeBytes(cast([..] const u8, "WAVEfmt "))
    writer.writeLittleEndian(16_u32)
    writer.writeLittleEndian(1_u16)
    writer.writeLittleEndian(2_u16)
    writer.writeLittleEndian(sampleRate)
    writer.writeLittleEndian(sampleRate * 4)
    writer.writeLittleEndian(4_u16)
    writer.writeLittleEndian(16_u16)
    writer.writeBytes(cast([..] const u8, "data"))
    writer.writeLittleEndian(cast(u32, samples.count))
    writer.writeBytes(samples)
    return result
}

func loadBytes(bytes: Array!{u8}, label: string)->SoundFile
{
    let path = audioRunTempPath(label, "wav")
    expect File.writeAllBytes(path, bytes.toSlice())
    return expect SoundFile.load(path)
}

func requireSameSound(actual, expected: *const SoundFile)
{
    Swag.require(actual.sampleEncoding() == expected.sampleEncoding())
    Swag.require(actual.sampleRateHz() == expected.sampleRateHz() and actual.numChannels() == expected.numChannels())
    Swag.require(actual.speakerChannelMask() == expected.speakerChannelMask())
    let actualSamples   = expect audioDecodeSoundPcm16(actual)
    let expectedSamples = expect audioDecodeSoundPcm16(expected)
    Swag.require(Slice.equals(actualSamples.toSlice(), expectedSamples.toSlice()))
}

// AC-3 and DTS frames in the samples of a WAVE file sound as they do in a file of their own.
#test
{
    let cases: [..] const struct {name: string, packing: Packing} = [
        {name: "ac3-5.1-48000.ac3",    packing: .Burst},
        {name: "ac3-stereo-22050.ac3", packing: .Burst},
        {name: "dts-stereo-44100.dts", packing: .Burst},
        {name: "dts-stereo-44100.dts", packing: .Bare},
        {name: "dts-stereo-44100.dts", packing: .Bare14Bit}]
    defer discard catch File.delete(audioRunTempPath("coded", "wav"))
    for item in cases
    {
        let sourcePath = audioGetTestFixturePath(item.name)
        let source = expect SoundFile.load(sourcePath)
        let sound  = loadBytes(wrapPackets(ref source, item.packing), "coded")
        Swag.require(sound.packetCount() == source.packetCount() and not sound.isIncomplete())
        requireSameSound(ref sound, ref source)
    }
}

// A track that starts inside a frame plays from the next one, and an empty place between frames is silent.
#test
{
    defer discard catch File.delete(audioRunTempPath("coded-gap", "wav"))
    let sourcePath = audioGetTestFixturePath("ac3-5.1-48000.ac3")
    let source = expect SoundFile.load(sourcePath)
    var bytes  = wrapPackets(ref source, .Burst, [9_u8, 8, 7, 6, 5, 4, 3, 2])
    let sound  = loadBytes(bytes, "coded-gap")
    requireSameSound(ref sound, ref source)

    // The header of the third burst.
    Slice.clear(bytes.toSlice()[44 + 8 + 2 * 1536 * 4 until 44 + 16 + 2 * 1536 * 4])
    let gap = loadBytes(bytes, "coded-gap")
    Swag.require(gap.sampleFrameCount() == sound.sampleFrameCount())
    let silent = expect gap.packet(2)
    Swag.require(not silent.byteSize and silent.sampleFrameCount == 1536)

    // A cut inside a frame.
    let cut = loadBytes(waveFile(48_000, bytes.toSlice()[44 until bytes.count - 1536 * 4 + 64]), "coded-gap")
    Swag.require(cut.isIncomplete() and cut.packetCount() == source.packetCount() - 1)
}

// A sound with sync words in it is still sound, unless two frames follow one another.
#test
{
    defer discard catch File.delete(audioRunTempPath("coded-chance", "wav"))
    let sourcePath = audioGetTestFixturePath("ac3-5.1-48000.ac3")
    let source = expect SoundFile.load(sourcePath)
    var bytes  = wrapPackets(ref source, .Burst)
    for index in 1 until source.packetCount()
    {
        bytes[44 + index * 1536 * 4] = 0
    }

    let sound = loadBytes(bytes, "coded-chance")
    Swag.require(sound.sampleEncoding() == .Pcm16 and sound.numChannels() == 2)
    Swag.require(sound.payloadSize() == bytes.count - 44)

    // Sync words with no frame behind them.
    var words: Array!{u8}
    for _ in 8_192
    {
        words.add([0x72_u8, 0xF8, 0x1F, 0x4E, 0xFE, 0x7F, 0x01, 0x80])
    }

    Swag.require(loadBytes(waveFile(48_000, words.toSlice()), "coded-chance").sampleEncoding() == .Pcm16)
}
