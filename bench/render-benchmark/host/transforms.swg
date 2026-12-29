#global private

using Core, Core.Math, Core.Threading

const Bodies = 32768_u32
const Partitions = 8_u32
const PerPartition = Bodies / Partitions
const Warmup = 32_u32
const Samples = 256_u32

enum DirtyMode { Individual, CommitColumn, PhysicsColumn }

struct DirtyBody
{
    handle: InstanceHandle
    origin, target, position, velocity: Vector3
}

struct DirtyPartition
{
    bodies:  [..] DirtyBody = []
    slots:   [..] u32 = []
    edits:   [..] InstanceTransformEdit = []
    changed: u32
}

struct DirtyTick
{
    released, commitStarted, committed: u64
    changed: u64
}

func publishTransforms(world: *RenderWorld, parts: [..] const DirtyPartition, mode: DirtyMode, scratch: *Array!{InstanceTransformEdit})->u64
{
    var changed = 0_u64
    scratch.clear()
    for ref part in parts
    {
        changed += part.changed
        if mode == .PhysicsColumn
        {
            scratch.add(part.edits[until part.changed])
            continue
        }

        for index in part.slots[until part.changed]
        {
            let body = ref part.bodies[index]
            let transform = Matrix4x4.createTranslation(body.position)
            if mode == .Individual
            {
                world.setTransform(body.handle, transform)
            }
            else
            {
                scratch.add(InstanceTransformEdit{body.handle, transform})
            }
        }
    }

    if mode != .Individual
    {
        Swag.require(world.setTransforms(scratch.toSlice()) == changed)
    }
    return changed
}

