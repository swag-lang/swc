using Swag, Core, Audio

// A disc puts the frames of an AC-3 track between those of the TrueHD one. The first ones play.
#test
{
    let reader = expect Reader.open(videoFixturePath("synthetic-ts-truehd-ac3.ts"))
    Swag.require(reader.frameCount() == 0 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    let alone = expect SoundFile.load(videoFixturePath("ffmpeg-ac3-sine.ac3"))
    Swag.require(sound.sampleEncoding() == .Ac3 and sound.numChannels() == 1 and sound.sampleRateHz() == 48_000)
    Swag.require(sound.packetCount() == 8 and
                 sound.sampleFrameCount() == 8 * 1536 and
                 alone.sampleFrameCount() == 8 * 1536)
    var played, wanted: Array!{s16}
    played.resize(8 * 1536)
    wanted.resize(8 * 1536)
    expect sound.decodePcm16(0, played.toSlice())
    expect alone.decodePcm16(0, wanted.toSlice())
    Swag.require(played.toSlice() == wanted.toSlice())

    // A read from the middle finds the same samples.
    expect sound.decodePcm16(5000, played.toSlice()[until 3000])
    Swag.require(played.toSlice()[until 3000] == wanted.toSlice()[5000 until 8000])
}

// The table of a disc has no name for the AAC that FFmpeg writes there.
#test
{
    let reader = expect Reader.open(videoFixturePath("ffmpeg-m2ts-private-aac.m2ts"))
    Swag.require(reader.frameCount() == 10 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .AacLc and sound.numChannels() == 1 and sound.sampleRateHz() == 44_100)
    Swag.require(sound.packetCount() == 19 and sound.sampleFrameCount() == 19 * 1024)
}
