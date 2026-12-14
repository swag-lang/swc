#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Returns shape `index` of a block of shapes.
func instanceOf(block: *const DebugDraw.Block, index: u32)->DebugDraw.Instance
{
    var result: #returntype
    Memory.copy(ref result, ref block.records[index * 2], #sizeof(DebugDraw.Instance))
    return result
}

// The built-in shapes hold the edges and faces their constants describe.
#test
{
    let shapes = DebugDraw.builtinShapes()
    Swag.require(shapes.count == DebugDraw.BuiltinShapes)

    let box = shapes[DebugDraw.Shape.Box.id]
    Swag.require(box.edges.count == 12 * 2 and box.triangles.count == 12 * 3)
    for point in box.triangles
    {
        Swag.require(Math.abs(point.x) == 1 and Math.abs(point.y) == 1 and Math.abs(point.z) == 1)
    }

    let sphere = shapes[DebugDraw.Shape.Sphere.id]
    Swag.require(sphere.edges.count == 3 * DebugDraw.WireSegments * 2)
    for point in sphere.triangles
    {
        Swag.require(Math.isEqualEpsilon(point.length(), 1, 1e-5))
    }

    // The half sphere stays above its base; the tube leaves its rims to the half spheres.
    for point in shapes[DebugDraw.Shape.Hemisphere.id].triangles
    {
        Swag.require(point.y >= -1e-6)
    }

    Swag.require(shapes[DebugDraw.Shape.Tube.id].edges.count == 4 * 2)
    Swag.require(shapes[DebugDraw.Shape.Cylinder.id].edges.count == (2 * DebugDraw.WireSegments + 4) * 2)
    Swag.require(shapes[DebugDraw.Shape.Cone.id].edges.count == (DebugDraw.WireSegments + 4) * 2)
    Swag.require(shapes[DebugDraw.Shape.Disc.id].triangles.count == DebugDraw.SolidSegments * 3)
    Swag.require(shapes[DebugDraw.Shape.Plane.id].edges.count == 4 * 2 and shapes[DebugDraw.Shape.Plane.id].triangles.count == 2 * 3)
}

// A registered mesh draws its outline and creases: a box of split faces draws twelve edges, and
// faces with no area or an index out of range are skipped.
#test
{
    var positions: Array!{Vector3}
    var indices:   Array!{u32}
    for face in 6
    {
        // Four corners a face, as an exporter splits them for their normals.
        let axis      = face / 2
        let sign: f32 = (face & 1) ? 1 : -1
        let base      = cast(u32, positions.count)
        for corner in 4
        {
            var point: [3] f32
            point[axis] = sign
            point[(axis + 1) % 3] = (corner & 1) ? 1.0 : -1.0
            point[(axis + 2) % 3] = (corner & 2) ? 1.0 : -1.0
            positions.add(Vector3{point[0], point[1], point[2]})
        }

        let quad: [6] u32 = [base, base + 1, base + 3, base, base + 3, base + 2]
        indices.add(quad)
    }

    let invalid: [6] u32 = [0, 0, 1, 0, 1, 99]
    indices.add(invalid)

    var geometry: DebugDraw.ShapeGeometry
    DebugDraw.buildMesh(ref geometry, positions.toSlice(), indices.toSlice())
    Swag.require(geometry.triangles.count == 12 * 3 and geometry.edges.count == 12 * 2)
    for i in 12
    {
        let a = geometry.edges[i * 2]
        let b = geometry.edges[i * 2 + 1]
        Swag.require(Math.isEqualEpsilon((b - a).length(), 2, 1e-5))
    }

    // An open quad keeps its outline, its diagonal left out.
    let quad:    [4] Vector3 = [{0, 0, 0}, {1, 0, 0}, {1, 0, 1}, {0, 0, 1}]
    let corners: [6] u32     = [0, 1, 2, 0, 2, 3]
    var open:    DebugDraw.ShapeGeometry
    DebugDraw.buildMesh(ref open, quad, corners)
    Swag.require(open.edges.count == 4 * 2)
}

// A shape is one instance of two records, in a block of its own shape: its transform in rows,
// its color, and its edge width. Both modes write the faces, faint, and the edges.
#test
{
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    let place  = Matrix4x4.createTranslation({1, 2, 3})
    writer.shape(DebugDraw.Shape.Box, place, {1, 0, 0, 1}, .Both, 3)
    writer.sphere({0, 0, 0}, 2, {0, 1, 0, 1}, .Solid)
    Swag.require(frame.blockCount() == 3 and frame.recordCount() == 6)

    var wire, solid, sphere: u32
    for i in frame.blockCount()
    {
        let block    = frame.block(i)
        let instance = instanceOf(block, 0)
        Swag.require(block.used == 2)
        if block.shape == DebugDraw.Shape.Sphere.id
        {
            sphere += 1
            Swag.require(block.kind == .Solid and instance.rows[0].x == 2 and instance.rows[1].y == 2)
            continue
        }

        Swag.require(instance.rows[0].w == 1 and instance.rows[1].w == 2 and instance.rows[2].w == 3)
        if block.kind == .Wire
        {
            wire += 1
            Swag.require(instance.color == DebugDraw.packColor({1, 0, 0, 1}) and instance.width == 3)
        }
        else
        {
            solid += 1
            Swag.require(instance.color == DebugDraw.packColor({1, 0, 0, DebugDraw.BothFaceAlpha}))
        }
    }

    Swag.require(wire == 1 and solid == 1 and sphere == 1)
}

// The shapes placed on a segment map their axis onto it; a capsule is a tube and two half
// spheres, and a block of one shape holds half as many shapes as records.
#test
{
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    writer.cylinder({0, 0, 0}, {0, 0, 4}, 1, {1, 1, 1, 1})
    writer.cone({0, 0, 0}, {4, 0, 0}, 2, {1, 1, 1, 1})
    writer.capsule({0, 0, 0}, {0, 6, 0}, 1, {1, 1, 1, 1})
    Swag.require(frame.blockCount() == 4 and frame.recordCount() == 5 * 2)
    for i in frame.blockCount()
    {
        let block    = frame.block(i)
        let instance = instanceOf(block, 0)
        let local    = Vector4{0, 1, 0, 1}
        let top      = Vector3{instance.rows[0].dot(local), instance.rows[1].dot(local), instance.rows[2].dot(local)}
        switch block.shape
        {
        case DebugDraw.Shape.Cylinder.id:   Swag.require(top.isEqualEpsilon({0, 0, 4}, 1e-5))
        case DebugDraw.Shape.Cone.id:       Swag.require(top.isEqualEpsilon({4, 0, 0}, 1e-5))
        case DebugDraw.Shape.Tube.id:       Swag.require(top.isEqualEpsilon({0, 6, 0}, 1e-5))
        case DebugDraw.Shape.Hemisphere.id: Swag.require(block.used == 4)
        default: Swag.require(false)
        }
    }

    frame.reset({maxRecords: DebugDraw.BlockRecords})
    writer = frame.writer()
    for 200
    {
        writer.shape(DebugDraw.Shape.Plane, Matrix4x4.createIdentity(), {1, 1, 1, 1})
    }

    // One block holds 128 shapes; the other 72 are dropped, two records each.
    Swag.require(frame.blockCount() == 1 and
                 frame.recordCount() == DebugDraw.BlockRecords and
                 frame.droppedCount() == 72 * 2)
}

// Writers on several threads add shapes without losing one.
#test
{
    const Jobs   = 8_u32
    const Shapes = 5000_u32
    var frame: DebugDraw.Frame
    frame.reset({})
    var jobs: Threading.TaskGraph
    for job in Jobs
    {
        let target = ref frame
        discard jobs.add(func|target, job|(_)
        {
            var writer = target.writer()
            for i in Shapes
            {
                let x = cast(f32, job * Shapes + i)
                writer.shape(DebugDraw.Shape.Box, Matrix4x4.createTranslation({x, 0, 0}), {1, 1, 1, 1})
            }
        })
    }

    expect jobs.run()
    Swag.require(frame.recordCount() == Jobs * Shapes * 2 and frame.droppedCount() == 0)

    var seen: Array!{bool}
    seen.resize(Jobs * Shapes)
    for i in frame.blockCount()
    {
        let block = frame.block(i)
        Swag.require(block.kind == .Wire and block.shape == DebugDraw.Shape.Box.id)
        for j in block.used / 2
        {
            let instance = instanceOf(block, j)
            let index    = cast(u32, instance.rows[0].w)
            Swag.require(not seen[index])
            seen[index] = true
        }
    }
}

// The overlay draws each block of shapes as one draw of its shape, an instance a shape: faces
// first, then edges. A registered mesh joins the shape buffer, read as storage by the pass, and
// the buffer it replaces is destroyed once no frame in flight reads it. Culling is off, so the
// upload holds the arguments.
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

    let quad:  [4] Vector3 = [{0, 0, 0}, {1, 0, 0}, {1, 0, 1}, {0, 0, 1}]
    let faces: [6] u32     = [0, 1, 2, 0, 2, 3]
    let floor = overlay.registerShape(quad, faces)
    Swag.require(floor.id == DebugDraw.BuiltinShapes)

    let frame  = overlay.begin()
    var writer = frame.writer()
    for i in 300
    {
        writer.shape(DebugDraw.Shape.Box, Matrix4x4.createTranslation({cast(f32, i), 0, 0}), {1, 1, 1, 1}, .Both)
    }

    writer.shape(floor, Matrix4x4.createIdentity(), {1, 1, 1, 1}, .Solid)
    overlay.publish()

    let overlays: [1] IRenderOverlay = [drawn]
    let first = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let stats = overlay.stats()
    Swag.require(stats.wires == 300 and stats.solids == 301 and stats.blocks == 3 + 3 + 1)

    var draws: Array!{Command}
    for i in first until device.submissions.count
    {
        for command in device.submissions[i].commands where command.kind == .DrawIndirect
        {
            draws.add(command)
        }
    }

    // Solid boxes and the floor, in one group of four blocks; wire boxes, in a group of three
    // uploaded before them.
    Swag.require(draws.count == 2 and draws[0].count == 4 and draws[1].count == 3)
    let data = expect gpu.mapBuffer(draws[0].buffer)
    let args = cast([*] const u32, data.buffer + draws[0].offset)
    let half = DebugDraw.BlockRecords / 2
    var boxes, floors: u32
    for i in 4
    {
        let draw = args + i * 4
        if draw[0] == 12 * 3
        {
            boxes += draw[1]
            Swag.require(draw[2] == 0)
        }
        else
        {
            floors += draw[1]
            Swag.require(draw[0] == 2 * 3)
        }

        Swag.require(draw[3] == (3 + i) * half)
    }

    Swag.require(boxes == 300 and floors == 1)
    let wires = cast([*] const u32, data.buffer + draws[1].offset)
    var wired = 0_u32
    for i in 3
    {
        let draw = wires + i * 4
        Swag.require(draw[0] == 12 * 6 and draw[2] == 0 and draw[3] == i * half)
        wired += draw[1]
    }

    Swag.require(wired == 300)

    // The pass reads the shape buffer, whose descriptors the draws of shapes name in their push
    // constants. Their pipelines exist once a frame drew, and declaring where they read the
    // indices makes the next frame record every index its draws use.
    let shapes = overlay.library.buffer
    Swag.require(device.owns(shapes.id, .Buffer) and device.stateOf(shapes.id) == .AnyRead)
    let shapeSlots: [2] RecordedSlot = [{kind: .Buffer, offset: cast(u32, #offsetof(DebugDraw.DrawPush.edges))},
                                        {kind: .Buffer, offset: cast(u32, #offsetof(DebugDraw.DrawPush.vertices))}]
    for kind in [cast(u32, DebugDraw.RecordKind.Wire), cast(u32, DebugDraw.RecordKind.Solid)]
    {
        for depth in 3
        {
            device.declareSlots(overlay.drawer.pipelines[kind * 3 + depth], shapeSlots)
        }
    }

    device.descriptorUses.clear()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.library.buffer.id == shapes.id)
    var named = 0_u32
    for use in device.descriptorUses where use.kind == .Buffer
    {
        if use.index == overlay.library.edges.index or use.index == overlay.library.vertices.index
        {
            named += 1
        }
    }

    Swag.require(named >= 4)

    // A released mesh draws nothing: its range is emptied in place.
    let writes = device.bufferWrites.count
    overlay.releaseShape(floor)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.library.buffer.id == shapes.id and overlay.library.ranges[floor.id].isEmpty())
    Swag.require(device.bufferWrites.count == writes + 1 and device.bufferWrites[writes].size == DebugDraw.ShapeBuffer.RangeBytes)
}

// Returns a flat square of `side` by `side` cells, two triangles a cell.
func floorMesh(side: u32)->{positions: Array!{Vector3}, indices: Array!{u32}}
{
    var result: #returntype
    for z in side + 1
    {
        for x in side + 1
        {
            result.positions.add(Vector3{cast(f32, x), 0, cast(f32, z)})
        }
    }

    for z in side
    {
        for x in side
        {
            let corner        = z * (side + 1) + x
            let cell: [6] u32 = [corner, corner + 1, corner + side + 2, corner, corner + side + 2, corner + side + 1]
            result.indices.add(cell)
        }
    }

    return result
}

// Meshes registered after the shape buffer was written go after the others, in place: a small
// mesh after a large one uploads its own bytes, not the buffer again. Past the room the buffer
// keeps, every shape goes to a new buffer, the old one destroyed once no frame in flight reads it.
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

    let frame  = overlay.begin()
    var writer = frame.writer()
    writer.line({0, 0, 0}, {0, 1, 0}, {1, 1, 1, 1})
    overlay.publish()
    let overlays: [1] IRenderOverlay = [drawn]

    // Returns the bytes of device memory written into the shape buffer by one frame.
    func shapeWrites(device: *RecordingDevice, overlay: *DebugDraw.Overlay, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, overlays: [..] const IRenderOverlay)->u64
    {
        let first = device.bufferWrites.count
        expect renderer.render(world, camera, target, {0, 0, 0, 1}, overlays)
        var result = 0_u64
        for i in first until device.bufferWrites.count where device.bufferWrites[i].buffer == overlay.library.buffer.id
        {
            result += device.bufferWrites[i].size
        }

        return result
    }

    // The built-in shapes, then a large mesh: it does not fit, and both go to a new buffer.
    discard shapeWrites(ref device, overlay, ref renderer, ref world, camera, target, overlays)
    let builtins = overlay.library.buffer
    let {positions: largePositions, indices: largeIndices} = floorMesh(64)
    let large    = overlay.registerShape(largePositions.toSlice(), largeIndices.toSlice())
    Swag.require(shapeWrites(ref device, overlay, ref renderer, ref world, camera, target, overlays) == 0)
    let library = overlay.library.buffer
    Swag.require(library.id != builtins.id and overlay.retired.count == 1)
    Swag.require(overlay.library.ranges[large.id].vertexCount == 64 * 64 * 2 * 3)
    let largeBytes = device.bufferDescs[library.id - 1].size

    // Small meshes after it upload their edges, faces and ranges alone, into the same buffer.
    let {positions: smallPositions, indices: smallIndices} = floorMesh(1)
    let small      = overlay.registerShape(smallPositions.toSlice(), smallIndices.toSlice())
    let smallBytes = 4 * 2 * #sizeof(Vector4) + 2 * 3 * #sizeof(Vector4) + DebugDraw.ShapeBuffer.RangeBytes
    let written    = shapeWrites(ref device, overlay, ref renderer, ref world, camera, target, overlays)
    Console.printf("debug shapes: a mesh of 2 triangles after one of % uploads % bytes into a buffer of % bytes\n", 64 * 64 * 2, written, largeBytes)
    Swag.require(overlay.library.buffer.id == library.id and written == smallBytes)

    // The faces of the small mesh land after those of the large one.
    let range    = overlay.library.ranges[small.id]
    let contents = device.contents[library.id - 1].toSlice()
    let faces    = cast([*] const Vector4, contents.buffer + overlay.library.vertexStart())
    Swag.require(range.firstVertex == overlay.library.ranges[large.id].firstVertex + 64 * 64 * 2 * 3 and range.vertexCount == 2 * 3)
    for i in 6
    {
        let point = faces[range.firstVertex + i]
        Swag.require(point.y == 0 and point.x <= 1 and point.z <= 1 and point.w == 1)
    }

    // Two more small meshes and a release, still in place.
    discard overlay.registerShape(smallPositions.toSlice(), smallIndices.toSlice())
    discard overlay.registerShape(smallPositions.toSlice(), smallIndices.toSlice())
    overlay.releaseShape(small)
    Swag.require(shapeWrites(ref device, overlay, ref renderer, ref world, camera, target, overlays) == 2 * (smallBytes - DebugDraw.ShapeBuffer.RangeBytes) + 3 * DebugDraw.ShapeBuffer.RangeBytes)
    Swag.require(overlay.library.buffer.id == library.id and overlay.library.ranges[small.id].isEmpty())

    // A second large mesh does not fit: every live shape goes to a new buffer, the released one
    // left out, and the buffers replaced are destroyed once no frame in flight reads them.
    discard overlay.registerShape(largePositions.toSlice(), largeIndices.toSlice())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.library.buffer.id != library.id and overlay.library.ranges[small.id].isEmpty())
    Swag.require(overlay.library.vertexCount == overlay.library.ranges[large.id].firstVertex + 2 * 64 * 64 * 2 * 3 + 2 * 2 * 3)
    for 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    }

    Swag.require(not device.owns(library.id, .Buffer) and
                 not device.owns(builtins.id, .Buffer) and
                 overlay.retired.count == 0)
}
