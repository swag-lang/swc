#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPngPackedKernel(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let options = DecodeOptions{palettePlacement: .Gpu, samplePlacement: .Gpu}
    for depth in [1_u8, 2, 4]
    {
        for indexed in [false, true]
        {
            for alpha in [false, true]
            {
                for adam7 in [false, true]
                {
                    let fixture = expect pngPackedRowsFixture(17, depth, indexed, alpha, height: 13, adam7: adam7)
                    let bytes = fixture.encoded.toSlice()
                    let native = expect Image.decode("packed.png", bytes)
                    let gpu = expect Image.decode("packed.png", bytes, options)
                    assertExpandedStorage(ref gpu, ref native)
                    var reader = expect ImageReader.decode("packed.png", bytes, options)
                    let frame = expect reader.read(0)
                    assertExpandedStorage(ref frame, ref native)
                }
            }

            let bytes = expect pngPackedAdam7Animation(depth, indexed)
            var native = expect ImageReader.decode("packed.apng", bytes.toSlice())
            var gpu = expect ImageReader.decode("packed.apng", bytes.toSlice(), options)
            let expected = expect native.read(1)
            let canvas = expect gpu.read(1)
            assertExpandedStorage(ref canvas, ref expected)
        }
    }
}
