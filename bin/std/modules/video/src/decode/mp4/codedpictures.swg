#global namespace Mp4

using Core, Audio, Audio.Mp4

// Opens the coded track of an ISO-BMFF video. Its sample entries select the codec, and the color
// they declare replaces the one of a stream that names none.
internal func openPictures(video: *PictureStream, track: *const Track, frames: [..] const SampleEntry) fail
{
    let color          = ref track.colorDescription
    let declaredMatrix = color.kind != .None ? color.matrix : UnspecifiedMatrix
    let config         = track.videoConfig.toSlice()
    if track.isVp9
    {
        var declared = try Vp9.readConfigurationRecord(config)
        if declaredMatrix != UnspecifiedMatrix
        {
            declared.matrixCoefficients = declaredMatrix
        }

        video.kind = .Vp9
        try video.vp9.open(frames, [], declared, track.width, track.height)
        return
    }

    video.avc.sampleSets  = track.sampleSets
    video.hevc.sampleSets = track.sampleSets
    try video.open(track.pictureKind(), config, frames, [], track.width, track.height, matrixCoefficients: declaredMatrix)
}
