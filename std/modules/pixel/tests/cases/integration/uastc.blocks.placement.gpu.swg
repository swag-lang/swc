#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func compareUastcHardware(data: [..] const u8) fail
    where waits
{
    let cpu = try Image.decode("samples.ktx2", data, {blockPlacement: .Cpu})
    let gpu = try Image.decode("samples.ktx2", data, {blockPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref cpu)
    var reader = try ImageReader.decode("samples.ktx2", data, {blockPlacement: .Gpu})
    let frame = try reader.read(0)
    assertExpandedStorage(ref frame, ref cpu)

    let levels = try Ktx2Levels.parse(data)
    let metadata = data[until levels.metadataSize]
    let first = levels.range(0)
    let stored = data[first.offset until first.offset + first.size]
    let streamed = try levels.decodeLevel(metadata, 0, stored, {blockPlacement: .Gpu})
    assertExpandedStorage(ref streamed, ref cpu)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyUastcPlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let payload = uastcPlacementPayload()
    let plain = uastcPlacementFixture(payload.toSlice(), 63, 75, channels: 3).toArray()
    expect compareUastcHardware(plain.toSlice())

    let packed = Compress.Zstd.compress(payload.toSlice())
    let fixture = uastcPlacementFixture(packed.toSlice(), 63, 75, 2, topDown: false, srgb: true,
                                         premultiplied: true, rawLength: payload.count, channels: 3)
    let bytes = fixture.toArray()
    expect compareUastcHardware(bytes.toSlice())

    let normal = expect File.readAllBytes(getTestFixturePath("uastc-leather-normal.ktx2"))
    expect compareUastcHardware(normal.toSlice())
}
