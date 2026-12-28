#global internal

using Core

const EacPlacementFormats = [TextureBlocks.Format.EacR11, .EacR11Signed, .EacRg11, .EacRg11Signed]

func eacPlacementPayload(format: TextureBlocks.Format, width, height: u32)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(format, width, height)
    let stride = TextureBlocks.blockBytes(format)
    var bytes: #returntype
    bytes.resize(size)

    const Selectors = [0x05_u8, 0x39, 0x77, 0x05, 0x39, 0x77]
    for block in size / stride
    {
        for channel in stride / 8
        {
            let at = block * stride + channel * 8
            bytes[at] = cast #wrap(u8, 128 + (block * 43) + channel * 101)
            bytes[at + 1] = cast #wrap(u8, block + channel * 51)
            Slice.copy(bytes.toSlice()[at + 2 until at + 8], Selectors)
        }
    }

    return bytes
}

func verifyEacPlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for format in EacPlacementFormats
    {
        let pixels = TextureBlocks.decodedFormat(format)
        for size in [[1, 1], [1, 7], [2, 1], [3, 5], [4, 4], [7, 5], [65, 65], [181, 151]]
        {
            let width = size[0]
            let height = size[1]
            let payload = eacPlacementPayload(format, cast(u32, width), cast(u32, height))
            for topDown in [false, true]
            {
                var reference = Image.create(width, height, pixels)
                var actual = Image.create(width, height, pixels)
                try TextureBlocks.decode(ref reference, payload.toSlice(), format, topDown)
                try TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), format, device, topDown)
                assertExpandedStorage(ref actual, ref reference)
            }
        }
    }
}
