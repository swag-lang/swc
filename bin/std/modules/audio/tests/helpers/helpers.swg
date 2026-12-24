#global internal

using Swag, Core

func audioAssertFloat(actual, expected: f32, epsilon = 0.0001_f32)
{
    Swag.require(Math.isEqualEpsilon(actual, expected, epsilon))
}

func audioAssertBufferBytes(actual: maybe [*] void, actualSize: u64, expected: [..] const u8)
{
    Swag.require(actualSize == expected.count)
    Swag.require(Slice.equals(Swag.makeSlice(cast(maybe [*] const u8, actual), actualSize), expected))
}

func audioAssertSamples(actual: [..] const u8, expected: [..] const s16)
{
    Swag.require(actual.count == expected.count * #sizeof(s16))
    let samples = cast([*] const s16, actual.buffer)
    for index in expected.count
    {
        Swag.require(samples[index] == expected[index])
    }
}

// Resolves a required fixture from the Audio test tree wherever the caller lives.
func audioGetTestFixturePath(fileName: string)->String
{
    let extension = Path.extension(fileName) orelse ""
    Swag.require(extension.count > 1)
    let path = Path.combine(testSourceRoot(), "fixtures", String.toLower(extension[1 to]), fileName)
    Swag.require(File.exists(path))
    return path
}

// Keeps the requested extension because it can select the codec under test.
func audioTempPath(label, extension: string)->String
{
    let fileName = Format.toString("audio-%-%.%", label, Guid128.random(), extension)
    return Path.combine(Env.getSpecialDirectory(.Temp), fileName)
}

// Tells the files of this test run from those of another one.
private var g_TempRun: Guid128

// Names the same file at each call of a test run, for a test that writes it again and again.
func audioRunTempPath(label, extension: string)->String
{
    if g_TempRun == Guid128{}
    {
        g_TempRun = Guid128.random()
    }

    return Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("audio-%-%.%", label, g_TempRun, extension))
}

// Collects the complete interleaved PCM16 stream through the sound file decoder.
func audioDecodeSoundPcm16(sound: *const SoundFile)->Array!{s16} fail
{
    var result: #returntype
    try sound.decodePcm16(func|result = ref result|(samples: [..] const s16)->bool
    {
        result.add(samples)
        return true
    })

    return result
}

// Collects the complete interleaved Float32 stream through the sound file decoder.
func audioDecodeSoundFloat32(sound: *const SoundFile)->Array!{f32} fail
{
    var result: #returntype
    try sound.decodeFloat32(func|ref result|(samples: [..] const f32)->bool
    {
        result.add(samples)
        return true
    })

    return result
}

// Creates a voice of the silent engine that decodes to PCM16 whatever the precision of its sound, to compare its
// buffers with PCM16 samples. The caller owns it.
func audioCreatePcm16Voice(sound: *const SoundFile)->*Voice fail
{
    let voice = try Voice.create(sound)
    voice.requestedEncoding = .Pcm16
    return voice
}

// Returns the samples of a buffer that a voice gives its device, which is PCM16 or Float32.
func audioVoiceSamples(voice: *Voice, buffer: maybe [*] const void, size: u64)->Array!{f32}
{
    var result: #returntype
    if voice.requestedEncoding == .Float32
    {
        result.add(Swag.makeSlice(cast([*] const f32, unwrap buffer), size / #sizeof(f32)))
        return result
    }

    Swag.require(voice.requestedEncoding == .Pcm16)
    for sample in Swag.makeSlice(cast([*] const s16, unwrap buffer), size / #sizeof(s16))
    {
        result.add(cast(f32, sample) / 32_768)
    }

    return result
}

func audioDecodePcmToPcm16(sourceEncoding: SoundFileEncoding,
                           source: [..] u8,
                           destinationCapacity: u64)->{ destination: Array!{u8}, progress: CodecProgress } fail
{
    var codec: CodecPcmToPcm16
    let allocator = unwrap Swag.getContext().allocator
    codec.configure(sourceEncoding, .Pcm16, #typeof(CodecPcmToPcm16), allocator)

    var result: #returntype
    result.destination.resize(destinationCapacity)
    let itf: ICodec       = ref codec
    let destinationBuffer = result.destination.storage()
    result.progress = try itf.decode(destinationBuffer, result.destination.count, source.buffer, source.count)
    return result
}

private func testSourceRoot()->String
{
    let helpersDir = Path.directoryName(#curlocation.fileName)
    return unwrap Path.directoryName(helpersDir)
}

// Returns the power of one frequency in one channel of interleaved PCM16, measured by correlation.
func audioTonePower(samples: [*] const s16,
                    firstFrame,
                    frameCount,
                    channels,
                    channel: u64,
                    frequency: f64,
                    sampleRate = 48_000.0_f64)->f64
{
    var real, imaginary: f64
    for frame in frameCount
    {
        let angle = 2.0 * Math.ConstF64.Pi * frequency * cast(f64, frame) / sampleRate
        let value = cast(f64, samples[(firstFrame + frame) * channels + channel])
        real      += value * Math.cos(angle)
        imaginary -= value * Math.sin(angle)
    }

    return real * real + imaginary * imaginary
}

// Requires a sine of `amplitude`, from 0 to 1, in one channel of PCM16 at 48,000 Hz, within the
// fraction `tolerance` of it.
//
// The measure takes a tenth of a second, so `frequency` is a multiple of ten hertz.
func audioRequireTone(samples: [..] const s16, firstFrame, channels, channel: u64, frequency, amplitude: f64, tolerance = 0.05_f64)
{
    const Frames = 4_800_u64
    Swag.require((firstFrame + Frames) * channels <= samples.count)
    let power  = audioTonePower(samples.buffer, firstFrame, Frames, channels, channel, frequency)
    let actual = 2 * Math.sqrt(power) / cast(f64, Frames) / 32_768
    Swag.require(Math.abs(actual - amplitude) < tolerance * amplitude)
}

// Returns `samples` as the nearest PCM16 values.
func audioRoundToPcm16(samples: [..] const f32)->Array!{s16}
{
    var result: #returntype
    result.reserve(samples.count)
    for sample in samples
    {
        result.add(cast(s16, quantizeSample(sample, 32_768)))
    }

    return result
}
