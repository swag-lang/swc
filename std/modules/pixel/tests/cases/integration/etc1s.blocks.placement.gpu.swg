#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func compareEtc1sHardware(bytes: [..] const u8) fail
    where waits
{
    let cpu = try Image.decode("basis.ktx2", bytes, {blockPlacement: .Cpu})
    let gpu = try Image.decode("basis.ktx2", bytes, {blockPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref cpu)

    var cpuReader = try ImageReader.decode("basis.ktx2", bytes, {blockPlacement: .Cpu})
    var gpuReader = try ImageReader.decode("basis.ktx2", bytes, {blockPlacement: .Gpu})
    let levels = try Ktx2Levels.parse(bytes)
    let metadata = bytes[until levels.metadataSize]
    for index in gpuReader.info.frames.count
    {
        let level = gpuReader.info.frames[index].level
        let reference = try cpuReader.read(cast(u32, index))
        let frame = try gpuReader.read(cast(u32, index))
        assertExpandedStorage(ref frame, ref reference)

        let range = levels.range(level)
        let stored = bytes[range.offset until range.offset + range.size]
        let streamed = try levels.decodeLevel(metadata, level, stored, {blockPlacement: .Gpu})
        assertExpandedStorage(ref streamed, ref reference)
    }
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyEtc1sPlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let opaque = expect File.readAllBytes(getTestFixturePath("flighthelmet-rubberwood-basecolor.ktx2"))
    expect compareEtc1sHardware(opaque.toSlice())

    let alpha = expect clippedEtc1sPlacementFixture()
    expect compareEtc1sHardware(alpha.toSlice())
}
