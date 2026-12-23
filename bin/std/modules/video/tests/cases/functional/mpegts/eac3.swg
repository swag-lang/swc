using Swag, Core, Audio

// The dependent substreams of Dolby Digital Plus stay in the packet of the frame that they extend.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-ts-eac3-7.1.ts"))
    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Eac3 and sound.numChannels() == 8 and sound.sampleRateHz() == 48_000)
    Swag.require(sound.packetCount() == 3 and sound.sampleFrameCount() == 3 * 1536)
    for index in sound.packetCount()
    {
        Swag.require((expect sound.packet(index)).byteSize == 1536 + 768)
    }
}
