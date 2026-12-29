#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

const AstcBlockCount = 467

#test
{
    let astcBlocks = loadBlockFixture("astc", "astc", 16, 16, 128, AstcBlockCount)
    requireHalfBlocks(.Astc4x4, astcBlocks.toSlice())
}

#test
{
    let astcSrgbBlocks = loadBlockFixture("astc", "astc", 16, 16, 48, AstcBlockCount, referenceName: "astcsrgb")
    requireAstcSrgb(astcSrgbBlocks.toSlice())
}
