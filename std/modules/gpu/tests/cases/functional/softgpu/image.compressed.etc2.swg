#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

#test
{
    let etc2RgbBlocks = loadBlockFixture("etc2rgb", "ktx", 68, 8, 64, 100)
    requireBlocks(.Etc2Rgb, 8, etc2RgbBlocks.toSlice())
    let etc2RgbaBlocks = loadBlockFixture("etc2rgba", "ktx", 68, 16, 64, 48)
    requireBlocks(.Etc2Rgba, 16, etc2RgbaBlocks.toSlice())
}
