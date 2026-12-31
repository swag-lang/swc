#global #[Swag.StrictSafety]

#global private

using Core

// The picture track shows the pictures of media times 0.5 to 1.2, nothing for 0.2 seconds, then those of
// media times 2.0 to 2.3. The sound track shows 0.7 seconds from media time 0.5.
#test
{
    const Times: [10] f64 = [0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.9, 1.0, 1.1]
    let path   = videoFixturePath("ffmpeg-h264-cut-edits.mp4")
    var reader = expect Reader.open(path)
    Swag.require(reader.frameCount() == Times.count)
    for time, index in Times
    {
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(index), time, 0.0001))
        Swag.require(reader.frameAtTime(time + 0.05) == index)
    }

    // The last picture before the gap stays on screen, and the list ends at 1.2 seconds.
    Swag.require(reader.frameAtTime(0.85) == 6 and reader.frameAtTime(1.21) == Times.count)
    Swag.require(videoPlanesDigest(ref reader) == "A355D33AD3FEAC3427CCA9FBEEB5820F")

    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleFrameCount() == 11_200 and Math.isEqualEpsilon(sound.timelineStartSeconds(), 0.0, 0.0001))
}

// The first shown picture depends on pictures the list leaves out, and a seek to it decodes them.
#test
{
    let path    = videoFixturePath("ffmpeg-h264-cut-edits.mp4")
    var ordered = expect Reader.open(path)
    var expected: Array!{PlanarFrame}
    for index in ordered.frameCount()
    {
        var picture: PlanarFrame
        expect ordered.decodeFramePlanesInto(ref picture, index)
        expected.add(#move picture)
    }

    var reader = expect Reader.open(path)
    for index in [7_u64, 0, 9, 3, 8, 6, 0]
    {
        var picture: PlanarFrame
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(Slice.equals(picture.luma.toSlice(), expected[index].luma.toSlice()))
        Swag.require(Slice.equals(picture.chromaB.toSlice(), expected[index].chromaB.toSlice()))
    }

    // Of the key pictures, one every 0.8 seconds, the list shows the second alone.
    Swag.require(reader.syncFrameAt(0) == 3 and reader.syncFrameAt(3) == 3)
    Swag.require(reader.syncFrameAt(4) == reader.frameCount())

    // Diagnostics keep the clock of the media, whose first picture is at tick 2,048.
    let first  = reader.frameDiagnostics(0)
    let later  = reader.frameDiagnostics(7)
    let synced = reader.frameDiagnostics(3)
    Swag.require(first.playback.ticks == 0 and first.media.ticks == 7_168 and first.syncSample == .NonSync)
    Swag.require(later.playback.ticks == 9_216 and later.media.ticks == 22_528 and synced.syncSample == .Sync)
}
