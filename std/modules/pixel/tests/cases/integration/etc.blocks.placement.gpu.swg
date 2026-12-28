#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func compareEtcHardware(name: string, bytes: [..] const u8, hasOwnedBlocks: bool) fail
    where waits
{
    let reference = try Image.decode(name, bytes, {blockPlacement: .Cpu})
    let actual = try Image.decode(name, bytes, {blockPlacement: .Gpu})
    assertExpandedStorage(ref actual, ref reference)
    var reader = try ImageReader.decode(name, bytes, {blockPlacement: .Gpu})
    let frame = try reader.read(0)
    assertExpandedStorage(ref frame, ref reference)

    if hasOwnedBlocks
    {
        let blocks = try reader.readCompressedTexture(0)
        let decoded = try blocks.decode(.Gpu)
        assertExpandedStorage(ref decoded, ref reference)
    }
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyEtcPlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    const OpenGlFormats = [0x9274_u32, 0x9276, 0x9278]
    const VulkanFormats = [147_u32, 149, 151]
    const PvrFormats = [22_u32, 24, 23]
    for format, index in EtcPlacementFormats
    {
        let payload = etcPlacementPayload(format, 7, 5)
        let ownsBlocks = format != .ETC2PunchThrough
        let ktx1 = ktxBcPlacementFixture(OpenGlFormats[index], 7, 5, payload.toSlice(), topDown: false, bigEndian: true)
        expect compareEtcHardware("colors.ktx", ktx1.toSlice(), ownsBlocks)
        let fixture = ktx2BcFixture(VulkanFormats[index], payload.toSlice(), width: 7, height: 5)
        let ktx2 = fixture.toArray()
        expect compareEtcHardware("colors.ktx2", ktx2.toSlice(), ownsBlocks)
        let pvr = pvrBcPlacementFixture(PvrFormats[index], 7, 5, payload.toSlice(), topDown: false)
        expect compareEtcHardware("colors.pvr", pvr.toSlice(), ownsBlocks)
    }

    let etc1 = expect File.readAllBytes(getTestFixturePath("etc1.ktx"))
    expect compareEtcHardware("etc1.ktx", etc1.toSlice(), true)
}
