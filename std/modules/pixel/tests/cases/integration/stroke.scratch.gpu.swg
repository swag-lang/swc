#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

const GpuStrokeWidth  = 96
const GpuStrokeHeight = 64

func drawStrokePair(renderer: IRenderer, target: *RenderTarget, split: bool, writeAlpha: bool)
{
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(target)
    painter.setColorMaskFull()
    painter.clear(Argb.White)
    painter.setColorMaskColor()
    painter.drawLine(18, 30, 78, 40, Color.fromArgb(155_u8, 205, 20, 50), 8)
    if split
    {
        painter.unbindRenderTarget()
        painter.end()
        expect painter.render()
        painter.begin()
        painter.bindRenderTarget(target)
        painter.setColorMaskColor()
    }

    if writeAlpha
    {
        painter.setColorMaskAlpha()
        painter.setBlendingMode(.Copy)
        painter.fillRect({0, 0, GpuStrokeWidth, GpuStrokeHeight}, Argb.White)
        painter.setColorMaskColor()
        painter.setBlendingMode(.Alpha)
    }

    painter.drawLine(18, 30, 78, 40, Color.fromArgb(127_u8, 10, 140, 240), 8)
    painter.unbindRenderTarget()
    painter.end()
    expect painter.render()
}

// Consecutive strokes reuse the clear until a new submission or a draw writes alpha.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var ctx = expect gpu.createContext(null, GpuStrokeWidth, GpuStrokeHeight)
    defer gpu.deleteContext(ref ctx)
    gpu.begin(ctx)
    defer gpu.end()
    var target = gpu.createRenderTarget(GpuStrokeWidth, GpuStrokeHeight)
    defer gpu.deleteRenderTarget(ref target)

    var pixels: Array!{u8}
    var drawCounts: [3] u64
    for scenario in 3
    {
        let start = device.stats().draws
        drawStrokePair(gpu, ref target, scenario == 1, scenario == 2)
        drawCounts[scenario] = device.stats().draws - start
        var image = gpu.readRenderTarget(ref target, 0, 0, GpuStrokeWidth, GpuStrokeHeight)
        assertPixel(image, 0, 0, Argb.White)
        Swag.require(image.pixelColor(48, 35).argb != Argb.White)
        if scenario == 0
        {
            pixels = #move image.pixels
        }
        else
        {
            Swag.require(Slice.equals(pixels.toSlice(), image.pixels.toSlice()))
        }
    }

    Swag.require(drawCounts[1] == drawCounts[0] + 1 and drawCounts[2] == drawCounts[0] + 2)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
