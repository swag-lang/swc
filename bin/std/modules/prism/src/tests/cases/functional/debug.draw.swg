#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Colors pack as RGBA8, red in the low byte, clamped.
#test
{
    Swag.require(DebugDraw.packColor({1, 0, 0, 1}) == 0xFF0000FF)
    Swag.require(DebugDraw.packColor({0, 0.5, 2, -1}) == 0x00FF8000)
}

// A writer fills blocks of one kind and style, and keeps a block open for each it writes.
#test
{
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    for i in 300
    {
        writer.line({0, 0, 0}, {cast(f32, i), 0, 0}, {1, 1, 1, 1}, 2)
        writer.point({cast(f32, i), 1, 0}, {1, 0, 0, 1}, 6, .Disc)
    }

    writer.line({0, 0, 0}, {0, 1, 0}, {0, 1, 0, 1}, style: {depth: .Front})
    Swag.require(frame.recordCount() == 601 and frame.blockCount() == 5 and frame.droppedCount() == 0)

    var lines, points, front: u32
    for i in frame.blockCount()
    {
        let block = frame.block(i)
        if block.style.depth == .Front
        {
            front += block.used
        }
        else if block.kind == .Line
        {
            lines += block.used
            Swag.require(block.records[0].width == 2)
        }
        else
        {
            points += block.used
            Swag.require(block.records[0].width == 6 and block.records[0].b.x == 1)
        }
    }

    Swag.require(lines == 300 and points == 300 and front == 1)
}

// The shapes drawn with lines write their lines; a box or a sphere is one instance.
#test
{
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    var bounds: Bounds
    bounds.add({-1, -1, -1})
    bounds.add({1, 1, 1})
    writer.box(bounds, {1, 1, 1, 1})
    Swag.require(frame.recordCount() == 2)
    writer.box(Bounds{}, {1, 1, 1, 1})
    Swag.require(frame.recordCount() == 2)
    writer.axes(Matrix4x4.createIdentity())
    writer.circle({0, 0, 0}, {0, 1, 0}, 2, {1, 1, 1, 1}, segments: 16)
    writer.sphere({0, 0, 0}, 1, {1, 1, 1, 1})
    writer.arrow({0, 0, 0}, {0, 0, 5}, {1, 1, 1, 1})
    writer.cross({0, 0, 0}, 1, {1, 1, 1, 1})
    writer.frustum(Matrix4x4.createIdentity(), {1, 1, 1, 1})
    let polyline: [4] Vector3 = [{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}]
    writer.polyline(polyline, {1, 1, 1, 1}, closed: true)
    writer.lines(polyline, {1, 1, 1, 1})
    Swag.require(frame.recordCount() == 2 + 3 + 16 + 2 + 5 + 3 + 12 + 4 + 2)

    // Circle points lie at the radius, in the plane facing the normal.
    for i in frame.blockCount()
    {
        let block = frame.block(i)
        if block.kind != .Line
        {
            continue
        }

        for j in 3 until 19
        {
            let record = block.records[j]
            Swag.require(Math.isEqualEpsilon(record.a.length(), 2, 1e-4) and Math.abs(record.a.y) < 1e-5)
        }
    }
}

// Past the budget, records are dropped and counted; rewinding forgets what was written since
// the frame was kept.
#test
{
    var frame: DebugDraw.Frame
    frame.reset({maxRecords: 2 * DebugDraw.BlockRecords})
    var writer = frame.writer()
    for 600
    {
        writer.line({0, 0, 0}, {1, 1, 1}, {1, 1, 1, 1})
    }

    Swag.require(frame.blockCount() == 2 and frame.recordCount() == 512 and frame.droppedCount() == 88)

    frame.reset({maxRecords: 4 * DebugDraw.BlockRecords})
    writer = frame.writer()
    writer.line({0, 0, 0}, {1, 1, 1}, {1, 1, 1, 1})
    frame.keep()
    writer = frame.writer()
    for 300
    {
        writer.point({0, 0, 0}, {1, 1, 1, 1})
    }

    Swag.require(frame.recordCount() == 301 and frame.blockCount() == 3)
    frame.rewind()
    Swag.require(frame.recordCount() == 1 and frame.blockCount() == 1 and frame.droppedCount() == 0)
}

