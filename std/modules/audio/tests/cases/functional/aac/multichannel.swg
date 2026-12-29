#global #[Swag.StrictSafety]
using Core

// The six-channel ADTS fixture keeps a small PCM error against the FFmpeg 9.1 reference.
#test
{
    let soundPath = audioGetTestFixturePath("aac-lc-5.1-48000.aac")
    let sound     = expect SoundFile.load(soundPath, preloadData: false)
    let reference = expect File.readAllBytes(audioGetTestFixturePath("aac-lc-5.1-48000.pcm"))
    Swag.require(sound.sampleEncoding() == .AacLc)
    Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == 6)
    Swag.require(sound.sampleFrameCount() == 25_600)
    Swag.require(sound.speakerChannelMask() == 0x3F)
    Swag.require(reference.count == 25_600 * 6 * #sizeof(s16))

    var decoded: Array!{s16}
    expect sound.decodePcm16(func|ref decoded|(part: [..] const s16)->bool
    {
        decoded.add(part)
        return true
    })
    Swag.require(decoded.count == 25_600 * 6)

    let expected = audioPcm16Samples(reference.toSlice())
    var maximum  = 0_s32
    var squares  = 0_u64
    for sample, index in decoded
    {
        let delta = Math.abs(cast(s32, sample) - cast(s32, expected[index]))
        maximum = Math.max(maximum, delta)
        squares += cast(u64, delta * delta)
    }

    let rms = Math.sqrt(cast(f64, squares) / cast(f64, decoded.count))
    Swag.require(maximum < 64 and rms < 2.0)
}
