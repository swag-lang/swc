#global #[Swag.StrictSafety]
using Core

private func aacCheckExternalReference(name: string, channels: u32, frames: u64)
{
    let audioPath = audioGetTestFixturePath(Format.toString("%.aac", name).toString())
    let pcmPath   = audioGetTestFixturePath(Format.toString("%.pcm", name).toString())
    let sound     = expect SoundFile.load(audioPath, preloadData: false)
    let reference = expect File.readAllBytes(pcmPath)
    Swag.require(sound.sampleEncoding() == .AacLc)
    Swag.require(sound.sampleRateHz() == 44_100 and sound.numChannels() == channels)
    Swag.require(sound.sampleFrameCount() == frames)
    Swag.require(reference.count == frames * channels * #sizeof(s16))

    var decoded: Array!{s16}
    expect sound.decodePcm16(func|ref decoded|(part: [..] const s16)->bool
    {
        decoded.add(part)
        return true
    })
    Swag.require(decoded.count == frames * channels)

    let expected = audioPcm16Samples(reference.toSlice())
    for sample, index in decoded
    {
        Swag.require(Math.abs(cast(s32, sample) - cast(s32, expected[index])) <= 1)
    }
}

// FDK AAC 2.0.3 encodes a swept mono tone at 64 kb/s. The PCM reference is from FFmpeg 9.1.
#test
{
    aacCheckExternalReference("aac-lc-mono-44100-fdk", 1, 28_672)
}

// FFmpeg 9.1 encodes staggered stereo attacks at 128 kb/s using all four window sequences.
// Noise substitution and intensity stereo are disabled to isolate the transform transitions.
#test
{
    aacCheckExternalReference("aac-lc-stereo-44100-transients", 2, 27_648)
}

// FFmpeg 9.1 encodes the staggered attacks with intensity stereo and no noise substitution.
#test
{
    aacCheckExternalReference("aac-lc-stereo-44100-intensity", 2, 27_648)
}

// Bands that hold noise keep the level that FFmpeg 6.1.1 gives them. Their samples have no reference, since
// every decoder draws its own noise.
#test
{
    const Levels: [2] f64 = [1348.1, 678.3]
    let soundPath = audioGetTestFixturePath("aac-lc-stereo-48000-noise.aac")
    let sound   = expect SoundFile.load(soundPath)
    let samples = expect audioDecodeSoundPcm16(ref sound)
    for level, channel in Levels
    {
        // Differences of neighbors leave the tones out.
        var energy = 0_f64
        let frames = samples.count / 2
        for index in 1 until frames
        {
            let step = cast(f64, samples[index * 2 + channel]) - samples[index * 2 - 2 + channel]
            energy += step * step
        }

        Swag.require(Math.abs(Math.sqrt(energy / frames) / level - 1) < 0.04)
    }

    // The noise of a packet is the same wherever reading starts.
    const From = 10_000_u64
    var part: Array!{s16}
    part.resize(samples.count - 2 * From)
    expect sound.decodePcm16(From, part.toSlice())
    Swag.require(Slice.equals(part.toSlice(), samples.toSlice()[2 * From until]))
}
