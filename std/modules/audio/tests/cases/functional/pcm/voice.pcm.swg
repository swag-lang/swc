#global private

using Swag, Core

// A voice seeks to the block holding the target frame and discards the frames before it, so the
// samples heard after a seek are the same ones a decode from the start reaches.
#test
{
    destroyEngine()
    discard expect createNoSoundEngine()
    defer destroyEngine()

    var sound  = expect SoundFile.load(audioGetTestFixturePath("adpcm-ms-stereo-22050.wav").toString())
    let wanted = expect audioDecodeSoundPcm16(ref sound)
    let voice  = expect Voice.create(ref sound)
    defer voice.destroy()

    const Target = 1500_u64
    expect voice.seekSampleFrame(Target)
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.buffer != null and decoded.size >= 512 * 2 * #sizeof(s16))
    let samples = cast([*] const s16, decoded.buffer)
    for index in 512 * 2
    {
        Swag.require(samples[index] == wanted[Target * 2 + index])
    }
}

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

            let voice = expect audioCreatePcm16Voice(ref sound)
            defer voice.destroy()
            discard expect voice.seekSampleFrame(3)
            let block = expect voice.readBuffer()
            audioAssertBufferBytes(block.buffer, block.size, wanted.toSlice()[3 * 4 to])
        }
    }
}

// Both channels contain all 256 G.711 codes in opposite orders. The PCM16 references were
// decoded by FFmpeg 9.1 from the same classic and extensible WAVE payloads.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()

    for name in ["alaw", "mulaw"]
    {
        let encoding = name == "alaw" ? SoundFileEncoding.ALaw : SoundFileEncoding.MuLaw
        let wanted   = expect File.readAllBytes(audioGetTestFixturePath(Format.toString("wav-g711-%.pcm", name)))
        for extensible in [false, true]
        {
            let pattern = extensible ? "wav-g711-%-extensible.wav" : "wav-g711-%.wav"
            let path    = audioGetTestFixturePath(Format.toString(pattern, name))
            for preload in [false, true]
            {
                let sound = expect SoundFile.load(path, preloadData: preload)
                Swag.require(sound.sampleEncoding() == encoding and sound.isDataPreloaded() == preload)
                Swag.require(sound.sampleFrameCount() == 256 and
                             sound.numChannels() == 2 and
                             sound.sampleRateHz() == 8000)
                var decoded: Array!{s16}
                expect sound.decodePcm16(func|ref decoded|(part)
                {
                    decoded.add(part)
                    return true
                })
                audioAssertBufferBytes(decoded.storage(), decoded.count * #sizeof(s16), wanted.toSlice())

                let voice = expect Voice.create(ref sound)
                defer voice.destroy()
                discard expect voice.seekSampleFrame(73)
                let block = expect voice.readBuffer()
                audioAssertBufferBytes(block.buffer, block.size, wanted.toSlice()[73 * 4 to])
            }
        }
    }
}
