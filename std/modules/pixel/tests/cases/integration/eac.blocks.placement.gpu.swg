#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func compareEacHardware(name: string, bytes: [..] const u8) fail
    where waits
{
    let reference = try Image.decode(name, bytes, {blockPlacement: .Cpu})
    let actual = try Image.decode(name, bytes, {blockPlacement: .Gpu})
    assertExpandedStorage(ref actual, ref reference)
    var reader = try ImageReader.decode(name, bytes, {blockPlacement: .Gpu})
    let frame = try reader.read(0)
    assertExpandedStorage(ref frame, ref reference)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyEacPlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for format, index in EacPlacementFormats
    {
        let payload = eacPlacementPayload(format, 7, 5)
        let ktx1 = ktxBcPlacementFixture(0x9270_u32 + cast(u32, index), 7, 5, payload.toSlice(),
                                         topDown: false, bigEndian: true)
        expect compareEacHardware("samples.ktx", ktx1.toSlice())
        let fixture = ktx2BcFixture(153_u32 + cast(u32, index), payload.toSlice(), width: 7, height: 5)
        let ktx2 = fixture.toArray()
        expect compareEacHardware("samples.ktx2", ktx2.toSlice())

        if format == .EacR11 or format == .EacRg11
        {
            let pvr = pvrBcPlacementFixture(format == .EacR11 ? 25_u32 : 26_u32, 7, 5, payload.toSlice(), topDown: false)
            expect compareEacHardware("samples.pvr", pvr.toSlice())
        }
    }
}
