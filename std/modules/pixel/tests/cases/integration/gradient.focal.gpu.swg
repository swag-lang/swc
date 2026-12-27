#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

// Check the cone's transparency, the offset through the affine object-bounds matrix, two radii and a
// mask.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend = expect RenderGpu.create(device)
    let renderer: IRenderer = ref backend
    var context = expect renderer.createContext(null, 192, 64)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()

    for source, index in [SvgFocalGradientProbe, SvgFocalAffineProbe, SvgFocalRadiusProbe, SvgMaskProbe]
    {
        let drawing  = expect Svg.Drawing.parse(source)
        let width    = cast(s32, drawing.width)
        let height   = cast(s32, drawing.height)
        let expected = drawing.rasterize(width, height, 1)
        let actual   = drawing.rasterize(renderer, width, height, 1)
        Testing.assertRenderersAgree(ref expected, ref actual, Format.toString("gradient.focal.ogl.%", index), {maxChannelDelta: 3})
    }

    Swag.require(device.stats().validationMessages == 0)
}
