#global internal
#global namespace Viewers.Model

using Core, Core.Math

// A mesh where the scene draws it: the mesh, and its transform to world space.
struct Placement
{
    mesh:      u32
    transform: Matrix4x4
}

// Returns every placement of a mesh that a root reaches through visible nodes, as the renderer
// draws them: one per node, or one per instance of a node that has instances.
func placements(scene: *const Prism.Scene)->Array!{Placement}
{
    var result: #returntype

    func visit(scene: *const Prism.Scene, result: *Array!{Placement}, index: u32, parent: Matrix4x4)
    {
        let node = ref scene.nodes[index]
        if not node.visible
        {
            return
        }

        let world = node.localTransform().multiplied(parent)
        if node.mesh != Prism.NoMesh
        {
            if node.instances.isEmpty()
            {
                result.add(Placement{node.mesh, world})
            }

            for instance in node.instances
            {
                result.add(Placement{node.mesh, instance.toMatrix4x4().multiplied(world)})
            }
        }

        for child in node.children
        {
            visit(scene, result, child, world)
        }
    }

    for root in scene.roots
    {
        visit(scene, ref result, root, Matrix4x4.createIdentity())
    }

    return result
}

// What the batches of the inspection drawings hold.
struct DebugCounts
{
    boxes:        u64     // Boxes of the bounds, the scene's included.
    normals:      u64     // Lines of the normals.
    normalStride: u64     // One vertex normal drawn out of this many.
    wires:        u64     // Shapes of the wireframe.
    shapes:       u64     // Shapes registered for the wireframe, one a primitive of a placed mesh.
    dropped:      u64     // Records the budgets refused.
}

/*
The inspection drawings of the 3D model viewer: the bounds, the normals and the wireframe of the
scene, plus the optional debug display.

The first three do not move with the camera, so they are written once when the scene shows, each
into a retained batch of the overlay, and only shown or hidden after that. The wireframe draws
one shape a primitive of a placed mesh, registered with the overlay once. The debug display emits
the labels of the states the view is in, and its logs.
*/
struct DebugViews
{
    late overlay: *Prism.DebugDraw.Overlay     // Borrowed; it outlives the views or stops drawing first.

    display:    DebugDisplay
    bounds:     Prism.DebugDraw.Batch
    normals:    Prism.DebugDraw.Batch
    wireframe:  Prism.DebugDraw.Batch
    shapes:     Array!{Prism.DebugDraw.Shape}     // Registered for the scene shown.
    counts:     DebugCounts
}

impl DebugViews
{
    // Most vertex normals drawn: a denser mesh draws one vertex out of several, spread over it.
    const MaxNormals = 1_u32 << 16

    // Length of a normal line, in radii of the scene.
    const NormalLength = 0.04_f32

    // Display colors, opacity in W.
    const BoundsColor:    Vector4 = {1, 0.72, 0.2, 0.9}         // A placed mesh.
    const SceneColor:     Vector4 = {0.95, 0.95, 0.95, 0.9}     // The whole scene.
    const NormalColor:    Vector4 = {0.35, 0.7, 1, 0.9}
    const WireframeColor: Vector4 = {0.85, 0.85, 0.85, 0.7}

    // Draws through `overlay` and adds the debug display emitter.
    mtd attach(overlay: *Prism.DebugDraw.Overlay)
    {
        .overlay = overlay
        overlay.addEmitter(ref .display)
    }

    // Writes the batches of `scene`, whose radius is `radius`, in place of those of the scene
    // shown before, and shows those `settings` asks for.
    mtd build(scene: *const Prism.Scene, radius: f32, settings: ViewerSettings)
    {
        .release()
        let placed = placements(scene)
        var frame: Prism.DebugDraw.Frame
        .writeBounds(ref frame, scene, placed)
        .bounds = .overlay.addBatch(ref frame)
        .writeNormals(ref frame, scene, placed, radius)
        .normals = .overlay.addBatch(ref frame)
        .writeWireframe(ref frame, scene, placed)
        .wireframe = .overlay.addBatch(ref frame)
        .show(settings)
    }

