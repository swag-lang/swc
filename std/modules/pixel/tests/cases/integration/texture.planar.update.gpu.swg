#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

// A raw update replaces every plane of a planar texture, including rounded subsampled edges.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 8, 8)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    for format in [PixelFormat.Yuv420, .Yuv422, .Yuv444]
    {
        let chromaWidth = format.chromaWidth(3)
        let chromaSize  = cast(u64, chromaWidth * format.chromaHeight(3))
        var initial: Array!{u8}
        initial.resize(9 + chromaSize * 2)
        for i in 9_u64
        {
            initial[i] = 16
        }

        for i in 9_u64 until initial.count
        {
            initial[i] = 128
        }

        let planes = YuvPlanarView{
            luma: initial.storage(),
            chromaB: initial.storage() + 9,
            chromaR: initial.storage() + 9 + chromaSize,
            lumaStride: 3,
            chromaStride: cast(u64, chromaWidth),
            width: 3,
            height: 3,
            chromaShift: format == .Yuv444 ? 0 : 1,
            fullHeightChroma: format == .Yuv422}
        var texture = gpu.addImage(ref planes)
        defer gpu.removeTexture(ref texture)

        var updated: Array!{u8}
        updated.resize(texture.byteCount())
        for i in 9_u64
        {
            updated[i] = 235
        }

        for i in 9_u64 until updated.count
        {
            updated[i] = 128
        }

        Swag.require(gpu.updateTexture(texture, updated.storage()))

        for i in 9_u64
        {
            initial[i] = 235
        }

        for i in 9_u64 until initial.count
        {
            initial[i] = 128
        }

        Swag.require(gpu.updateTexture(texture, ref planes))
        var target = gpu.createRenderTarget(3, 3)
        defer gpu.deleteRenderTarget(ref target)
        var painter = Painter.create(gpu)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.clear(Argb.Black)
        painter.setBlendingMode(.Copy)
        painter.drawTexture({0, 0, 3, 3}, texture)
        painter.unbindRenderTarget()
        painter.end()
        expect gpu.draw(ref painter)

        let image = gpu.readRenderTarget(ref target, 0, 0, 3, 3)
        for y in 3_s32
        {
            for x in 3_s32
            {
                Swag.require(image.pixelColor(x, y).r >= 250)
            }
        }
    }

    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}

// Planar texture readback converts all three planes for each supported chroma layout.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 8, 8)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    for format in [PixelFormat.Yuv420, .Yuv422, .Yuv444]
    {
        let chromaWidth = format.chromaWidth(3)
        let chromaSize  = cast(u64, chromaWidth * format.chromaHeight(3))
        var pixels: Array!{u8}
        pixels.resize(9 + chromaSize * 2)
        for i in 9_u64
        {
            pixels[i] = cast(u8, 54 + i * 17)
        }

        for i in 9_u64 until 9 + chromaSize
        {
            pixels[i] = cast(u8, 72 + (i - 9) * 19)
        }

        for i in 9 + chromaSize until pixels.count
        {
            pixels[i] = cast(u8, 184 - (i - 9 - chromaSize) * 13)
        }

        let planes = YuvPlanarView{
            luma: pixels.storage(),
            chromaB: pixels.storage() + 9,
            chromaR: pixels.storage() + 9 + chromaSize,
            lumaStride: 3,
            chromaStride: cast(u64, chromaWidth),
            width: 3,
            height: 3,
            chromaShift: format == .Yuv444 ? 0 : 1,
            fullHeightChroma: format == .Yuv422}
        var texture = gpu.addImage(ref planes)
        var expectedImage: Image
        planes.convertToRgb(ref expectedImage)
        let expected = expectedImage.pixels
        let actual   = gpu.readTexturePixels(texture, .RGB8)
        Swag.require(actual.count == expected.count)
        for index in expected.count
        {
            let delta = cast(s32, actual[index]) - cast(s32, expected[index])
            Swag.require(Math.abs(delta) <= 1)
        }

        gpu.removeTexture(ref texture)
    }

    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}

// A planar texture with an opacity shows what is under it, and an update can add or remove the opacity.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 32, 32)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    assertPlanarOpacity(gpu)
    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}

// High dynamic range planes become the sRGB texture that the processor computes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 32, 32)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    assertHdrPlanarConversion(gpu)
    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}
