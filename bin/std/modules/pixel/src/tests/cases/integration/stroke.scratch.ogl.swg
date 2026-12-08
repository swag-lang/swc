#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const StrokeScratchWidth  = 96
const StrokeScratchHeight = 64

func renderStrokeScratch(renderer: *RenderOgl, target: *RenderTarget, splitSubmission = false, writeAlpha = false)->{image: Image, cleared: u64}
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
        expect gpu.draw(ref painter)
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
    expect gpu.draw(ref painter)
    return {gpu.readRenderTarget(target, 0, 0, StrokeScratchWidth, StrokeScratchHeight), renderer.scratchClearedPixels}
}

// Two strokes can reuse cleared scratch alpha until a submission boundary or an alpha write.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var renderer: RenderOgl
    renderer.setOffscreen()
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, StrokeScratchWidth, StrokeScratchHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var target = gpu.createRenderTarget(StrokeScratchWidth, StrokeScratchHeight)
    defer gpu.deleteRenderTarget(ref target)
    let reused      = renderStrokeScratch(ref renderer, ref target)
    let split       = renderStrokeScratch(ref renderer, ref target, splitSubmission: true)
    let overwritten = renderStrokeScratch(ref renderer, ref target, writeAlpha: true)

    Swag.require(reused.cleared > 0 and split.cleared == reused.cleared * 2)
    Swag.require(overwritten.cleared == split.cleared)
    Swag.require(Slice.equals(reused.image.pixels.toSlice(), split.image.pixels.toSlice()))
    Swag.require(Slice.equals(reused.image.pixels.toSlice(), overwritten.image.pixels.toSlice()))
}
