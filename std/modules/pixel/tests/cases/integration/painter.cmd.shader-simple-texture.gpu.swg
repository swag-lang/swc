#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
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

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend        = expect RenderGpu.create(device)
    let gpu: IRenderer = ref backend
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
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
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

    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend        = expect RenderGpu.create(device)
    let gpu: IRenderer = ref backend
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
    Swag.require(device.stats().validationMessages == 0)
}
