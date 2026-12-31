#global #[Swag.StrictSafety]
#global private

// Compare the spatial and exhaustive evaluations of 10,000 local lights on a Vulkan device.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageTextures or not RayScene.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    let pipeline = expect lampQueryPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    checkLampQuery(gpu, pipeline, 10000)
    checkSampledLamps(gpu, pipeline)
    Swag.require(device.stats().stateMismatches == 0)
}
