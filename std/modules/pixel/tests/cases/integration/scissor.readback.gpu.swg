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
    var context        = expect gpu.createContext(null, 32, 24)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var target = gpu.createRenderTarget(32, 24)
    defer gpu.deleteRenderTarget(ref target)
    gpu.bindRenderTarget(ref target)
    defer gpu.unbindRenderTarget()
    var painter = Painter.create(gpu)
    painter.begin()
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Navy)
    painter.end()
    expect gpu.draw(ref painter)
    let before = gpu.readRenderTarget(ref target, 0, 0, 32, 24)

    for rect in [Rectangle{12, 8, -4, 6}, Rectangle{12, 8, 4, -6}, Rectangle{12, 8, 0, 6}]
    {
        gpu.setScissorRect(rect)
        gpu.clear()
        let after = gpu.readRenderTarget(ref target, 0, 0, 32, 24)
        Swag.require(Slice.equals(before.pixels.toSlice(), after.pixels.toSlice()))
    }

    gpu.setScissorRect({7, 6, 8, 4})
    painter.begin()
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.fillRect({0, 0, 32, 24}, Argb.Crimson)
    painter.end()
    expect gpu.draw(ref painter)
    let cropped = gpu.readRenderTarget(ref target, 6, 5, 10, 6)
    Swag.require(cropped.width == 10 and cropped.height == 6 and cropped.pixelFormat == .BGRA8)
    assertPixel(cropped, 0, 0, Argb.Navy)
    assertPixel(cropped, 1, 1, Argb.Crimson)
    assertPixel(cropped, 8, 4, Argb.Crimson)
    assertPixel(cropped, 9, 5, Argb.Navy)
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 16, 16)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var active = gpu.createRenderTarget(16, 16)
    defer gpu.deleteRenderTarget(ref active)
    gpu.bindRenderTarget(ref active)
    defer gpu.unbindRenderTarget()
    var other = gpu.createRenderTarget(8, 8)
    defer gpu.deleteRenderTarget(ref other)
    var painter = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref other)
    painter.setColorMaskFull()
    painter.clear(Argb.Red)
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)
    let before = gpu.readRenderTarget(ref other, 0, 0, 8, 8)
    assertPixel(before, 2, 2, Argb.Red)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Blue)
    painter.end()
    expect gpu.draw(ref painter)
    assertPixel(gpu.readRenderTarget(ref active, 0, 0, 16, 16), 5, 5, Argb.Blue)
    assertPixel(gpu.readRenderTarget(ref other, 0, 0, 8, 8), 2, 2, Argb.Red)

    var image = Image.create(3, 2, .RGBA8)
    image.fill(Argb.Red)
    var texture = gpu.addImage(image)
    defer gpu.removeTexture(ref texture)
    Swag.require(texture.isValid())
    image.fill(Argb.Blue)
    image.pixels[0] = 27
    image.pixels[1] = 86
    image.pixels[2] = 162
    Swag.require(gpu.updateTexture(texture, image.pixels.storage()))
    let rgba = gpu.readTexturePixels(texture, .RGBA8)
    Swag.require(Slice.equals(rgba.toSlice(), image.pixels.toSlice()))
    let bgra = gpu.readTexturePixels(texture, .BGRA8)
    Swag.require(Slice.equals(bgra.toSlice(), image.convertedTo(.BGRA8).pixels.toSlice()))
    Swag.require(device.stats().validationMessages == 0)
}
