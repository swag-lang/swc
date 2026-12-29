#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

#test
{
    let bc7Blocks = loadBlockFixture("bc7", "dds", 148, 16, 64, 96)
    requireBlocks(.Bc7, 16, bc7Blocks.toSlice())
}
