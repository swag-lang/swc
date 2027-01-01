#global #[Swag.StrictSafety]

#global private

using Core

func fixtureBytes(name: string)->Array!{u8} => expect File.readAllBytes(videoFixturePath(name))

// Returns the position after the first `name` at or past `from`.
func afterName(bytes: *const Array!{u8}, name: string, from = 0_u64)->u64
{
    let found = Utf8.indexOf(bytes.toSlice(), name, from)
    Swag.require(found < bytes.count, name)
    return found + name.count
}

// A stream can state its parameter sets before its key pictures and leave the record of the container
// empty.
#test
{
    var avc = fixtureBytes("ffmpeg-h264-avc3.mp4")
    avc[afterName(ref avc, "avcC") + 5] = 0xE0
    var reader = expect Reader.openMemory("sets.mp4", avc.toSlice())
    Swag.require(reader.frameCount() == 8 and videoPlanesDigest(ref reader) == "EA9FB7AE6DFD5CD5FCB2F724EE50B26E")

    var hevc = fixtureBytes("ffmpeg-hevc-inband.mp4")
    hevc[afterName(ref hevc, "hvcC") + 22] = 0
    var other = expect Reader.openMemory("sets.mp4", hevc.toSlice())
    Swag.require(videoPlanesDigest(ref other) == "5B5841EA7C9AD5B9F65BCCE0568213FD")
}

// A track whose record and samples both lack a sequence is refused.
#test
{
    var bytes = fixtureBytes("ffmpeg-h264-baseline.mp4")
    bytes[afterName(ref bytes, "avcC") + 5] = 0xE0
    requireError(try Reader.openMemory("sets.mp4", bytes.toSlice()), Errors.InvalidFormatError)
}

// The samples of one track can change between two sample entries, here with pictures of 64 by 48 and
// of 96 by 64. A seek lands in the group of the picture it asks for.
#test
{
    struct Case
    {
        name:   string
        digest: string
    }

    const Cases: [2] Case = [{"ffmpeg-h264-two-entries.mp4", "1400C65B47C643772D242E2DB4A12F49"},
                             {"ffmpeg-hevc-two-entries.mp4", "17AA41D97A3310743EBD55C9E9B3F374"}]
    for entry in Cases
    {
        let path   = videoFixturePath(entry.name)
        var reader = expect Reader.open(path)
        Swag.require(reader.frameCount() == 9 and videoPlanesDigest(ref reader) == entry.digest, entry.name)

        var seeker = expect Reader.open(path)
        for index in [7_u64, 4, 0, 5, 8, 3, 1]
        {
            var expected: PlanarFrame
            var picture:  PlanarFrame
            expect reader.decodeFramePlanesInto(ref expected, index)
            expect seeker.decodeFramePlanesInto(ref picture, index)
            Swag.require(picture.width == (index >= 3 and index < 6 ? 96 : 64), entry.name)
            Swag.require(Slice.equals(picture.luma.toSlice(), expected.luma.toSlice()), entry.name)
        }
    }
}

// Samples that move to an entry of a codec without a decoder are refused, and an unused entry is not.
#test
{
    var bytes  = fixtureBytes("ffmpeg-h264-two-entries.mp4")
    let second = afterName(ref bytes, "avc1", afterName(ref bytes, "avcC"))
    bytes[second - 4] = 'x'
    requireError(try Reader.openMemory("entries.mp4", bytes.toSlice()), Errors.UnsupportedFormatError)

    // The second run of chunks starts after the version, the count and one run of twelve bytes.
    let runs = afterName(ref bytes, "stsc") + 8
    bytes[runs + 12 + 11] = 1
    var reader = expect Reader.openMemory("entries.mp4", bytes.toSlice())
    Swag.require(reader.frameCount() == 9)
}

// A pixel aspect ratio of zero states nothing.
#test
{
    var bytes = fixtureBytes("ffmpeg-h264-baseline.mp4")
    let ratio = afterName(ref bytes, "pasp")
    for index in 8_u32
    {
        bytes[ratio + index] = 0
    }

    var reader = expect Reader.openMemory("aspect.mp4", bytes.toSlice())
    Swag.require(videoPlanesDigest(ref reader) == "3D719B288A1D12AF83011BEA07CE9FAF")
}

