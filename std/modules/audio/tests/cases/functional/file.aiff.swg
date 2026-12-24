#global private

using Swag, Core

const AiffSamples: [4] s16 = [-32_767_s16, 4_660, 32_766, -2]

// Returns a file of two stereo sample frames, whose samples `payload` holds as they are stored.
func aiffFile(bits: u16, compression: string, payload: [..] const u8)->Array!{u8}
{
    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, "FORM"))
    writer.writeBigEndian(0_u32)
    let aifc = compression.count != 0
    writer.writeBytes(cast([..] const u8, aifc ? "AIFC" : "AIFF"))
    if aifc
    {
        writer.writeBytes(cast([..] const u8, "FVER"))
        writer.writeBigEndian(4_u32)
        writer.writeBigEndian(0xA2805140_u32)
    }

    writer.writeBytes(cast([..] const u8, "COMM"))
    writer.writeBigEndian(aifc ? 24_u32 : 18_u32)
    writer.writeBigEndian(2_u16)
    writer.writeBigEndian(2_u32)
    writer.writeBigEndian(bits)
    writer.writeBigEndian(0x400E_u16)
    writer.writeBigEndian(0xAC44_0000_0000_0000_u64)     // 44100 as an extended precision float.
    if aifc
    {
        writer.writeBytes(cast([..] const u8, compression))
        writer.writeBigEndian(0_u16)     // Empty compression name and its pad.
    }

    writer.writeBytes(cast([..] const u8, "JUNK"))
    writer.writeBigEndian(1_u32)
    writer.writeBytes([0x7F_u8, 0x00])     // Odd-length chunk and its pad.
    writer.writeBytes(cast([..] const u8, "SSND"))
    writer.writeBigEndian(10_u32 + cast(u32, payload.count))
    writer.writeBigEndian(2_u32)     // The first sound sample begins after two offset bytes.
    writer.writeBigEndian(0_u32)     // No block alignment.
    writer.writeBytes([0xFE_u8, 0xED])
    writer.writeBytes(payload)
    writer.setPosition(4)
    writer.writeBigEndian(cast(u32, bytes.count - 8))
    return bytes
}

func aiffFixture(bits: u16, compression: string = "")->Array!{u8}
{
    var payload: Array!{u8}
    var writer = ByteStream.openWrite(ref payload)
    for sample in AiffSamples
    {
        if compression == "sowt"
        {
            if bits == 24
            {
                writer.writeBigEndian(0xAB_u8)
            }

            writer.writeLittleEndian(sample)
        }
        else
        {
            writer.writeBigEndian(sample)
            if bits == 24
            {
                writer.writeBigEndian(0xAB_u8)
            }
        }
    }

    return aiffFile(bits, compression, payload.toSlice())
}

#test
{
    let path = audioTempPath("aiff", "bin")
    defer discard catch File.delete(path)
    Swag.require(SoundFile.canLoad("sound.AIF"))
    Swag.require(SoundFile.canLoad("sound.aiff"))
    Swag.require(SoundFile.canLoad("sound.aifc"))

    for compression in ["", "NONE", "sowt", "twos"]
    {
        for bits in [16_u16, 24_u16] where compression != "twos" or bits == 16
        {
            let bytes = aiffFixture(bits, compression)
            var extension: string = ""
            Swag.require(SoundFile.tryDetectFormat(bytes.toSlice(), ref extension) and extension == ".aiff")
            expect File.writeAllBytes(path, bytes.toSlice())
            for preload in [false, true]
            {
                let sound = expect SoundFile.load(path, preloadData: preload)
                let encoding: SoundFileEncoding = compression == "sowt" ? (bits == 16 ? .Pcm16 : .Pcm24) :
                                                  (bits == 16 ? .Pcm16Be : .Pcm24Be)
                Swag.require(sound.sampleRateHz() == 44_100 and
                             sound.numChannels() == 2 and
                             sound.sampleFrameCount() == 2)
                Swag.require(sound.sampleEncoding() == encoding and sound.sampleStorageBits() == bits)
                Swag.require(sound.payloadSize() == 4 * (cast(u64, bits) / 8) and sound.isDataPreloaded() == preload)
                let raw = expect sound.readPayload(1, 2)
                Swag.require(Slice.equals(raw.toSlice(), bytes.toSlice()[bytes.count - sound.payloadSize() + 1 until bytes.count - sound.payloadSize() + 3]))

                var all: Array!{s16}
                expect sound.decodePcm16(func|ref all|(part: [..] const s16)->bool
                {
                    all.add(part)
                    return true
                })
                Swag.require(Slice.equals(all.toSlice(), AiffSamples))
                var direct: [2] s16
                expect sound.decodePcm16(1, direct)
                Swag.require(Slice.equals(direct, AiffSamples[2 to]))
            }
        }
    }
}

