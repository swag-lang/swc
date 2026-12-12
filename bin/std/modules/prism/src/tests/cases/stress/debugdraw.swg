#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Eight writers fill a frame with four million lines in parallel, past a budget that keeps three
// million, and the overlay uploads what was kept and draws it with one indirect draw.
#[Swag.TestTag("stress")]
#test
{
    const Jobs    = 8_u32
    const Lines   = 500_000_u32
    const Allowed = 3_000_000_u32

    let overlay                = Memory.new!{DebugDraw.Overlay}()
    let drawn:  IRenderOverlay = overlay
    var device: RecordingDevice
    let gpu:    IDevice        = ref device
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    overlay.setBudget({maxRecords: Allowed})
    var watch: Time.Stopwatch
    watch.start()
    let frame = overlay.begin()
    var jobs: Threading.TaskGraph
    for job in Jobs
    {
        discard jobs.add(func|frame, job|(_)
        {
            var writer = frame.writer()
            for i in Lines
            {
                let x = cast(f32, job * Lines + i) * 0.001
                writer.line({x, 0, 0}, {x, 1, 0}, {1, 1, 1, 1})
            }
        })
    }

    expect jobs.run()
    let written = cast(f64, watch.elapsedMicroseconds()) / 1000

    // The budget rounds up to whole blocks, all of them taken; every line is kept or counted.
    let blocks = (Allowed + DebugDraw.BlockRecords - 1) / DebugDraw.BlockRecords
    let kept   = frame.recordCount()
    Swag.require(frame.blockCount() == blocks and kept + frame.droppedCount() == Jobs * Lines)
    Swag.require(kept > (blocks - Jobs) * DebugDraw.BlockRecords)
    overlay.publish()

    // One frame through the renderer: the lines upload as one group of blocks.
    var scene:     Scene
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    var primitive: Primitive
    primitive.positions.add(corners)
    let indices: [3] u32 = [0, 1, 2]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let first = device.submissions.count
    let overlays: [1] IRenderOverlay = [drawn]
    watch.restart()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let uploaded = cast(f64, watch.elapsedMicroseconds()) / 1000
    Console.printf("debug draw of % lines: % ms to write with % writers, % ms for a frame that uploads them\n", Jobs * Lines, written, Jobs, uploaded)
    let stats = overlay.stats()
    Swag.require(stats.lines == kept and stats.dropped == Jobs * Lines - kept and stats.blocks == blocks)

    var draws = 0_u32
    for i in first until device.submissions.count
    {
        for command in device.submissions[i].commands where command.kind == .DrawIndirect
        {
            Swag.require(command.count == stats.blocks)
            draws += 1
        }
    }

    Swag.require(draws == 1)
}

// Eight writers add a million shapes in parallel, boxes and spheres, and the overlay draws them
// with one indirect draw a kind of shape: a draw a block, an instance a shape.
#[Swag.TestTag("stress")]
#test
{
    const Jobs   = 8_u32
    const Shapes = 125_000_u32

    let overlay                = Memory.new!{DebugDraw.Overlay}()
    let drawn:  IRenderOverlay = overlay
    var device: RecordingDevice
    let gpu:    IDevice        = ref device
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    // Each writer leaves its last block of each shape partly filled.
    overlay.setBudget({maxRecords: Jobs * Shapes * 2 + Jobs * 2 * DebugDraw.BlockRecords})
    var watch: Time.Stopwatch
    watch.start()
    let frame = overlay.begin()
    var jobs: Threading.TaskGraph
    for job in Jobs
    {
        discard jobs.add(func|frame, job|(_)
        {
            var writer = frame.writer()
            for i in Shapes
            {
                let x = cast(f32, job * Shapes + i) * 0.01
                if i & 1
                {
                    writer.sphere({x, 0, 0}, 0.5, {0.2, 0.6, 1, 1}, .Solid)
                }
                else
                {
                    writer.shape(DebugDraw.Shape.Box, Matrix4x4.createTranslation({x, 1, 0}), {1, 0.8, 0.2, 1})
                }
            }
        })
    }

    expect jobs.run()
    let written = cast(f64, watch.elapsedMicroseconds()) / 1000
    Swag.require(frame.recordCount() == Jobs * Shapes * 2 and frame.droppedCount() == 0)
    overlay.publish()

    var scene:     Scene
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    var primitive: Primitive
    primitive.positions.add(corners)
    let indices: [3] u32 = [0, 1, 2]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let first = device.submissions.count
    let overlays: [1] IRenderOverlay = [drawn]
    watch.restart()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let uploaded = cast(f64, watch.elapsedMicroseconds()) / 1000
    Console.printf("debug draw of % shapes: % ms to write with % writers, % ms for a frame that uploads them\n", Jobs * Shapes, written, Jobs, uploaded)
    let stats = overlay.stats()
    Swag.require(stats.wires == Jobs * Shapes / 2 and stats.solids == Jobs * Shapes / 2)

    var draws = 0_u32
    for i in first until device.submissions.count
    {
        for command in device.submissions[i].commands where command.kind == .DrawIndirect
        {
            draws += 1
        }
    }

    Swag.require(draws == 2)
}

// Eight writers fill a batch of four million lines, which uploads once: the frames after the
// first upload nothing, the culling pass writing the indirect arguments.
#[Swag.TestTag("stress")]
#test
{
    const Jobs  = 8_u32
    const Lines = 500_000_u32

    let overlay                = Memory.new!{DebugDraw.Overlay}()
    let drawn:  IRenderOverlay = overlay
    var device: RecordingDevice
    let gpu:    IDevice        = ref device
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    let built = Memory.new!{DebugDraw.Frame}()
    defer Memory.delete(built)
    built.reset({maxRecords: DebugDraw.Budget.MaxRecords})
    var watch: Time.Stopwatch
    watch.start()
    var jobs: Threading.TaskGraph
    for job in Jobs
    {
        discard jobs.add(func|built, job|(_)
        {
            var writer = built.writer()
            for i in Lines
            {
                let x = cast(f32, job * Lines + i) * 0.001
                writer.line({x, 0, 0}, {x, 1, 0}, {1, 1, 1, 1})
            }
        })
    }

    expect jobs.run()
    discard overlay.addBatch(built)
    let added = cast(f64, watch.elapsedMicroseconds()) / 1000
    Swag.require(built.recordCount() == Jobs * Lines)

    var scene:     Scene
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    var primitive: Primitive
    primitive.positions.add(corners)
    let indices: [3] u32 = [0, 1, 2]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let overlays: [1] IRenderOverlay = [drawn]
    watch.restart()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let uploaded = cast(f64, watch.elapsedMicroseconds()) / 1000
    watch.restart()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let next  = cast(f64, watch.elapsedMicroseconds()) / 1000
    let stats = overlay.stats()
    Console.printf("debug draw batch of % lines: % ms to write and add with % writers, % ms for the frame that uploads it, % ms for the next, % bytes written\n", Jobs * Lines, added, Jobs, uploaded, next, stats.bytes)
    Swag.require(stats.lines == Jobs * Lines and
                 stats.batches == 1 and
                 stats.bytes == 0)
}
