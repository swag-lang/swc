#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Swag, Core, Ogl

// Repeated shader selection refreshes base uniforms after mutations and ignores caller GL state
// left between synchronous painter submissions.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, 96, 64)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var target = gpu.createRenderTarget(96, 64)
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
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Red)

    // SetShaderParam can mutate a base handle. A repeated selection must restore copyMode so a
    // transparent texel erases its destination instead of being discarded by the fragment shader.
    painter.setShader(ref ogl.shaderAA)
    painter.setShaderParam(ogl.shaderAA.copyMode, cast(s32, 0))
    painter.setShader(ref ogl.shaderAA)
    painter.drawTexture({8, 8, 16, 16}, texture)

    // Transform updates mdl on the active shader; blend changes update copy/premultiply state.
    painter.setTransform(Transform2.createTranslation(4, 0))
    painter.setShader(ref ogl.shaderAA)
    painter.fillRect({24, 4, 8, 8}, Color.fromArgb(Argb.Green))
    painter.setTransform(Transform2.Identity)
    painter.setBlendingMode(.Alpha)
    painter.setShader(ref ogl.shaderAA)
    painter.fillRect({24, 4, 8, 8}, Color.fromArgb(128_u8, 0, 0, 255))

    // Clip-state uploads keep the active shader current. Switching away and back must refresh it.
    painter.startClippingRegion()
    painter.fillRect({32, 32, 12, 12}, Color.fromArgb(Argb.White))
    painter.endClippingRegion()
    painter.setShader(ref ogl.shaderAA)
    painter.fillRect({28, 28, 20, 20}, Color.fromArgb(Argb.Blue))
    painter.resetClippingRegion()
    painter.setDefaultShader(.Simple)
    painter.fillRect({52, 8, 8, 8}, Color.fromArgb(Argb.Yellow))
    painter.setShader(ref ogl.shaderAA)
    painter.fillRect({64, 8, 8, 8}, Color.fromArgb(Argb.White))
    painter.unbindRenderTarget()
    painter.end()
    expect gpu.draw(ref painter)

    let first = gpu.readRenderTarget(ref target, 0, 0, 96, 64)
    Swag.require(first.pixelColor(10, 10).a == 0, "repeated shader selection did not restore copyMode")
    let transformed = first.pixelColor(34, 8)
    let blended     = first.pixelColor(30, 8)
    Swag.require(transformed.g > 120 and transformed.r < 20,
                 "transform uniform was stale after a repeated shader selection")
    Swag.require(blended.g > 40 and blended.b > 100 and blended.r < 20,
                 "blend uniforms were stale after a repeated shader selection")
    let background = first.pixelColor(4, 8)
    Swag.require(background.r > 240 and background.g < 20,
                 "transform leaked outside its translated geometry")
    Swag.require(first.pixelColor(35, 35).b > 240 and first.pixelColor(29, 29).r > 240,
                 "clip uniform was stale after a repeated shader selection")
    Swag.require(first.pixelColor(55, 11).r > 240 and first.pixelColor(67, 11).r > 240,
                 "shader switch and restore lost the expected program")

    // The caller can alter the public context between submissions; the next stream starts with
    // unknown GL program state and must bind/refresh its selected shader.
    glUseProgram(0)
    var second = Painter.create(gpu)
    second.begin()
    second.bindRenderTarget(ref target)
    second.setColorMaskFull()
    second.setBlendingMode(.Copy)
    second.setShader(ref ogl.shaderAA)
    second.fillRect({80, 48, 8, 8}, Color.fromArgb(Argb.White))
    second.unbindRenderTarget()
    second.end()
    expect gpu.draw(ref second)

    let final = gpu.readRenderTarget(ref target, 0, 0, 96, 64)
    Swag.require(final.pixelColor(84, 52) == Color.fromArgb(Argb.White),
                 "external program mutation leaked across painter submissions")
    gpu.end()
}
