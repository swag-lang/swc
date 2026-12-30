#global #[Swag.StrictSafety]
#global namespace Mp4

using Core, Audio, Audio.Mp4

// Returns the colors that the sample entry of a track declares.
internal func declaredColor(track: *const Track)->FrameColor fail
{
    var result = FrameColor{mastering: track.mastering, contentLight: track.contentLight}
    let color  = ref track.colorDescription
    if color.kind != .None
    {
        result.range     = color.range
        result.primaries = colorCode(color.primaries)
        result.transfer  = colorCode(color.transfer)
        result.matrix    = matrixCode(color.matrix)
    }

    if track.isVp9
    {
        let declared = try Vp9.readConfigurationRecord(track.videoConfig.toSlice())
        result.complete(ref declared.color)
    }

    return result
}
