#global private

using Core, Core.Errors

func decodePlanar(encoding: SoundFileEncoding, channels: u32, packet: [..] const u8)->Array!{s16} fail
{
    var codec: PlanarCodec
    let itf:   IPacketCodec = ref codec
    try itf.initialize([cast(u8, encoding)], 48_000, channels)
    var result: Array!{s16}
    result.resize(16)
    let size = try itf.decodePacket(result.storage(), result.count * #sizeof(s16), packet)
    result.resize(size / #sizeof(s16))
    return result
}

// A packet holds the samples of the first channel, then those of the second one.
#test
{
    let deep = expect decodePlanar(.Pcm24, 2, [9, 1, 0, 9, 2, 0, 9, 0xFE, 0xFF, 9, 0, 0x80])
    Swag.require(Slice.equals(deep.toSlice(), [1_s16, -2, 2, Swag.S16.Min]))
    let plain = expect decodePlanar(.Pcm16, 2, [1, 0, 2, 0, 3, 0, 4, 0])
    Swag.require(Slice.equals(plain.toSlice(), [1_s16, 3, 2, 4]))
    let three = expect decodePlanar(.Pcm8, 3, [128, 129, 127])
    Swag.require(Slice.equals(three.toSlice(), [0_s16, 256, -256]))
    Swag.require((expect decodePlanar(.Pcm16, 2, [])).isEmpty())
}

// Channels of different lengths, and samples of no fixed width, are refused.
#test
{
    requireError(try decodePlanar(.Pcm16, 2, [1, 0, 2, 0, 3, 0]), InvalidFormatError)
    requireError(try decodePlanar(.Vorbis, 2, [1, 0, 2, 0]), BadParameterError)
    requireError(try decodePlanar(.PcmPlanar, 2, [1, 0, 2, 0]), BadParameterError)
    requireError(try decodePlanar(.Pcm16, 0, []), BadParameterError)
}
