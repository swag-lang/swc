#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Core, Ogl

const ActiveTextureStateWidth  = 48
const ActiveTextureStateHeight = 16

func createSolidActiveTexture(renderer: IRenderer, r, g, b: u8)->Texture
{
    var image = Image.create(1, 1, .BGRA8)
    image.pixels[0] = b
    image.pixels[1] = g
    image.pixels[2] = r
    image.pixels[3] = 255
    return renderer.addImage(image)
}

func drawActiveTextureStatePass(renderer: IRenderer, target: *RenderTarget,
                                red, blue: Texture, second: bool)
{
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    if not second
    {
        painter.clear(Argb.Black)
        painter.fillRect({0, 0, 16, 16}, Brush.createTexture(red))
    }
    else
    {
        // Force transitions between the brush texture (unit 0), gradient table (unit 2),
        // and coverage mask (unit 5) in one command stream.
        painter.startClippingRegion()
        painter.fillRect({16, 0, 16, 16}, Argb.White)
        painter.endClippingRegion()
        painter.fillRect({16, 0, 16, 16}, Brush.createTexture(blue))
        painter.resetClippingRegion()

        var gradient = Brush.createLinearGradient(32, 0, 48, 0, Argb.Magenta, Argb.Magenta)
        for index in 12
        {
            gradient.addGradientStop(cast(f32, index + 1) / 13, Argb.Magenta)
        }
        painter.fillRect({32, 0, 16, 16}, gradient)
    }
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(&painter)
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var cpu: RenderCpu
    let reference: IRenderer = &cpu
    reference.init()
    var cpuRed = createSolidActiveTexture(reference, 255, 0, 0)
    defer reference.removeTexture(&cpuRed)
    var cpuBlue = createSolidActiveTexture(reference, 0, 0, 255)
    defer reference.removeTexture(&cpuBlue)
    var cpuTarget = reference.createRenderTarget(ActiveTextureStateWidth, ActiveTextureStateHeight)
    defer reference.deleteRenderTarget(&cpuTarget)
    drawActiveTextureStatePass(reference, &cpuTarget, cpuRed, cpuBlue, false)
    drawActiveTextureStatePass(reference, &cpuTarget, cpuRed, cpuBlue, true)
    let expected = reference.readRenderTarget(&cpuTarget, 0, 0,
                                              ActiveTextureStateWidth, ActiveTextureStateHeight)
    Swag.require(expected.isValid())

    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = &ogl
    var context = expect gpu.createContext(null, ActiveTextureStateWidth, ActiveTextureStateHeight)
    defer gpu.deleteContext(&context)
    gpu.setCurrentContext(context)
    gpu.init()
    var gpuRed = createSolidActiveTexture(gpu, 255, 0, 0)
    defer gpu.removeTexture(&gpuRed)
    var gpuBlue = createSolidActiveTexture(gpu, 0, 0, 255)
    defer gpu.removeTexture(&gpuBlue)
    var gpuTarget = gpu.createRenderTarget(ActiveTextureStateWidth, ActiveTextureStateHeight)
    defer gpu.deleteRenderTarget(&gpuTarget)

    drawActiveTextureStatePass(gpu, &gpuTarget, gpuRed, gpuBlue, false)

    // Mutate the public context between streams and leave an unrelated texture unit active.
    glActiveTexture(GL_TEXTURE1)
    glBindTexture(GL_TEXTURE_2D, cast(GLuint, gpuRed.handle))
    drawActiveTextureStatePass(gpu, &gpuTarget, gpuRed, gpuBlue, true)

    let actual = gpu.readRenderTarget(&gpuTarget, 0, 0,
                                      ActiveTextureStateWidth, ActiveTextureStateHeight)
    Testing.assertImagesNear(&expected, &actual, "active.texture.state.external", {maxChannelDelta: 0})
    Swag.require(actual.pixelColor(4, 4) == Color.fromArgb(Argb.Red) and
                 actual.pixelColor(20, 4) == Color.fromArgb(Argb.Blue) and
                 actual.pixelColor(40, 4) == Color.fromArgb(Argb.Magenta))
    Swag.require(glGetError() == GL_NO_ERROR)
}
