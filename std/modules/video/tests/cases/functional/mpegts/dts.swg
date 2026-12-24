using Swag, Core, Audio

// A lossless sound without a core comes out of a transport stream exact.
#test
{
    let reader = expect Reader.open(videoFixturePath("ffmpeg-ts-dts-hd-stereo-192000.ts"))
    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Dts and sound.numChannels() == 2 and sound.sampleRateHz() == 96_000)
    let wanted = expect File.readAllBytes(videoFixturePath("dts-hd-stereo-192000.pcm"))
    var played: Array!{s16}
    played.resize(sound.sampleFrameCount() * 2)
    Swag.require(played.count * #sizeof(s16) == wanted.count)
    expect sound.decodePcm16(0, played.toSlice())
    Swag.require(Slice.equals(played.toSlice(), cast([*] const s16, unwrap wanted.buffer)[until played.count]))
}
