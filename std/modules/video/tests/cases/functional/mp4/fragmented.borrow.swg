#global #[Swag.StrictSafety]
#global private

using Core, Swag

// The file writer keeps a view of an independent memory buffer valid.
#test
{
    var independent: ConcatBuffer
    independent.addBytes([17_u8, 41])
    let bytes = unwrap independent.toSlice()

    let path = videoTempPath("fragmented-borrow-contract", "mp4")
    defer discard catch File.delete(path)
    var pictures      = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-baseline.packets").toString())
    let configuration = expect readStoredPacket(ref pictures)
    let key           = expect readStoredPacket(ref pictures)
    const AudioConfig: [2] u8 = [0x12, 0x10]
    var writer = expect Mp4.FragmentedWriter.createWithAudio(path, 64, 48, 12_800, configuration.toSlice(), {44_100, 2, AudioConfig})
    expect writer.addPacket({key.toSlice(), 0, 0, 512, true})

    var audio  = expect ByteSource.openFile(videoFixturePath("glint-aac-lc-stereo.packets").toString())
    let packet = expect readStoredPacket(ref audio)
    for index in 3
    {
        let time = cast(u64, index) * 1024
        expect writer.addAudioPacket({packet.toSlice(), time, time, 1024, true})
    }

    expect writer.flush()
    const Counts: [1] u64 = [2048]
    expect writer.setPresentationEdits(0, Counts)
    const Ranges: [1] Mp4.AudioPresentationRange = [{1024, 2048}]
    expect writer.setPresentationEdits(0, Ranges)
    expect writer.end()
    Swag.require(Slice.equals(bytes, [17_u8, 41]))

    var cursor = expect Mp4.FragmentedPacketCursor.open(path)
    var edit: Mp4.AudioPresentationRange
    Swag.require(expect cursor.tryAudioPresentationRange(0, ref edit))
    Swag.require(edit.firstSample == 1024 and edit.sampleCount == 2048)
}