// Checks one storage against the PCM16 samples of its two stereo frames.
func requireAiffStorage(compression: string, bits: u16, encoding: SoundFileEncoding, payload: [..] const u8, expected: [..] const s16)
{
    let path = audioTempPath("aiff-storage", "aiff")
    defer discard catch File.delete(path)
    let bytes = aiffFile(bits, compression, payload)
    expect File.writeAllBytes(path, bytes.toSlice())
    for preload in [false, true]
    {
        let sound = expect SoundFile.load(path, preloadData: preload)
        Swag.require(sound.sampleEncoding() == encoding and sound.sampleFrameCount() == 2)
        Swag.require(sound.sampleStorageBits() == pcmSampleBits(encoding))
        Swag.require(sound.payloadSize() == payload.count and sound.isDataPreloaded() == preload)
        Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref sound)).toSlice(), expected))
        var direct: [2] s16
        expect sound.decodePcm16(1, direct)
        Swag.require(Slice.equals(direct, expected[2 to]))
    }
}

// Every width and storage converts to the PCM16 samples that FFmpeg gives.
#test
{
    requireAiffStorage("", 8, .Pcm8Signed, [0x80, 0xFF, 0x01, 0x7F], [-32_768, -256, 256, 32_512])
    requireAiffStorage("NONE", 8, .Pcm8Signed, [0x80, 0xFF, 0x01, 0x7F], [-32_768, -256, 256, 32_512])
    requireAiffStorage("raw ", 8, .Pcm8, [0x00, 0x7F, 0x81, 0xFF], [-32_768, -256, 256, 32_512])

    // A width between two bytes is stored in the high bits of the next one.
    requireAiffStorage("", 12, .Pcm16Be, [0x80, 0x10, 0x00, 0x10, 0xFF, 0xF0, 0x7F, 0xF0], [-32_752, 16, -16, 32_752])
    requireAiffStorage("", 20, .Pcm24Be, [0x80, 0x01, 0x10, 0, 1, 0xF0, 0xFF, 0xFE, 0x10, 0x7F, 0xFF, 0xF0], [-32_767, 1, -2, 32_767])

    const Wide:    [16] u8 = [0x80, 0x01, 0xAB, 0xCD, 0x12, 0x34, 0xAB, 0xCD, 0x7F, 0xFE, 0xAB, 0xCD, 0xFF, 0xFE, 0xAB, 0xCD]
    const WideLow: [16] u8 = [0xCD, 0xAB, 0x01, 0x80, 0xCD, 0xAB, 0x34, 0x12, 0xCD, 0xAB, 0xFE, 0x7F, 0xCD, 0xAB, 0xFE, 0xFF]
    requireAiffStorage("", 32, .Pcm32Be, Wide, AiffSamples)
    requireAiffStorage("twos", 32, .Pcm32Be, Wide, AiffSamples)
    requireAiffStorage("in32", 16, .Pcm32Be, Wide, AiffSamples)
    requireAiffStorage("sowt", 32, .Pcm32, WideLow, AiffSamples)
    requireAiffStorage("23ni", 16, .Pcm32, WideLow, AiffSamples)

    // 0.5, -0.25, 2 and -1, of which the third is out of range.
    let half: [4] s16 = [16_384, -8_192, 32_767, -32_768]
    for compression in ["fl32", "FL32"]
    {
        requireAiffStorage(compression, 32, .Float32Be, [0x3F, 0, 0, 0, 0xBE, 0x80, 0, 0, 0x40, 0, 0, 0, 0xBF, 0x80, 0, 0], half)
    }

    for compression in ["fl64", "FL64"]
    {
        requireAiffStorage(compression,
                           64,
                           .Float64Be,
                           [0x3F, 0xE0, 0, 0, 0, 0, 0, 0, 0xBF, 0xD0, 0, 0, 0, 0, 0, 0,
                            0x40, 0, 0, 0, 0, 0, 0, 0, 0xBF, 0xF0, 0, 0, 0, 0, 0, 0],
                           half)
    }

    // QuickTime states the width of the samples before compression.
    requireAiffStorage("ulaw", 16, .MuLaw, [0x00, 0x80, 0xFF, 0x7F], [-32_124, 32_124, 0, 0])
    requireAiffStorage("alaw", 16, .ALaw, [0x55, 0xD5, 0x2A, 0xAA], [-8, 8, -32_256, 32_256])
}

