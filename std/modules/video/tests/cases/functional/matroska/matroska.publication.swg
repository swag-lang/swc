#global private

using Core, Audio

// The opening worker can finish after a distant seek. Its old window must not replace the
// sought window even when no complete audio index is available yet.
#test
{
    var index:     Matroska.FileIndex
    var tracks:    Array!{SoundFile}
    var subtitles: Array!{Subtitle.Track}
    var pictures:  Array!{Subtitle.PictureTrack}
    Matroska.selectSoundWindow(ref index, 0)
    Matroska.selectSoundWindow(ref index, 480_000_000_000)
    Matroska.publishSeekSound(ref index, ref tracks, ref subtitles, ref pictures, 480_000_000_000, 540_000_000_000)
    let sought = Atomic.get(ref index.currentSeekSound)
    Swag.require(sought != 0)

    Matroska.publishSeekSound(ref index, ref tracks, ref subtitles, ref pictures, 0, 60_000_000_000)
    Swag.require(Atomic.get(ref index.currentSeekSound) == sought)
    Swag.require(Atomic.get(ref index.seekSoundEnd) == 540_000_000_000)
    Swag.require(index.seekSounds.count == 1)
}

// Once the full index is playable, a late bounded window must not hide the rest of the film.
#test
{
    var index:     Matroska.FileIndex
    var tracks:    Array!{SoundFile}
    var subtitles: Array!{Subtitle.Track}
    var pictures:  Array!{Subtitle.PictureTrack}
    Matroska.selectSoundWindow(ref index, 0)
    Matroska.publishFullSound(ref index, ref tracks, ref subtitles, ref pictures)
    Matroska.publishSeekSound(ref index, ref tracks, ref subtitles, ref pictures, 0, 60_000_000_000)
    Swag.require(Atomic.get(ref index.currentSeekSound) == 0)
    Swag.require(index.seekSounds.isEmpty())
}

// A foreground seek keeps its bounded window while the full scanner is paused. Completing
// that scan must not remove the window before the decoder resumes it.
#test
{
    var index:     Matroska.FileIndex
    var tracks:    Array!{SoundFile}
    var subtitles: Array!{Subtitle.Track}
    var pictures:  Array!{Subtitle.PictureTrack}
    Atomic.exchange(ref index.soundPause, 1)
    Matroska.selectSoundWindow(ref index, 480_000_000_000)
    Matroska.publishSeekSound(ref index, ref tracks, ref subtitles, ref pictures, 480_000_000_000, 540_000_000_000)
    let sought = Atomic.get(ref index.currentSeekSound)
    Swag.require(sought != 0)
    Matroska.publishFullSound(ref index, ref tracks, ref subtitles, ref pictures)
    Swag.require(Atomic.get(ref index.currentSeekSound) == sought)
    Swag.require(Atomic.get(ref index.soundStage) == 1)
}

// A voice crosses the windows of a long film without being replaced, and only the current window stays.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac-10min.mkv"))
    waitForMatroskaAudio(ref reader, 2)
    let decoder = cast(*Matroska.Decoder, (unwrap reader.decoder).buffer)
    let index   = unwrap decoder.fileIndex

    // The window that opening the file asked for must be over too: it publishes a window of its own when it ends
    // after the seek below holds the full index back.
    reader.waitForIndex()

    // A seek in progress holds the full index back.
    Atomic.exchange(ref index.soundPause, 1)
    expect Audio.createNoSoundEngine()
    defer Audio.destroyEngine()
    buildWindow(index, 0)
    var sound = unwrap reader.audioTrack(1)
    let voice = expect Audio.Voice.create(sound)
    defer voice.destroy()
    let full = ref index.soundTracks[1]
    Swag.require(sound != full and sound.durationInSeconds() < full.durationInSeconds() / 2)

    // Opening the film can have built a window too.
    reader.releaseReplacedTracks(sound)
    Swag.require(index.seekSounds.count == 1)

    var seconds: u64
    while seconds < 520
    {
        seconds += 40
        let frame = cast(u64, (cast(f64, seconds) - sound.timelineStartSeconds()) * sound.sampleRateHz())
        expect voice.seekSampleFrame(frame)
        buildWindow(index, seconds)
        let next = unwrap reader.audioTrack(1)
        Swag.require(next != sound and index.seekSounds.count == 2)

        // Both windows stay while the voice reads the first one.
        reader.releaseReplacedTracks(sound)
        Swag.require(index.seekSounds.count == 2)
        expect voice.continueWith(next)
        reader.releaseReplacedTracks(next)
        Swag.require(index.seekSounds.count == 1 and reader.audioTrack(1) == next)
        sound = next
        let position = sound.timelineStartSeconds() + voice.playbackPositionSeconds()
        Swag.require(Math.abs(position - cast(f64, seconds)) < 0.05, Format.toString("% at %", position, seconds))
    }

    // The full index takes over like a window, and then no window stays.
    let position = sound.timelineStartSeconds() + voice.playbackPositionSeconds()
    Atomic.exchange(ref index.currentSeekSound, 0)
    Swag.require(reader.audioTrack(1) == full)
    expect voice.continueWith(full)
    reader.releaseReplacedTracks(full)
    Swag.require(index.seekSounds.isEmpty())
    Swag.require(Math.abs(full.timelineStartSeconds() + voice.playbackPositionSeconds() - position) < 0.05)
}

private func buildWindow(index: *Matroska.FileIndex, seconds: u64)
{
    let target = seconds * 1_000_000_000
    Matroska.selectSoundWindow(index, target)
    expect Matroska.buildSoundWindow(index, target)
}