// Writers on several threads fill one frame without losing a record.
#test
{
    const Jobs  = 8_u32
    const Lines = 20000_u32
    var frame: DebugDraw.Frame
    frame.reset({})
    var jobs: Threading.TaskGraph
    for job in Jobs
    {
        let target = ref frame
        discard jobs.add(func|target, job|(_)
        {
            var writer = target.writer()
            for i in Lines
            {
                let x = cast(f32, job * Lines + i)
                writer.line({x, 0, 0}, {x, 1, 0}, {1, 1, 1, 1})
            }
        })
    }

    expect jobs.run()
    Swag.require(frame.recordCount() == Jobs * Lines and frame.droppedCount() == 0)

    // Each line was written once.
    var seen: Array!{bool}
    seen.resize(Jobs * Lines)
    for i in frame.blockCount()
    {
        let block = frame.block(i)
        for j in block.used
        {
            let index = cast(u32, block.records[j].a.x)
            Swag.require(not seen[index])
            seen[index] = true
        }
    }
}

// An emitter that writes one line in front of the camera each frame.
struct LineEmitter
{
    emitted: u32
}

impl DebugDraw.IEmitter for LineEmitter
{
    mtd impl emit(context: *const OverlayContext, writer: *DebugDraw.Writer)
    {
        .emitted += 1
        writer.line(context.eye + Vector3{0, 0, -5}, context.eye + Vector3{1, 0, -5}, {1, 1, 1, 1})
    }
}

// Without culling, the overlay declares one draw pass that reads its upload buffer as storage and
// as indirect arguments, and draws each group of blocks with one indirect draw: x-ray twice.
#test
{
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

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let emitter = Memory.new!{LineEmitter}()
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
        Memory.delete(emitter)
    }

    overlay.setCulling(false)

    overlay.addEmitter(emitter)
    let frame  = overlay.begin()
    var writer = frame.writer()
    for i in 300
    {
        writer.line({0, 0, 0}, {cast(f32, i), 0, 0}, {1, 1, 1, 1}, style: {depth: .Xray})
    }

    writer.point({0, 0, 0}, {1, 1, 1, 1})
    overlay.publish()

    let overlays: [1] IRenderOverlay = [drawn]
    let first = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(emitter.emitted == 1)
    let stats = overlay.stats()
    Swag.require(stats.lines == 301 and
                 stats.points == 1 and
                 stats.blocks == 4 and
                 stats.dropped == 0 and
                 stats.bytes > 0)

    // The pipelines state the attachments of the scene color they draw into.
    for pipeline in device.pipelines where pipeline.id == overlay.drawer.pipelines[0].id
    {
        Swag.require(pipeline.attachments.color == .Rgba16Float and
                     pipeline.attachments.depth and
                     pipeline.attachments.samples == Math.max(renderer.settings.samples, 1))
    }

    // Find the pass that draws indirectly.
    var draws: Array!{Command}
    var resumed = false
    for i in first until device.submissions.count
    {
        let commands = device.submissions[i].commands
        for command in commands where command.kind == .DrawIndirect
        {
            draws.add(command)
            for other in commands where other.kind == .BeginPass
            {
                resumed = other.keep
            }
        }
    }

    // The emitter's line, tested; the lines in x-ray, hidden then tested; the point, tested.
    Swag.require(resumed and draws.count == 4)
    Swag.require(draws[0].count == 1 and draws[1].count == 2 and draws[2].count == 2 and draws[3].count == 1)
    Swag.require(draws[1].offset == draws[0].offset + 16 and
                 draws[2].offset == draws[1].offset and
                 draws[3].offset == draws[0].offset + 3 * 16)

    // The arguments draw six vertices a record, from the first record of each block.
    let data = expect gpu.mapBuffer(draws[0].buffer)
    let args = cast([*] const u32, data.buffer + draws[0].offset)
    Swag.require(args[0] == 6 and args[1] == 1 and args[2] == 0)
    Swag.require(args[4] == 256 * 6 and args[6] == 256 * 6)
    Swag.require(args[8] == 44 * 6 and args[10] == 2 * 256 * 6)
    Swag.require(args[12] == 6 and args[14] == 3 * 256 * 6)

    // A frame without a new publication draws the same records, and the emitters again.
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(emitter.emitted == 2 and overlay.stats().lines == 301)

    // An empty frame with no emitter declares no pass.
    overlay.removeEmitter(emitter)
    overlay.clear()
    let before = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let debugBuffer = draws[0].buffer.id
    draws.clear()
    for i in before until device.submissions.count
    {
        for command in device.submissions[i].commands where command.kind == .DrawIndirect and command.buffer.id == debugBuffer
        {
            draws.add(command)
        }
    }

    Swag.require(draws.isEmpty() and overlay.stats().lines == 0)
}
