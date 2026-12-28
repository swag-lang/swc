#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifySignedBcDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    const Dxgi = [81_u32, 84]
    const Vulkan = [140_u32, 142]
    const OpenGl = [0x8DBC_u32, 0x8DBE]
    for format, index in SignedBcFormats
    {
        let payload = signedBcPayload(format, 7, 5)
        let dds = syntheticBcPlacementDds(Dxgi[index], 7, 5, payload.toSlice())
        let cpu = expect Image.decode("signed.dds", dds.toSlice(), {blockPlacement: .Cpu})
        let gpu = expect Image.decode("signed.dds", dds.toSlice(), {blockPlacement: .Gpu})
        assertExpandedStorage(ref gpu, ref cpu)

        let fixture = ktx2BcFixture(Vulkan[index], payload.toSlice(), width: 7, height: 5, topDown: false)
        let ktx2 = fixture.toArray()
        var cpuReader = expect ImageReader.decode("signed.ktx2", ktx2.toSlice(), {blockPlacement: .Cpu})
        let cpuFrame = expect cpuReader.read(0)
        var gpuReader = expect ImageReader.decode("signed.ktx2", ktx2.toSlice(), {blockPlacement: .Gpu})
        let gpuFrame = expect gpuReader.read(0)
        assertExpandedStorage(ref gpuFrame, ref cpuFrame)

        let ktx1 = ktxBcPlacementFixture(OpenGl[index], 7, 5, payload.toSlice(), topDown: false, bigEndian: true)
        let legacyCpu = expect Image.decode("signed.ktx", ktx1.toSlice(), {blockPlacement: .Cpu})
        let legacyGpu = expect Image.decode("signed.ktx", ktx1.toSlice(), {blockPlacement: .Gpu})
        assertExpandedStorage(ref legacyGpu, ref legacyCpu)
    }
}
