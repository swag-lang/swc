#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Swag, Core, Ogl

const ShaderSimpleTextureWidth  = 64
const ShaderSimpleTextureHeight = 48

func createShaderSimpleAlphaTexture(renderer: IRenderer)->Texture
{
    var image = Image.create(4, 4, .BGRA8)
    for index in 16
    {
        image.pixels[index * 4]     = 255
        image.pixels[index * 4 + 1] = 255
        image.pixels[index * 4 + 2] = 255
        image.pixels[index * 4 + 3] = index % 4 == 0 ? 0_u8 : 255_u8
    }

    return renderer.addImage(image)
}

func renderShaderSimpleTextureScene(renderer: IRenderer, target: *RenderTarget, texture: Texture, disableTextureFastPath: bool, includeAntialiasedTriangle: bool)->Image
{
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Navy)
    painter.setBlendingMode(.Alpha)

    let textureBrush = Brush.createTexture(texture)
    painter.fillRect({0, 0, 8, 8}, textureBrush)
    painter.fillRect({8, 0, 8, 8}, textureBrush)
    painter.fillRect({16, 0, 8, 8}, textureBrush)
    var subRectBrush = textureBrush
    subRectBrush.uvMode = .FillSubRect
    subRectBrush.uvRect = {1, 1, 3, 3}
    painter.fillRect({24, 0, 8, 8}, subRectBrush)

    if includeAntialiasedTriangle
    {
        // Keep an antialiased path after the texture batches so it exercises the AA restore.
        var triangle: LinePath
        triangle.start(31.25, 8.25)
        triangle.lineTo(48.25, 10.25)
        triangle.lineTo(35.25, 23.25)
        triangle.close()
        painter.fillPath(ref triangle, Argb.LimeGreen)
    }

    // The mask excludes the right half of this textured rectangle.
    painter.startClippingRegion()
    painter.fillRect({0, 24, 16, 8}, Argb.White)
    painter.endClippingRegion()
    painter.fillRect({0, 24, 24, 8}, textureBrush)
    painter.resetClippingRegion()

    painter.unbindRenderTarget()
    painter.end()

    var textureBinds         = 0
    var textureDraws         = 0
    var textureFastPathFlags = 0
    var texturePending       = false
    var commands             = painter.commandBuffer.storage()
    for commandIndex in painter.commandBuffer.count
    {
        var command = commands + commandIndex
        if command.op is .BindTexture0 and command.texture0.type == .Texture
        {
            textureBinds   += 1
            texturePending = true
        }
        else if command.op is .DrawTriangles and texturePending
        {
            textureDraws += 1
            if command.drawTriangles.fullCoverageTexture
            {
                textureFastPathFlags += 1
            }

            if disableTextureFastPath
            {
                command.drawTriangles.fullCoverageTexture = false
            }

            texturePending = false
        }
    }

    Swag.require(textureBinds == 5 and textureDraws == 5,
                 "each textured fillRect must have its own binding and draw batch")
    Swag.require(textureFastPathFlags == 5,
                 "the five full-coverage texture rectangles were not marked eligible")

    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(target, 0, 0, ShaderSimpleTextureWidth, ShaderSimpleTextureHeight)
}

