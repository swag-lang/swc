#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Swag, Core

const CopyRectCount  = 8192
const CopyRectWidth  = 256
const CopyRectHeight = 256

private func paintCopyRectScene(painter: *Painter)
{
    painter.begin()
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Black)
    for shape in CopyRectCount
    {
        let x     = cast(f32, (shape % 32) * 8)
        let y     = cast(f32, ((shape / 32) % 32) * 8)
        let color = Color.fromArgb(cast(u8, (shape * 19) % 256),
                                   cast(u8, (shape * 37 + 11) % 256),
                                   cast(u8, (shape * 53 + 17) % 256),
                                   cast(u8, (shape * 71 + 23) % 256))
        painter.fillRect(x, y, 8, 8, color)
    }

    painter.end()
}

private func hashCopyRectImage(image: *Image)->u64
{
    var hash = 14695981039346656037_u64
    for y in image.height
    {
        for x in image.width
        {
            hash = (hash ^ cast(u64, image.pixelColor(cast(s32, x), cast(s32, y)).argb)) * #wrap 1099511628211_u64
        }
    }

    return hash
}

#[Swag.TestTag("functional.pixel.copy.simple.parity")]
#test
{
    var painter: Painter
    paintCopyRectScene(ref painter)
    var image = renderCpu(CopyRectWidth, CopyRectHeight, ref painter)
    Swag.require(image.isValid())
    Swag.require(hashCopyRectImage(ref image) == 3060326535016842021_u64,
                 "Copy rectangle CPU pixels changed")
    Console.println("copy-simple checksum=", hashCopyRectImage(ref image))
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var cpuPainter: Painter
    paintCopyRectScene(ref cpuPainter)
    var expected = renderCpu(CopyRectWidth, CopyRectHeight, ref cpuPainter)

    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, CopyRectWidth, CopyRectHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    gpu.begin(context)
    var target = gpu.createRenderTarget(CopyRectWidth, CopyRectHeight)
    defer gpu.deleteRenderTarget(ref target)
    gpu.bindRenderTarget(ref target)

    var painter = Painter.create(gpu)
    paintCopyRectScene(ref painter)
    for 3
    {
        expect gpu.draw(ref painter)
        glFinish()
    }

    var timings: [7] u64
    for sample in timings.count
    {
        var watch: Time.Stopwatch
        watch.start()
        expect gpu.draw(ref painter)
        glFinish()
        watch.stop()
        timings[sample] = watch.elapsedMicroseconds()
        Console.println("copy-simple sample=", sample, " elapsed_us=", timings[sample])
    }

    var actual = gpu.readRenderTarget(ref target, 0, 0, CopyRectWidth, CopyRectHeight)
    Swag.require(hashCopyRectImage(ref actual) == hashCopyRectImage(ref expected))
    Testing.assertImagesNear(ref expected, ref actual, "copy.simple.rect.ogl", {maxChannelDelta: 0})
    Console.println("copy-simple gpu-checksum=", hashCopyRectImage(ref actual))
    gpu.unbindRenderTarget()
    gpu.end()
}
