#global internal

using Core

const Bc6hPlacementFormats = [TextureBlocks.Format.BC6HUnsigned, .BC6HSigned]

func bc6hPlacementPayload(width, height: u32)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(.BC6HUnsigned, width, height)
    var bytes: #returntype
    bytes.resize(size)
    for i in size
    {
        bytes[i] = cast #wrap(u8, (i * 197 + 41) ^ (i >> 3) ^ ((i * i) >> 4))
    }

    // Exercise every endpoint layout and all four reserved prefixes.
    const Prefixes = [0_u8, 1, 2, 6, 10, 14, 18, 22, 26, 30, 3, 7, 11, 15, 19, 23, 27, 31]
    for block in size / 16
    {
        let prefix = Prefixes[block % Prefixes.count]
        let at = block * 16
        let mask = prefix < 2 ? 3_u8 : 31_u8
        bytes[at] = (bytes[at] & ~mask) | prefix
    }

    return bytes
}

func verifyBc6hPlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for format in Bc6hPlacementFormats
    {
        for size in [[1, 1], [1, 7], [5, 7], [8, 8], [17, 19], [132, 130], [133, 129]]
        {
            let width = size[0]
            let height = size[1]
            let payload = bc6hPlacementPayload(cast(u32, width), cast(u32, height))
            for topDown in [false, true]
            {
                var reference = Image.create(width, height, .RGBF16)
                var actual = Image.create(width, height, .RGBF16)
                try TextureBlocks.decode(ref reference, payload.toSlice(), format, topDown)
                try TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), format, device, topDown)
                assertExpandedStorage(ref actual, ref reference)
            }
        }
    }
}
