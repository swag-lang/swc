#global if #command == Swag.CompilerCommand.Test and (#os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux)
#global private

using Core

const BlendStateWidth  = 64
const BlendStateHeight = 48

func drawBlendStatePass(renderer: IRenderer, target: *RenderTarget, pass: s32)
{
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(target)
    painter.setColorMaskFull()

    if pass == 0
    {
        painter.setBlendingMode(.Copy)
        painter.clear(Argb.Black)
        painter.setBlendingMode(.Alpha)
        for 4
        {
            painter.setBlendingMode(.Alpha)
        }

        // Building and ending a coverage mask temporarily replaces GL blend state. The same
        // mode must restore it before the following gradient draw switches shader programs.
        painter.startClippingRegion()
        painter.fillRect({8, 8, 24, 24}, Argb.White)
        painter.endClippingRegion()
        painter.setBlendingMode(.Alpha)
        let gradient = Brush.createLinearGradient(8, 8, 32, 8, Color.fromArgb(128_u8, 255, 0, 0), Color.fromArgb(128_u8, 255, 0, 0))
        painter.fillRect({8, 8, 24, 24}, gradient)
        painter.resetClippingRegion()
    }
    else
    {
        // A caller may change the public GL context between completed painter streams.
        // Repeating the logical mode must still re-establish enable, factors, and equation.
        painter.setBlendingMode(.Alpha)
        for 4
        {
            painter.setBlendingMode(.Alpha)
        }

        painter.fillRect({8, 8, 24, 24}, Color.fromArgb(128_u8, 0, 255, 0))
    }

    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
}

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    var cpuTarget = reference.createRenderTarget(BlendStateWidth, BlendStateHeight)
    defer reference.deleteRenderTarget(ref cpuTarget)
    drawBlendStatePass(reference, ref cpuTarget, 0)
    drawBlendStatePass(reference, ref cpuTarget, 1)
    let expected = reference.readRenderTarget(ref cpuTarget, 0, 0, BlendStateWidth, BlendStateHeight)

    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, BlendStateWidth, BlendStateHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()
    var gpuTarget = gpu.createRenderTarget(BlendStateWidth, BlendStateHeight)
    defer gpu.deleteRenderTarget(ref gpuTarget)
    drawBlendStatePass(gpu, ref gpuTarget, 0)

    // The test renderer deliberately perturbs state between independent submissions. This is
    // supported by the public context contract and exercises drawImpl's cache boundary.
    glDisable(GL_BLEND)
    glBlendFunc(GL_ONE, GL_ZERO)
    glBlendEquation(GL_FUNC_REVERSE_SUBTRACT)
    glUseProgram(0)
    drawBlendStatePass(gpu, ref gpuTarget, 1)
    let actual = gpu.readRenderTarget(ref gpuTarget, 0, 0, BlendStateWidth, BlendStateHeight)
    gpu.end()

    Testing.assertImagesNear(ref expected, ref actual, "blend.state.ogl", {maxChannelDelta: 3})
    Swag.require(actual.pixelColor(16, 16).r > 55 and
                 actual.pixelColor(16, 16).r < 75 and
                 actual.pixelColor(16, 16).g > 120,
                 "repeated alpha blend mode did not restore GL blending")
    Swag.require(actual.pixelColor(40, 16) == Color.fromArgb(Argb.Black),
                 "clipping mask changed pixels outside its region")
}
