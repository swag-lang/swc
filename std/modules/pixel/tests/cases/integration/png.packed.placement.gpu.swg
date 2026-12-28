#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func assertPackedPngParity(actual, reference: *const Image, route: string, depth: u8, indexed, alpha, adam7: bool)
{
    let want = reference.pixels.toSlice()
    let got = actual.pixels.toSlice()
    if got.count == want.count and not Slice.equals(want, got)
    {
        let stride = cast(u64, reference.rowStride)
        let bytes = cast(u64, reference.bytesPerPixel)
        for value, at in want where value != got[at]
        {
            let x = (at % stride) / bytes
            let y = cast(u64, reference.height - 1) - at / stride
            Swag.require(false, Format.toString("% PNG width %, height %, depth %, indexed %, alpha %, Adam7 %, pixel (%, %), channel %: CPU %, GPU %",
                                                route, reference.width, reference.height, depth, indexed, alpha,
                                                adam7, x, y, at % bytes, value, got[at]).toString())
        }
    }
    assertExpandedStorage(actual, reference)
}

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
    for depth in [1_u8, 2, 4, 8]
    {
        for indexed in [false, true] where depth != 8 or indexed
        {
            for alpha in [false, true]
            {
                for adam7 in [false, true] where depth != 8 or adam7
                {
                    let fixture = expect pngPackedRowsFixture(17, depth, indexed, alpha, height: 13, adam7: adam7)
                    let bytes = fixture.encoded.toSlice()
                    let native = expect Image.decode("packed.png", bytes)
                    let gpu = expect Image.decode("packed.png", bytes, options)
                    assertPackedPngParity(ref gpu, ref native, "decode", depth, indexed, alpha, adam7)
                    var reader = expect ImageReader.decode("packed.png", bytes, options)
                    let frame = expect reader.read(0)
                    assertPackedPngParity(ref frame, ref native, "reader", depth, indexed, alpha, adam7)
                }
            }

            let bytes = expect pngPackedAdam7Animation(depth, indexed)
            var native = expect ImageReader.decode("packed.apng", bytes.toSlice())
            var gpu = expect ImageReader.decode("packed.apng", bytes.toSlice(), options)
            let expected = expect native.read(1)
            let canvas = expect gpu.read(1)
            assertPackedPngParity(ref canvas, ref expected, "animation", depth, indexed, true, true)
        }
    }
}
