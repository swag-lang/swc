#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global internal

using Swag, Core

// Draws `scene` with the CPU and the GPU renderer and requires the two images to agree.
//
// `width` and `height` size the offscreen drawable the GPU renders through; the scene owns its
// render target. This is the entry point of a renderer parity test: a divergence found in a real
// scene is reduced to one such scene, which then stays as its regression test.
func assertSceneParity(scene: RenderParityScene, name: string, width, height: s32, options: Testing.ImageGoldenOptions = {}, loc = #callerlocation)
{
    var ogl: RenderOgl
    ogl.setOffscreen()
    let gpu: IRenderer = ref ogl
    var context        = expect gpu.createContext(null, width, height)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()

    let expected = scene(reference)
    var actual   = scene(gpu)
    #static if #os == Swag.TargetOs.Windows
    {
        if expect ogl.recoverLostDevice()
        {
            actual = scene(gpu)
            Swag.require(not expect ogl.recoverLostDevice(), "OpenGL device reset again during renderer parity scene")
        }
    }

    Testing.assertRenderersAgree(ref expected, ref actual, name, options, loc)
}

func assertVulkanSceneParity(scene: RenderParityScene, name: string, width, height: s32, options: Testing.ImageGoldenOptions = {}, loc = #callerlocation)
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, width, height)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()

    let expected = scene(reference)
    let actual   = scene(gpu)
    Testing.assertRenderersAgree(ref expected, ref actual, name, options, loc)
    Swag.require(device.stats().validationMessages == 0)
}
