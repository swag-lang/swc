#global private

using Core, Core.Errors, Audio

const Packet     = 188_u64
const PicturePid = 0x100_u32
const LatmName   = "ffmpeg-ts-avc-latm"

func requireReference(sound: *const SoundFile, name: string, firstFrame: u64)
{
    let bytes     = expect File.readAllBytes(videoFixturePath(name))
    let reference = cast([*] const s16, unwrap bytes.buffer)[until bytes.count / #sizeof(s16)]
    var samples: Array!{s16}
    samples.resize(reference.count)
    expect sound.decodePcm16(firstFrame, samples.toSlice())
    for sample, index in reference
    {
        Swag.require(Math.abs(cast(s32, samples[index]) - cast(s32, sample)) <= 2)
    }
}

// LATM sound beside pictures plays as FFmpeg decodes it.
#test
{
    var reader = expect Reader.open(videoFixturePath(Format.toString("%.ts", LatmName)))
    Swag.require(reader.frameCount() == 50 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .AacLatm and
                 sound.sampleRateHz() == 32_000 and
                 sound.numChannels() == 1)
    Swag.require(sound.sampleFrameCount() == 64 * 1024 and sound.timelineStartSeconds() == 0)
    Swag.require(Math.abs(reader.frameTimestamp(0) - 0.032) < 1e-9)
    requireReference(sound, "ffmpeg-ts-avc-latm.pcm", 30_000)
}

// FFmpeg states the configuration in one element out of twenty. A stream cut before the next one
// keeps the sound in between, at its time.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath(Format.toString("%.ts", LatmName)))
    var cut: Array!{u8}
    cut.add(bytes.toSlice()[until 3 * Packet])

    // The packets of the second random access picture follow.
    var at     = 0_u64
    var starts = 0_u32
    for
    {
        let pid      = cast(u32, Math.make16(bytes[at + 1], bytes[at + 2])) & 0x1FFF
        let isRandom = (bytes[at + 3] & 0x20) != 0 and bytes[at + 4] != 0 and (bytes[at + 5] & 0x40) != 0
        starts += cast(u32, pid == PicturePid and isRandom)
        if starts == 2
        {
            break
        }

        at += Packet
    }

    cut.add(bytes.toSlice()[at until])
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("video-latm-%.ts", Guid128.random()))
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, cut.toSlice())

    var reader = expect Reader.open(path)
    Swag.require(reader.frameCount() == 38 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleFrameCount() == 53 * 1024)
    Swag.require(Math.abs(reader.frameTimestamp(0) - 0.16) < 1e-9)
    requireReference(sound, "ffmpeg-ts-avc-latm.pcm", 30_000 - 11 * 1024)
}

// A broadcast changes from stereo to 5.1 sound. The stereo part plays to its last sample.
#test
{
    var reader = expect Reader.open(videoFixturePath("fate-ts-latm-stereo-to-5.1.ts"))
    Swag.require(reader.frameCount() == 0 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .AacLatm and
                 sound.sampleRateHz() == 48_000 and
                 sound.numChannels() == 2)
    Swag.require(sound.sampleFrameCount() == 75 * 1024)
    requireReference(sound, "fate-ts-latm-stereo-to-5.1.pcm", 73 * 1024)
}

// Any truncation of the stream opens with what is whole or is refused.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath(Format.toString("%.ts", LatmName)))
    var size  = 5 * Packet
    while size < bytes.count
    {
        let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("video-latm-%.ts", Guid128.random()))
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, bytes.toSlice()[until size])
        var error: Swag.Error
        let reader = catch Reader.open(path) into error orelse {}
        if not error.value()
        {
            Swag.require(reader.frameCount() <= 50 and reader.audioTrackCount() <= 1)
            if reader.audioTrackCount()
            {
                let sound = unwrap reader.audioTrack(0)
                Swag.require(sound.sampleFrameCount() % 1024 == 0 and sound.sampleFrameCount() <= 64 * 1024)
            }
        }

        size += 4567
    }
}
