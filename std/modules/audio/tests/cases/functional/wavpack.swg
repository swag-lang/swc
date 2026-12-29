#global #[Swag.StrictSafety]
#global private

using Core, Hash

// The checksums of the PCM16 samples of the WavPack fixtures, as another decoder gives them.
const Fixtures: [..] const struct {name: string, rate, channels: u32, frames: u64, crc: u32} = [
    {name: "wavpack-stereo-44100.wv",       rate: 44_100, channels: 2, frames: 12_000, crc: 0x41C9E8E6},
    {name: "wavpack-mono8-22050.wv",        rate: 22_050, channels: 1, frames: 9000,   crc: 0x5FAA9834},
    {name: "wavpack-stereo24-96000.wv",     rate: 96_000, channels: 2, frames: 6000,   crc: 0x0739985E},
    {name: "wavpack-float-48000.wv",        rate: 48_000, channels: 2, frames: 6000,   crc: 0x2F797F1D},
    {name: "wavpack-false-stereo-48000.wv", rate: 48_000, channels: 2, frames: 6000,   crc: 0x9981758A},
    {name: "fate-false-stereo.wv",          rate: 44_100, channels: 2, frames: 22_050, crc: 0x3A7AA960},
    {name: "fate-hybrid-clipping.wv",       rate: 32_000, channels: 2, frames: 32_000, crc: 0x79511F43},
    {name: "fate-hybrid-float.wv",          rate: 48_000, channels: 2, frames: 24_000, crc: 0x19B20F26},
    {name: "fate-hybrid-4.0-32bit.wv",      rate: 48_000, channels: 4, frames: 24_000, crc: 0xB6FBE549}]

func checksum(samples: [..] const s16)->u32
{
    return Crc32.compute(Slice.asBytes(samples))
}

func openBytes(bytes: [..] const u8)->SoundFile fail
{
    let path = audioRunTempPath("wavpack", "wv")
    try File.writeAllBytes(path, bytes)
    return try SoundFile.load(path, preloadData: false)
}

func closeBytes()
{
    discard catch File.delete(audioRunTempPath("wavpack", "wv"))
}

// Integer and floating-point sound, lossless and hybrid, plays the samples of another decoder.
#test
{
    for fixture in Fixtures
    {
        let soundPath = audioGetTestFixturePath(fixture.name)
        let sound = expect SoundFile.load(soundPath, preloadData: false)
        Swag.require(sound.sampleEncoding() == .WavPack, fixture.name)
        Swag.require(sound.sampleRateHz() == fixture.rate and sound.numChannels() == fixture.channels, fixture.name)
        Swag.require(sound.sampleFrameCount() == fixture.frames, fixture.name)
        let pcm = expect audioDecodeSoundPcm16(sound)
        Swag.require(checksum(pcm.toSlice()) == fixture.crc, fixture.name)
    }
}

// Every packet decodes alone, so any range has the samples of the whole.
#test
{
    let soundPath = audioGetTestFixturePath("wavpack-stereo-44100.wv")
    let sound = expect SoundFile.load(soundPath, preloadData: false)
    let whole = expect audioDecodeSoundPcm16(sound)
    var part: [2 * 1500] s16
    for first in [0_u64, 1, 2999, 3000, 7400, 10_500]
    {
        expect sound.decodePcm16(first, part)
        Swag.require(Slice.equals(part, whole.toSlice()[first * 2 until (first + 1500) * 2]))
    }
}

// The blocks of a Matroska track leave out the fields the container states.
#test
{
    let soundPath = audioGetTestFixturePath("wavpack-quad.mka")
    let sound  = expect SoundFile.load(soundPath)
    let nativePath = audioGetTestFixturePath("fate-hybrid-4.0-32bit.wv")
    let native = expect SoundFile.load(nativePath)
    Swag.require(sound.sampleEncoding() == .WavPack and sound.sampleFrameCount() == native.sampleFrameCount())
    let pcm      = expect audioDecodeSoundPcm16(sound)
    let expected = expect audioDecodeSoundPcm16(native)
    Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()))
}

// Foreign bytes before the first block and tags after the last do not matter.
#test
{
    defer closeBytes()
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("wavpack-mono8-22050.wv"))
    var file: Array!{u8}
    file.resize(5000)
    file.add(bytes.toSlice())
    file.add(cast([..] const u8, "APETAGEX and what follows it, long enough for a block header"))
    let sound = expect openBytes(file.toSlice())
    Swag.require(sound.sampleFrameCount() == 9000 and not sound.isIncomplete())
    let pcm = expect audioDecodeSoundPcm16(sound)
    Swag.require(checksum(pcm.toSlice()) == 0x5FAA9834)
}

// A damaged block fails its checksum instead of playing noise.
#test
{
    defer closeBytes()
    var bytes = expect File.readAllBytes(audioGetTestFixturePath("wavpack-stereo-44100.wv"))
    bytes[bytes.count - 200] ^= 0x10
    let sound = expect openBytes(bytes.toSlice())
    requireError(try audioDecodeSoundPcm16(sound), Errors.InvalidFormatError)
}

// DSD sound is refused by its name, as the first block states it.
#test
{
    defer closeBytes()
    var bytes = expect File.readAllBytes(audioGetTestFixturePath("wavpack-mono8-22050.wv"))
    bytes[27] |= 0x80     // The highest of the flags.
    requireError(try openBytes(bytes.toSlice()), Errors.UnsupportedFormatError)
}
