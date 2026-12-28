#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func compareBc6hHardware(name: string, bytes: [..] const u8) fail
    where waits
{
    let cpu = try Image.decode(name, bytes, {blockPlacement: .Cpu})
    let gpu = try Image.decode(name, bytes, {blockPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref cpu)
    var reader = try ImageReader.decode(name, bytes, {blockPlacement: .Gpu})
    let frame = try reader.read(0)
    assertExpandedStorage(ref frame, ref cpu)
    let blocks = try reader.readCompressedTexture(0)
    let owned = try blocks.decode(.Gpu)
    assertExpandedStorage(ref owned, ref cpu)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyBc6hPlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    const OpenGl = [0x8E8F_u32, 0x8E8E]
    let payload = bc6hPlacementPayload(17, 19)
    for format, index in Bc6hPlacementFormats
    {
        let dds = syntheticBcPlacementDds(95_u32 + cast(u32, index), 17, 19, payload.toSlice())
        expect compareBc6hHardware("blocks.dds", dds.toSlice())
        let ktx1 = ktxBcPlacementFixture(OpenGl[index], 17, 19, payload.toSlice(), topDown: false, bigEndian: true)
        expect compareBc6hHardware("blocks.ktx", ktx1.toSlice())
        if format == .BC6HUnsigned
        {
            let pvr = pvrBcPlacementFixture(14, 17, 19, payload.toSlice(), topDown: false)
            expect compareBc6hHardware("blocks.pvr", pvr.toSlice())
        }

        let fixture = ktx2BcFixture(143_u32 + cast(u32, index), payload.toSlice(), width: 17, height: 19, topDown: false)
        let ktx2 = fixture.toArray()
        expect compareBc6hHardware("blocks.ktx2", ktx2.toSlice())
    }
}
