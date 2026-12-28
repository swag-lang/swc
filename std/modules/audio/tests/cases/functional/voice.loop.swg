using Swag, Core

// Writes a mono PCM16 sound at 8 kHz whose samples count its frames.
private func countingSound(frames: u64)->String
{
    let path   = audioTempPath("voice-loop", "wav")
    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, "RIFF"))
    writer.writeLittleEndian(cast(u32, 36 + frames * 2))
    writer.writeBytes(cast([..] const u8, "WAVEfmt "))
    writer.writeLittleEndian(16_u32)
    writer.writeLittleEndian(1_u16)
    writer.writeLittleEndian(1_u16)
    writer.writeLittleEndian(8_000_u32)
    writer.writeLittleEndian(16_000_u32)
    writer.writeLittleEndian(2_u16)
    writer.writeLittleEndian(16_u16)
    writer.writeBytes(cast([..] const u8, "data"))
    writer.writeLittleEndian(cast(u32, frames * 2))
    for frame in frames
    {
        writer.writeLittleEndian(cast(s16, frame))
    }

    expect File.writeAllBytes(path, bytes.toSlice())
    return path
}

// Returns the frame that a voice from `first` plays after `played` frames, with a range that repeats.
private func loopedFrame(first, played, start, end: u64)->u64
{
    let frame = first + played
    return frame < end ? frame : start + (frame - start) % (end - start)
}

// Checks that the next `count` frames of the voice are those of `whole`, which repeats its range.
private func requireLoopedSamples(voice: *Voice, whole: [..] const f32, first, count: u64)
{
    let channels = cast(u64, voice.file!.numChannels())
    let range    = voice.loopRange()
    var played   = 0_u64
    while played < count
    {
        let {buffer, size} = expect voice.readBuffer()
        let samples        = audioVoiceSamples(voice, buffer, size)
        Swag.require(samples.count != 0 and samples.count % channels == 0)
        for sample, index in samples
        {
            let frame = loopedFrame(first, played + index / channels, range.start, range.end)
            Swag.require(sample == whole[frame * channels + index % channels], Format.toString("frame %, after %", frame, played))
        }

        played += samples.count / channels
    }
}

// A range repeats with its exact frames, whether it lasts one frame or several buffers.
#test
{
    const Frames = 5_000_u64
    let path = countingSound(Frames)
    defer discard catch File.delete(path)
    discard expect createNoSoundEngine()
    defer destroyEngine()

    for preload in [false, true]
    {
        var sound = expect SoundFile.load(path, preloadData: preload)
        let whole = expect audioDecodeSoundFloat32(ref sound)
        for range in [{first: 0_u64, start: 700_u64, end: 3_100_u64}, {first: 120, start: 100, end: 900},
                      {first: 37, start: 37, end: 38}, {first: 0, start: 4_990, end: Frames},
                      {first: 0, start: 0, end: Frames}, {first: 10, start: 200, end: 207}]
        {
            let voice = expect Voice.create(ref sound)
            defer voice.destroy()
            expect voice.seekSampleFrame(range.first)
            expect voice.setLoopRange(range.start, range.end)
            requireLoopedSamples(voice, whole.toSlice(), range.first, 20_000)
        }
    }
}

// The range of a compressed sound starts again with the samples that uninterrupted decoding gives.
// AC-3 is left out: its decoder fills empty bands with a noise that depends on all it decoded before.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    for name in ["flac-stereo-44100.flac", "vorbis-stereo-44100.ogg", "opus-stereo-48000.opus", "aac-lc-stereo-44100.aac",
                 "mp2-stereo-44100.mp2", "mp3-stereo-44100.mp3", "adpcm-ms-stereo-22050.wav", "wav-g711-alaw.wav"]
    {
        var sound  = expect SoundFile.load(audioGetTestFixturePath(name), preloadData: false)
        let whole  = expect audioDecodeSoundFloat32(ref sound)
        let frames = sound.sampleFrameCount()
        let voice  = expect Voice.create(ref sound)
        defer voice.destroy()
        for range in [{start: frames / 3, end: frames * 2 / 3 + 1}, {start: frames / 2 + 5, end: frames / 2 + 12}]
        {
            expect voice.seekSampleFrame(range.start)
            expect voice.setLoopRange(range.start, range.end)
            requireLoopedSamples(voice, whole.toSlice(), range.start, 2 * (range.end - range.start) + frames)
        }
    }
}

// The position follows the range, which a running voice can change, leave and take again.
#test
{
    let path = countingSound(5_000)
    defer discard catch File.delete(path)
    discard expect createNoSoundEngine()
    defer destroyEngine()
    var sound = expect SoundFile.load(path, preloadData: false)
    let voice = expect Voice.create(ref sound)
    defer voice.destroy()

    Swag.require(voice.loopRange() == {start: 0_u64, end: 0_u64})
    expect voice.setLoopRange(1_000, 1_500)
    expect voice.play()
    for _ in 10
    {
        Swag.require(expect voice.updateNative())
        Swag.require(voice.playbackSampleFrame() == loopedFrame(0, voice.playedFramesNative(), 1_000, 1_500))
    }

    Swag.require(voice.playedFramesNative() >= 8_000)

    // A new range takes effect where playback stands, before the frames that already wait.
    let stands = voice.playbackSampleFrame()
    expect voice.setLoopRange(1_200, 1_300)
    Swag.require(voice.isPlaying() and voice.playbackSampleFrame() == stands)
    Swag.require(voice.loopRange() == {start: 1_200_u64, end: 1_300_u64})

    // Past its end, the voice plays the rest of the sound.
    expect voice.seekSampleFrame(1_300)
    Swag.require(not (expect voice.updateNative()) and voice.playbackSampleFrame() == 5_000)

    expect voice.stop()
    expect voice.play()
    Swag.require(expect voice.updateNative())
    Swag.require(expect voice.updateNative())
    let looped = voice.playbackSampleFrame()
    Swag.require(looped >= 1_200 and looped < 1_300)
    expect voice.clearLoopRange()
    Swag.require(voice.isPlaying() and voice.playbackSampleFrame() == looped and not voice.loopRange().end)
    Swag.require(not (expect voice.updateNative()) and voice.playbackSampleFrame() == 5_000)
}

// An empty range, one past the end of the sound, and one of a voice without an engine are refused.
#test
{
    var idle: Voice
    requireError(try idle.setLoopRange(0, 1), Errors.BadParameterError)

    let path = countingSound(100)
    defer discard catch File.delete(path)
    discard expect createNoSoundEngine()
    defer destroyEngine()
    var sound = expect SoundFile.load(path, preloadData: false)
    let voice = expect Voice.create(ref sound)
    defer voice.destroy()
    expect voice.setLoopRange(10, 100)
    requireError(try voice.setLoopRange(20, 20), Errors.BadParameterError)
    requireError(try voice.setLoopRange(30, 20), Errors.BadParameterError)
    requireError(try voice.setLoopRange(0, 101), Errors.BadParameterError)
    Swag.require(voice.loopRange() == {start: 10_u64, end: 100_u64})
}
