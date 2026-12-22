#global private

using Core, Core.Errors

func decodeDvdPcm(description: u8, packet: [..] const u8)->Array!{s16} fail
{
    let format = try dvdPcmFormat(description)
    var codec: DvdPcmCodec
    let itf:   IPacketCodec = ref codec
    try itf.initialize([description], format.sampleRate, format.channels)
    var result: Array!{s16}
    result.resize(16)
    let size = try itf.decodePacket(result.storage(), result.count * #sizeof(s16), packet)
    result.resize(size / #sizeof(s16))
    return result
}

// The description names the depth, the rate, and the channels.
#test
{
    let disc = expect dvdPcmFormat(0x01)
    Swag.require(disc.bitsPerSample == 16 and disc.sampleRate == 48_000 and disc.channels == 2)
    let deep = expect dvdPcmFormat(0x95)
    Swag.require(deep.bitsPerSample == 24 and deep.sampleRate == 96_000 and deep.channels == 6)
    Swag.require(deep.groupBytes() == 4 * 6 * 3)

    var error: Swag.Error
    discard catch dvdPcmFormat(0xC1) into error
    Swag.require(error.value() is InvalidFormatError)
}

// Four high halves come first, then the low bits of the four samples: a nibble or a byte each.
#test
{
    const High: [8] u8 = [0x12, 0x34, 0xFF, 0xFE, 0x80, 0x00, 0x7F, 0xFF]
    var packet: Array!{u8}
    packet.add(High)
    packet.add(High)
    let plain = expect decodeDvdPcm(0x01, packet.toSlice())
    Swag.require(Slice.equals(plain.toSlice(), [0x1234_s16, -2, Swag.S16.Min, Swag.S16.Max, 0x1234, -2, Swag.S16.Min, Swag.S16.Max]))

    packet.clear()
    for 2
    {
        packet.add(High)
        packet.add([0xAB, 0xCD])
    }

    Swag.require(Slice.equals((expect decodeDvdPcm(0x41, packet.toSlice())).toSlice(), plain.toSlice()))

    packet.clear()
    for 2
    {
        packet.add(High)
        packet.add([1, 2, 3, 4])
    }

    Swag.require(Slice.equals((expect decodeDvdPcm(0x81, packet.toSlice())).toSlice(), plain.toSlice()))

    // Half a group cannot be told apart from its low bits.
    var error: Swag.Error
    discard catch decodeDvdPcm(0x81, packet.toSlice()[until packet.count - 6]) into error
    Swag.require(error.value() is InvalidFormatError)
    discard catch decodeDvdPcm(0x81, []) into error
    Swag.require(error.value() is InvalidFormatError)
}
