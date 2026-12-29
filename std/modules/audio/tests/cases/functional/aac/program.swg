#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

// How far rounding may put a sample from the one FFmpeg decodes.
const Tolerance = 2

func requireNearReference(samples: [..] const s16, referenceName: string, firstSample: u64)
{
    let bytes     = expect File.readAllBytes(audioGetTestFixturePath(referenceName))
    let reference = audioPcm16Samples(bytes.toSlice())
    Swag.require(firstSample + reference.count <= samples.count)
    for sample, index in reference
    {
        Swag.require(Math.abs(cast(s32, samples[firstSample + index]) - cast(s32, sample)) <= Tolerance)
    }
}

func requireWindow(sound: *const SoundFile, samples: [..] const s16, first, count: u64)
{
    let channels = sound.numChannels()
    var window: Array!{s16}
    window.resize(count * channels)
    expect sound.decodePcm16(first, window.toSlice())
    Swag.require(Slice.equals(window.toSlice(), samples[first * channels until (first + count) * channels]))
}

// The program names eight channels. The elements come in any order, with pulses and two coupling channels: one
// adds lines, also to a channel that codes fewer lines than it, and the other one adds samples.
#test
{
    const FirstFrame = 1024_u64
    var first: Array!{s16}
    for name in ["aac-program-7.1-48000.aac", "aac-program-7.1-48000.m4a", "aac-program-7.1-48000.mka"]
    {
        let soundPath = audioGetTestFixturePath(name)
        let sound   = expect SoundFile.load(soundPath)
        let samples = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(sound.numChannels() == 8 and sound.sampleRateHz() == 48_000, name)
        Swag.require(sound.speakerChannelMask() == 0xFF and not sound.hasUnmappedLayout(), name)
        requireNearReference(samples.toSlice(), "aac-program-7.1-48000.pcm", FirstFrame * 8)
        requireWindow(ref sound, samples.toSlice(), 2500, 1000)
        if first.isEmpty()
        {
            first = samples
        }

        Swag.require(Slice.equals(samples.toSlice(), first.toSlice()), name)
    }
}

// Frames of 960 samples, with the four window sequences and pulses.
#test
{
    for name in ["aac-960-stereo-44100.latm", "aac-960-stereo-44100.caf"]
    {
        let soundPath = audioGetTestFixturePath(name)
        let sound   = expect SoundFile.load(soundPath)
        let samples = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(sound.numChannels() == 2 and sound.sampleFrameCount() == 10 * 960, name)
        requireNearReference(samples.toSlice(), "aac-960-stereo-44100.pcm", 0)
        requireWindow(ref sound, samples.toSlice(), 4000, 1500)
    }

    var unread: ByteSource
    let format = expect aacFormat([0x12, 0x14], ref unread, [])
    Swag.require(format.packetFrames == 960 and format.coreFrames == 960)
}

func requireLayout(record: [..] const u8, channels, mask: u32)
{
    let layout = Aac.programLayout(record, channels)
    Swag.require(layout.speakerMask == mask and layout.isUnmapped == not mask)
}

// The elements of a program go to the WAVE positions they stand for.
#test
{
    // A side pair and a back center, a side pair alone, which is at the back, and two back pairs.
    requireLayout([0x11, 0x80, 0x04, 0xC8, 0x44, 0x00, 0x01, 0x08, 0x84, 0x00], 6, 0x0707)
    requireLayout([0x11, 0x80, 0x04, 0xC8, 0x40, 0x00, 0x01, 0x08, 0x80, 0x00], 5, 0x0037)
    requireLayout([0x11, 0x80, 0x04, 0xC4, 0x09, 0x00, 0x21, 0x19, 0x00, 0x00], 7, 0x063B)

    // Two single channels after the center are a pair.
    requireLayout([0x11, 0x80, 0x04, 0xCC, 0x00, 0x00, 0x00, 0x11, 0x00, 0x00], 3, 0x0007)

    // Three pairs in front, and a center after a pair, have no place.
    requireLayout([0x11, 0x80, 0x04, 0xCC, 0x00, 0x00, 0x21, 0x19, 0x00, 0x00], 6, 0)
    requireLayout([0x11, 0x80, 0x04, 0xCC, 0x00, 0x00, 0x20, 0x08, 0x80, 0x00], 5, 0)
}

func requireRefusal(record: [..] const u8, message: string)
{
    var error: Swag.Error
    discard catch Aac.AudioConfig.parse(record) into error
    Swag.require(Core.Errors.message(error.value()) == message, message)
}

// A program with too many channels, none, or a cut one is refused, and so is a stream that changes its own.
#test
{
    requireRefusal([0x11, 0x80, 0x04, 0xCC, 0x08, 0x00, 0x01, 0x08, 0xCA, 0x60, 0x00], "audio decoder supports AAC programs of up to eight channels")
    requireRefusal([0x11, 0x80, 0x04, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00], "AAC program configuration has no channels")
    requireRefusal([0x11, 0x80, 0x04, 0xC8, 0x44, 0x00], "AAC program configuration is truncated")

    // The fifth access unit states the program again: here with another tag for its first element.
    var bytes = expect File.readAllBytes(audioGetTestFixturePath("aac-program-7.1-48000.aac"))
    var at    = 0_u64
    for _ in 4
    {
        at += (expect elementaryFrame(.AacLc, bytes[at until])).byteSize
    }

    bytes[at + 11] ^= 0x02
    let path = audioTempPath("aac-program", "aac")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())
    let sound = expect SoundFile.load(path)
    var error: Swag.Error
    discard catch audioDecodeSoundPcm16(ref sound) into error
    Swag.require(Core.Errors.message(error.value()) == "AAC stream changes its program configuration")
}