func renderShaderSimpleCopyTextureScene(renderer: IRenderer, target: *RenderTarget, texture: Texture, forceDefaultShader: bool)->Image
{
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Navy)

    let textureBrush = Brush.createTexture(texture)
    painter.fillRect({0, 0, 8, 8}, textureBrush)
    painter.fillRect({8, 0, 8, 8}, textureBrush)
    painter.fillRect({16, 0, 8, 8}, textureBrush)
    var subRectBrush = textureBrush
    subRectBrush.uvMode = .FillSubRect
    subRectBrush.uvRect = {1, 1, 3, 3}
    painter.fillRect({24, 0, 8, 8}, subRectBrush)

    // The following AA path checks that the ordinary program is restored after the copy draws.
    painter.setBlendingMode(.Alpha)
    var triangle: LinePath
    triangle.start(31.25, 8.25)
    triangle.lineTo(48.25, 10.25)
    triangle.lineTo(35.25, 23.25)
    triangle.close()
    painter.fillPath(ref triangle, Argb.LimeGreen)

    painter.unbindRenderTarget()
    painter.end()

    var simpleSelections = 0
    var commands          = painter.commandBuffer.storage()
    for commandIndex in painter.commandBuffer.count
    {
        var command = commands + commandIndex
        if command.op is .SetDefaultShader and command.defaultShader.id == .Simple
        {
            simpleSelections += 1
            if forceDefaultShader
            {
                command.defaultShader.id = .Default
            }
        }
    }

    Swag.require(simpleSelections == 4,
                 "each Copy texture rectangle must select the simple shader")
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(target, 0, 0, ShaderSimpleTextureWidth, ShaderSimpleTextureHeight)
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    var cpuTexture = createShaderSimpleAlphaTexture(reference)
    defer reference.removeTexture(ref cpuTexture)
    var cpuTarget = reference.createRenderTarget(ShaderSimpleTextureWidth, ShaderSimpleTextureHeight)
    defer reference.deleteRenderTarget(ref cpuTarget)
    let expected = renderShaderSimpleTextureScene(reference, ref cpuTarget, cpuTexture, true, false)

    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, ShaderSimpleTextureWidth, ShaderSimpleTextureHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var gpuTexture = createShaderSimpleAlphaTexture(gpu)
    defer gpu.removeTexture(ref gpuTexture)
    var gpuTarget = gpu.createRenderTarget(ShaderSimpleTextureWidth, ShaderSimpleTextureHeight)
    defer gpu.deleteRenderTarget(ref gpuTarget)

    let baseline  = renderShaderSimpleTextureScene(gpu, ref gpuTarget, gpuTexture, true, true)
    let optimized = renderShaderSimpleTextureScene(gpu, ref gpuTarget, gpuTexture, false, true)
    let optimizedRectangles = renderShaderSimpleTextureScene(gpu, ref gpuTarget, gpuTexture, false, false)
    gpu.end()

    Testing.assertImagesNear(ref baseline, ref optimized, "shader.simple.texture.baseline", {maxChannelDelta: 0})
    Testing.assertImagesNear(ref expected, ref optimizedRectangles, "shader.simple.texture.cpu", {maxChannelDelta: 0})
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    var cpuTexture = createShaderSimpleAlphaTexture(reference)
    defer reference.removeTexture(ref cpuTexture)
    var cpuTarget = reference.createRenderTarget(ShaderSimpleTextureWidth, ShaderSimpleTextureHeight)
    defer reference.deleteRenderTarget(ref cpuTarget)
    let expected = renderShaderSimpleCopyTextureScene(reference, ref cpuTarget, cpuTexture, true)

    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, ShaderSimpleTextureWidth, ShaderSimpleTextureHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var gpuTexture = createShaderSimpleAlphaTexture(gpu)
    defer gpu.removeTexture(ref gpuTexture)
    var gpuTarget = gpu.createRenderTarget(ShaderSimpleTextureWidth, ShaderSimpleTextureHeight)
    defer gpu.deleteRenderTarget(ref gpuTarget)

    let baseline  = renderShaderSimpleCopyTextureScene(gpu, ref gpuTarget, gpuTexture, true)
    let optimized = renderShaderSimpleCopyTextureScene(gpu, ref gpuTarget, gpuTexture, false)
    gpu.end()

    Testing.assertImagesNear(ref baseline, ref optimized, "shader.simple.texture.copy.baseline", {maxChannelDelta: 0})
    for y in 8
    {
        for x in 32
        {
            Swag.require(expected.pixelColor(cast(s32, x), cast(s32, y)) ==
                         optimized.pixelColor(cast(s32, x), cast(s32, y)),
                         "Copy texture pixels differ from the CPU renderer")
        }
    }

    Swag.require(optimized.pixelColor(0, 0).a == 0,
                 "a transparent Copy texel must replace the cleared destination")
}
