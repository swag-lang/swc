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
func placements(scene: *const Prism.Scene, limit = Swag.U64.Max)->Array!{Placement}
{
    var result: #returntype

    func visit(scene: *const Prism.Scene, result: *Array!{Placement}, index: u32, parent: Matrix4x4, limit: u64)
    {
        let node = ref scene.nodes[index]
        if result.count >= limit or not node.visible or Swag.isCancelled()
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
                if result.count >= limit or Swag.isCancelled()
                {
                    return
                }

                result.add(Placement{node.mesh, instance.toMatrix4x4().multiplied(world)})
            }
        }

        for child in node.children
        {
            visit(scene, result, child, world, limit)
        }
    }

    for root in scene.roots
    {
        if result.count >= limit
        {
            break
        }

        visit(scene, ref result, root, Matrix4x4.createIdentity(), limit)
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
scene.

The first three do not move with the camera, so they are written once when the scene shows, each
into a retained batch of the overlay, and only shown or hidden after that. The wireframe draws
one shape a primitive of a placed mesh, registered with the overlay once.
*/
struct DebugViews
{
    late overlay: *Prism.DebugDraw.Overlay     // Borrowed; it outlives the views or stops drawing first.
    late wires:   *Prism.DebugDraw.Overlay     // Borrowed, holds the wireframe alone so that one pane of a split view can draw it.

    bounds:    Prism.DebugDraw.Batch
    normals:   Prism.DebugDraw.Batch
    wireframe: Prism.DebugDraw.Batch
    shapes:    Array!{Prism.DebugDraw.Shape}     // Registered for the scene shown.
    counts:    DebugCounts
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

    // Display color under a wireframe with no surface: dark in every theme, as its edges are light.
    const WireframeGround: Vector4 = {0.09, 0.1, 0.11, 1}

    // Draws through `overlay`, and the wireframe through `wires`.
    mtd attach(overlay, wires: *Prism.DebugDraw.Overlay)
        where .overlay keeps overlay
        where .wires keeps wires
    {
        .overlay = overlay
        .wires   = wires
    }

    // Writes the batches of `scene`, whose radius is `radius`, in place of those of the scene
    // shown before, and shows those `settings` asks for.
    mtd build(scene: *const Prism.Scene, radius: f32, settings: ViewerSettings)
        where ends .shapes
    {
        .release()
        // Diagnostic overlays should not expand millions of foliage transforms
        // before the first frame. The actual scene still owns every placement.
        const MaxPlacements = 65536_u64
        var placed = placements(scene, MaxPlacements + 1)
        if placed.count > MaxPlacements
        {
            placed.removeBack()
            .counts.dropped += 1
        }
        var frame: Prism.DebugDraw.Frame
        .writeBounds(ref frame, scene, placed)
        .bounds = .overlay.addBatch(ref frame, settings.isOn(.Bounds))
        .writeNormals(ref frame, scene, placed, radius)
        .normals = .overlay.addBatch(ref frame, settings.isOn(.Normals))
        .writeWireframe(ref frame, scene, placed)
        .wireframe = .wires.addBatch(ref frame, true)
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
        .wires.removeBatch(.wireframe)
        for shape in .shapes
        {
            .wires.releaseShape(shape)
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
        if not .bounds.id
        {
            return
        }

        .overlay.showBatch(.bounds, settings.isOn(.Bounds))
        .overlay.showBatch(.normals, settings.isOn(.Normals))
    }
}

private impl DebugViews
{
    // Writes the box of each placement, then the box of the whole scene.
    mtd writeBounds(frame: *Prism.DebugDraw.Frame, scene: *const Prism.Scene, placed: Array!{Placement})
    {
        frame.reset({})
        var writer = frame.writer()
        var whole:    Prism.Bounds
        var boxes:    Array!{Prism.Bounds}
        var measured: Array!{bool}
        boxes.resize(scene.meshes.count)
        measured.resize(scene.meshes.count)
        for placement in placed
        {
            if Swag.isCancelled()
            {
                return
            }

            if not measured[placement.mesh]
            {
                boxes[placement.mesh]    = scene.meshes[placement.mesh].bounds()
                measured[placement.mesh] = true
            }

            let bounds = boxes[placement.mesh].transformed(placement.transform)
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
            if Swag.isCancelled()
            {
                return
            }

            for primitive in scene.meshes[placement.mesh].primitives where primitive.normals.count == primitive.positions.count
            {
                total += primitive.normals.count
            }
        }

        let stride = Math.max((total + MaxNormals - 1) / MaxNormals, 1)
        let length = Math.max(radius, 1e-3) * NormalLength
        frame.reset({maxRecords: MaxNormals})
        .counts.normalStride = stride
        if not total
        {
            return
        }

        var writer = frame.writer()
        var nextNormal: u64
        for placement in placed
        {
            if Swag.isCancelled()
            {
                return
            }

            // Normals follow the inverse transpose, which keeps them across a scale that differs by axis.
            let normalTransform = placement.transform.inverted().transposed()
            for primitive in scene.meshes[placement.mesh].primitives where primitive.normals.count == primitive.positions.count
            {
                while nextNormal < primitive.normals.count
                {
                    let base      = placement.transform.transformPoint(primitive.positions[nextNormal])
                    let direction = normalTransform.transformDirection(primitive.normals[nextNormal]).normalizedOrZero()
                    writer.line(base, base + direction * length, NormalColor)
                    nextNormal += stride
                }

                nextNormal -= primitive.normals.count
            }
        }

        .counts.normals = frame.recordCount()
        .counts.dropped += frame.droppedCount()
    }

    // Writes the available geometry of each placement as wire shapes. A deferred primitive has
    // no vertices for this overlay, so leave it out while registering the mesh.
    mtd writeWireframe(frame: *Prism.DebugDraw.Frame, scene: *const Prism.Scene, placed: Array!{Placement})
    {
        const NotRegistered = Swag.U64.Max
        var firstShape, endShape: Array!{u64}
        firstShape.resize(scene.meshes.count)
        endShape.resize(scene.meshes.count)
        for ref first in firstShape
        {
            deref first = NotRegistered
        }

        frame.reset({})
        var writer = frame.writer()
        for placement in placed
        {
            if Swag.isCancelled()
            {
                return
            }

            if firstShape[placement.mesh] == NotRegistered
            {
                firstShape[placement.mesh] = .shapes.count
                for primitive in scene.meshes[placement.mesh].primitives where primitive.positions.count and primitive.indices.count >= 3
                {
                    .shapes.add(.wires.registerShape(primitive.positions.toSlice(), primitive.indices.toSlice()))
                }

                endShape[placement.mesh] = .shapes.count
            }

            for i in firstShape[placement.mesh] until endShape[placement.mesh]
            {
                writer.shape(.shapes[i], placement.transform, WireframeColor, .Wire)
            }
        }

        .counts.wires   = frame.recordCount() / 2
        .counts.shapes  = .shapes.count
        .counts.dropped += frame.droppedCount()
    }
}
