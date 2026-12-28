#global private

using Core, Core.Errors, Audio

const AvcName   = "ffmpeg-flv-h264-aac"
const HevcName  = "ffmpeg-flv-hevc-mp3"
const FirstTag  = 13_u64
const TagHeader = 11_u64
const SoundTag  = 8_u8
const VideoTag  = 9_u8

func fixtureBytes(name: string)->Array!{u8} => expect File.readAllBytes(videoFixturePath(Format.toString("%.flv", name)))

// Returns the offsets of the tags of one type.
func tagsOf(bytes: [..] const u8, type: u8)->Array!{u64}
{
    var result: #returntype
    var at = FirstTag
    while at < bytes.count
    {
        if bytes[at] == type
        {
            result.add(at)
        }

        at += Math.make32(0, bytes[at + 1], bytes[at + 2], bytes[at + 3]) + TagHeader + 4
    }

    return result
}

func requireOpenError(bytes: *const Array!{u8}, message: string)
{
    var rejected: Swag.Error
    discard catch Reader.openMemory("clip.flv", bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
    Swag.require(Core.Errors.message(rejected.value()) == message)
}

// H.264 pictures that are not shown in the order they are stored, and AAC sound.
#test
{
    var reader = expect Reader.open(videoFixturePath(Format.toString("%.flv", AvcName)))
    let info   = reader.streamInfo()
    Swag.require(info.codecName == "H.264 / AVC" and info.width == 96 and info.height == 64)
    Swag.require(Math.abs(info.frameRate.framesPerSecond() - 25) < 0.01)
    for index in reader.frameCount()
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0011)
    }

    videoRequirePictures(ref reader, AvcName)

    Swag.require(reader.trackCount() == 2 and reader.audioTrackCount() == 1)
    Swag.require(reader.track(0)!.kind == .Picture and reader.track(0)!.isPlayable)
    Swag.require(reader.track(1)!.kind == .Sound and
                 reader.track(1)!.isPlayable and
                 reader.track(1)!.codecId == "AAC")
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleRateHz() == 44100 and
                 sound.numChannels() == 1 and
                 Math.abs(sound.timelineStartSeconds()) < 0.001)
    Swag.require(Math.abs(cast(f64, sound.sampleFrameCount()) / 44100 - 2) < 0.05)

    let silent = expect Reader.open(videoFixturePath(Format.toString("%.flv", AvcName)), pictureOnly: true)
    Swag.require(silent.frameCount() == 50 and silent.audioTrackCount() == 0)
}

// The codecs that Enhanced RTMP names with four characters, and MP3 sound.
#test
{
    let path  = videoFixturePath(Format.toString("%.flv", HevcName))
    var hevc  = expect Reader.open(path)
    let sound = unwrap hevc.audioTrack(0)
    Swag.require(hevc.streamInfo().codecName == "H.265 / HEVC" and sound.sampleRateHz() == 44100)
    videoRequirePictures(ref hevc, HevcName)

    var av1 = expect Reader.open(videoFixturePath("ffmpeg-flv-av1.flv"))
    Swag.require(av1.streamInfo().codecName == "AV1" and av1.audioTrackCount() == 0)
    videoRequirePictures(ref av1, "ffmpeg-flv-av1")
}

// Pictures whose tags all state no offset are shown in the order their slices give, at the times of the
// tags, and a seek finds them there.
#test
{
    const PacketType   = TagHeader + 1
    const OffsetSize   = 3_u64
    const JoinedFrames = 100_u64
    let bytes = fixtureBytes(AvcName)
    var flat: Array!{u8}
    flat.add(bytes.toSlice())
    for tag in tagsOf(bytes.toSlice(), VideoTag) where flat[tag + PacketType] == 1
    {
        for index in OffsetSize
        {
            flat[tag + PacketType + 1 + index] = 0
        }
    }

    var reader = expect Reader.openMemory("clip.flv", flat.toSlice())
    videoRequirePictures(ref reader, AvcName)
    for index in reader.frameCount()
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0011)
    }

    // The second recording has a group of its own.
    flat.add(flat.toSlice()[FirstTag until bytes.count])
    var joined = expect Reader.openMemory("clip.flv", flat.toSlice())
    Swag.require(joined.frameCount() == JoinedFrames)
    var first, second: PlanarFrame
    expect joined.decodeFramePlanesInto(ref second, 67)
    expect joined.decodeFramePlanesInto(ref first, 17)
    Swag.require(Slice.equals(first.luma.toSlice(), second.luma.toSlice()))
}

