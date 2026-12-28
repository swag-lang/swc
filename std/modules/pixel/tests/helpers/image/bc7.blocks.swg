#global internal

using Core

func bc7PlacementPayload(width, height: u32)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(.BC7, width, height)
    var bytes: #returntype
    bytes.resize(size)
    for i in size
    {
        bytes[i] = cast #wrap(u8, (i * 197 + 41) ^ (i >> 3) ^ ((i * i) >> 4))
    }

    // Exercise every mode, every fix-up width, and the reserved zero prefix.
    for block in size / 16
    {
        let mode = block % 9
        let at = block * 16
        if mode == 8
        {
            bytes[at] = 0
        }
        else
        {
            let code = 1_u32 << mode
            let high = bytes[at] & cast #wrap(u8, ~((code << 1) - 1))
            bytes[at] = high | cast(u8, code)
        }
    }

    return bytes
}

func verifyBc7PlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for size in [[1, 1], [1, 7], [5, 7], [8, 8], [17, 19], [133, 129]]
    {
        let width = size[0]
        let height = size[1]
        let payload = bc7PlacementPayload(cast(u32, width), cast(u32, height))
        for topDown in [false, true]
        {
            var reference = Image.create(width, height, .RGBA8)
            var actual = Image.create(width, height, .RGBA8)
            try TextureBlocks.decode(ref reference, payload.toSlice(), .BC7, topDown)
            try TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), .BC7, device, topDown)
            assertExpandedStorage(ref actual, ref reference)
        }
    }
}
