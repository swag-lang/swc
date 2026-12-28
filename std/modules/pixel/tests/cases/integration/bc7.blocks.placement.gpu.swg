#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func compareBc7Hardware(name: string, bytes: [..] const u8) fail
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
    expect verifyBc7PlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let payload = bc7PlacementPayload(17, 19)
    let dds = syntheticBcPlacementDds(98, 17, 19, payload.toSlice())
    expect compareBc7Hardware("blocks.dds", dds.toSlice())
    let ktx1 = ktxBcPlacementFixture(0x8E8C, 17, 19, payload.toSlice(), topDown: false, bigEndian: true)
    expect compareBc7Hardware("blocks.ktx", ktx1.toSlice())
    let pvr = pvrBcPlacementFixture(15, 17, 19, payload.toSlice(), topDown: false)
    expect compareBc7Hardware("blocks.pvr", pvr.toSlice())

    let fixture = ktx2BcFixture(146, payload.toSlice(), width: 17, height: 19, topDown: false)
    let ktx2 = fixture.toArray()
    expect compareBc7Hardware("blocks.ktx2", ktx2.toSlice())
}
