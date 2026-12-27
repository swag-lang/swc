#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

// The simple shader is used only for solid-color full-coverage batches and is restored before the next batch.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend        = expect RenderGpu.create(device)
    let gpu: IRenderer = ref backend
    var context        = expect gpu.createContext(null, 32, 24)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var target = gpu.createRenderTarget(32, 24)
    defer gpu.deleteRenderTarget(ref target)

    var transparent = Image.create(1, 1, .BGRA8)
    transparent.pixels[0] = 0
    transparent.pixels[1] = 0
    transparent.pixels[2] = 0
    transparent.pixels[3] = 0
    var texture = gpu.addImage(transparent)
    defer gpu.removeTexture(ref texture)

    var painter = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Blue)
    painter.setBlendingMode(.Alpha)
    painter.fillRect({0, 0, 8, 8}, Argb.Red)
    painter.setBlendingMode(.Copy)
    painter.setBlendingMode(.Alpha)
    painter.fillCircle(20, 12, 5, Argb.Green)
    painter.setBlendingMode(.Add)
    painter.fillRect({8, 0, 8, 8}, Argb.Green)
    painter.setBlendingMode(.Alpha)
    painter.fillRect({0, 0, 16, 8}, Brush.createTexture(texture))
    painter.unbindRenderTarget()
    painter.end()

    var fullCoverageSolidBatches = 0
    var totalDrawBatches         = 0
    var textureBatchExcluded     = false
    for command in painter.commandBuffer
    {
        if command.op is .DrawTriangles
        {
            totalDrawBatches += 1
            if command.drawTriangles.fullCoverageRect
            {
                fullCoverageSolidBatches += 1
            }
            else if totalDrawBatches == 4
            {
                textureBatchExcluded = true
            }
        }
    }

    Swag.require(fullCoverageSolidBatches == 2,
                 "the two solid-color rectangles were not separate eligible batches")
    Swag.require(totalDrawBatches == 4 and textureBatchExcluded, "the alpha texture batch was not excluded")

    var wasEligible: [4]bool
    var drawIndex = 0
    var commands  = painter.commandBuffer.storage()
    for commandIndex in painter.commandBuffer.count
    {
        var command = commands + commandIndex
        if command.op is .DrawTriangles
        {
            wasEligible[drawIndex] = command.drawTriangles.fullCoverageRect
            command.drawTriangles.fullCoverageRect = false
            drawIndex += 1
        }
    }

    Swag.require(drawIndex == totalDrawBatches,
                 "draw batch count changed while preparing the reference render")

    expect gpu.draw(ref painter)
    let reference = gpu.readRenderTarget(ref target, 0, 0, 32, 24)

    drawIndex = 0
    for commandIndex in painter.commandBuffer.count
    {
        var command = commands + commandIndex
        if command.op is .DrawTriangles
        {
            command.drawTriangles.fullCoverageRect = wasEligible[drawIndex]
            drawIndex += 1
        }
    }

    expect gpu.draw(ref painter)
    let optimized = gpu.readRenderTarget(ref target, 0, 0, 32, 24)
    Swag.require(optimized.pixels.count == reference.pixels.count, "the render target readback size changed")
    for index in reference.pixels.count
    {
        Swag.require(optimized.pixels[index] == reference.pixels[index],
                     Format.toString("the simple-shader rectangle changed readback byte %", index))
    }

    gpu.end()
    Swag.require(device.stats().validationMessages == 0)
}
