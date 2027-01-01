#global private

using Core, Gpu.Vulkan

// The terrain keeps its coarse cut while refinement pipelines build, then adopts both without
// compiling or waiting on the frame thread.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, preparePipelines: false, deferMaterialPipelines: true})
    var scene: Scene
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let lanes = device.pipelineConcurrency()
    device.setPipelineConcurrency(0)
    defer device.setPipelineConcurrency(lanes)
    let before = device.stats()
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, 4, 0,
                                                  {regionRadius: 0, maxTiles: 1, tessellation: {maxPatches: 1}})
    let refinement = ref terrain.refinement
    Swag.require(device.stats().preparedPipelines == before.preparedPipelines + 2)
    Swag.require(refinement.pipelinePreparationPending(ref renderer))
    Swag.require(not refinement.pipeline.isValid() and not refinement.detailPipeline.isValid())
    let pending = device.stats()
    Swag.require(pending.blockingCompiles == before.blockingCompiles and pending.awaitedPipelines == before.awaitedPipelines)

    device.setPipelineConcurrency(lanes)
    Threading.waitUntil("the terrain refinement pipelines are ready", func|refinement, ref renderer|()->bool
    {
        return not refinement.pipelinePreparationPending(ref renderer)
    })
    let ready = device.stats()
    Swag.require(expect refinement.prepare(ref renderer))
    let adopted = device.stats()
    Swag.require(refinement.pipeline.isValid() and refinement.detailPipeline.isValid())
    Swag.require(adopted.blockingCompiles == ready.blockingCompiles and adopted.awaitedPipelines == ready.awaitedPipelines)
    Swag.require(adopted.validationMessages == 0)
}

// Opening a terrain with geomorphing queues its compute pipeline without waiting, and a later
// update adopts it once the preparation finishes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, preparePipelines: false, deferMaterialPipelines: true})
    var scene: Scene
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let lanes = device.pipelineConcurrency()
    device.setPipelineConcurrency(0)
    defer device.setPipelineConcurrency(lanes)
    let before = device.stats()
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, 4, 0,
                            {regionRadius: 0, maxTiles: 1, geomorphSeconds: 0.25, tessellation: {maxPatches: 0}})
    Swag.require(device.stats().preparedPipelines == before.preparedPipelines + 1)
    Swag.require(terrain.morph.deferred and not terrain.morph.pipeline.isValid())
    Swag.require(not expect terrain.morph.prepare(ref renderer))
    let pending = device.stats()
    Swag.require(pending.blockingCompiles == before.blockingCompiles and pending.awaitedPipelines == before.awaitedPipelines)

    device.setPipelineConcurrency(lanes)
    Threading.waitUntil("the terrain morph pipeline is ready", func|ref terrain, ref renderer|()->bool
    {
        terrain.morph.begin(ref terrain.cells)
        return expect terrain.morph.prepare(ref renderer)
    })
    let adopted = device.stats()
    Swag.require(terrain.morph.pipeline.isValid())
    Swag.require(adopted.blockingCompiles == pending.blockingCompiles and adopted.awaitedPipelines == pending.awaitedPipelines)
    Swag.require(adopted.validationMessages == 0)
}
