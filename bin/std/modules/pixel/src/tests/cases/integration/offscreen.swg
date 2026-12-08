#global if #command == Swag.CompilerCommand.Test
#global if #os == Swag.TargetOs.Windows
#global private

using Core, Ogl, Win32

// Invisible drawables share resources and survive deletion of the first context.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    Swag.require(not gpu.needsNativeWindow())
    var first  = expect gpu.createContext(null, 64, 48)
    var second = expect gpu.createContext(null, 32, 24, ref first)
    gpu.setCurrentContext(first)
    gpu.init()
    var target = gpu.createRenderTarget(32, 24)
    for context in [first, second]
    {
        gpu.begin(context)
        var painter = Painter.create(gpu)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.clear(Argb.Red)
        painter.unbindRenderTarget()
        painter.end()
        expect gpu.draw(ref painter)
        let pixels = gpu.readRenderTarget(ref target, 0, 0, 32, 24)
        Swag.require(pixels.pixelColor(17, 13).argb == Argb.Red)
        gpu.end()
    }

    // A zero-sized drawable skips drawing, but a successful no-op submission must still return
    // queued transient targets to the pool before the painter discards its command stream.
    var zeroSized = first
    zeroSized.width = 0
    let transient = gpu.acquireRenderTarget(8, 8)
    gpu.begin(zeroSized)
    var releasePainter = Painter.create(gpu)
    releasePainter.begin()
    releasePainter.releaseRenderTarget(transient)
    releasePainter.end()
    expect gpu.draw(ref releasePainter)
    let reused = gpu.acquireRenderTarget(8, 8)
    Swag.require(reused == transient)
    gpu.releaseRenderTarget(reused)
    gpu.end()

    gpu.deleteContext(ref first)
    gpu.begin(second)
    let retained = gpu.readRenderTarget(ref target, 0, 0, 32, 24)
    Swag.require(retained.pixelColor(17, 13).argb == Argb.Red)
    gpu.deleteRenderTarget(ref target)
    gpu.end()
    gpu.deleteContext(ref second)
}

// The receiving context samples the same GPU texture after the worker context is gone.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var owner: RenderOgl
    owner.setOffscreen()
    let gpu: IRenderer = ref owner
    var context        = expect gpu.createContext(null, 32, 24)
    defer gpu.deleteContext(ref context)
    gpu.begin(context)
    gpu.init()

    let ownerContext  = wglGetCurrentContext()
    let ownerDrawable = wglGetCurrentDC()
    var reservation   = #move expect owner.reserveSharedOffscreenContext()
    Swag.require(wglGetCurrentContext() == ownerContext and wglGetCurrentDC() == ownerDrawable)

    var fence: RenderOglSharedFence
    var work:  Swag.Task!{Texture}
    work.submit(func|ref reservation, ref fence|()->Texture fail
    {
        var peer:     RenderOgl
        let renderer: IRenderer = ref peer
        var source = try peer.openSharedOffscreenContext(ref reservation, 32, 24)
        defer renderer.deleteContext(ref source)
        renderer.begin(source)
        renderer.init()
        defer renderer.end()

        var target = renderer.createRenderTarget(32, 24)
        defer renderer.deleteRenderTarget(ref target)
        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.clear(Argb.Blue)
        painter.fillRect({0, 0, 16, 24}, Color.fromArgb(Argb.Red))
        painter.unbindRenderTarget()
        painter.end()
        try renderer.draw(ref painter)
        fence = #move try peer.createSharedDrawingFence()
        let color = peer.takeSharedColorTexture(ref target)
        Swag.require(color.isValid() and not target.colorBuffer.isValid())
        return color
    })

    var texture = expect work.take()
    Swag.require(texture.isValid())
    gpu.begin(context)
    defer gpu.end()
    defer gpu.removeTexture(ref texture)
    defer fence.release()
    var watch: Time.Stopwatch
    watch.start()
    while fence.poll() == .Pending and watch.elapsedMilliseconds() < 5_000
    {
        Sleep(1)
    }

    Swag.require(fence.poll() == .Complete)
    var target = gpu.createRenderTarget(32, 24)
    defer gpu.deleteRenderTarget(ref target)
    var painter = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setInterpolationMode(.Pixel)
    painter.setBlendingMode(.Copy)
    painter.drawTexture({0, 0, 32, 24}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)
    let pixels = gpu.readRenderTarget(ref target, 0, 0, 32, 24)
    Swag.require(pixels.isValid() and pixels.pixelColor(5, 8).argb == Argb.Red)
    Swag.require(pixels.pixelColor(23, 8).argb == Argb.Blue)
}
