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

    // A batch added hidden waits to be shown.
    let hidden = overlay.addBatch(ref frame, visible: false)
    Swag.require(not (unwrap overlay.batches[hidden.id - 1]).visible)
    overlay.removeBatch(hidden)

    // An empty frame makes an empty batch; removing and showing ignore unknown batches.
    var empty: DebugDraw.Frame
    empty.reset({})
    let none = overlay.addBatch(ref empty)
    Swag.require(none.id == 3 and (unwrap overlay.batches[2]).blockCount() == 0)
    overlay.removeBatch({7})
    overlay.showBatch({0}, false)
    overlay.removeBatch(none)
    Swag.require(overlay.batches[2] == null and overlay.removed.count == 2)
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

// Placing a batch sends the rows of its transform after its block styles, and nothing else: its
// records stay in the buffer they were uploaded to. Its draws and its culling name where the rows
// lie; a batch left where it was written names none, and the frame never does.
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

    // Nine blocks of lines, enough for the culling pass.
    const Blocks = 9_u32
    var built: DebugDraw.Frame
    built.reset({})
    var writer = built.writer()
    for i in Blocks * DebugDraw.BlockRecords
    {
        writer.line({0, 0, 0}, {cast(f32, i), 0, 0}, {1, 1, 1, 1})
    }

    let batch = overlay.addBatch(ref built)
    let frame = overlay.begin()
    writer = frame.writer()
    writer.line({0, 0, 0}, {0, 1, 0}, {1, 1, 1, 1})
    overlay.publish()

    let overlays: [1] IRenderOverlay = [drawn]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let retained = unwrap overlay.batches[batch.id - 1]
    let buffer   = retained.buffer
    Swag.require(retained.blockCount() == Blocks and
                 overlay.drawer.sources[1].placement == 0 and
                 overlay.culler.dispatches[1].placement == 0)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let steady = overlay.stats().bytes

    // A move writes the 48 bytes of the rows, after the block styles.
    let writes = device.bufferWrites.count
    overlay.placeBatch(batch, Matrix4x4.createTranslation({2, 5, -1}))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(retained.buffer.id == buffer.id and overlay.stats().bytes == steady + DebugDraw.RetainedBatch.PlacementBytes)
    Swag.require(device.bufferWrites.count == writes + 1)
    let write = device.bufferWrites[writes]
    Swag.require(write.buffer == buffer.id and
                 write.size == DebugDraw.RetainedBatch.PlacementBytes and
                 write.offset == DebugDraw.RetainedBatch.placementOffset(Blocks))
    let rows = cast([*] const f32, device.contents[buffer.id - 1].toSlice().buffer + write.offset)
    Swag.require(rows[0] == 1 and
                 rows[3] == 2 and
                 rows[5] == 1 and
                 rows[7] == 5 and
                 rows[10] == 1 and
                 rows[11] == -1)

    // The draws and the culling of the batch read the rows from the entry after its last style;
    // the frame's records stay where they were written.
    Swag.require(overlay.drawer.sources[0].placement == 0 and overlay.drawer.sources[1].placement == Blocks)
    Swag.require(overlay.culler.dispatches[0].placement == 0 and overlay.culler.dispatches[1].placement == Blocks)
    Swag.require(overlay.culler.dispatches[1].styles == retained.styles.index)

    // A batch that does not move writes nothing more; placed back, it names no rows.
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(device.bufferWrites.count == writes + 1 and overlay.stats().bytes == steady)
    overlay.placeBatch(batch, Matrix4x4.createIdentity())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.drawer.sources[1].placement == 0 and overlay.culler.dispatches[1].placement == 0)

    // A batch placed before its upload carries its rows in it.
    var other: DebugDraw.Frame
    other.reset({})
    writer = other.writer()
    writer.point({0, 0, 0}, {1, 1, 1, 1})
    let pending = overlay.addBatch(ref other)
    overlay.placeBatch(pending, Matrix4x4.createTranslation({0, 0, 3}))
    let before = device.bufferWrites.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let pendingBatch = unwrap overlay.batches[pending.id - 1]
    let pendingRows  = cast([*] const f32, device.contents[pendingBatch.buffer.id - 1].toSlice().buffer + DebugDraw.RetainedBatch.placementOffset(1))
    Swag.require(device.bufferWrites.count == before and
                 pendingRows[11] == 3 and
                 overlay.drawer.sources[2].placement == 1)
}
