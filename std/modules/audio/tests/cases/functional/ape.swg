#global #[Swag.StrictSafety]
#global private

using Core, Hash

// The checksums of the PCM16 samples of the Monkey's Audio fixtures.
const Fixtures: [..] const struct {name: string, rate, channels: u32, frames: u64, crc: u32} = [
    {name: "ape-fast-stereo-44100.ape",        rate: 44100, channels: 2, frames: 12000, crc: 0x41C9E8E6},
    {name: "ape-normal-stereo-44100.ape",      rate: 44100, channels: 2, frames: 12000, crc: 0x41C9E8E6},
    {name: "ape-high-mono-48000.ape",          rate: 48000, channels: 1, frames: 9000,  crc: 0xA0DFE59F},
    {name: "ape-extra-high-stereo8-22050.ape", rate: 22050, channels: 2, frames: 9000,  crc: 0xF500A8C5},
    {name: "ape-insane-silences-44100.ape",    rate: 44100, channels: 2, frames: 9000,  crc: 0xF0FBD120},
    {name: "ape-normal-noise-44100.ape",       rate: 44100, channels: 2, frames: 6000,  crc: 0x353C3758},
    {name: "fate-24bit-stereo.ape",            rate: 44100, channels: 2, frames: 2304,  crc: 0x6D0C85C2},
    {name: "fate-24bit-mono.ape",              rate: 44100, channels: 1, frames: 4612,  crc: 0x4C21DD80},
    {name: "fate-24bit-mono-fast.ape",         rate: 44100, channels: 1, frames: 128,   crc: 0x6EA3E4B7},
    {name: "fate-24bit-mono-older.ape",        rate: 44100, channels: 1, frames: 13230, crc: 0xC8DC0D55}]

func checksum(samples: [..] const s16)->u32
{
    return Crc32.compute(Slice.asBytes(samples))
}

func openBytes(bytes: [..] const u8)->SoundFile fail
{
    let path = audioRunTempPath("ape", "ape")
    try File.writeAllBytes(path, bytes)
    return try SoundFile.load(path, preloadData: false)
}

func closeBytes()
{
    discard catch File.delete(audioRunTempPath("ape", "ape"))
}

// Every compression level and sample width plays the samples that were coded.
#test
{
    for fixture in Fixtures
    {
        let soundPath = audioGetTestFixturePath(fixture.name)
        let sound = expect SoundFile.load(soundPath, preloadData: false)
        Swag.require(sound.sampleEncoding() == .Ape, fixture.name)
        Swag.require(sound.sampleRateHz() == fixture.rate and sound.numChannels() == fixture.channels, fixture.name)
        Swag.require(sound.sampleFrameCount() == fixture.frames and not sound.isIncomplete(), fixture.name)
        let pcm = expect audioDecodeSoundPcm16(sound)
        Swag.require(checksum(pcm.toSlice()) == fixture.crc, fixture.name)
    }
}

// A range starts from the first piece of its frame, wherever it is in that frame.
#test
{
    let soundPath = audioGetTestFixturePath("fate-24bit-mono-older.ape")
    let sound = expect SoundFile.load(soundPath, preloadData: false)
    let whole = expect audioDecodeSoundPcm16(sound)
    var part: [1500] s16
    for first in [0_u64, 1, 4607, 4608, 9000, 11_730]
    {
        expect sound.decodePcm16(first, part)
        Swag.require(Slice.equals(part, whole.toSlice()[first until first + 1500]))
    }

    let framesPath = audioGetTestFixturePath("ape-normal-stereo-44100.ape")
    let frames  = expect SoundFile.load(framesPath, preloadData: false)
    let samples = expect audioDecodeSoundPcm16(frames)
    Swag.require(frames.packetCount() == 6)
    var pair: [2 * 1500] s16
    for first in [0_u64, 4700, 5002, 5003, 8000, 9700, 10_500]
    {
        expect frames.decodePcm16(first, pair)
        Swag.require(Slice.equals(pair, samples.toSlice()[first * 2 until (first + 1500) * 2]))
    }
}

// A damaged frame fails its checksum instead of playing noise.
#test
{
    defer closeBytes()
    var bytes = expect File.readAllBytes(audioGetTestFixturePath("ape-normal-stereo-44100.ape"))
    bytes[bytes.count - 2000] ^= 0x10
    let sound = expect openBytes(bytes.toSlice())
    requireError(try audioDecodeSoundPcm16(sound), Errors.InvalidFormatError)
}

// Versions with another decoder and unread sample formats are refused by their names.
#test
{
    defer closeBytes()
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("fate-24bit-mono-fast.ape"))

    var older = bytes
    older[4] = 0x6E
    older[5] = 0x0F
    var failure: Swag.Error
    discard catch openBytes(older.toSlice()) into failure
    Swag.require(failure.value() is Errors.UnsupportedFormatError)
    Swag.require(Slice.findSubslice(Errors.message(failure.value()), "3.95") != Swag.U64.Max)

    // The number of channels, then the bits of a sample.
    var wide = bytes
    wide[52 + 18] = 6
    requireError(try openBytes(wide.toSlice()), Errors.UnsupportedFormatError)
    var deep = bytes
    deep[52 + 16] = 32
    requireError(try openBytes(deep.toSlice()), Errors.UnsupportedFormatError)
}

// Sizes and offsets that lead outside the file are refused.
#test
{
    defer closeBytes()
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("ape-normal-stereo-44100.ape"))
    for place in [8_u64, 12, 16, 52 + 4, 52 + 12, 52 + 24]
    {
        var damaged = bytes
        damaged[place + 3] = 0x7F
        requireError(try openBytes(damaged.toSlice()), Errors.InvalidFormatError)
    }
}
