#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

const FullScale = 8_388_608.0_f32

// Signals that suit each way to write a block of 24-bit samples.
enum Signal
{
    Silence
    Constant
    Tone
    Noise
    Loud
    Narrow
    Duplicated
    Opposed
}

const Signals: [..] const Signal = [.Silence, .Constant, .Tone, .Noise, .Loud, .Narrow, .Duplicated, .Opposed]

func deepSample(signal: Signal, frame, channel: u64)->s32
{
    let noise = cast #bit(s32, cast #wrap(u32, (frame * 8 + channel + 1) * 2_654_435_761))
    let phase = cast(f64, frame) * (0.031 + 0.002 * cast(f64, channel))
    switch signal
    {
    case .Silence:    return 0
    case .Constant:   return -8_388_608 + cast(s32, channel)
    case .Tone:       return cast(s32, Math.round(Math.sin(phase) * 7_000_000))
    case .Noise:      return noise >> 8
    case .Loud:       return noise < 0 ? -8_388_608 : 8_388_607
    case .Narrow:     return (noise >> 20) << 8
    case .Duplicated: return cast(s32, Math.round(Math.sin(cast(f64, frame) * 0.05) * 5_000_000)) + (noise >> 24)
    case .Opposed:    return (channel & 1 ? 8_388_607 : -8_388_608) + (noise & 0xFF) * (channel & 1 ? -1 : 1)
    }
}

func deepSamples(signal: Signal, frames, channels: u64)->Array!{f32}
{
    var result: #returntype
    result.reserve(frames * channels)
    for frame in frames
    {
        for channel in channels
        {
            let source = signal == .Duplicated ? 0_u64 : channel
            result.add(cast(f32, deepSample(signal, frame, source)) / FullScale)
        }
    }

    return result
}

func requireDeepFile(path: string, expected: [..] const f32, channels: u16, label: string)
{
    let sound = expect SoundFile.load(path, preloadData: false)
    Swag.require(sound.sampleValidBits() == 24 and sound.numChannels() == channels, label)
    Swag.require(Slice.equals((expect audioDecodeSoundFloat32(sound)).toSlice(), expected), label)
}

// Every kind of signal comes back bit for bit, in blocks of all lengths, and resumes after a flush.
#test
{
    for channels in [1_u16, 2, 3, 8]
    {
        for signal in Signals
        {
            for frames in [1_u64, 2, 3, 5, 17, 4_096, 4_800, 9_001]
            {
                let label = Format.toString("%, % channels, % frames", signal, channels, frames)
                let path  = audioTempPath("flac-deep", "flac")
                defer discard catch File.delete(path)
                let samples = deepSamples(signal, frames, channels)
                let cut     = frames / 3 * channels
                scope
                {
                    var writer = expect Flac.Writer.create(path.toString(), channels, 96_000, .Pcm24)
                    expect writer.addFloat32Frames(samples.toSlice()[until cut])
                    expect writer.flush()
                }

                var writer = expect Flac.Writer.resume(path.toString())
                Swag.require(writer.sampleFrameCount() == frames / 3, label)
                expect writer.addFloat32Frames(samples.toSlice()[cut until])
                expect writer.end()
                requireDeepFile(path.toString(), samples.toSlice(), channels, label)

                // The checksum of the samples that the header holds is the one of the whole sound.
                var again = expect Flac.Writer.resume(path.toString())
                Swag.require(again.sampleFrameCount() == frames, label)
                expect again.end()
            }
        }
    }
}

func deepFileSize(signal: Signal, encoding: SoundFileEncoding)->u64
{
    let path = audioTempPath("flac-deep-size", "flac")
    defer discard catch File.delete(path)
    let samples = deepSamples(signal, 48_000, 2)
    var writer  = expect Flac.Writer.create(path.toString(), 2, 48_000, encoding)
    expect writer.addFloat32Frames(samples.toSlice())
    expect writer.end()
    return writer.writtenByteCount()
}

