#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func rgbaScene(renderer: IRenderer)->Image
{
    var context = expect renderer.createContext(null, 11, 7)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()
    renderer.begin(context)
    defer renderer.end()

    var target = renderer.createRenderTarget(11, 7)
    defer renderer.deleteRenderTarget(ref target)
    Swag.require(target.colorBuffer.isValid())

    // Pixel image rows start at the bottom. Four distinct corners make inversion visible.
    let bytes: [16] u8 = [20, 200, 30, 255, 170, 90, 15, 255,
                          210, 30, 75, 255, 60, 75, 230, 255]
    let source  = Image.create(2, 2, .RGBA8, bytes)
    var texture = renderer.addImage(source)
    defer renderer.removeTexture(ref texture)
    Swag.require(texture.isValid())

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Color.fromRgb(35, 40, 45))
    painter.setBlendingMode(.Copy)
    painter.drawTexture({1, 1, 4, 4}, texture)
    painter.fillRect({7, 0, 3, 5}, Color.fromRgb(30, 80, 175))
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    // A second submission must load the target, preserve the first drawing and clip the overlay.
    for 3_s32
    {
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.setClippingRect({6, 2, 3, 3})
        painter.setBlendingMode(.Alpha)
        painter.fillRect({5, 1, 6, 5}, Color.fromArgb(0x805038E0_u32))
        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)
    }

    return renderer.readRenderTarget(ref target, 0, 0, 11, 7)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var gpu      = expect RenderGpu.create(device)
    var cpu: RenderCpu
    let expected = rgbaScene(ref cpu)
    let actual   = rgbaScene(ref gpu)
    Testing.assertImagesNear(ref expected, ref actual, "render.parity.solidrgba.cpu-gpu", {maxChannelDelta: 3})
    Swag.require(actual.pixelColor(1, 1) == Color.fromRgb(210, 30, 75))
    Swag.require(actual.pixelColor(1, 4) == Color.fromRgb(20, 200, 30))
    Swag.require(actual.pixelColor(10, 6) == Color.fromRgb(35, 40, 45))
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var gpu     = expect RenderGpu.create(device)
    let renderer: IRenderer = ref gpu
    var context = expect renderer.createContext(null, 4, 4)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()

    let source  = Image.create(1, 1, .RGBA8)
    var texture = renderer.addImage(source)
    let retired = texture
    renderer.removeTexture(ref texture)
    var replacement = renderer.addImage(source)
    defer renderer.removeTexture(ref replacement)
    Swag.require(retired.handle != replacement.handle)
    Swag.require(renderer.readTexturePixels(retired, .RGBA8).isEmpty())

    var target = renderer.createRenderTarget(4, 4)
    defer renderer.deleteRenderTarget(ref target)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.drawTexture({0, 0, 1, 1}, retired)
    painter.releaseTexture(replacement)
    painter.unbindRenderTarget()
    painter.end()

    var failure: Swag.Error
    catch renderer.draw(ref painter) into failure
    Swag.require(not failure.isEmpty())
    Swag.require(renderer.readTexturePixels(replacement, .RGBA8).isEmpty())
}
