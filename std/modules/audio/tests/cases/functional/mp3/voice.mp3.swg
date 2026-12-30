using Core

// Packetized MP3 playback advances the same public cursor the player polls for its timeline.
#test
{
    destroyEngine()
    discard expect createNoSoundEngine()
    defer destroyEngine()

    var sound = expect SoundFile.load(audioGetTestFixturePath("mp3-stereo-44100.mp3").toString())
    let voice = expect Voice.create(ref sound)
    defer voice.destroy()
    discard expect voice.play(.Loop)
    discard expect voice.updateNative()
    Swag.require(voice.playbackSampleFrame() > 0 and voice.playbackSampleFrame() < sound.sampleFrameCount())
}

// Playback after a seek has the samples of uninterrupted decoding, although packets borrow main data
// from the ones before them. A frame holds two granules in MPEG-1, and one in the lower versions.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    for name in ["mp3-stereo-44100.mp3", "mp3-transient-44100.mp3", "mp3-mpeg2-stereo-22050.mp3", "mp3-mono-8000.mp3"]
    {
        let sound    = expect SoundFile.load(audioGetTestFixturePath(name), preloadData: false)
        let expected = expect audioDecodeSoundPcm16(ref sound)
        let channels = cast(u64, sound.numChannels())
        let voice    = expect audioCreatePcm16Voice(ref sound)
        defer voice.destroy()
        for step in 40_u64
        {
            let target = step * 7919 % sound.sampleFrameCount()
            expect voice.seekSampleFrame(target)
            let buffer = expect voice.readBuffer()
            let played = Swag.makeSlice(cast([*] const s16, unwrap buffer.buffer), buffer.size / #sizeof(s16))
            Swag.require(played.count != 0)
            Swag.require(Slice.equals(played, expected.toSlice()[target * channels until target * channels + played.count]))
        }
    }
}
