#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global internal

using Swag, Core

func assertVulkanSceneParity(scene: RenderParityScene, name: string, width, height: s32, options: Testing.ImageGoldenOptions = {}, loc = #callerlocation)
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(width, height)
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
