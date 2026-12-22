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
