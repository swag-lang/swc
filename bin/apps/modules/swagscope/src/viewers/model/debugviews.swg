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
scene, and the frame rate and the statistics of the debug drawing.

The first three do not move with the camera, so they are written once when the scene shows, each
into a retained batch of the overlay, and only shown or hidden after that. The wireframe draws
one shape a primitive of a placed mesh, registered with the overlay once. The statistics change
every frame: an emitter writes them, with the frame rate, on the render thread.
*/
struct DebugViews
{
    late overlay: *Prism.DebugDraw.Overlay     // Borrowed; it outlives the views or stops drawing first.

    statistics: StatisticsText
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

    // Draws through `overlay`, which writes the statistics of what it draws from now on.
    mtd attach(overlay: *Prism.DebugDraw.Overlay)
    {
        .overlay = overlay
        .statistics.overlay = overlay
        overlay.addEmitter(ref .statistics)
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
        .overlay.showBatch(.bounds, settings.boundsVisible)
        .overlay.showBatch(.normals, settings.normalsVisible)
        .overlay.showBatch(.wireframe, settings.wireframeVisible)
        .statistics.setVisible(settings.statisticsVisible, settings.frameRateVisible)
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

// Names of the statistics, as `Prism.DebugDraw.Stats` names its fields: a technical readout in the
// ASCII the debug font holds, not prose.
const StatisticsFormat = "lines    %\npoints   %\nrects    %\nglyphs   %\nwires    %\nsolids   %\nblocks   %\nbatches  %\ndropped  %\nbytes    %"

// Returns the lines that show `stats`, one statistic a line.
func statisticsText(stats: Prism.DebugDraw.Stats)->String
{
    return Format.toString(StatisticsFormat,
                           stats.lines,
                           stats.points,
                           stats.rects,
                           stats.glyphs,
                           stats.wires,
                           stats.solids,
                           stats.blocks,
                           stats.batches,
                           stats.dropped,
                           stats.bytes)
}

// Returns the line that shows a frame period of `period` milliseconds, as frames per second and
// milliseconds a frame.
func frameRateText(period: f32)->String
{
    let rate = period > 0 ? 1000 / period : 0
    return Format.toString("fps      %{f1}\nms       %{f1}", rate, period)
}

/*
Writes the frame rate and the statistics of an overlay in the bottom left corner of the view, as
an emitter of that overlay: the frame rate first, then what the last frame drawn held, read while
the next one is declared.

The frame rate is measured where the frames are declared, on the render thread, between one call
and the next, and smoothed over the last frames, so it reads what the view really draws.
*/
#[Swag.NoCopy]
struct StatisticsText
{
    late overlay: *Prism.DebugDraw.Overlay

    mutex:      Swag.Mutex
    statistics: bool     // Whether the statistics are shown.
    frameRate:  bool     // Whether the frame rate is shown.

    // Owned by the render thread.
    clock:  Time.Stopwatch
    period: f32     // Smoothed milliseconds between two frames, zero before the second one.
}

impl StatisticsText
{
    // Pixels between the text and the edges of the view.
    const Margin = 12_f32

    // Share of a new frame period in the smoothed one.
    const Smoothing = 0.1_f32

    // How the statistics look: light mono text on a dark translucent box.
    const Style: Prism.DebugDraw.TextStyle = {size: 13, color: {0.92, 0.92, 0.92, 1}, background: {0, 0, 0, 0.6}, padding: 6, vertical: .Bottom}

    // Shows or hides the statistics and the frame rate, from the next frame on.
    mtd setVisible(statistics, frameRate: bool)
    {
        Sync.scopedLock(ref .mutex)
        .statistics = statistics
        .frameRate  = frameRate
    }

    // Reports whether the next frames show the statistics.
    mtd showsStatistics()->bool
    {
        Sync.scopedLock(ref .mutex)
        return .statistics
    }

    // Reports whether the next frames show the frame rate.
    mtd showsFrameRate()->bool
    {
        Sync.scopedLock(ref .mutex)
        return .frameRate
    }

    // Takes `elapsed` milliseconds between two frames into the smoothed period.
    mtd addPeriod(elapsed: f32)
    {
        .period = .period > 0 ? .period + (elapsed - .period) * Smoothing : elapsed
    }
}

impl Prism.DebugDraw.IEmitter for StatisticsText
{
    mtd impl emit(context: *const Prism.OverlayContext, writer: *Prism.DebugDraw.Writer)
    {
        if .clock.isRunning()
        {
            .addPeriod(cast(f32, .clock.elapsedMicroseconds()) / 1000)
        }

        .clock.restart()

        var text: String
        if .showsFrameRate()
        {
            text += frameRateText(.period)
        }

        if .showsStatistics()
        {
            if text.count
            {
                text += "\n"
            }

            text += statisticsText(.overlay.stats())
        }

        if text.count
        {
            writer.screenText(Margin, cast(f32, context.height) - Margin, text, Style)
        }
    }
}
