#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: true})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPngPaletteKernel(device)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for entries in [2_u32, 3, 13, 253]
    {
        let alpha = entries % 2 != 0
        let bytes = expect indexedPngFixture(47, 19, entries, alpha, alpha)
        let cpu = expect Image.decode("indexed.png", bytes.toSlice(), {palettePlacement: .Cpu})
        let gpu = expect Image.decode("indexed.png", bytes.toSlice(), {palettePlacement: .Gpu})
        assertIndexedPng(ref gpu, ref cpu)
        var reader = expect ImageReader.decode("indexed.png", bytes.toSlice(), {palettePlacement: .Gpu})
        let frame = expect reader.read(0)
        assertIndexedPng(ref frame, ref cpu)
    }

    // Large one-bit PNGs have a distinct direct CPU fast path.
    let bytes = expect indexedPngFixture(389, 173, 2, true, false)
    let cpu = expect Image.decode("indexed.png", bytes.toSlice(), {palettePlacement: .Cpu})
    let gpu = expect Image.decode("indexed.png", bytes.toSlice(), {palettePlacement: .Gpu})
    assertIndexedPng(ref gpu, ref cpu)
}
