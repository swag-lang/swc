#global #[Swag.StrictSafety]

using Swag

// PCM16, PCM24 and Float32 use proportional capacities to cover the same duration.
#test
{
    let sound = SoundFile{channelCount: 2, sampleRate: 48_000}
    var voice = Voice{file: ref sound}
    for layout in [{encoding: SoundFileEncoding.Pcm8, frameBytes: 2_u64, capacity: 65_536_u64},
                   {encoding: .Pcm16, frameBytes: 4, capacity: 65_536},
                   {encoding: .Pcm24, frameBytes: 6, capacity: 98_304},
                   {encoding: .Pcm32, frameBytes: 8, capacity: 131_072},
                   {encoding: .Float32, frameBytes: 8, capacity: 131_072},
                   {encoding: .Unknown, frameBytes: 4, capacity: 65_536}]
    {
        voice.requestedEncoding = layout.encoding
        voice.decodedCapacity   = 0
        Swag.require(voice.decodedBytesPerFrame() == layout.frameBytes)
        Swag.require(voice.decodedBufferCapacity() == layout.capacity)
        Swag.require(voice.decodedFillSize() == 4_800 * layout.frameBytes)
    }
}

// A wide stream caps its scheduled fill at the decoded buffer capacity.
#test
{
    let sound = SoundFile{channelCount: 8, sampleRate: 192_000}
    var voice = Voice{file: ref sound, requestedEncoding: .Float32}
    Swag.require(voice.decodedBufferCapacity() == 131_072)
    Swag.require(voice.decodedFillSize() == 131_072)
}

// A packet stays whole if it exceeds the normal fill or the capacity of a PCM stream.
#test
{
    var sound = SoundFile{channelCount: 2, sampleRate: 48_000, encoding: .Flac}
    sound.packets.add({sampleFrameCount: 2_400})
    sound.packets.add({sampleFrameCount: 30_000})
    var voice = Voice{file: ref sound, requestedEncoding: .Float32}
    Swag.require(voice.decodedBufferCapacity() == 240_000)
    Swag.require(voice.decodedFillSize() == 38_400)
    voice.streamPacketIdx = 1
    Swag.require(voice.decodedFillSize() == 240_000)
    voice.streamPacketIdx = 2
    Swag.require(voice.decodedFillSize() == 240_000)
}