// H.265 pictures without an offset are ordered as well. Some of these tags have no field for one.
#test
{
    const OffsetAt   = TagHeader + 5
    const OffsetSize = 3_u64
    var bytes = fixtureBytes(HevcName)
    for tag in tagsOf(bytes.toSlice(), VideoTag) where bytes[tag + TagHeader] & 0x0F == 1
    {
        for index in OffsetSize
        {
            bytes[tag + OffsetAt + index] = 0
        }
    }

    var reader = expect Reader.openMemory("clip.flv", bytes.toSlice())
    videoRequirePictures(ref reader, HevcName)
    for index in reader.frameCount()
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0011)
    }
}

// A recording appended to another one starts its times again, and the timeline goes on.
#test
{
    let bytes = fixtureBytes(AvcName)
    var joined: Array!{u8}
    joined.add(bytes.toSlice())
    joined.add(bytes.toSlice()[FirstTag until bytes.count])
    var reader = expect Reader.openMemory("clip.flv", joined.toSlice())
    Swag.require(reader.frameCount() == 100)
    for index in 1_u64 until 100_u64
    {
        let step = reader.frameTimestamp(index) - reader.frameTimestamp(index - 1)
        Swag.require(step > 0 and step < 0.12)
    }

    var first, second: PlanarFrame
    expect reader.decodeFramePlanesInto(ref first, 17)
    expect reader.decodeFramePlanesInto(ref second, 67)
    Swag.require(Slice.equals(first.luma.toSlice(), second.luma.toSlice()))
}

// Unrelated bytes between two tags cost nothing, a wrong size costs the tag that states it, and a
// file that was cut keeps what comes before.
#test
{
    let bytes  = fixtureBytes(AvcName)
    let tags   = tagsOf(bytes.toSlice(), VideoTag)
    let middle = tags[21]
    var whole  = expect Reader.openMemory("clip.flv", bytes.toSlice())
    for form in 3_u64
    {
        var damaged: Array!{u8}
        damaged.add(bytes.toSlice()[until middle])
        switch form
        {
        case 0:
            damaged.add("unrelated bytes")
            damaged.add(bytes.toSlice()[middle until bytes.count])

        case 1:
            damaged.add(bytes.toSlice()[middle until bytes.count])
            damaged[middle + 1] = 0x40

        default:
            damaged.add(bytes.toSlice()[middle until middle + 20])
        }

        const Counts: [3] u64 = [50, 49, 20]
        var reader = expect Reader.openMemory("clip.flv", damaged.toSlice())
        Swag.require(reader.frameCount() == Counts[form])
        var expected, picture: PlanarFrame
        expect whole.decodeFramePlanesInto(ref expected, 9)
        expect reader.decodeFramePlanesInto(ref picture, 9)
        Swag.require(Slice.equals(picture.luma.toSlice(), expected.luma.toSlice()))
    }
}

// What the reader does not decode is named, and the sound of such a file still plays.
#test
{
    var bytes = fixtureBytes(AvcName)
    for at in tagsOf(bytes.toSlice(), VideoTag)
    {
        bytes[at + TagHeader] = (bytes[at + TagHeader] & 0xF0) | 2
    }

    requireOpenError(ref bytes, "video decoder does not support the 'Sorenson H.263' pictures of this FLV file")
    let path = videoTempPath("flv-sound", "flv")
    defer catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())
    let sound = expect Reader.open(path)
    Swag.require(sound.frameCount() == 0 and sound.audioTrackCount() == 1)
    Swag.require(sound.streamInfo().unavailablePictureCodec == "Sorenson H.263")

    bytes = fixtureBytes(AvcName)
    bytes[tagsOf(bytes.toSlice(), VideoTag)[3]] |= 0x20
    requireOpenError(ref bytes, "FLV file is encrypted")

    bytes.resize(FirstTag)
    requireOpenError(ref bytes, "FLV file has no picture and no sound")
}

// No damage makes the reader leave its buffers.
#test
{
    for name in ["ffmpeg-flv-hevc-mp3", "ffmpeg-flv-av1", AvcName]
    {
        let bytes = fixtureBytes(name)
        var random: Random.Generator!{Random.MersenneTwister64}
        random.seedU64(43)
        for turn in 60_u64
        {
            var damaged: Array!{u8}
            damaged.add(bytes.toSlice())
            for _ in 1 + turn % 8
            {
                damaged[random.nextU64() % damaged.count] = cast(u8, random.nextU64() & 255)
            }

            var rejected: Swag.Error
            var reader = catch Reader.openMemory("clip.flv", damaged.toSlice()) into rejected orelse {}
            if rejected.isEmpty()
            {
                var picture: PlanarFrame
                catch reader.decodeFramePlanesInto(ref picture, 0)
                catch reader.decodeFramePlanesInto(ref picture, reader.frameCount() / 2)
            }
        }
    }
}
