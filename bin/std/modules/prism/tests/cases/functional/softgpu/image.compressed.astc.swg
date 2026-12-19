#global namespace SoftGpu

using Swag, Core, SoftGpu.Image

#test
{
    let astcBlocks = loadBlockFixture("astc", "astc", 16, 16, 128, 467)
    requireHalfBlocks(.Astc4x4, astcBlocks.toSlice())
}

#test
{
    let astcSrgbBlocks = loadBlockFixture("astcsrgb", "astc", 16, 16, 48, 467)
    requireAstcSrgb(astcSrgbBlocks.toSlice())
}
