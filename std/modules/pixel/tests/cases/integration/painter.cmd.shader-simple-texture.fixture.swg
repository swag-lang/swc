#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

internal const ShaderSimpleTextureWidth  = 64
internal const ShaderSimpleTextureHeight = 48

internal func createShaderSimpleAlphaTexture(renderer: IRenderer)->Texture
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

internal func renderShaderSimpleTextureScene(renderer: IRenderer, target: *RenderTarget, texture: Texture, disableTextureFastPath: bool, includeAntialiasedTriangle: bool)->Image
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

internal func renderShaderSimpleCopyTextureScene(renderer: IRenderer, target: *RenderTarget, texture: Texture, forceDefaultShader: bool)->Image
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
    var commands         = painter.commandBuffer.storage()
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
