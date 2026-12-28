#global internal

using Core

const Pvrtc2PlacementFormats = [TextureBlocks.Format.PVRTC2RGB, .PVRTC2RGBA]

func pvrtc2PlacementPayload(width, height: u32)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(.PVRTC2RGBA, width, height)
    var bytes: #returntype
    bytes.resize(size)
    for i in size
    {
        bytes[i] = cast #wrap(u8, (i * 197 + 41) ^ (i >> 3) ^ ((i * i) >> 4))
    }

    // Morton neighbors exercise direct, four-way, horizontal and vertical weights.
    for block in size / 8
    {
        let at = block * 8
        let mode = block % 4
        bytes[at + 4] = (bytes[at + 4] & ~1_u8) | (mode == 0 ? 0_u8 : 1_u8)
        bytes[at] = (bytes[at] & ~1_u8) | (mode >= 2 ? 1_u8 : 0_u8)
        bytes[at + 2] = (bytes[at + 2] & ~0x10_u8) | (mode == 3 ? 0x10_u8 : 0_u8)
    }

    return bytes
}

func verifyPvrtc2PlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for format in Pvrtc2PlacementFormats
    {
        for size in [[1, 1], [1, 8], [2, 4], [4, 4], [16, 8], [16, 32], [64, 16], [64, 64]]
        {
            let width = size[0]
            let height = size[1]
            let payload = pvrtc2PlacementPayload(cast(u32, width), cast(u32, height))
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

    // These checked-in version 2 and 3 fixtures both contain 2-bit RGBA blocks after their headers.
    for name in ["pvrtc-2bpp.pvr", "pvrtc-legacy.pvr"]
    {
        let bytes = try File.readAllBytes(getTestFixturePath(name))
        let reference = try Image.decode(name, bytes.toSlice())
        var actual = Image.create(reference.width, reference.height, .RGBA8)
        try TextureBlocks.decodeBlocksGpu(ref actual, bytes.toSlice()[52 to], .PVRTC2RGBA, device)
        assertExpandedStorage(ref actual, ref reference)
    }
}
