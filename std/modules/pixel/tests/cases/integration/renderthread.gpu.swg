#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core, Core.Math

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var backend: RenderGpu
    var worker:  RenderThread
    worker.start(ref backend)
    defer worker.close()

    var device:      maybe *Gpu.VulkanDevice
    var ownerThread: u64
    let callerThread = Env.Process.currentThreadId()
    expect worker.executeFallible(func|ref device, ref backend, ref ownerThread|() fail
    {
        ownerThread = Env.Process.currentThreadId()
        let owner = try Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
        defer #fail Gpu.VulkanDevice.close(owner)
        var native = try RenderGpu.create(owner)
        backend = #move native
        device  = owner
    })
    defer expect worker.executeFallible(func|ref device, ref backend, ownerThread|() fail
    {
        Swag.require(Env.Process.currentThreadId() == ownerThread)
        backend.close()
        Gpu.VulkanDevice.close(unwrap device)
    })
    Swag.require(ownerThread != callerThread)

    let renderer: IRenderer = ref worker
    var context = expect renderer.createContext(null, 64, 64)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()
    renderer.begin(context)
    var target = renderer.createRenderTarget(32, 32)
    defer renderer.deleteRenderTarget(ref target)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.clear(Argb.Red)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    let actual   = renderer.readRenderTarget(ref target, 0, 0, 32, 32)
    var expected = Image.create(32, 32, .BGRA8)
    expected.fill(Color.fromArgb(Argb.Red))
    Testing.assertImagesNear(ref expected, ref actual, "renderthread.vulkan", {maxChannelDelta: 0})
    renderer.end()
    worker.wait()
    Swag.require(worker.isReady())
    expect worker.executeFallible(func|ref device, ownerThread|() fail
    {
        Swag.require(Env.Process.currentThreadId() == ownerThread)
        Swag.require((unwrap device).stats().validationMessages == 0)
    })
}
