#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core, Core.Math

func transformCommandCount(painter: *Painter)->u64
{
    var count: u64
    for command in painter.commandBuffer
    {
        if command.op is .Transform
        {
            count += 1
        }
    }

    return count
}

func triangleBatchCount(painter: *Painter)->u64
{
    var count: u64
    for command in painter.commandBuffer
    {
        if command.op is .DrawTriangles
        {
            count += 1
        }
    }

    return count
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const ImageWidth  = 64
    const ImageHeight = 48

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend        = expect RenderGpu.create(device)
    let gpu: IRenderer = ref backend
    var context        = expect gpu.createContext(null, ImageWidth, ImageHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var target = gpu.createRenderTarget(ImageWidth, ImageHeight)
    defer gpu.deleteRenderTarget(ref target)
    var layer = gpu.createRenderTarget(ImageWidth, ImageHeight)
    defer gpu.deleteRenderTarget(ref layer)

    var painter = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.removeParams(.Antialiased)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)

    painter.setTransform(Transform2.Identity)
    painter.fillRect({0, 0, 2, 2}, Argb.Red)
    let firstTransformCount = transformCommandCount(ref painter)
    for x in 1 until 4
    {
        painter.setTransform(Transform2.Identity)
        Swag.require(transformCommandCount(ref painter) == firstTransformCount,
                     "an identical transform emitted a redundant command")
        painter.fillRect({cast(f32, x * 4), 0, 2, 2}, Argb.Red)
    }

    Swag.require(triangleBatchCount(ref painter) == 1,
                 "identical transforms split a contiguous triangle batch")

    // Every matrix component participates in equality. The alternating transforms must be
    // emitted, and returning to an earlier transform must restore it after the intervening one.
    var tr = Transform2.Identity
    tr.tx = 4
    painter.setTransform(tr)
    painter.fillRect({0, 4, 2, 2}, Argb.Green)
    tr.ty = 4
    painter.setTransform(tr)
    painter.fillRect({12, 0, 2, 2}, Argb.Blue)
    tr.m11 = 2
    painter.setTransform(tr)
    painter.fillRect({0, 12, 2, 2}, Argb.White)
    tr.m22 = 2
    painter.setTransform(tr)
    painter.fillRect({16, 0, 2, 2}, Argb.Cyan)
    tr.m12 = 1
    painter.setTransform(tr)
    painter.fillRect({0, 2, 2, 2}, Argb.Magenta)
    tr.m21 = 1
    painter.setTransform(tr)
    painter.fillRect({2, 0, 2, 2}, Argb.Orange)
    tr = Transform2.Identity
    painter.setTransform(tr)
    painter.fillRect({20, 8, 2, 2}, Argb.Purple)
    painter.setTransform(tr)
    painter.fillRect({24, 8, 2, 2}, Argb.Purple)

    // Target bind/unbind recomputes backend matrices. An identical request after restoring the
    // outer target must therefore emit a restore command even though Painter's logical matrix
    // did not change.
    let translated = Transform2.createTranslation(4, 20)
    painter.setTransform(translated)
    painter.fillRect({0, 0, 2, 2}, Argb.Red)
    painter.bindRenderTarget(ref layer)
    painter.removeParams(.Antialiased)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    painter.setTransform(translated)
    let nestedTransform = Transform2.createTranslation(20, 0)
    painter.setTransform(nestedTransform)
    painter.fillRect({0, 0, 2, 2}, Argb.Green)
    painter.unbindRenderTarget()
    painter.setTransform(translated)
    painter.fillRect({4, 0, 2, 2}, Argb.Blue)
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)

    let actual     = gpu.readRenderTarget(ref target, 0, 0, ImageWidth, ImageHeight)
    let layerImage = gpu.readRenderTarget(ref layer, 0, 0, ImageWidth, ImageHeight)
    Swag.require(actual.pixelColor(0, 0) == Color.fromArgb(Argb.Red) and
                 actual.pixelColor(8, 0) == Color.fromArgb(Argb.Red),
                 "identical transforms changed grouped geometry")
    Swag.require(actual.pixelColor(4, 4) == Color.fromArgb(Argb.Green),
                 "translation x changed the rendered pixels")
    Swag.require(actual.pixelColor(16, 4) == Color.fromArgb(Argb.Blue),
                 "translation y changed the rendered pixels")
    Swag.require(actual.pixelColor(4, 16) == Color.fromArgb(Argb.White),
                 "matrix m11 change was lost")
    Swag.require(actual.pixelColor(36, 4) == Color.fromArgb(Argb.Cyan),
                 "matrix m22 change was lost")
    Swag.require(actual.pixelColor(6, 9) == Color.fromArgb(Argb.Magenta),
                 "matrix m12 change was lost")
    Swag.require(actual.pixelColor(8, 6) == Color.fromArgb(Argb.Orange),
                 "matrix m21 change was lost")
    Swag.require(actual.pixelColor(20, 8) == Color.fromArgb(Argb.Purple) and
                 actual.pixelColor(24, 8) == Color.fromArgb(Argb.Purple),
                 "returning to an earlier transform changed geometry")
    Swag.require(actual.pixelColor(4, 20) == Color.fromArgb(Argb.Red) and
                 actual.pixelColor(8, 20) == Color.fromArgb(Argb.Blue),
                 "outer target transform was not restored after nested rendering")
    Swag.require(layerImage.pixelColor(20, 0) == Color.fromArgb(Argb.Green),
                 "nested target transform was not applied")

    // A reused Painter starts each submission with a fresh transform memo.
    var reused = Painter.create(gpu)
    for pass in 2
    {
        reused.begin()
        reused.setTransform(Transform2.Identity)
        let first = transformCommandCount(ref reused)
        reused.setTransform(Transform2.Identity)
        Swag.require(transformCommandCount(ref reused) == first,
                     "a new stream did not reset its transform memo")
        reused.bindRenderTarget(ref target)
        reused.removeParams(.Antialiased)
        reused.setColorMaskFull()
        reused.setBlendingMode(.Copy)
        reused.fillRect({cast(f32, 44 + pass * 4), 24, 2, 2}, Argb.Yellow)
        reused.unbindRenderTarget()
        reused.end()
        expect gpu.draw(ref reused)
    }

    let separateStreams = gpu.readRenderTarget(ref target, 0, 0, ImageWidth, ImageHeight)
    Swag.require(separateStreams.pixelColor(44, 24) == Color.fromArgb(Argb.Yellow) and
                 separateStreams.pixelColor(48, 24) == Color.fromArgb(Argb.Yellow),
                 "transform state leaked between Painter submissions")

    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}
