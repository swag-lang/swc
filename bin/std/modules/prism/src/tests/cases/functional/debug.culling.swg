#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A block keeps the box around the anchors of its records, how far they reach on screen in
// pixels, and the largest scale of its shapes.
#test
{
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    writer.line({-1, 0, 2}, {3, 4, -5}, {1, 1, 1, 1}, 6)
    writer.line({0, -2, 0}, {0, 0, 0}, {1, 1, 1, 1})
    writer.rect({1, 1, 1}, 10, -20, 30, 40, {1, 1, 1, 1})
    writer.sphere({5, 0, 0}, 3, {1, 1, 1, 1})
    writer.shape(DebugDraw.Shape.Box, Matrix4x4.createScale({1, 2, 2}).multiplied(Matrix4x4.createTranslation({-4, 0, 1})), {1, 1, 1, 1})
    Swag.require(frame.blockCount() == 4)

    for i in frame.blockCount()
    {
        let block = frame.block(i)
        switch block.kind
        {
        case .Line:
            Swag.require(block.low.x == -1 and block.low.y == -2 and block.low.z == -5)
            Swag.require(block.high.x == 3 and block.high.y == 4 and block.high.z == 2)
            Swag.require(block.pixels == 4 and block.reach == 0)

        case .Rect:
            Swag.require(block.low.x == 1 and block.high.z == 1 and block.pixels == 10 + 20 + 30 + 40)

        case .Wire:
            if block.shape == DebugDraw.Shape.Sphere.id
            {
                Swag.require(block.low.x == 5 and
                             block.high.x == 5 and
                             Math.isEqualEpsilon(block.reach, Math.sqrt(27.0_f32), 1e-4))
            }
            else
            {
                Swag.require(block.low.x == -4 and block.low.z == 1 and block.reach == 3)
            }

        default:
            Swag.require(false)
        }
    }
}

// Shape ranges carry the radius of each shape, which the culling grows the boxes of shapes by.
#test
{
    var packing: DebugDraw.ShapePacking
    for ref geometry in DebugDraw.builtinShapes()
    {
        packing.add(geometry)
    }

    Swag.require(Math.isEqualEpsilon(packing.ranges[DebugDraw.Shape.Box.id].radius, Math.sqrt(3.0_f32), 1e-5))
    Swag.require(Math.isEqualEpsilon(packing.ranges[DebugDraw.Shape.Sphere.id].radius, 1, 1e-5))
    Swag.require(Math.isEqualEpsilon(packing.ranges[DebugDraw.Shape.Cylinder.id].radius, Math.sqrt(2.0_f32), 1e-5))
    Swag.require(packing.ranges[DebugDraw.Shape.Plane.id].firstEdge == packing.ranges[DebugDraw.Shape.Disc.id].firstEdge + packing.ranges[DebugDraw.Shape.Disc.id].edgeCount)
}

// Blocks of boxes in the batch, enough for the overlay to cull them on the GPU rather than draw
// them directly, and the boxes that fill them: a box takes two records of a block.
const CulledBlocks = 8_u32
const CulledShapes = CulledBlocks * 128

// Renders one frame of `overlay` with a frame of a line and a batch of boxes, and returns the
// commands of its submissions.
func renderOnce(device: *RecordingDevice, overlay: *DebugDraw.Overlay)->Array!{Command}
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

    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var built: DebugDraw.Frame
    built.reset({})
    var writer = built.writer()
    for i in CulledShapes
    {
        writer.shape(DebugDraw.Shape.Box, Matrix4x4.createTranslation({cast(f32, i), 0, 0}), {1, 1, 1, 1})
    }

    discard overlay.addBatch(ref built)
    let frame = overlay.begin()
    writer = frame.writer()
    writer.line({0, 0, 0}, {0, 1, 0}, {1, 1, 1, 1})
    overlay.publish()

    let drawn:    IRenderOverlay     = overlay
    let overlays: [1] IRenderOverlay = [drawn]
    let first = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)

    var result: #returntype
    for i in first until device.submissions.count
    {
        result.add(device.submissions[i].commands.toSlice())
    }

    return result
}

// With culling, a compute pass writes the arguments of every block, a dispatch the frame and a
// dispatch a batch, into a buffer the draws then read as indirect arguments; the upload holds
// the bounds and no arguments.
#test
{
    var device: RecordingDevice
    let overlay = Memory.new!{DebugDraw.Overlay}()
    defer
    {
        let drawn: IRenderOverlay = overlay
        drawn.release(ref device)
        Memory.delete(overlay)
    }

    let commands = renderOnce(ref device, overlay)
    var dispatches, draws: u32
    var dispatchedBeforeDraw = true
    for command in commands
    {
        switch command.kind
        {
        case .Dispatch:
            Swag.require(command.groups[0] == 1)
            dispatchedBeforeDraw = dispatchedBeforeDraw and draws == 0
            dispatches += 1

        case .DrawIndirect:
            Swag.require(command.buffer.id == overlay.slots[0].culled.id or command.buffer.id == overlay.slots[1].culled.id)
            draws += 1

        default:
            break
        }
    }

    // The frame's line and the batch's blocks of boxes.
    Swag.require(dispatches == 2 and draws == 2 and dispatchedBeforeDraw)
    let culler = overlay.culler
    Swag.require(culler.dispatches.count == 2)
    Swag.require(culler.dispatches[0].count == 1 and culler.dispatches[0].first == 0)
    Swag.require(culler.dispatches[1].count == CulledBlocks and culler.dispatches[1].first == 1)
    Swag.require(culler.push.ranges == overlay.library.table.index and culler.push.shapes == DebugDraw.BuiltinShapes)
    let stats = overlay.stats()
    Swag.require(stats.lines == 1 and stats.wires == CulledShapes and stats.batches == 1)

    // The frame's block bounds sit in the upload: flags, shape and records, then its box.
    var slot: *DebugDraw.UploadSlot = ref overlay.slots[0]
    if not slot.buffer.isValid()
    {
        slot = ref overlay.slots[1]
    }

    let bounds = cast([*] const u32, slot.data.buffer + slot.boundsOffset())
    let box    = cast([*] const f32, bounds)
    Swag.require(bounds[0] == cast(u32, DebugDraw.RecordKind.Line) and bounds[2] == 1)
    Swag.require(box[4] == 0 and box[5] == 0 and box[9] == 1 and box[11] == 1.5)
}

// A device without compute pipelines draws every block, from arguments in the upload.
#test
{
    var device: RecordingDevice
    device.featureSet.compute = false
    let overlay = Memory.new!{DebugDraw.Overlay}()
    defer
    {
        let drawn: IRenderOverlay = overlay
        drawn.release(ref device)
        Memory.delete(overlay)
    }

    let commands = renderOnce(ref device, overlay)
    var draws: u32
    for command in commands
    {
        Swag.require(command.kind != .Dispatch)
        if command.kind == .DrawIndirect
        {
            Swag.require(command.buffer.id == overlay.slots[0].buffer.id or command.buffer.id == overlay.slots[1].buffer.id)
            draws += 1
        }
    }

    Swag.require(draws == 2 and not overlay.cullable and not overlay.culler.pipeline.isValid())
}
