#global private

using Core, Audio

// First frame of the reference window in the whole stream, which is 24 packets long.
const WindowStart = 16_384_u64

// Requires the sound to follow FFmpeg's decode from its frame `first`.
func requireReference(sound: *const SoundFile, name: string, first: u64)
{
    let bytes  = expect File.readAllBytes(videoFixturePath(name))
    let window = cast([*] const s16, unwrap bytes.buffer)[until bytes.count / #sizeof(s16)]
    var played: Array!{s16}
    played.resize(sound.sampleFrameCount() * 2)
    expect sound.decodePcm16(0, played.toSlice())
    for sample, index in window
    {
        Swag.require(Math.abs(cast(s32, played[first * 2 + index]) - cast(s32, sample)) <= 2)
    }
}

// Containers time HE-AAC with its coded channel of 16 kHz, and it decodes to stereo at 32 kHz.
#test
{
    for name in ["he-aac-v2-32000.mp4", "he-aac-v2-32000.mka", "he-aac-v2-32000.ts"]
    {
        let reader = expect Reader.open(videoFixturePath(name))
        Swag.require(reader.audioTrackCount() == 1)
        let sound = unwrap reader.audioTrack(0)
        Swag.require(sound.sampleRateHz() == 32_000 and sound.numChannels() == 2)
        Swag.require(sound.sampleFrameCount() == 24 * 2048 and sound.timelineStartSeconds() == 0)
        requireReference(sound, "he-aac-v2-32000.pcm", WindowStart)
    }
}

// The edit of a movie leaves out the first 0.1 second, which is not a whole number of packets.
#test
{
    const Skipped = 3_200_u64
    let reader = expect Reader.open(videoFixturePath("he-aac-v2-32000-edit.mp4"))
    let sound  = unwrap reader.audioTrack(0)
    Swag.require(reader.streamInfo().codecName == "HE-AAC audio")
    Swag.require(sound.sampleRateHz() == 32_000 and sound.numChannels() == 2)
    Swag.require(sound.sampleFrameCount() == 24 * 2048 - Skipped)
    requireReference(sound, "he-aac-v2-32000-edit.pcm", WindowStart - Skipped)
}
