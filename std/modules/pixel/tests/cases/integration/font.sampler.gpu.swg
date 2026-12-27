#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core, Core.Math

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var first          = expect gpu.createContext(null, 64, 32)
    defer gpu.deleteContext(ref first)
    gpu.setCurrentContext(first)
    gpu.init()

    let face        = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    var firstTarget = gpu.createRenderTarget(64, 32)
    defer gpu.deleteRenderTarget(ref firstTarget)
    var second = expect gpu.createContext(null, 64, 32, ref first)
    defer gpu.deleteContext(ref second)
    var secondTarget = gpu.createRenderTarget(64, 32)
    defer gpu.deleteRenderTarget(ref secondTarget)

    for mode in [FontRenderMode.Bitmap, .Msdf]
    {
        let font = gpu.fontCache().createFont(face, 20, mode)
        gpu.setCurrentContext(first)
        drawFontSamplerScene(gpu, font, ref firstTarget)
        let expected = gpu.readRenderTarget(ref firstTarget, 0, 0, 64, 32)
        drawFontSamplerScene(gpu, font, ref firstTarget, splitRuns: true)
        let split = gpu.readRenderTarget(ref firstTarget, 0, 0, 64, 32)
        Testing.assertImagesNear(ref expected, ref split, "font.sampler.vulkan.split", {maxChannelDelta: 0})

        gpu.setCurrentContext(second)
        drawFontSamplerScene(gpu, font, ref secondTarget)
        let shared = gpu.readRenderTarget(ref secondTarget, 0, 0, 64, 32)
        Testing.assertImagesNear(ref expected, ref shared, "font.sampler.vulkan.shared", {maxChannelDelta: 0})
    }

    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 1280, 800)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    let scale = 576.0_f32 / 612
    let face  = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let font  = gpu.fontCache().createFont(face, 12, .Bitmap)
    let drawn = Font.resolveDrawFont(font, 12 * scale)
    discard drawn.getGlyphDesc('0')
    discard drawn.getGlyphDesc('(')
    discard drawn.getGlyphDesc('D')
    discard drawn.cache.getGlyphDescByIndex(drawn.glyphIndex('('), 2)
    discard drawn.getGlyphDesc('M')

    var target = gpu.createRenderTarget(1280, 800)
    defer gpu.deleteRenderTarget(ref target)
    let aligned  = Transform2{scale, 0, 0, scale, 615, 606}
    let shifted  = Transform2{scale, 0, 0, scale, 615.5001, 605.5001}
    let expected = renderScaledBitmapGlyph(gpu, ref target, font, aligned, (shifted.tx - aligned.tx) / scale)
    let actual   = renderScaledBitmapGlyph(gpu, ref target, font, shifted, 0)
    Testing.assertImagesNear(ref expected, ref actual, "font.sampler.vulkan.fractional", {maxChannelDelta: 0})
    Swag.require(device.stats().validationMessages == 0)
}
