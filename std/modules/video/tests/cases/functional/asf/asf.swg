#global private

using Core, Core.Errors, Audio

func requireOpenError(bytes: [..] const u8, message: string)
{
    var rejected: Swag.Error
    discard catch Reader.openMemory("clip.wmv", bytes) into rejected
    Swag.require(rejected.value() != null)
    let text = Core.Errors.message(rejected.value())
    Swag.require(text == message, text)
}

// VC-1 pictures that are not shown in the order they are stored, and MP3 sound.
#test
{
    var reader = expect Reader.open(videoFixturePath("generated-vc1-groups-mp3.wmv"))
    Swag.require(reader.streamFormat().matches("clip.wmv") and reader.streamFormat().matches("clip.asf"))
    let info = reader.streamInfo()
    Swag.require(info.codecName == "VC-1" and info.width == 64 and info.height == 96)
    for index in reader.frameCount()
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0011)
        Swag.require(reader.syncFrameAt(index) == (index + 3) / 4 * 4)
    }

    videoRequirePictures(ref reader, "generated-vc1-groups")

    Swag.require(reader.trackCount() == 2 and reader.audioTrackCount() == 1)
    Swag.require(reader.track(1)!.kind == .Sound and reader.track(1)!.isPlayable)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleRateHz() == 44100 and sound.numChannels() == 1)
    Swag.require(Math.abs(cast(f64, sound.sampleFrameCount()) / 44100 - 0.5) < 0.05)
    var samples: Array!{s16}
    samples.resize(4410)
    expect sound.decodePcm16(8820, samples.toSlice())
    var crossings = 0_u32
    for index in 1_u64 until samples.count where samples[index - 1] < 0 and samples[index] >= 0
    {
        crossings += 1
    }

    Swag.require(crossings >= 43 and crossings <= 45)

    let silent = expect Reader.open(videoFixturePath("generated-vc1-groups-mp3.wmv"), pictureOnly: true)
    Swag.require(silent.frameCount() == 12 and silent.audioTrackCount() == 0)
}

// Windows Media Audio has no decoder: the track is described, and the pictures play without it.
#test
{
    var reader = expect Reader.open(videoFixturePath("generated-wmv9-groups-wma.wmv"))
    Swag.require(reader.streamInfo().codecName == "Windows Media Video 9")
    Swag.require(reader.trackCount() == 2 and reader.audioTrackCount() == 0)
    Swag.require(not reader.track(1)!.isPlayable and reader.track(1)!.codecId == "Windows Media Audio 2")
    videoRequirePictures(ref reader, "generated-wmv9-groups")
}

// Older pictures are named, and the sound of such a file still plays. A protected file is refused.
#test
{
    let path  = videoFixturePath("ffmpeg-wmv8-ac3.wmv")
    var bytes = expect File.readAllBytes(path)
    requireOpenError(bytes.toSlice(), "video decoder does not support the 'Windows Media Video 8' pictures of this ASF file")
    let sound = expect Reader.open(path)
    Swag.require(sound.frameCount() == 0 and sound.audioTrackCount() == 1)
    Swag.require(sound.streamInfo().unavailablePictureCodec == "Windows Media Video 8")

    // The list of codecs becomes the object of a protected file.
    const CodecList:  [16] u8 = [0x40, 0x52, 0xD1, 0x86, 0x1D, 0x31, 0xD0, 0x11, 0xA3, 0xA4, 0x00, 0xA0, 0xC9, 0x03, 0x48, 0xF6]
    const Protection: [16] u8 = [0xFB, 0xB3, 0x11, 0x22, 0x23, 0xBD, 0xD2, 0x11, 0xB4, 0xB7, 0x00, 0xA0, 0xC9, 0x55, 0xFC, 0x6E]
    let at = Slice.findSubslice(bytes.toSlice(), CodecList)
    Swag.require(at < bytes.count)
    for value, index in Protection
    {
        bytes[at + index] = value
    }

    requireOpenError(bytes.toSlice(), "ASF file is protected by Windows Media DRM")
}

// A file that lost its end keeps the pictures before, and damage never leaves the buffers.
#test
{
    const Name = "generated-vc1-groups-mp3.wmv"
    let bytes = expect File.readAllBytes(videoFixturePath(Name))
    var cut   = expect Reader.openMemory(Name, bytes.toSlice()[until bytes.count - 4000])
    var whole = expect Reader.openMemory(Name, bytes.toSlice())
    var expected, picture: PlanarFrame
    Swag.require(cut.frameCount() >= 4 and cut.frameCount() < 12)
    expect cut.decodeFramePlanesInto(ref picture, 2)
    expect whole.decodeFramePlanesInto(ref expected, 2)
    Swag.require(Slice.equals(picture.luma.toSlice(), expected.luma.toSlice()))

    var random: Random.Generator!{Random.MersenneTwister64}
    random.seedU64(59)
    for turn in 400_u64
    {
        var damaged: Array!{u8}
        damaged.add(bytes.toSlice()[until turn % 5 ? bytes.count : random.nextU64() % bytes.count + 1])
        for _ in 1 + turn % 8
        {
            // Half of the damage goes to the header.
            let range = turn & 1 ? Math.min(damaged.count, 900) : damaged.count
            damaged[random.nextU64() % range] = cast(u8, random.nextU64() & 255)
        }

        var rejected: Swag.Error
        var reader = catch Reader.openMemory(Name, damaged.toSlice()) into rejected orelse {}
        if rejected.isEmpty()
        {
            catch reader.decodeFramePlanesInto(ref picture, 0)
            catch reader.decodeFramePlanesInto(ref picture, reader.frameCount() / 2)
        }
    }
}
