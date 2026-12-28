#global internal

using Core

const Pvrtc4PlacementFormats = [TextureBlocks.Format.PVRTC4RGB, .PVRTC4RGBA]

func pvrtc4PlacementPayload(width, height: u32)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(.PVRTC4RGBA, width, height)
    var bytes: #returntype
    bytes.resize(size)
    for i in size
    {
        bytes[i] = cast #wrap(u8, (i * 197 + 41) ^ (i >> 3) ^ ((i * i) >> 4))
    }

    // Exercise both modulation tables, including transparent texels at the seams.
    for block in size / 8
    {
        let at = block * 8
        bytes[at + 4] = (bytes[at + 4] & ~1_u8) | cast(u8, block % 2)
        if block == 1
        {
            Slice.storeAt(bytes.toSlice(), at, 0xAAAA_AAAA_u32)
        }
    }

    return bytes
}

func legacyPvrPvrtc4Fixture(width, height: u32, payload: [..] const u8, alpha, topDown: bool)->Array!{u8}
{
    let flags = 0x19_u32 | (alpha ? 0x8000_u32 : 0_u32) | (topDown ? 0_u32 : 0x0001_0000_u32)
    let size = cast(u32, payload.count)
    var packet: ConcatBuffer
    for word in [52_u32, height, width, 0, flags, size, 4, 0, 0, 0, 0, 0x2152_5650, 1]
    {
        packet.addLittleEndian(word)
    }

    packet.addBytes(payload)
    return packet.toArray()
}

func verifyPvrtc4PlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for format in Pvrtc4PlacementFormats
    {
        for size in [[1, 1], [1, 8], [2, 4], [4, 4], [8, 8], [8, 32], [64, 16], [64, 64]]
        {
            let width = size[0]
            let height = size[1]
            let payload = pvrtc4PlacementPayload(cast(u32, width), cast(u32, height))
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

    // The checked-in native oracle fixture has a version 3 header with no metadata.
    let bytes = try File.readAllBytes(getTestFixturePath("pvrtc-4bpp.pvr"))
    let reference = try Image.decode("reference.pvr", bytes.toSlice())
    var actual = Image.create(reference.width, reference.height, .RGBA8)
    try TextureBlocks.decodeBlocksGpu(ref actual, bytes.toSlice()[52 to], .PVRTC4RGBA, device)
    assertExpandedStorage(ref actual, ref reference)
}
