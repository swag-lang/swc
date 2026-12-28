#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func compareAstcLdrHardware(name: string, bytes: [..] const u8, owned: bool) fail
    where waits
{
    let reference = try Image.decode(name, bytes, {blockPlacement: .Cpu})
    let gpu = try Image.decode(name, bytes, {blockPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref reference)
    var reader = try ImageReader.decode(name, bytes, {blockPlacement: .Gpu})
    let frame = try reader.read(0)
    assertExpandedStorage(ref frame, ref reference)

    if owned
    {
        let blocks = try reader.readCompressedTexture(0)
        let expanded = try blocks.decode(.Gpu)
        assertExpandedStorage(ref expanded, ref reference)
    }
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyAstcLdrPlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let payload = expect astcLdrPlacementCorpus()
    let data = payload.toSlice()[until 64]
    let ktx1 = ktxBcPlacementFixture(0x93B0, 7, 5, data, topDown: false, bigEndian: true)
    expect compareAstcLdrHardware("blocks.ktx", ktx1.toSlice(), true)
    let fixture = ktx2BcFixture(157, data, width: 7, height: 5)
    let ktx2 = fixture.toArray()
    expect compareAstcLdrHardware("blocks.ktx2", ktx2.toSlice(), true)
    let pvr = pvrBcPlacementFixture(27, 7, 5, data, topDown: false)
    expect compareAstcLdrHardware("blocks.pvr", pvr.toSlice(), true)

    let raw = expect File.readAllBytes(getTestFixturePath("footprint.astc"))
    expect compareAstcLdrHardware("footprint.astc", raw.toSlice(), false)
}
