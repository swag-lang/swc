#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

// Pixel resources belong to one renderer. An application target belongs to the device and
// survives the producer renderer, so a second renderer can sample its color directly.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let native = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(native)
    let device: Gpu.IDevice = native
    let callerThread = Env.Process.currentThreadId()

    var producerBackend = expect RenderGpu.create(device)
    var producer: RenderThread
    producer.start(ref producerBackend)
    defer producer.close()
    defer expect producer.executeFallible(func|ref producerBackend|() fail { producerBackend.close() })

    var producerThread: u64
    var nativeTarget:   Gpu.TargetHandle
    expect producer.executeFallible(func|device, ref producerThread, ref nativeTarget|() fail
    {
        producerThread = Env.Process.currentThreadId()
        let target = try device.createTarget({width: 12, height: 8, sampled: true})
        defer #fail device.destroyTarget(target)
        var commands: Gpu.CommandList
        commands.beginPass(target, {1, 0, 1, 1})
        commands.endPass()
        commands.barrier(Gpu.Barrier.ofTarget(target, .Color, .ColorTarget, .ShaderRead))
        let ticket = try device.submit({lists: [ref commands]})
        try device.wait(ticket)
        nativeTarget = target
    })
    defer device.destroyTarget(nativeTarget)
    Swag.require(producerThread != callerThread)

    let producerRenderer: IRenderer = ref producer
    var source = Image.create(2, 2, .RGBA8)
    source.fill(Argb.Red)
    let foreign = producerRenderer.addImage(source)
    Swag.require(foreign.isValid())

    var consumerBackend = expect RenderGpu.create(device)
    var consumer: RenderThread
    consumer.start(ref consumerBackend)
    defer consumer.close()
    defer expect consumer.executeFallible(func|ref consumerBackend|() fail { consumerBackend.close() })

    var texture: Texture
    expect consumer.executeFallible(func|ref consumerBackend, ref texture, nativeTarget, foreign, producerThread, callerThread|() fail
    {
        let thread = Env.Process.currentThreadId()
        Swag.require(thread != callerThread and thread != producerThread)
        requireError(try consumerBackend.textureDescriptor(foreign), RenderResourceError)
        texture = try consumerBackend.borrowTargetColor(nativeTarget)
    })
    Swag.require(texture.isValid())

    // Serialize the producer's teardown before submitting to the same device from the consumer.
    expect producer.executeFallible(func|ref producerBackend|() fail { producerBackend.close() })
    Swag.require(not foreign.isValid() and texture.isValid())

    let renderer: IRenderer = ref consumer
    defer renderer.removeTexture(ref texture)
    var context = expect renderer.createContext(null, 12, 8)
    defer renderer.deleteContext(ref context)
    renderer.begin(context)
    var destination = renderer.createRenderTarget(12, 8)
    defer renderer.deleteRenderTarget(ref destination)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref destination)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.drawTexture({0, 0, 12, 8}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    let pixels = renderer.readRenderTarget(ref destination, 0, 0, 12, 8)
    var expected = Image.create(12, 8, .BGRA8)
    expected.fill(Argb.Magenta)
    Testing.assertImagesNear(ref expected, ref pixels, "renderthread.vulkan.borrowed-target", {maxChannelDelta: 0})
    renderer.end()
    consumer.wait()
    Swag.require(native.stats().validationMessages == 0)
}
