#global private

using Core, Audio

// Every container that carries MPEG Layer II sound gives the packets of one reference stream.
#test
{
    let reference = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg2-mp2.pcm"))
    let expected  = cast([*] const s16, reference.storage())
    let total     = reference.count / #sizeof(s16)
    const Names = [
        "ffmpeg-mpeg2-mp2.ts",
        "ffmpeg-mpeg2-mp2.vob",
        "ffmpeg-mpeg2-mp2.mpg",
        "ffmpeg-mpeg2-mp2.mkv",
        "ffmpeg-mpeg2-mp2.mp4",
        "ffmpeg-mjpeg-mp2.avi"]
    for name in Names
    {
        var reader = expect Reader.open(videoFixturePath(name))
        waitForMatroskaAudio(ref reader, 1)
        let sound = unwrap reader.audioTrack(0)
        Swag.require(sound.sampleEncoding() == SoundFileEncoding.Mp2)
        Swag.require(sound.sampleRateHz() == 48_000 and
                     sound.numChannels() == 1 and
                     sound.packetCount() == total / 1152)
        Swag.require(Math.abs(sound.timelineStartSeconds()) <= 0.011)

        // A container can hide the priming samples of the encoder.
        let count = sound.sampleFrameCount()
        Swag.require(count <= total and total - count < 1152)
        var actual: Array!{s16}
        actual.resize(count)
        expect sound.decodePcm16(0, actual.toSlice())
        for index in count
        {
            Swag.require(Math.abs(cast(s32, actual[index]) - expected[total - count + index]) <= 2)
        }
    }
}
