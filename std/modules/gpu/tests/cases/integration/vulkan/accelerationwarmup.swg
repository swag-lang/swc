#global private
#global #[Swag.StrictSafety]

using Core

// The first native build is recorded on a private command buffer. The device remains usable
// while the job owns those inputs and can release them before normal hardware tracing.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer
    {
        let messages = device.stats().validationMessages
        VulkanDevice.close(device)
        Swag.require(messages == 0, "the Vulkan validation layer reported messages")
    }
    let gpu: IDevice = device
    if not gpu.features().rayQuery or not Swag.workerCount()
    {
        Console.println("acceleration warmup: hardware ray queries or worker threads unavailable")
        return
    }

    device.warmAcceleration = true
    expect device.prepareAccelerationWarmup(null, preferFastBuild: true)
    let warmup = unwrap device.accelerationWarmup
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    warmup.work.wait()
    let ready = device.accelerationReady()
    Swag.require(ready)
    Swag.require(not device.accelerationWarmup)
    expect device.prepareAccelerationWarmup(null)
    Swag.require(not device.accelerationWarmup, "the native builder was primed more than once")

    expect device.prepareStreamedProxyWarmup(true, null)
    Swag.require(device.retiredProxyRecordings.count == 1)
    let proxy = device.retiredProxyRecordings[0]
    proxy.work.wait()
    Swag.require(proxy.warmOnly and proxy.error.isEmpty() and not proxy.submitted)
    Swag.require(proxy.sample.fastBuilds == 1 and proxy.sample.opaqueBuilds == 1)
    device.collectRetiredProxyRecordings(false)
    Swag.require(device.retiredProxyRecordings.isEmpty())
    expect device.prepareStreamedProxyWarmup(true, null)
    Swag.require(device.retiredProxyRecordings.isEmpty(), "the streamed builder was primed more than once")
}
