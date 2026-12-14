#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const StrokeScratchWidth  = 96
const StrokeScratchHeight = 64

struct StrokeScratchCapture
{
    image:   Image
    cleared: u64
}

func renderStrokeScratch(renderer: *RenderOgl, target: *RenderTarget, splitSubmission = false, writeAlpha = false)->StrokeScratchCapture fail
{
    renderer.resetScratchCounters()
    let gpu: IRenderer = renderer
    var painter        = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(target)
    painter.setColorMaskFull()
    painter.clear(Argb.White)
    painter.setColorMaskColor()
    painter.drawLine(18, 30, 78, 40, Color.fromArgb(155_u8, 205, 20, 50), 8)

    if splitSubmission
    {
        painter.unbindRenderTarget()
        painter.end()
        try gpu.draw(ref painter)
        painter.begin()
        painter.bindRenderTarget(target)
        painter.setColorMaskColor()
    }

    if writeAlpha
    {
        painter.setColorMaskAlpha()
        painter.setBlendingMode(.Copy)
        painter.fillRect({0, 0, StrokeScratchWidth, StrokeScratchHeight}, Argb.White)
        painter.setColorMaskColor()
        painter.setBlendingMode(.Alpha)
    }

    painter.drawLine(18, 30, 78, 40, Color.fromArgb(127_u8, 10, 140, 240), 8)
    painter.unbindRenderTarget()
    painter.end()
    try gpu.draw(ref painter)
    return {gpu.readRenderTarget(target, 0, 0, StrokeScratchWidth, StrokeScratchHeight), renderer.scratchClearedPixels}
}

// Two strokes can reuse cleared scratch alpha until a submission boundary or an alpha write.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var window = expect Env.createWindow({identifier: "pixel-stroke-scratch", title: "Stroke scratch test",
                                          width: StrokeScratchWidth, height: StrokeScratchHeight})
    expect window.showOffScreen()
    var renderer: RenderOgl
    let gpu:      IRenderer = ref renderer
    var context = expect gpu.createContext(window.nativeRenderHandle(), StrokeScratchWidth, StrokeScratchHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    for 2
    {
        var target = gpu.createRenderTarget(StrokeScratchWidth, StrokeScratchHeight)
        defer gpu.deleteRenderTarget(ref target)
        var reused, split, overwritten: StrokeScratchCapture
        var drawError: Swag.Error
        catch
        {
            reused      = try renderStrokeScratch(ref renderer, ref target)
            split       = try renderStrokeScratch(ref renderer, ref target, splitSubmission: true)
            overwritten = try renderStrokeScratch(ref renderer, ref target, writeAlpha: true)
        } into drawError

        // A reported device reset invalidates all three captures and their target.
        #static if #os == Swag.TargetOs.Windows
        {
            if expect renderer.recoverLostDevice()
            {
                continue
            }
        }

        expect drawError.raise()
        Swag.require(reused.image.isValid() and split.image.isValid() and overwritten.image.isValid())
        Swag.require(reused.image.pixelColor(0, 0).argb == Argb.White)
        Swag.require(reused.image.pixelColor(48, 35).argb != Argb.White)
        Swag.require(reused.cleared > 0 and split.cleared == reused.cleared * 2)
        Swag.require(overwritten.cleared == split.cleared)
        Swag.require(Slice.equals(reused.image.pixels.toSlice(), split.image.pixels.toSlice()))
        Swag.require(Slice.equals(reused.image.pixels.toSlice(), overwritten.image.pixels.toSlice()))
        return
    }

    Swag.require(false, "OpenGL reset again during the stroke scratch scene")
}
