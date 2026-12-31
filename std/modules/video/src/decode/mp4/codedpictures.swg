#global namespace Mp4

using Core, Audio, Audio.Mp4

// Opens the coded track of an ISO-BMFF video. Its sample entries select the codec, and the color
// they declare replaces the one of a stream that names none.
internal func openPictures(video: *PictureStream, track: *const Track, frames: [..] const SampleEntry) fail
{
    let color  = try declaredColor(track)
    let config = track.videoConfig.toSlice()
    if track.isVp9
    {
        video.kind = .Vp9
        video.declareColor(ref color)
        try video.vp9.open(frames, [], try Vp9.readConfigurationRecord(config), track.width, track.height)
        return
    }

    video.avc.sampleSets  = track.sampleSets
    video.hevc.sampleSets = track.sampleSets
    try video.open(track.pictureKind(), config, frames, [], track.width, track.height, color: color)
}