    // Removes the batches and the shapes of the scene shown.
    mtd release()
    {
        if not .bounds.id
        {
            return
        }

        .overlay.removeBatch(.bounds)
        .overlay.removeBatch(.normals)
        .overlay.removeBatch(.wireframe)
        for shape in .shapes
        {
            .overlay.releaseShape(shape)
        }

        .bounds    = {}
        .normals   = {}
        .wireframe = {}
        .shapes.clear()
        .counts = {}
    }

    // Shows or hides each drawing as `settings` asks, from the next frame on.
    mtd show(settings: ViewerSettings)
    {
        .overlay.showBatch(.bounds, settings.shows(.Bounds))
        .overlay.showBatch(.normals, settings.shows(.Normals))
        .overlay.showBatch(.wireframe, settings.shows(.Wireframe))
        .display.setVisible(settings)
    }
}

private impl DebugViews
{
    // Writes the box of each placement, then the box of the whole scene.
    mtd writeBounds(frame: *Prism.DebugDraw.Frame, scene: *const Prism.Scene, placed: Array!{Placement})
    {
        frame.reset({})
        var writer = frame.writer()
        var whole: Prism.Bounds
        for placement in placed
        {
            let bounds = scene.meshes[placement.mesh].bounds().transformed(placement.transform)
            writer.box(bounds, BoundsColor)
            whole.add(bounds)
        }

        writer.box(whole, SceneColor, width: 2)
        .counts.boxes   = whole.isEmpty() ? 0 : placed.count + 1
        .counts.dropped += frame.droppedCount()
    }

    // Writes a line `NormalLength` radii long along the normal of the vertices, at most
    // `MaxNormals` of them: one out of every so many vertices of the scene, in order.
    mtd writeNormals(frame: *Prism.DebugDraw.Frame, scene: *const Prism.Scene, placed: Array!{Placement}, radius: f32)
    {
        var total: u64
        for placement in placed
        {
            for primitive in scene.meshes[placement.mesh].primitives where primitive.normals.count == primitive.positions.count
            {
                total += primitive.normals.count
            }
        }

        let stride = Math.max((total + MaxNormals - 1) / MaxNormals, 1)
        let length = Math.max(radius, 1e-3) * NormalLength
        frame.reset({maxRecords: MaxNormals})
        var writer = frame.writer()
        var vertex: u64
        for placement in placed
        {
            // Normals follow the inverse transpose, which keeps them across a scale that differs by axis.
            let normalTransform = placement.transform.inverted().transposed()
            for primitive in scene.meshes[placement.mesh].primitives where primitive.normals.count == primitive.positions.count
            {
                for normal, i in primitive.normals
                {
                    vertex += 1
                    if (vertex - 1) % stride
                    {
                        continue
                    }

                    let base      = placement.transform.transformPoint(primitive.positions[i])
                    let direction = normalTransform.transformDirection(normal).normalizedOrZero()
                    writer.line(base, base + direction * length, NormalColor)
                }
            }
        }

        .counts.normals      = frame.recordCount()
        .counts.normalStride = stride
        .counts.dropped      += frame.droppedCount()
    }

    // Writes each primitive of each placement as a wire shape, registering the primitives of a
    // mesh the first time it is placed.
    mtd writeWireframe(frame: *Prism.DebugDraw.Frame, scene: *const Prism.Scene, placed: Array!{Placement})
    {
        const NotRegistered = Swag.U32.Max
        var firstShape: Array!{u32}
        firstShape.resize(scene.meshes.count)
        for ref first in firstShape
        {
            deref first = NotRegistered
        }

        frame.reset({})
        var writer = frame.writer()
        for placement in placed
        {
            let mesh = ref scene.meshes[placement.mesh]
            if firstShape[placement.mesh] == NotRegistered
            {
                firstShape[placement.mesh] = cast(u32, .shapes.count)
                for primitive in mesh.primitives
                {
                    .shapes.add(.overlay.registerShape(primitive.positions.toSlice(), primitive.indices.toSlice()))
                }
            }

            let first = firstShape[placement.mesh]
            for i in mesh.primitives.count
            {
                writer.shape(.shapes[first + i], placement.transform, WireframeColor, .Wire)
            }
        }

        .counts.wires   = frame.recordCount() / 2
        .counts.shapes  = .shapes.count
        .counts.dropped += frame.droppedCount()
    }
}
