#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

#test
{
    let bc1Blocks = loadBlockFixture("bc1", "dds", 148, 8, 64, 24)
    requireBlocks(.Bc1, 8, bc1Blocks.toSlice())
    let bc2Blocks = loadBlockFixture("bc2", "dds", 148, 16, 64, 24)
    requireBlocks(.Bc2, 16, bc2Blocks.toSlice())
    let bc3Blocks = loadBlockFixture("bc3", "dds", 148, 16, 64, 24)
    requireBlocks(.Bc3, 16, bc3Blocks.toSlice())
    let bc4Blocks = loadBlockFixture("bc4", "dds", 148, 8, 64, 24)
    requireBlocks(.Bc4, 8, bc4Blocks.toSlice())
    let bc5Blocks = loadBlockFixture("bc5", "dds", 148, 16, 64, 24)
    requireBlocks(.Bc5, 16, bc5Blocks.toSlice())
}
