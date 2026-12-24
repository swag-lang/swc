#global private

using Core

// Pictures whose blocks the container compressed with zlib, which is the algorithm of an encoding that
// names none. The index reads the VP9 packets too, and H.264 only needs them for decoding.
#test
{
    struct Case
    {
        name:   string
        digest: string
    }

    const Cases: [2] Case = [{"ffmpeg-h264-zlib.mkv", "27906A0CD3334CE5983DE4AA12EE1EAC"},
                             {"ffmpeg-vp9-zlib.mkv", "9098EF5D8A3B24932565663C79101233"}]
    for entry in Cases
    {
        var reader = expect Reader.open(videoFixturePath(entry.name))
        Swag.require(videoPlanesDigest(ref reader, 6) == entry.digest, entry.name)
        Swag.require(reader.frameCount() == 6 and Math.isEqualEpsilon(reader.frameTimestamp(5), 0.2, 0.0001), entry.name)

        var picture: PlanarFrame
        expect reader.decodeFramePlanesInto(ref picture, 4)
        Swag.require(picture.isValid(), entry.name)
    }
}

// A damaged block loses the rest of its cluster, and the next cluster plays.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-zlib.mkv"))
    var intact = expect Reader.openMemory("intact.mkv", bytes.toSlice())

    // The second block of the first cluster now states a size far beyond the file.
    let first  = Slice.findSubslice(bytes.toSlice(), [0x1F_u8, 0x43, 0xB6, 0x75])
    let second = first + Slice.findSubslice(bytes.toSlice()[first until bytes.count], [0x81_u8, 0x00, 0x28, 0x00])
    Swag.require(second > first + 4 and second < bytes.count)
    bytes[second - 1] = 0x10

    var reader = expect Reader.openMemory("damaged.mkv", bytes.toSlice())
    const Kept: [4] u64 = [0, 3, 4, 5]
    for original, index in Kept
    {
        var expected: PlanarFrame
        var picture:  PlanarFrame
        expect intact.decodeFramePlanesInto(ref expected, original)
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(Slice.equals(picture.luma.toSlice(), expected.luma.toSlice()))
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(index), intact.frameTimestamp(original), 0.0001))
    }

    Swag.require(reader.frameCount() == Kept.count)
}
