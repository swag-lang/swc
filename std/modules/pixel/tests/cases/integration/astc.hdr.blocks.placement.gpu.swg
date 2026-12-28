#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyAstcHdrPlacementDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let footprint = TextureBlocks.Footprint{6, 5}
    let payload = astcHdrPlacementPayload(23, 14, footprint)
    let fixture = ktx2BcFixture(1000066003, payload.toSlice(), width: 23, height: 14, topDown: false)
    var bytes = fixture.toArray()
    bytes[118] = 1     // Linear DFD transfer.
    let reference = expect Image.decode("hdr.ktx2", bytes.toSlice(), {blockPlacement: .Cpu})
    let gpu = expect Image.decode("hdr.ktx2", bytes.toSlice(), {blockPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref reference)
    Swag.require(gpu.pixelFormat == .RGBAF16 and gpu.colorEncoding == .Linear)
    var reader = expect ImageReader.decode("hdr.ktx2", bytes.toSlice(), {blockPlacement: .Gpu})
    let frame = expect reader.read(0)
    assertExpandedStorage(ref frame, ref reference)
}
