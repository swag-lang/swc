#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

#test
{
    let bc6hUBlocks = loadBlockFixture("bc6hu", "dds", 148, 16, 128, 74)
    requireHalfBlocks(.Bc6hUfloat, bc6hUBlocks.toSlice())
    let bc6hSBlocks = loadBlockFixture("bc6hs", "dds", 148, 16, 128, 74)
    requireHalfBlocks(.Bc6hSfloat, bc6hSBlocks.toSlice())
}
