#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func comparePvrtc4Hardware(name: string, bytes: [..] const u8) fail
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
    expect verifyPvrtc4PlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let payload = pvrtc4PlacementPayload(32, 8)
    for alpha in [false, true]
    {
        let ktx = ktxBcPlacementFixture(alpha ? 0x8C02_u32 : 0x8C00_u32, 32, 8, payload.toSlice(),
                                        topDown: false, bigEndian: true)
        expect comparePvrtc4Hardware("blocks.ktx", ktx.toSlice())
        let pvr = pvrBcPlacementFixture(alpha ? 3_u32 : 2_u32, 32, 8, payload.toSlice(), topDown: false)
        expect comparePvrtc4Hardware("blocks.pvr", pvr.toSlice())
        let legacy = legacyPvrPvrtc4Fixture(32, 8, payload.toSlice(), alpha, false)
        expect comparePvrtc4Hardware("legacy.pvr", legacy.toSlice())
    }

    let file = expect File.readAllBytes(getTestFixturePath("pvrtc-4bpp.pvr"))
    expect comparePvrtc4Hardware("reference.pvr", file.toSlice())
}
