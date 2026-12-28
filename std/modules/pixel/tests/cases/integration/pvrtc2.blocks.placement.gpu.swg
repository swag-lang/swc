#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func comparePvrtc2Hardware(name: string, bytes: [..] const u8) fail
    where waits
{
    let cpu = try Image.decode(name, bytes, {blockPlacement: .Cpu})
    let gpu = try Image.decode(name, bytes, {blockPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref cpu)
    var reader = try ImageReader.decode(name, bytes, {blockPlacement: .Gpu})
    let frame = try reader.read(0)
    assertExpandedStorage(ref frame, ref cpu)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPvrtc2PlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let payload = pvrtc2PlacementPayload(32, 8)
    for alpha in [false, true]
    {
        let ktx = ktxBcPlacementFixture(alpha ? 0x8C03_u32 : 0x8C01_u32, 32, 8, payload.toSlice(),
                                        topDown: false, bigEndian: true)
        expect comparePvrtc2Hardware("samples.ktx", ktx.toSlice())
        let pvr = pvrBcPlacementFixture(alpha ? 1_u32 : 0_u32, 32, 8, payload.toSlice(), topDown: false)
        expect comparePvrtc2Hardware("samples.pvr", pvr.toSlice())
    }

    for name in ["pvrtc-2bpp.pvr", "pvrtc-legacy.pvr"]
    {
        let file = expect File.readAllBytes(getTestFixturePath(name))
        expect comparePvrtc2Hardware(name, file.toSlice())
    }
}
