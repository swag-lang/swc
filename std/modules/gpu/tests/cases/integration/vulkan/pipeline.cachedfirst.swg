#global private

using Core, Gpu.Vulkan

alias F32x4 = #simd [4] f32

struct PreparedVertex
{
    #[Swag.Shader.Position]
    position: F32x4
}

#[Swag.Shader.Vertex]
func preparedVertex()->PreparedVertex => {[0, 0, 0, 1]}

#[Swag.Shader.Fragment]
func preparedFragment()->F32x4 => [0, 1, 0, 1]

// A pipeline whose shaders need no compilation passes before one that compiles, and is not
// reported as compiling.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let known   = PipelineDesc{shaders: {vertex: Swag.shaderOf(preparedVertex), fragment: Swag.shaderOf(preparedFragment)},
                               depthTest: false, depthWrite: false, attachments: {samples: 1, depth: false}}
    var unknown = known
    unknown.shaders.fragment = "//@swag missingFragment\n"
    unknown.shaders.name     = "test.UnknownFragment"

    device.setPipelineConcurrency(0)
    let compiled = expect device.queueMaterialPipeline(unknown, essential: false)
    defer gpu.destroyPipeline(compiled)
    Threading.waitUntil("the lookup of a missing shader ends", func|device|()->bool => not device.cookJobs[0].lookup.isPending())
    Swag.require(device.isCompiling(compiled))

    // The baked pair of a material, for a program without a compiler, changes nothing.
    var material = known
    material.fallback = {vertex: "//@swag bakedVertex\n", fragment: "//@swag bakedFragment\n"}
    let cached = expect device.queueMaterialPipeline(material, essential: false)
    defer gpu.destroyPipeline(cached)
    Threading.waitUntil("the lookup of a known shader ends", func|device|()->bool => not device.cookJobs[1].lookup.isPending())
    Swag.require(not device.isCompiling(cached) and not (expect device.materialPipelineReady(cached)))
    Swag.require(device.isCookWaiting(device.cookJobs[0]) and device.isCookWaiting(device.cookJobs[1]))
    scope
    {
        Sync.scopedLock(ref device.pipelineLock)
        Swag.require(device.nextCook(essential: false) == device.cookJobs[1])
        Swag.require(not device.cookJobs[1].waiting)
        device.cookJobs[1].waiting = true
        device.waitingCooks.add(device.cookJobs[1])
    }

    device.setPipelineConcurrency(1)
    Threading.waitUntil("the known pipeline is ready", func|device, cached|()->bool
    {
        device.publishCompletedPipelines()
        return expect device.materialPipelineReady(cached)
    })
    Swag.require(not device.isCompiling(cached))

    // The failed deferred cook keeps its original error after the job is published and freed.
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    var failed = false
    catch { discard try device.materialPipelineReady(compiled) }
    {
        failed = true
    }
    Swag.require(failed and not (expect device.materialPipelineReady(compiled, optional: true)))
    Swag.require(device.stats().failedCooks == 1)
}
