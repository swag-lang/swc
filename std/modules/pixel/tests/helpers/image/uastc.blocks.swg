#global internal

using Core

// Returns a one-level KTX2 file of UASTC blocks without supercompression, or with `supercompression`.
func uastcPlacementFixture(blocks: [..] const u8, width, height: u32, supercompression: u32 = 0,
                            topDown = true, srgb = false, premultiplied = false, rawLength: u64 = 0, channels: u8 = 0)->ConcatBuffer
{
    const DescriptorSize = 44_u32
    const DescriptorOffset = 104_u32
    let kvdSize      = topDown ? 0_u32 : 24_u32
    let kvdOffset    = topDown ? 0_u32 : DescriptorOffset + DescriptorSize
    let dataOffset   = cast(u64, DescriptorOffset) + DescriptorSize + kvdSize
    let uncompressed = rawLength ? rawLength : blocks.count
    var result: #returntype
    result.addBytes([171_u8, 75, 84, 88, 32, 50, 48, 187, 13, 10, 26, 10])
    for value in [0_u32, 1, width, height, 0, 0, 1, 1, supercompression, DescriptorOffset, DescriptorSize, kvdOffset, kvdSize]
    {
        result.addLittleEndian(value)
    }

    for value in [0_u64, 0, dataOffset, blocks.count, uncompressed]
    {
        result.addLittleEndian(value)
    }

    // A basic data format descriptor with one sample: color model 166 is UASTC.
    for value in [DescriptorSize, 0, 2 | (40 << 16)]
    {
        result.addLittleEndian(value)
    }

    let transfer = srgb ? 2_u8 : 1_u8
    let flags = premultiplied ? 1_u8 : 0_u8
    result.addBytes([166_u8, 1, transfer, flags, 3, 3, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0])
    for value in [(0x7F_u32 << 16) | (cast(u32, channels) << 24), 0, 0, 0xFFFFFFFF]
    {
        result.addLittleEndian(value)
    }

    if not topDown
    {
        result.addLittleEndian(18_u32)
        result.addBytes("KTXorientation")
        result.addBytes([0_u8, 'r', 'u', 0, 0, 0])
    }

    result.addBytes(blocks)
    return result
}

func uastcPlacementPayload()->Array!{u8}
{
    var state = 0x91E1_0DA5_5AF3_4323_u64
    var uastc: #returntype
    for mode in Uastc.ModeCount
    {
        for _ in 16
        {
            uastc.add(randomUastcBlock(mode, ref state))
        }
    }

    return uastc
}

func verifyUastcPlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    let payload = uastcPlacementPayload()
    for topDown in [false, true]
    {
        var reference = Image.create(63, 75, .RGBA8)
        var actual = Image.create(63, 75, .RGBA8)
        try TextureBlocks.decode(ref reference, payload.toSlice(), .UASTC, topDown)
        try TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), .UASTC, device, topDown)
        assertExpandedStorage(ref actual, ref reference)
    }
}
