#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A pass that builds or updates one acceleration structure, draws into a target, or does nothing.
struct TracingPass
{
    structure: GraphResource
    output:    GraphResource
    instances: u32
}

impl IRenderPass for TracingPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if .structure.isValid()
        {
            commands.buildAccelerationStructure(graph.accelerationStructure(.structure), .instances)
        }

        if .output.isValid()
        {
            commands.resumePass(graph.target(.output))
            commands.endPass()
        }
    }
}

// Returns the barrier of `barriers` on the acceleration structure `structure`.
func structureBarrier(barriers: [..] const Barrier, structure: AccelerationStructureHandle)->Barrier
{
    for barrier in barriers where barrier.resource == .AccelerationStructure and barrier.structure.id == structure.id
    {
        return barrier
    }

    Swag.require(false, "no barrier names the acceleration structure")
    return {}
}

// A frame of ray-traced lighting: a pass rebuilds the bottom level of a skinned mesh, the next
// builds the top level from it, a compute pass traces the top level into a transient storage
// texture, and the output samples that texture. The graph moves the inputs to
// `AccelerationInput`, each structure to `AccelerationWrite` for its build and back to
// `AccelerationRead` for the builds and the rays that read it, and the recording device checks
// every state the builds find.
#test
{
    var device:   RecordingDevice
    let gpu:      IDevice = ref device
    let display           = expect gpu.createTarget({width: 4, height: 4})
    let positions         = expect gpu.createBuffer(BufferDesc{size: 36, usage: .Vertex | .Storage | .AccelerationInput}, [])
    let geometry: [1] AccelerationGeometry = [{vertexBuffer: positions, vertexCount: 3}]
    let mesh              = expect gpu.createAccelerationStructure({geometries: geometry})
    let instanceBuffer    = expect gpu.createBuffer(BufferDesc{size: 64, usage: .AccelerationInput, memory: .Upload}, [])
    let scene             = expect gpu.createAccelerationStructure({level: .Top, instanceBuffer: instanceBuffer, maxInstances: 1})
    var graph:    RenderGraph
    defer graph.release(gpu)

    graph.begin()
    let shown     = graph.importTarget("display", display)
    let vertices  = graph.importBuffer("skinned positions", positions)
    let instances = graph.importBuffer("instances", instanceBuffer)
    let bottom    = graph.importAccelerationStructure("mesh", mesh)
    let top       = graph.importAccelerationStructure("scene", scene)
    let shadows   = graph.createTexture("ray traced shadows", {width: 4, height: 4, format: .R8, mipmaps: false, storage: true})

    let refit = graph.addPass("bottom level", .Compute, .Compute)
    graph.use(refit, vertices, .AccelerationInput)
    graph.write(refit, bottom)
    let build = graph.addPass("top level", .Compute, .Compute)
    graph.use(build, instances, .AccelerationInput)
    graph.read(build, bottom)
    graph.write(build, top)
    let trace = graph.addPass("trace", .Compute)
    graph.read(trace, top)
    graph.write(trace, shadows)
    let output = graph.addPass("output")
    graph.read(output, shadows)
    graph.write(output, shown)

    var meshPass   = TracingPass{structure: bottom}
    var scenePass  = TracingPass{structure: top, instances: 1}
    var tracePass  = TracingPass{}
    var outputPass = TracingPass{output: shown}
    let recorders: [4] IRenderPass = [ref meshPass, ref scenePass, ref tracePass, ref outputPass]
    expect graph.execute(gpu, recorders)
    Swag.require(device.builds == 2 and graph.isLive(refit) and graph.isLive(build) and graph.isLive(trace))

    var buildsOnCompute = false
    var renderingWaitsForCompute = false
    for batch in device.batches
    {
        if batch.queue == .Compute
        {
            buildsOnCompute = true
        }

        if batch.queue == .Graphics
        {
            for wait in batch.waits where wait.queue == .Compute
            {
                renderingWaitsForCompute = true
            }
        }
    }

    Swag.require(buildsOnCompute)
    Swag.require(renderingWaitsForCompute)

    let first = graph.barriersBefore(refit)
    Swag.require(first.count == 2)
    Swag.require(first[0].resource == .Buffer and
                 first[0].before == .AnyRead and
                 first[0].after == .AccelerationInput)
    let writeMesh = structureBarrier(first, mesh)
    Swag.require(writeMesh.before == .AccelerationRead and
                 writeMesh.after == .AccelerationWrite and
                 not writeMesh.discardContent)

    let second   = graph.barriersBefore(build)
    let readMesh = structureBarrier(second, mesh)
    Swag.require(readMesh.before == .AccelerationWrite and readMesh.after == .AccelerationRead)
    let writeScene = structureBarrier(second, scene)
    Swag.require(writeScene.before == .AccelerationRead and writeScene.after == .AccelerationWrite)

    let traced = structureBarrier(graph.barriersBefore(trace), scene)
    Swag.require(traced.before == .AccelerationWrite and
                 traced.after == .AccelerationRead and
                 traced.afterStages == .Compute)

    // Every resource of the caller leaves the frame in the state it entered it in.
    Swag.require(device.stateOf(positions.id) == .AnyRead and device.stateOf(instanceBuffer.id) == .AnyRead)
    Swag.require(device.stateOf(mesh.id) == .AccelerationRead and device.stateOf(scene.id) == .AccelerationRead)

    // Without a pass that reads the shadows into an imported resource, nothing is traced, and
    // nothing is built either.
    graph.begin()
    let unusedTop  = graph.importAccelerationStructure("scene", scene)
    let unusedMask = graph.createTexture("ray traced shadows", {width: 4, height: 4, format: .R8, mipmaps: false, storage: true})
    let lonely     = graph.addPass("trace", .Compute)
    graph.read(lonely, unusedTop)
    graph.write(lonely, unusedMask)
    var nothing = TracingPass{}
    let single: [1] IRenderPass = [ref nothing]
    expect graph.execute(gpu, single)
    Swag.require(not graph.isLive(lonely))
}
