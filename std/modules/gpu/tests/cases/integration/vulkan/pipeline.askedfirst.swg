#global private

using Core, Gpu.Vulkan

alias F32x4 = #simd [4] f32

struct AskedVertex
{
    #[Swag.Shader.Position]
    position: F32x4
}

#[Swag.Shader.Vertex]
func askedVertex()->AskedVertex => {[0, 0, 0, 1]}

// Among the pipelines that compile, those the latest frames ask for pass first, then the oldest.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    device.setPipelineConcurrency(0)

    var pipelines: [3] PipelineHandle
    for index in pipelines.count
    {
        pipelines[index] = expect device.queueMaterialPipeline({shaders: {vertex: Swag.shaderOf(askedVertex),
                                                                  fragment: Format.toString("//@swag missingFragment%\n", index).toString(),
                                                                  name: "test.AskedFirst"},
                                                        depthTest: false, depthWrite: false, attachments: {samples: 1, depth: false}},
                                                       essential: false)
    }

    defer
    {
        for pipeline in pipelines
        {
            gpu.destroyPipeline(pipeline)
        }
    }

    Threading.waitUntil("the lookups end", func|device|()->bool
    {
        for job in device.cookJobs where job.lookup.isPending()
        {
            return false
        }

        return true
    })

    device.publishCompletedPipelines()
    Swag.require(not (expect device.materialPipelineReady(pipelines[1])))
    device.publishCompletedPipelines()
    Swag.require(not (expect device.materialPipelineReady(pipelines[2])))

    Sync.scopedLock(ref device.pipelineLock)
    for expected in [2_u64, 1, 0]
    {
        let job = unwrap device.nextCook(essential: false)
        Swag.require(job.pipeline == pipelines[expected].id)
    }
}
