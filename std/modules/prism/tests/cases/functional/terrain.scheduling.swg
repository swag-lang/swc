#global private

using Core

// The device ticket can remain pending while the CPU records a view of the
// previous terrain cut. Finishing the CPU frame would not retire this work.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    renderer.deviceThread = ref executor
    defer
    {
        renderer.finishFrames()
        renderer.deviceThread = null
    }

    var scene: Scene
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, 4, 0)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    let commands = CommandList{}
    let lists: [1] *const CommandList = [ref commands]
    device.holdQueues = true
    let refine = expect gpu.submit({queue: .Compute, lists: lists})
    let morph = expect gpu.submit({queue: .Compute, lists: lists})
    device.holdQueues = false
    terrain.refinement.ticket = refine
    terrain.morph.ticket = morph

    let camera = OrbitCamera{target: {2, 0, 2}, distance: 4, sceneRadius: 8}
    let finish = func||(failure: string) { Swag.require(failure == "") }
    expect renderer.renderPrepared(ref world, func||(_: Threading.TaskJob) fail {},
                                   {camera: camera, target: target, settings: renderer.settings}, finish)
    Swag.require(renderer.hasFrameInFlight())
    terrain.refinement.begin(ref terrain.cells, 0.12)
    Swag.require(renderer.hasFrameInFlight() and terrain.refinement.ticket == refine)
    terrain.morph.begin(ref terrain.cells)
    Swag.require(renderer.hasFrameInFlight() and terrain.morph.ticket == morph)

    let queue = cast(u32, morph.queue)
    Swag.atomicStore(ref device.queueDone[queue], morph.value)
    terrain.refinement.begin(ref terrain.cells, 0.12)
    terrain.morph.begin(ref terrain.cells)
    Swag.require(not renderer.hasFrameInFlight())
    Swag.require(not terrain.refinement.ticket.isValid() and not terrain.morph.ticket.isValid())
}