// Playback reads the requested frame position and converts the big-endian source before submission.
#test
{
    let path = audioTempPath("aiff-voice", "aif")
    defer discard catch File.delete(path)
    let bytes = aiffFixture(24)
    expect File.writeAllBytes(path, bytes.toSlice())
    let sound = expect SoundFile.load(path, preloadData: false)

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    discard expect voice.seekSampleFrame(1)
    let decoded = expect voice.readBuffer()
    audioAssertBufferBytes(decoded.buffer, decoded.size, [0xFE_u8, 0x7F, 0xFE, 0xFF])
    Swag.require(voice.streamCurSeek == sound.payloadSize())
}

#test
{
    let path = audioTempPath("aiff-bounds", "aiff")
    defer discard catch File.delete(path)

    let original = aiffFixture(16)
    for fieldOffset in [22_u64, 52_u64, 56_u64]     // COMM frames, SSND size and SSND offset.
    {
        var bytes  = original
        var writer = ByteStream.openWrite(ref bytes)
        writer.setPosition(fieldOffset)
        writer.writeBigEndian(0x7FFF_FFFF_u32)
        expect File.writeAllBytes(path, bytes.toSlice())
        requireError(try SoundFile.load(path, preloadData: false), Errors.InvalidFormatError)
    }

    // A file that is cut keeps its first complete sample frame, and one without any is refused.
    expect File.writeAllBytes(path, original[until original.count - 1])
    let cut = expect SoundFile.load(path)
    Swag.require(cut.isIncomplete() and cut.sampleFrameCount() == 1)
    Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref cut)).toSlice(), AiffSamples[until 2]))
    expect File.writeAllBytes(path, original[until original.count - 5])
    requireError(try SoundFile.load(path), Errors.InvalidFormatError)

    for compression in ["ima4", "NONE", "sowt"]
    {
        let bytes = aiffFile(compression == "NONE" ? 0 : (compression == "sowt" ? 33 : 16), compression, [0_u8, 0, 0, 0, 0, 0, 0, 0])
        expect File.writeAllBytes(path, bytes.toSlice())
        requireError(try SoundFile.load(path, preloadData: false), Errors.UnsupportedFormatError)
    }
}

func aiffChunk(name: string, content: [..] const u8, padded: bool)->Array!{u8}
{
    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBytes(cast([..] const u8, name))
    writer.writeBigEndian(cast(u32, content.count))
    writer.writeBytes(content)
    if padded and content.count & 1
    {
        writer.writeBigEndian(0_u8)
    }

    return result
}

// Returns a form of three mono frames of 24 bits, whose nine bytes make a sound chunk of odd length.
func aiffOddForm(padded: bool, after: [..] const u8)->Array!{u8}
{
    var content: Array!{u8}
    content.add(cast([..] const u8, "AIFF"))
    content.add(aiffChunk("COMM", [0, 1, 0, 0, 0, 3, 0, 24, 0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0], true).toSlice())
    content.add(aiffChunk("SSND", [0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9], padded).toSlice())
    content.add(after)
    return aiffChunk("FORM", content.toSlice(), false)
}

// GarageBand leaves out the pad of a sound chunk of odd length. The samples and the marker after it are read.
#test
{
    const Marker: [14] u8 = [0, 1, 0, 1, 0, 0, 0, 2, 3, 'H', 'e', 'y', 0, 0]
    let path   = audioTempPath("aiff-unpadded", "aif")
    let marker = aiffChunk("MARK", Marker[until 12], true)
    defer discard catch File.delete(path)
    for padded in [true, false]
    {
        for hasMarker in [true, false]
        {
            let bytes = aiffOddForm(padded, hasMarker ? marker.toSlice() : marker.toSlice()[until 0])
            expect File.writeAllBytes(path, bytes.toSlice())
            let sound = expect SoundFile.load(path, preloadData: false)
            Swag.require(sound.sampleFrameCount() == 3 and not sound.isIncomplete())
            Swag.require(Slice.equals((expect sound.readPayload(0, 9)).toSlice(), [1_u8, 2, 3, 4, 5, 6, 7, 8, 9]))

            let markers = expect SoundMarkers.read(path)
            Swag.require(markers.markers.count == (hasMarker ? 1_u64 : 0))
            if hasMarker
            {
                Swag.require(markers.markers[0].position == 2 and markers.markers[0].label == "Hey")
            }
        }
    }

    // Neither reading of what follows the sound makes sense, or one makes sense but the sound is too short.
    let broken = aiffOddForm(false, marker.toSlice()[until marker.count - 1])
    expect File.writeAllBytes(path, broken.toSlice())
    requireError(try SoundFile.load(path), Errors.InvalidFormatError)
    var short = aiffOddForm(false, marker.toSlice())
    short[12 + 8 + 5] = 4
    expect File.writeAllBytes(path, short.toSlice())
    requireError(try SoundFile.load(path), Errors.InvalidFormatError)
}
