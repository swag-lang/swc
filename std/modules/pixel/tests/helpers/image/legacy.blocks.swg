#global internal

using Core

const BcKtxFormats = [0x83F1_u32, 0x83F2, 0x83F3, 0x8DBB, 0x8DBD]
const BcPvrFormats = [7_u32, 9, 11, 12, 13]

func ktxBcPlacementFixture(formatCode, width, height: u32, payload: [..] const u8,
                           topDown = true, bigEndian = false)->Array!{u8}
{
    func addHeaderWord(header: *ConcatBuffer, value: u32, bigEndian: bool)
    {
        if bigEndian
        {
            header.addBigEndian(value)
        }
        else
        {
            header.addLittleEndian(value)
        }
    }

    var packet: ConcatBuffer
    packet.addBytes([0xAB_u8, 'K', 'T', 'X', ' ', '1', '1', 0xBB, 0x0D, 0x0A, 0x1A, 0x0A])
    let metadataSize = topDown ? 0_u32 : 28_u32
    let baseFormat = formatCode == 0x8DBB ? 0x1903_u32 : formatCode == 0x8DBD ? 0x8227_u32 : 0x1908_u32
    const EndianMarker = 0x0403_0201_u32
    for word in [EndianMarker, 0_u32, 1, 0, formatCode, baseFormat, width, height, 0, 0, 1, 1, metadataSize]
    {
        addHeaderWord(ref packet, word, bigEndian)
    }

    if not topDown
    {
        addHeaderWord(ref packet, 23, bigEndian)
        packet.addBytes("KTXorientation")
        packet.addNative(0_u8)
        packet.addBytes("S=r,T=u")
        packet.addBytes([0_u8, 0])
    }

    addHeaderWord(ref packet, cast(u32, payload.count), bigEndian)
    packet.addBytes(payload)
    return packet.toArray()
}

func pvrBcPlacementFixture(formatCode, width, height: u32, payload: [..] const u8,
                           topDown = true, premultiplied = false)->Array!{u8}
{
    const Signature = 0x0352_5650_u32
    var packet: ConcatBuffer
    let flags = premultiplied ? 2_u32 : 0_u32
    let metadataSize = topDown ? 0_u32 : 15_u32
    for word in [Signature, flags, formatCode, 0, 0, 0, height, width, 1, 1, 1, 1, metadataSize]
    {
        packet.addLittleEndian(word)
    }

    if not topDown
    {
        packet.addLittleEndian(Signature)
        packet.addLittleEndian(3_u32)     // Orientation metadata.
        packet.addLittleEndian(3_u32)
        packet.addBytes([0_u8, 1, 0])
    }

    packet.addBytes(payload)
    return packet.toArray()
}

func legacyPvrBcPlacementFixture(formatCode, width, height: u32, payload: [..] const u8,
                                 topDown = true)->Array!{u8}
{
    var packet: ConcatBuffer
    let flags = formatCode | (topDown ? 0_u32 : 0x0001_0000_u32)
    let bits = formatCode == 0x20 ? 4_u32 : 8_u32
    let size = cast(u32, payload.count)
    for word in [52_u32, height, width, 0, flags, size, bits, 0, 0, 0, 0, 0x2152_5650, 1]
    {
        packet.addLittleEndian(word)
    }

    packet.addBytes(payload)
    return packet.toArray()
}