func replayDirty(mode: DirtyMode) fail
{
    var device: RecordingDevice
    device.featureSet.indirect = false
    let gpu: IDevice = ref device
    var renderer = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene: Scene
    var mesh: Mesh
    var triangle: Primitive
    triangle.positions.add([Vector3{0, 0, 0}, {0, 0.1, 0}, {0.1, 0, 0}])
    triangle.indices.add([0_u32, 1, 2])
    mesh.primitives.add(#move triangle)
    scene.meshes.add(#move mesh)
    try renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var bodies: Array!{DirtyBody}
    bodies.reserve(Bodies)
    for index in Bodies
    {
        let origin = Vector3{cast(f32, index % 256) * 0.2 - 25.6, cast(f32, index / 256) * 0.2 - 12.8, 0}
        let handle = world.add(0, Matrix4x4.createTranslation(origin))
        bodies.add(DirtyBody{handle, origin, target: origin, position: origin})
    }

    // The physics jobs reuse disjoint slices. Only the caller assembles the ordered column.
    var indices: Array!{u32}
    var staged, column: Array!{InstanceTransformEdit}
    if mode == .PhysicsColumn
    {
        staged.resize(Bodies)
    }
    else
    {
        indices.resize(Bodies)
    }
    if mode != .Individual
    {
        column.reserve(Bodies)
    }
    var partitions: Array!{DirtyPartition}
    partitions.resize(Partitions)
    for ref part, index in partitions
    {
        let first = index * PerPartition
        let end = first + PerPartition
        part.bodies = bodies.toSlice()[first until end]
        if mode == .PhysicsColumn
        {
            part.edits = staged.toSlice()[first until end]
        }
        else
        {
            part.slots = indices.toSlice()[first until end]
        }
    }

    let target = try gpu.createTarget({width: 48, height: 24})
    defer gpu.destroyTarget(target)
    let views: [1] RenderView = [{view: renderer.createView(), target: target,
                                 camera: {distance: 60, halfHeight: 18, sceneRadius: 40},
                                 settings: {neutralLighting: true, samples: 1, drawsPerList: 256}}]
    const Densities: [4] u32 = [1, 13, 50, 100]
    var graph: TaskGraph
    var reports: [1] ViewSubmission
    let parts = partitions.toSlice()
    for tick in Warmup + Samples
    {
        graph.reset()
        device.batches.clear()
        device.submissions.clear()
        let density = Densities[tick / 8 % Densities.count]
        let phase = cast(f32, tick) * 0.075
        let cursor = world.changeCursor()
        let revision = world.depthRevision
        var trace: DirtyTick
        let start = graph.addCaller(func|ref trace|(_) { trace.released = Time.monotonicTicks() })
        let commit = graph.addCaller(func|ref world, ref trace, mode, parts, ref column|(_)
        {
            trace.commitStarted = Time.monotonicTicks()
            trace.changed = publishTransforms(ref world, parts, mode, ref column)
            trace.committed = Time.monotonicTicks()
        })
        for ref part, partition in parts
        {
            let base = cast(u32, partition) * PerPartition
            let animation = graph.add(func|part, phase|(_)
            {
                for ref body, index in part.bodies
                {
                    let t = phase + cast(f32, index % 17) * 0.24
                    body.target = body.origin + Vector3{sin(t) * 0.16, cos(t) * 0.12, 0}
                }
            })
            let physics = graph.add(func|part, mode, density, base, tick|(_)
            {
                var changed = 0_u32
                for ref body, index in part.bodies where ((base + cast(u32, index)) * 37 + tick * 11) % 100 < density
                {
                    let previous = body.position
                    for _ in 4
                    {
                        body.velocity = body.velocity * 0.87 + (body.target - body.position) * 0.14
                        body.position += body.velocity * 0.08
                    }
                    if body.position != previous
                    {
                        if mode == .PhysicsColumn
                        {
                            part.edits[changed] = {body.handle, Matrix4x4.createTranslation(body.position)}
                        }
                        else
                        {
                            part.slots[changed] = cast(u32, index)
                        }
                        changed += 1
                    }
                }
                part.changed = changed
            })
            graph.precede(start, animation)
            graph.precede(animation, physics)
            graph.precede(physics, commit)
        }

        var routes: [2] f32
        for ref route, index in routes
        {
            let work = graph.add(func|route, phase, index|(_)
            {
                var total = 0.0_f32
                for cell in 16384
                {
                    let x = cast(f32, cell % 128) * 0.01 + phase
                    let y = cast(f32, cell / 128 + index) * 0.01
                    total += sqrt(1 + x * x + y * y) + sin(x + y)
                }
                deref route = total
            })
            graph.precede(start, work)
        }

        discard try renderer.scheduleViews(ref graph, ref world, views, reports, [commit], workers: 2)
        try graph.run()
        let finished = Time.monotonicTicks()
        Swag.require(reports[0].status == .Submitted and try reports[0].pollReady(gpu))
        let entries = world.changeCursor().serial - cursor.serial
        let revisions = world.depthRevision - revision
        let expected = mode == .Individual ? trace.changed : cast(u64, trace.changed != 0)
        Swag.require(entries == trace.changed and revisions == expected)
        let storage = world.transforms.toSlice()
        let hash = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, storage.buffer), storage.count * #sizeof(Matrix4x4)))
        var indexed: u64
        for ref submission in device.submissions
        {
            for command in submission.commands where command.kind == .DrawIndexed
            {
                indexed += Math.max(command.instances, 1)
            }
        }
        Swag.require(indexed >= Bodies)
        if tick >= Warmup
        {
            Console.printf("dirty % % % % % % % % % % %\n", cast(u32, mode), tick - Warmup, density, trace.changed, revisions,
                           trace.commitStarted - trace.released, trace.committed - trace.commitStarted,
                           finished - trace.released, hash, indexed, routes[0] + routes[1])
        }
    }
}

#test
{
    Console.printf("dirty clock % workers %\n", Time.monotonicFrequency(), Swag.workerCount())
    let modes: [3] DirtyMode = [.Individual, .CommitColumn, .PhysicsColumn]
    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1"
    for index in modes.count
    {
        let mode = modes[reverse ? modes.count - 1 - index : index]
        expect replayDirty(mode)
    }
}
