#global internal

using Core

const EtcPlacementFormats = [TextureBlocks.Format.ETC2RGB, .ETC2PunchThrough, .ETC2RGBA]

func etcPlacementPayload(format: TextureBlocks.Format, width, height: u32)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(format, width, height)
    let stride = TextureBlocks.blockBytes(format)
    var bytes: #returntype
    bytes.resize(size)
    for i in size
    {
        bytes[i] = cast #wrap(u8, (i * 197 + 41) ^ (i >> 3) ^ ((i * i) >> 4))
    }

    // Individual, differential, T, H and planar blocks with both partition directions.
    const Headers = [[0x83_u8, 0x71, 0xE5, 0xA4], [0x51_u8, 0x4B, 0x98, 0x8F],
                     [0x04_u8, 0x4B, 0x98, 0x4E], [0x51_u8, 0x04, 0x98, 0x73],
                     [0x51_u8, 0x4B, 0x04, 0xBE]]
    for block in Core.Math.min(size / stride, 10_u64)
    {
        let start = block * stride
        let color = start + stride - 8
        Slice.copy(bytes.toSlice()[color until color + 4], Headers[block % 5])
        Slice.copy(bytes.toSlice()[color + 4 until color + 8], [0xAA_u8, 0xCC, 0xCC, 0xAA])
        if format == .ETC2PunchThrough
        {
            bytes[color + 3] = (bytes[color + 3] & ~2_u8) | (block < 5 ? 2_u8 : 0_u8)
        }

        if format == .ETC2RGBA
        {
            bytes[start] = cast #wrap(u8, 23 + block * 53)
            bytes[start + 1] = block % 2 == 0 ? 0x04_u8 : 0xF9_u8
            Slice.copy(bytes.toSlice()[start + 2 until start + 8], [0x05_u8, 0x39, 0x77, 0x05, 0x39, 0x77])
        }
    }

    return bytes
}

func verifyEtcPlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for format in EtcPlacementFormats
    {
        for size in [[1, 1], [1, 7], [5, 7], [8, 8], [17, 19], [125, 97]]
        {
            let width = size[0]
            let height = size[1]
            let payload = etcPlacementPayload(format, cast(u32, width), cast(u32, height))
            for topDown in [false, true]
            {
                var reference = Image.create(width, height, .RGBA8)
                var actual = Image.create(width, height, .RGBA8)
                try TextureBlocks.decode(ref reference, payload.toSlice(), format, topDown)
                try TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), format, device, topDown)
                assertExpandedStorage(ref actual, ref reference)
            }
        }
    }
}
