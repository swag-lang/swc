#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core, Ogl

internal const AaContractWidth  = 240
internal const AaContractHeight = 160
internal const AaStressWidth    = 640
internal const AaStressHeight   = 360
const AaStressLineCount         = 512
const AaStressCircleCount       = 96

internal func paintAaContractScene(painter: *Painter, pixelOffset = 0.0_f32)
{
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    painter.setBlendingMode(.Alpha)
    painter.setAntialiased(true)

    painter.fillCircle(30.35, 32.65, 12.3, Color.fromArgb(Argb.Coral))
    painter.fillCircle(77.35, 32.65, 16.3, Color.fromArgb(Argb.LimeGreen))

    for index in 11
    {
        let offset = cast(f32, index) * 0.1 + pixelOffset
        let y      = 94.0_f32 + cast(f32, index) * 4 + offset
        painter.drawLine(8, y, 122, y, Color.fromArgb(Argb.White))

        let x = 145.0_f32 + cast(f32, index) * 7 + offset
        painter.drawLine(x, 8, x, 146, Color.fromArgb(Argb.DeepSkyBlue))
    }
}

internal func paintAaTransitionScene(painter: *Painter, font: *Font)
{
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    painter.setBlendingMode(.Alpha)
    painter.setAntialiased(true)
    painter.fillCircle(74.35, 78.65, 23.3, Color.fromArgb(Argb.Coral))
    painter.drawLine(10.25, 122.35, 210.25, 138.75, Color.fromArgb(Argb.White))
    painter.drawString(236, 50, "AA transition", font, Color.fromArgb(Argb.White))
    painter.fillCircle(522.35, 78.65, 23.3, Color.fromArgb(Argb.LimeGreen))
    painter.drawLine(420.25, 220.35, 630.25, 244.75, Color.fromArgb(Argb.DeepSkyBlue))
}

internal func paintAaStressScene(painter: *Painter)
{
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    painter.setBlendingMode(.Alpha)
    painter.setAntialiased(true)

    for circle in AaStressCircleCount
    {
        let x      = cast(f32, (circle * 67) % AaStressWidth) + 0.35
        let y      = cast(f32, (circle * 43) % AaStressHeight) + 0.65
        let radius = cast(f32, 3 + circle % 17) + 0.2
        let color  = circle % 2 == 0 ? Color.fromArgb(170_u8, Argb.Coral) : Color.fromArgb(190_u8, Argb.LimeGreen)
        painter.fillCircle(x, y, radius, color)
    }

    for line in AaStressLineCount
    {
        let y0    = cast(f32, (line * 37) % AaStressHeight) + 0.25
        let y1    = cast(f32, (line * 53 + 19) % AaStressHeight) + 0.75
        let color = line % 2 == 0 ? Color.fromArgb(180_u8, Argb.DeepSkyBlue) : Color.fromArgb(210_u8, Argb.Gold)
        painter.drawLine(0.25, y0, AaStressWidth - 0.35, y1, color)
    }
}

private func hashAaImage(image: *const Image)->u64 => Hash.Crc64.compute(image.pixels.toSlice())

// Fill and stroke AA parity stays independent from font atlas sampling.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    var cpuTarget = reference.createRenderTarget(AaContractWidth, AaContractHeight)
    defer reference.deleteRenderTarget(ref cpuTarget)
    var cpuPainter = Painter.create(reference)
    cpuPainter.begin()
    cpuPainter.bindRenderTarget(ref cpuTarget)
    paintAaContractScene(ref cpuPainter)
    cpuPainter.unbindRenderTarget()
    cpuPainter.end()
    expect reference.draw(ref cpuPainter)
    let expected = reference.readRenderTarget(ref cpuTarget, 0, 0, AaContractWidth, AaContractHeight)

    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, AaContractWidth, AaContractHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var gpuTarget = gpu.createRenderTarget(AaContractWidth, AaContractHeight)
    defer gpu.deleteRenderTarget(ref gpuTarget)
    var gpuPainter = Painter.create(gpu)
    gpuPainter.begin()
    gpuPainter.bindRenderTarget(ref gpuTarget)
    paintAaContractScene(ref gpuPainter)
    gpuPainter.unbindRenderTarget()
    gpuPainter.end()
    expect gpu.draw(ref gpuPainter)
    let actual = gpu.readRenderTarget(ref gpuTarget, 0, 0, AaContractWidth, AaContractHeight)

    Testing.assertImagesNear(ref expected, ref actual, "aa.mask.elision.fills-strokes", {maxChannelDelta: 4})
}

// Hash the AA shader's transition back from MSDF text; baseline and candidate must match exactly.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, AaStressWidth, AaStressHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    let font   = gpu.fontCache().createFont(face, 20, .Msdf)
    var target = gpu.createRenderTarget(AaStressWidth, AaStressHeight)
    defer gpu.deleteRenderTarget(ref target)

    var painter = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref target)
    paintAaTransitionScene(ref painter, font)
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)
    let actual = gpu.readRenderTarget(ref target, 0, 0, AaStressWidth, AaStressHeight)
    Console.println("aa-mask-elision transition-crc64=", hashAaImage(ref actual))
}

// Stress AA fragments with repeated fills and strokes; exact candidate parity uses this GPU CRC.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, AaStressWidth, AaStressHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var target = gpu.createRenderTarget(AaStressWidth, AaStressHeight)
    defer gpu.deleteRenderTarget(ref target)

    var painter = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref target)
    paintAaStressScene(ref painter)
    painter.unbindRenderTarget()
    painter.end()

    for 3
    {
        expect gpu.draw(ref painter)
        glFinish()
    }

    var timings: [9] u64
    for sample in timings.count
    {
        var watch: Time.Stopwatch
        watch.start()
        expect gpu.draw(ref painter)
        glFinish()
        watch.stop()
        timings[sample] = watch.elapsedMicroseconds()
        Console.println("aa-mask-elision sample=", sample, " elapsed_us=", timings[sample])
    }

    let actual = gpu.readRenderTarget(ref target, 0, 0, AaStressWidth, AaStressHeight)
    Console.println("aa-mask-elision stress-crc64=", hashAaImage(ref actual))
}
