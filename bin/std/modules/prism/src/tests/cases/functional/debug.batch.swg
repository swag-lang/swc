#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A batch copies the records of a frame, grouped by kind and depth mode, with what they draw;
// the frame stays the caller's.
#test
{
    let overlay = Memory.new!{DebugDraw.Overlay}()
    defer Memory.delete(overlay)

    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    for i in 300
    {
        writer.line({0, 0, 0}, {cast(f32, i), 0, 0}, {1, 1, 1, 1})
    }

    writer.point({0, 0, 0}, {1, 1, 1, 1})
    writer.sphere({0, 0, 0}, 1, {1, 1, 1, 1}, .Both)
    let batch = overlay.addBatch(ref frame)
    Swag.require(batch.id == 1)

    frame.reset({})
    Swag.require(frame.recordCount() == 0)

    let retained = unwrap overlay.batches[0]
    Swag.require(retained.stats.lines == 300 and
                 retained.stats.points == 1 and
                 retained.stats.wires == 1 and
                 retained.stats.solids == 1 and
                 retained.stats.blocks == 5)
    Swag.require(retained.blockCount() == 5 and retained.data.count == DebugDraw.RetainedBatch.byteCount(5))

    // Lines first, then the point, the wire sphere and the solid one, as their groups order them.
    let groups = retained.layout.groups
    Swag.require(groups[0].start == 0 and groups[0].count == 2)
    Swag.require(groups[3].start == 2 and groups[3].count == 1)
    Swag.require(groups[12].start == 3 and groups[12].count == 1)
    Swag.require(groups[15].start == 4 and groups[15].count == 1)
    Swag.require(retained.layout.blocks[0].used + retained.layout.blocks[1].used == 300)

    // An empty frame makes an empty batch; removing and showing ignore unknown batches.
    var empty: DebugDraw.Frame
    empty.reset({})
    let none = overlay.addBatch(ref empty)
    Swag.require(none.id == 2 and (unwrap overlay.batches[1]).blockCount() == 0)
    overlay.removeBatch({7})
    overlay.showBatch({0}, false)
    overlay.removeBatch(none)
    Swag.require(overlay.batches[1] == null and overlay.removed.count == 1)
}

// A batch uploads once to a buffer of its own, and draws every frame after the frame's records,
// with its own indirect arguments, until hidden or removed; a removed batch's buffer outlives
// the frames in flight. Without culling, the upload holds the arguments.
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
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    overlay.setCulling(false)

    // Batch lines: two blocks. Batch boxes: one block of solid boxes.
    var built: DebugDraw.Frame
    built.reset({})
    var writer = built.writer()
    for i in 300
    {
        writer.line({0, 0, 0}, {cast(f32, i), 0, 0}, {1, 1, 1, 1})
    }

    let lines = overlay.addBatch(ref built)
    built.reset({})
    writer = built.writer()
    for i in 10
    {
        writer.shape(DebugDraw.Shape.Box, Matrix4x4.createTranslation({cast(f32, i), 0, 0}), {1, 1, 1, 1}, .Solid)
    }

    let boxes = overlay.addBatch(ref built)

    let frame = overlay.begin()
    writer = frame.writer()
    writer.line({0, 0, 0}, {0, 1, 0}, {1, 1, 1, 1})
    overlay.publish()

    let overlays: [1] IRenderOverlay = [drawn]
    let first = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let stats = overlay.stats()
    Swag.require(stats.lines == 301 and stats.solids == 10 and stats.batches == 2 and stats.blocks == 4)
    let firstBytes = stats.bytes

    var draws: Array!{Command}
    for i in first until device.submissions.count
    {
        for command in device.submissions[i].commands where command.kind == .DrawIndirect
        {
            draws.add(command)
        }
    }

    // The solid boxes, then the frame's line and the batch's lines, each from its own entries.
    Swag.require(draws.count == 3 and draws[0].count == 1 and draws[1].count == 1 and draws[2].count == 2)
    Swag.require(draws[1].offset + 16 == draws[2].offset and draws[0].offset == draws[1].offset + 3 * 16)
    let data = expect gpu.mapBuffer(draws[0].buffer)
    let args = cast([*] const u32, data.buffer + draws[1].offset)
    Swag.require(args[0] == 6 and args[2] == 0)
    Swag.require(args[4] == 256 * 6 and args[6] == 0 and args[8] == 44 * 6 and args[10] == 256 * 6)
    Swag.require(args[12] == 12 * 3 and args[13] == 10 and args[14] == 0 and args[15] == 0)

    // Each batch has a buffer the pass reads as storage, and keeps no copy in memory.
    let lineBatch = unwrap overlay.batches[lines.id - 1]
    let boxBatch  = unwrap overlay.batches[boxes.id - 1]
    Swag.require(lineBatch.uploaded and lineBatch.data.count == 0 and device.owns(lineBatch.buffer.id, .Buffer))
    Swag.require(device.stateOf(boxBatch.buffer.id) == .AnyRead)
    let lineBuffer = lineBatch.buffer.id

    // The next frame uploads only the arguments.
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.stats().bytes < firstBytes and lineBatch.buffer.id == lineBuffer)

    // A hidden batch is not drawn.
    overlay.showBatch(lines, false)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.stats().lines == 1 and overlay.stats().batches == 1)
    overlay.showBatch(lines, true)

    // A removed batch is not drawn, and its buffer is destroyed once no frame in flight reads it.
    overlay.removeBatch(lines)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.stats().lines == 1 and device.owns(lineBuffer, .Buffer))
    for 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    }

    Swag.require(not device.owns(lineBuffer, .Buffer) and overlay.dropping.count == 0)

    // Batches draw without a frame of records.
    overlay.clear()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.stats().solids == 10 and overlay.stats().lines == 0)
}