// Predictable sound takes less room, and samples without low bits take the room of a 16-bit file.
#test
{
    const Raw = 48_000_u64 * 6
    Swag.require(deepFileSize(.Silence, .Pcm24) < 400)
    Swag.require(deepFileSize(.Tone, .Pcm24) < Raw / 3)
    Swag.require(deepFileSize(.Duplicated, .Pcm24) < Raw * 11 / 48)
    Swag.require(deepFileSize(.Noise, .Pcm24) < Raw + Raw / 500)
    let narrow = deepFileSize(.Narrow, .Pcm24)
    Swag.require(narrow <= deepFileSize(.Narrow, .Pcm16) * 101 / 100)
}

// Float32 samples round to the width of the file, saturate, and are silence when they are no numbers.
#test
{
    const Source: [6] f32 = [1.5, -1.5, 0.25 + 0.4 / 32_768, Swag.F32.NaN, Swag.F32.Inf, -1.6 / 32_768]
    const Narrow: [6] s16 = [32_767, -32_768, 8_192, 0, 0, -2]
    let path = audioTempPath("flac-float32", "flac")
    defer discard catch File.delete(path)
    var writer = expect Flac.Writer.create(path.toString(), 2, 48_000)
    expect writer.addFloat32Frames(Source)
    requireError(try writer.addFloat32Frames(Source[until 3]), BadParameterError)
    expect writer.end()
    let narrow = expect audioDecodeSoundPcm16(expect SoundFile.load(path.toString()))
    Swag.require(Slice.equals(narrow.toSlice(), Narrow))

    var deep = expect Flac.Writer.create(path.toString(), 2, 48_000, .Pcm24)
    expect deep.addFrames(Narrow)
    expect deep.addFloat32Frames(Source)
    expect deep.end()
    let wide = expect audioDecodeSoundFloat32(expect SoundFile.load(path.toString()))
    for sample, index in Narrow
    {
        Swag.require(wide[index] == cast(f32, sample) / 32_768)
    }

    Swag.require(wide[6] == 8_388_607 / FullScale and wide[7] == -1 and wide[9] == 0 and wide[10] == 0)
    Swag.require(wide[8] == Math.round(Source[2] * FullScale) / FullScale)
    requireError(try Flac.Writer.create(path.toString(), 2, 48_000, .Float32), BadParameterError)
}

// A 24-bit recording goes through the resampler to a FLAC file without a step in 16 bits.
#test
{
    const Frames = 48_000_u64
    var source: Array!{f32}
    for frame in Frames
    {
        // Every sample is under half a step of 16 bits.
        source.add(cast(f32, Math.sin(cast(f64, frame) * 2 * Math.ConstF64.Pi * 440 / 48_000)) * (100 / FullScale))
    }

    let path = audioTempPath("flac-resampled", "flac")
    defer discard catch File.delete(path)
    var output: Array!{f32}
    var resampler = expect Resampler.create(48_000, 44_100, 1)
    expect resampler.addFrames(source.toSlice(), ref output)
    expect resampler.end(ref output)
    var writer = expect Flac.Writer.create(path.toString(), 1, 44_100, .Pcm24)
    expect writer.addFloat32Frames(output.toSlice())
    expect writer.end()
    let decoded = expect audioDecodeSoundFloat32(expect SoundFile.load(path.toString()))
    Swag.require(decoded.count == output.count)
    var signal, noise: f64
    for frame in 4_410_u64 until 39_690
    {
        let expected = Math.sin(cast(f64, frame) * 2 * Math.ConstF64.Pi * 440 / 44_100) * (100 / FullScale)
        let error    = cast(f64, decoded[frame]) - expected
        signal += expected * expected
        noise  += error * error
    }

    // Rounding to 24 bits alone leaves 48 decibels here, and to 16 bits nothing at all.
    Swag.require(signal > 10_000 * noise, Format.toString("signal %, noise %", signal, noise))
}
