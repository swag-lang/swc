#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyBcPlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    const Dxgi = [71_u32, 74, 77, 80, 83]
    for format, index in BcPlacementFormats
    {
        let payload = bcPlacementPayload(format, 7, 5)
        let bytes = syntheticBcPlacementDds(Dxgi[index], 7, 5, payload.toSlice())
        let cpu = expect Image.decode("blocks.dds", bytes.toSlice(), {blockPlacement: .Cpu})
        let actual = expect Image.decode("blocks.dds", bytes.toSlice(), {blockPlacement: .Gpu})
        assertExpandedStorage(ref actual, ref cpu)

        var reader = expect ImageReader.decode("blocks.dds", bytes.toSlice(), {blockPlacement: .Gpu})
        let frame = expect reader.read(0)
        assertExpandedStorage(ref frame, ref cpu)
    }

    let payload = bcPlacementPayload(.BC3, 7, 5)
    let rxgb = syntheticBcPlacementDds(0, 7, 5, payload.toSlice(), rxgb: true)
    let cpu = expect Image.decode("normal.dds", rxgb.toSlice(), {blockPlacement: .Cpu})
    let actual = expect Image.decode("normal.dds", rxgb.toSlice(), {blockPlacement: .Gpu})
    assertExpandedStorage(ref actual, ref cpu)
}
