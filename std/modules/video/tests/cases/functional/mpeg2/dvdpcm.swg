#global private

using Core, Audio

// The linear PCM a DVD stores beside its pictures, exact to the sample. The high halves of deep
// samples are what sixteen bits keep.
#test
{
    const Names    = ["ffmpeg-mpeg2-pcm16-stereo", "ffmpeg-mpeg2-pcm24-stereo", "ffmpeg-mpeg2-pcm16-5.1"]
    const Channels = [2_u32, 2, 6]
    for name, index in Names
    {
        let expected = expect File.readAllBytes(videoFixturePath(Format.toString("%.pcm", name)))
        var reader   = expect Reader.open(videoFixturePath(Format.toString("%.vob", name)))
        Swag.require(reader.audioTrackCount() == 1)
        let sound = unwrap reader.audioTrack(0)
        Swag.require(sound.sampleEncoding() == SoundFileEncoding.PcmDvd)
        Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == Channels[index])

        // Sound from before the first picture is not heard.
        let size  = sound.sampleFrameCount() * sound.numChannels() * #sizeof(s16)
        let total = expected.count
        Swag.require(size <= total and total - size < 4096 * #sizeof(s16) * sound.numChannels())
        var actual: Array!{s16}
        actual.resize(size / #sizeof(s16))
        expect sound.decodePcm16(0, actual.toSlice())
        Swag.require(Memory.compare(actual.storage(), expected.storage() + (total - size), size) == 0)
    }
}