// A sound track without a decoder does not limit the film, however many samples it has.
#test
{
    var bytes  = fixtureBytes("ffmpeg-h264-ac3.mp4")
    var intact = expect Reader.openMemory("sound.mp4", bytes.toSlice())
    let film   = videoPlanesDigest(ref intact)
    let sound  = afterName(ref bytes, "soun")
    let sizes  = afterName(ref bytes, "stsz", sound)
    bytes[sizes + 8] = 0x7F
    requireError(try Reader.openMemory("sound.mp4", bytes.toSlice()), Errors.UnsupportedFormatError)

    bytes[afterName(ref bytes, "ac-3", sound) - 1] = '?'
    var reader = expect Reader.openMemory("sound.mp4", bytes.toSlice())
    Swag.require(reader.audioTrackCount() == 0 and videoPlanesDigest(ref reader) == film)
}

// A negative composition offset stored in an unsigned table does not move its picture far ahead.
#test
{
    var track: Mp4.Track
    track.times.add({3, 100})
    for _ in 3
    {
        track.sizes.add(1)
    }

    track.ctsEntries.add({2, 200})
    track.ctsEntries.add({1, 0xFFFF_FF9C_s64})
    track.timescale = 1000
    track.foldNegativeOffsets()
    let times = expect track.sampleTimes()
    Swag.require(times[0] == 200 and times[1] == 300 and times[2] == 100)
}

// The container hides the rows that fill the last macroblocks when the stream does not.
#test
{
    var bytes = fixtureBytes("ffmpeg-h264-baseline.mp4")
    let entry = afterName(ref bytes, "avc1", afterName(ref bytes, "stsd"))
    Swag.require(bytes[entry + 27] == 48)
    bytes[entry + 27] = 46
    var reader = expect Reader.openMemory("rows.mp4", bytes.toSlice())
    Swag.require(reader.height() == 46)
    Swag.require(videoPlanesDigest(ref reader) == "AB3C478C207229C02A14CF11F3E6DAA4")

    // A size that would hide a whole macroblock row is an error of the container.
    bytes[entry + 27] = 16
    var other = expect Reader.openMemory("rows.mp4", bytes.toSlice())
    var picture: PlanarFrame
    expect other.decodeFramePlanesInto(ref picture, 0)
    Swag.require(picture.height == 48)
}

// A fragment that starts again before the end of the one before it replaces its last pictures.
#test
{
    var bytes    = fixtureBytes("av1-rav1e-fragments.mp4")
    var original = expect Reader.openMemory("fragments.mp4", bytes.toSlice())
    let first    = afterName(ref bytes, "tfdt")
    let second   = afterName(ref bytes, "tfdt", first)

    // The fragments hold twelve pictures of 512 ticks. The second one now starts four pictures early.
    Swag.require(bytes[second + 10] == 0x18)
    bytes[second + 10] = 0x10
    var reader = expect Reader.openMemory("fragments.mp4", bytes.toSlice())
    Swag.require(reader.frameCount() == original.frameCount() - 4)
    for index in [0_u64, 7, 8, 19, 20, 12]
    {
        var expected: PlanarFrame
        var picture:  PlanarFrame
        expect original.decodeFramePlanesInto(ref expected, index < 8 ? index : index + 4)
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(Slice.equals(picture.luma.toSlice(), expected.luma.toSlice()))
    }
}

// Files older than the file-type box start with the movie or its data, perhaps after free space.
#test
{
    var bytes = fixtureBytes("ffmpeg-h264-baseline.mp4")
    let kind  = afterName(ref bytes, "ftyp") - 4
    for value, index in "free"
    {
        bytes[kind + index] = value
    }

    var reader = expect Reader.openMemory("untyped.mp4", bytes.toSlice())
    Swag.require(videoPlanesDigest(ref reader) == "3D719B288A1D12AF83011BEA07CE9FAF")

    var decoder: Mp4.Decoder
    let probe:   IVideoContainerProbe = ref decoder
    for accepted in ["\0\0\0\x01mdat\0\0\0\0", "\0\0\0\x08wide\0\0\x10\0mdat\0\0\0\0", "\0\0\x10\0moov\0\0\0\x6C"]
    {
        Swag.require(probe.matchesContainer(accepted))
    }

    for refused in ["\0\0\0\x04mdat\0\0\0\0", "\0\0\0\x07free\0\0\0\0mdat\0\0\0\0", "\0\0\x10\0free\0\0\0\0", "freefreemdat"]
    {
        Swag.require(not probe.matchesContainer(refused))
    }
}
