#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

// Two samples of eight channels: the word of channel `c` holds `c` and 24 bits, then bits that mean nothing here.
func element(samples: [..] const u32, mask: u8)->Array!{u8}
{
    let frames = samples.count / 8
    var result: #returntype
    result.add([1, cast(u8, frames), 0, mask])
    for sample, index in samples
    {
        let word = cast(u32, index % 8) | 8 | (sample << 4) | 0xA000_0000
        for shift in [0_u32, 8, 16, 24]
        {
            result.add(cast(u8, (word >> shift) & 255))
        }
    }

    return result
}

func decodeElement(mask: u8, channels: u32, packet: [..] const u8)->Array!{s16} fail
{
    var codec: Aes3Codec
    let itf:   IPacketCodec = ref codec
    try itf.initialize([mask], 48_000, channels)
    var result: Array!{s16}
    result.resize(32)
    let size = try itf.decodePacket(Slice.asMutableBytes(result.toSlice()), packet)
    result.resize(size / #sizeof(s16))
    return result
}

// The channels asked for come one after the other, whatever lies between them.
#test
{
    let packet = element([0x123456, 0xFFFE00, 0x800000, 0x7FFFFF, 1, 2, 3, 0x050000,
                          0x654321, 0x000100, 0x7FFF00, 0x800001, 1, 2, 3, 0x060000],
                         0x8B)
    let header = expect aes3Element(packet.toSlice())
    Swag.require(header.sampleFrames == 2 and header.channelMask == 0x8B)

    let pair = expect decodeElement(0x03, 2, packet.toSlice())
    Swag.require(Slice.equals(pair.toSlice(), [0x1234_s16, -2, 0x6543, 1]))
    let apart = expect decodeElement(0x8C, 3, packet.toSlice())
    Swag.require(Slice.equals(apart.toSlice(), [Swag.S16.Min, Swag.S16.Max, 0x500, Swag.S16.Max, Swag.S16.Min, 0x600]))
}

// Single precision keeps the 24 bits of a sample.
#test
{
    let packet = element([0x123456_u32, 0xFFFFFF, 0x800000, 0, 0, 0, 0, 0], 0x07)
    var codec: Aes3Codec
    codec.configure(.PcmAes3, .Float32, #typeof(Aes3Codec), unwrap Swag.getContext().allocator)
    let itf: IPacketCodec = ref codec
    expect itf.initialize([0x07], 48_000, 3)
    var output: [3] f32
    Swag.require(expect itf.decodePacket(Slice.asMutableBytes(output), packet.toSlice()) == #sizeof(output))
    const Scale = 8_388_608.0_f32
    Swag.require(output[0] * Scale == 0x123456 and output[1] * Scale == -1 and output[2] == -1)
}

// An element that lacks samples, and a mask that does not fit the track, are refused.
#test
{
    let packet = element([0_u32, 0, 0, 0, 0, 0, 0, 0], 0xFF)
    Swag.require((expect decodeElement(0xFF, 8, packet.toSlice())).count == 8)
    requireError(try decodeElement(0xFF, 8, packet.toSlice()[until packet.count - 1]), InvalidFormatError)
    requireError(try decodeElement(0xFF, 8, packet.toSlice()[until 3]), InvalidFormatError)
    requireError(try decodeElement(0x01, 2, packet.toSlice()), InvalidFormatError)
    requireError(try decodeElement(0, 0, packet.toSlice()), InvalidFormatError)
    requireError(try aes3Element([]), InvalidFormatError)
}
