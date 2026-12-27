#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, 144, 96)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    // Temporary targets round to bounded buckets, survive active reuse, and retire on an idle frame.
    gpu.begin(context)
    let first = gpu.acquireRenderTarget(1025, 513)
    Swag.require(first.colorBuffer.width >= 1025 and first.colorBuffer.width < 1089)
    Swag.require(first.colorBuffer.height >= 513 and first.colorBuffer.height < 577)
    Swag.require(first.depthStencil == InvalidRenderTargetSurfaceHandle)
    let texture = first.colorBuffer
    gpu.releaseRenderTarget(first)
    gpu.end()

    gpu.begin(context)
    let again = gpu.acquireRenderTarget(1025, 513)
    Swag.require(again.colorBuffer.handle == texture.handle)
    gpu.releaseRenderTarget(again)
    gpu.end()

    gpu.begin(context)
    gpu.end()
    Swag.require(gpu.readTexturePixels(texture, .RGBA8).isEmpty())

    var cpu:       RenderCpu
    let reference: IRenderer = ref cpu
    reference.init()
    for algorithm in [BackdropBlur.Gaussian, .DualKawase]
    {
        for scale in [1.0_f32, 1.5]
        {
            for 2
            {
                reference.begin({width: 144, height: 96})
                gpu.begin(context)
                let expected = renderBackdropScene(reference, algorithm, scale)
                let actual   = renderBackdropScene(gpu, algorithm, scale)
                Testing.assertImagesNear(ref expected, ref actual, "backdrop.vulkan", {maxChannelDelta: 4})
                reference.end()
                gpu.end()
            }
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}
