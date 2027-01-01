#global private

using Core

// Failure of the second stage releases the first, and a later attempt can prepare both.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    var refinement: TerrainRefinement
    let before = device.liveCount()
    device.refusedCompute = TerrainDetailShaders.name
    requireError(try refinement.prepare(ref renderer))
    Swag.require(not refinement.pipeline.isValid() and not refinement.detailPipeline.isValid())
    Swag.require(device.liveCount() == before)

    device.refusedCompute = ""
    Swag.require(expect refinement.prepare(ref renderer))
    Swag.require(refinement.pipeline.isValid() and refinement.detailPipeline.isValid())
    gpu.destroyPipeline(refinement.pipeline)
    gpu.destroyPipeline(refinement.detailPipeline)
    Swag.require(device.liveCount() == before)
}
