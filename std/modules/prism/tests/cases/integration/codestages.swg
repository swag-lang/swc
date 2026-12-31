#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Functions of the program are the stages of pipelines on a Vulkan device that has no compiler and an empty tier,
// at once or prepared ahead, and no frame waits for a cook.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let empty   = testShaderDirectory()
    let options = VulkanDeviceOptions{validation: true, cacheDirectory: empty, bakedShaders: empty, compileShaders: false}
    let device  = openTestDevice(options)
    defer closeTestDevice(device)
    let gpu: IDevice = device
    Swag.require(not shadersOf(device).canCompile())
    requireCodeCompute(gpu)

    var desc = tintDesc({vertex: Swag.shaderOf(coverTinted), fragment: Swag.shaderOf(paintTinted)})
    requireTinted(gpu, desc)
    desc.attachments = {samples: 1}
    device.preparePipeline(desc)
    let adopted = device.stats().adoptedPipelines
    requireTinted(gpu, desc)

    let fill = ComputePipelineDesc{shaders: {compute: Swag.shaderOf(fillPlaces)}}
    device.prepareComputePipeline(fill)
    device.waitForShaderCooks()
    gpu.destroyPipeline(expect gpu.createComputePipeline(fill))
    Swag.require(device.stats().adoptedPipelines > adopted)

    // The fallback of a text that no tier holds is a function too.
    desc.shaders  = {CoverScreenSwag, PaintSwag, name: "test.fallback"}
    desc.fallback = {vertex: Swag.shaderOf(coverTinted), fragment: Swag.shaderOf(paintTinted)}
    requireTinted(gpu, desc)

    if gpu.features().meshShaders
    {
        requireTinted(gpu, tintDesc({task: Swag.shaderOf(launchTinted), mesh: Swag.shaderOf(meshTinted), fragment: Swag.shaderOf(paintTinted)}), isMesh: true)
    }

    Swag.require(device.stats().shaderCompiles == 0 and device.stats().blockingCompiles == 0)
    requireError(try gpu.createPipeline(tintDesc({vertex: Swag.shaderOf(paintTinted), fragment: Swag.shaderOf(paintTinted)})))
}
