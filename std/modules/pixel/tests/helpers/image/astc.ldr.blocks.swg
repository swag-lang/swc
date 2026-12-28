#global internal

using Core

func astcLdrPlacementCorpus()->Array!{u8} fail
{
    var state = 0x2545F4914F6CDD1D_u64
    var uastc: Array!{u8}
    for mode in Uastc.ModeCount
    {
        for _ in 16
        {
            uastc.add(randomUastcBlock(mode, ref state))
        }
    }

    return try Uastc.transcodeBlocksAstc(uastc.toSlice(), uastc.count / 16)
}

func verifyAstcLdrBlocks(device: Gpu.IDevice, source: [..] const u8, width, height: s32,
                         format: TextureBlocks.Format, footprint: TextureBlocks.Footprint) fail
    where waits
{
    for topDown in [false, true]
    {
        var reference = Image.create(width, height, .RGBA8)
        var actual = Image.create(width, height, .RGBA8)
        try TextureBlocks.decode(ref reference, source, format, topDown, footprint)
        try TextureBlocks.decodeBlocksGpu(ref actual, source, format, device, topDown, footprint)
        assertExpandedStorage(ref actual, ref reference)
    }
}

func verifyAstcLdrPlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    let corpus = try astcLdrPlacementCorpus()
    try verifyAstcLdrBlocks(device, corpus.toSlice(), 63, 75, .ASTC4x4, {})

    // Mix a valid LDR void-extent block, an HDR void extent, and a reserved mode.
    var blocks: [64] u8
    const Void = [0xFC_u8, 0xFD, 255, 255, 255, 255, 255, 255, 85, 172, 14, 228, 90, 31, 57, 214]
    Slice.copy(blocks[0 until 16], Void)
    Slice.copy(blocks[16 until 32], Void)
    Slice.copy(blocks[32 until 48], Void)
    blocks[17] |= 2
    for footprint in Ktx2.AstcFootprints
    {
        let width  = cast(s32, footprint.width * 2 - 1)
        let height = cast(s32, footprint.height * 2 - 1)
        try verifyAstcLdrBlocks(device, blocks, width, height, .ASTC, footprint)
    }

    let fixture = try File.readAllBytes(getTestFixturePath("footprint.astc"))
    let reference = try Image.decode("footprint.astc", fixture.toSlice())
    let footprint = TextureBlocks.Footprint{fixture[4], fixture[5]}
    var actual = Image.create(reference.width, reference.height, .RGBA8)
    try TextureBlocks.decodeBlocksGpu(ref actual, fixture.toSlice()[16 to], .ASTC, device, true, footprint)
    assertExpandedStorage(ref actual, ref reference)
}
