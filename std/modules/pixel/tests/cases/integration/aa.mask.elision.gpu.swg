#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func scene(renderer: IRenderer)->Image
    {
        var target = renderer.createRenderTarget(AaContractWidth, AaContractHeight)
        defer renderer.deleteRenderTarget(ref target)
        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target)
        paintAaContractScene(ref painter, 0.025)
        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)
        return renderer.readRenderTarget(ref target, 0, 0, AaContractWidth, AaContractHeight)
    }

    assertVulkanSceneParity(ref scene, "aa.mask.elision.vulkan.fills-strokes", AaContractWidth, AaContractHeight, {maxChannelDelta: 4})
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func scene(renderer: IRenderer)->Image
    {
        let font   = makeRenderParityFont(renderer, 20, .Msdf)
        var target = renderer.createRenderTarget(AaStressWidth, AaStressHeight)
        defer renderer.deleteRenderTarget(ref target)
        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target)
        paintAaTransitionScene(ref painter, font)
        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)
        return renderer.readRenderTarget(ref target, 0, 0, AaStressWidth, AaStressHeight).convertedTo(.RGB8)
    }

    assertVulkanSceneParity(ref scene, "aa.mask.elision.vulkan.transition", AaStressWidth, AaStressHeight, {maxChannelDelta: 4})
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var renderer       = expect RenderGpu.create(device)
    let gpu: IRenderer = ref renderer
    var context        = expect gpu.createContext(null, AaStressWidth, AaStressHeight)
    defer gpu.deleteContext(ref context)
    gpu.setCurrentContext(context)
    gpu.init()

    var target = gpu.createRenderTarget(AaStressWidth, AaStressHeight)
    defer gpu.deleteRenderTarget(ref target)
    var painter = Painter.create(gpu)
    painter.begin()
    painter.bindRenderTarget(ref target)
    paintAaStressScene(ref painter)
    painter.unbindRenderTarget()
    painter.end()

    expect gpu.draw(ref painter)
    let expected = gpu.readRenderTarget(ref target, 0, 0, AaStressWidth, AaStressHeight)
    for 2
    {
        expect gpu.draw(ref painter)
        let actual = gpu.readRenderTarget(ref target, 0, 0, AaStressWidth, AaStressHeight)
        Testing.assertImagesNear(ref expected, ref actual, "aa.mask.elision.vulkan.stress", {maxChannelDelta: 0})
    }

    Swag.require(device.stats().validationMessages == 0)
}
