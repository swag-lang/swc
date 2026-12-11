#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Classic and extensible Float64 WAVE files preserve channel order and clipped PCM16 values.
#test
{
    let wanted = expect File.readAllBytes(audioGetTestFixturePath("wav-float64.pcm"))
    discard expect createNoSoundEngine()
    defer destroyEngine()

    for name in ["wav-float64.wav", "wav-float64-extensible.wav"]
    {
        for preload in [false, true]
        {
            let sound = expect SoundFile.load(audioGetTestFixturePath(name), preloadData: preload)
            Swag.require(sound.sampleEncoding() == .Float64 and sound.isDataPreloaded() == preload)
            Swag.require(sound.sampleFrameCount() == 8 and
                         sound.numChannels() == 2 and
                         sound.sampleRateHz() == 48_000)

            var decoded: [16] s16
            expect sound.decodePcm16(0, decoded)
            audioAssertBufferBytes(ref decoded[0], #sizeof(decoded), wanted.toSlice())

            let voice = expect Voice.create(ref sound)
            defer voice.destroy()
            discard expect voice.seekSampleFrame(3)
            let block = expect voice.readBuffer()
            audioAssertBufferBytes(block.buffer, block.size, wanted.toSlice()[3 * 4 to])
        }
    }
}

// PCM16 truncates finite fractions at double precision, saturates infinities, and silences NaN.
#test
{
    const Expected: [22] s16 = [
        0, Swag.S16.Max, Swag.S16.Min, 0, 0, 1, -1, 0, 0, 1, -1, 0,
        Swag.S16.Max, Swag.S16.Min, 0, 0, Swag.S16.Max, Swag.S16.Min, 0, 0, 0, 0]
    let sound = expect SoundFile.load(audioGetTestFixturePath("wav-float64-edge-values.wav"), preloadData: false)
    var decoded: [Expected.count] s16
    expect sound.decodePcm16(0, decoded)
    Swag.require(Slice.equals(decoded, Expected))
}

// Odd Float64 sample counts exercise the final scalar lane after vector pairs.
#test
{
    var source: [9] f64 = [-2.0_f64, -1.0, -0.5, -0.000030517578125, -0.1, 0.0, 0.1, 0.5, 2.0]
    let decoded         = expect audioDecodePcmToPcm16(.Float64,
                                                       cast([..] u8, source),
                                                       source.count * #sizeof(s16))
    Swag.require(decoded.progress.bytesWritten == source.count * #sizeof(s16))
    Swag.require(decoded.progress.bytesRead == source.count * #sizeof(f64))
    audioAssertSamples(decoded.destination.toSlice(), [
        -32768_s16, -32768, -16384, -1, -3276, 0, 3276, 16384, 32767])
}
