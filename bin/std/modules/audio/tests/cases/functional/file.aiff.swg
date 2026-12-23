#global private

using Swag, Core

const AiffSamples: [4] s16 = [-32_767_s16, 4_660, 32_766, -2]

func aiffFixture(bits: u16, compression: string = "")->Array!{u8}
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
    writer.writeBigEndian(10_u32 + 4 * (cast(u32, bits) / 8))
    writer.writeBigEndian(2_u32)     // The first sound sample begins after two offset bytes.
    writer.writeBigEndian(0_u32)     // No block alignment.
    writer.writeBytes([0xFE_u8, 0xED])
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

    writer.setPosition(4)
    writer.writeBigEndian(cast(u32, bytes.count - 8))
    return bytes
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
    let voice = expect Voice.create(ref sound)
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

    for compression in ["fl32", "twos"]
    {
        let bytes = aiffFixture(compression == "twos" ? 24 : 16, compression)
        expect File.writeAllBytes(path, bytes.toSlice())
        requireError(try SoundFile.load(path, preloadData: false), Errors.UnsupportedFormatError)
    }
}
