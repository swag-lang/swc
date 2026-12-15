#global public
#global namespace DebugDraw

using Core, Core.Math

// Writes debug geometry that follows the camera, such as a grid, each frame an overlay draws.
//
// `emit` runs on the thread that owns the device, while the overlay declares its passes, and
// writes after what the producer published.
interface IEmitter
{
    // Writes the geometry of the frame seen from `context` with `writer`.
    mtd emit(context: *const OverlayContext, writer: *Writer)
}

/*
Draws large amounts of debug lines, points, shapes and text over a frame, as a
[[Prism.IRenderOverlay]].

A producer writes a frame from any thread, with as many writers as it has jobs, then publishes
it:

```swag
let frame  = overlay.begin()
var writer = frame.writer()
writer.box(bounds, {1, 0.8, 0.2, 1})
overlay.publish()
```

The overlay keeps three frames: the producer writes one while the device thread reads another,
and the last one published waits between them, so neither side waits for the other. A published
frame is drawn until the next one replaces it. [[Prism.DebugDraw.IEmitter]]s add the geometry
that follows the camera on the device thread, each frame drawn.

Shapes are instances: each is a transform and a color, which the shaders apply to the edges or
the faces of a [[Prism.DebugDraw.Shape]] stored once on the device. The built-in shapes are always
there; a mesh registered with [[Prism.DebugDraw.Overlay.registerShape]], such as a collision
mesh, joins them on the next frame drawn.

Text is laid out on the CPU into one record per glyph, and a rectangle behind it, all placed in
pixels from an anchor in the scene or on the view. Glyphs come from an atlas of multi-channel
distance fields that TrueType renders once from a small embedded font, so they stay sharp at
every size.

Geometry that does not change, such as the bounds of a static scene, goes into a
[[Prism.DebugDraw.Batch]]: written once, uploaded once, and drawn every frame until removed.

Each frame is copied into an upload buffer of its frame slot, block after block, grouped by kind
and depth mode, with the indirect arguments of its blocks and of the batches drawn. The shaders
pull the records from storage, six vertices a record or a shape once an instance, and each group
of a frame or a batch is one indirect draw over its blocks, in one pass of the render graph that
reads the buffers as storage and as indirect arguments. The overlay draws nothing on a device
without storage buffers and indirect draws.
*/
#[Swag.NoCopy, Swag.ReflectPublic]
struct Overlay
{
    mutex:     Swag.Mutex     // Guards the frame exchange, the budget, the emitters and the stats.
    frames:    [3] Frame
    writing:   u32  = 0     // Frame of the producer.
    published: u32  = 1     // Frame last published.
    reading:   u32  = 2     // Frame of the device thread.
    fresh:     bool         // Whether the published frame is newer than the one read.
    budget:    Budget
    emitters:  Array!{IEmitter}
    lastStats: Stats
    shapes:    Array!{maybe *ShapeGeometry}     // Registered shapes, from [[BuiltinShapes]]; null once released.
    shapesSeq: u32                              // Changes of the registered shapes.
    batches:   Array!{maybe *RetainedBatch}     // By identifier, from one; null once removed.
    removed:   Array!{*RetainedBatch}           // Batches removed since the last frame declared.
    culling:   bool = true                      // Whether blocks outside the view are skipped on the GPU.

    // Owned by the device thread.
    active:       Array!{IEmitter}     // Emitters of the frame being declared.
    slots:        [FrameRing.MaxFramesInFlight] UploadSlot
    drawer:       DrawRecorder
    screenDrawer: ScreenDrawRecorder
    culler:       CullRecorder
    cull:         bool     // Whether the frame being declared culls its blocks.
    font:         FontResources
    library:      ShapeBuffer
    retired:      Array!{ShapeBuffer}        // Shape buffers the frames in flight may still read.
    drawn:        Array!{*RetainedBatch}     // Batches of the frame being declared.
    dropping:     Array!{RetiredBatch}       // Removed batches the frames in flight may still read.
    layout:       PackedLayout               // Blocks of the frame being declared.
    created:      bool                       // Whether the pipelines were created.
    supported:    bool                       // Whether the device can draw them.
    cullable:     bool                       // Whether the device can run the culling pass.
}

impl Overlay
{
    mtd opDrop()
    {
        for shape in .shapes
        {
            Memory.delete(shape)
        }

        for batch in .batches
        {
            Memory.delete(batch)
        }

        for batch in .removed
        {
            Memory.delete(batch)
        }

        for retired in .dropping
        {
            Memory.delete(retired.batch)
        }
    }

    // Starts a new frame for the producer, empty, and returns it.
    //
    // The frame belongs to the producer until [[Prism.DebugDraw.Overlay.publish]].
    mtd begin()->*Frame
    {
        Sync.scopedLock(ref .mutex)
        let frame = ref .frames[.writing]
        frame.reset(.budget)
        return frame
    }

    // Hands the frame written since [[Prism.DebugDraw.Overlay.begin]] to the next frames drawn.
    //
    // Every writer of the frame must have finished.
    mtd publish()
    {
        Sync.scopedLock(ref .mutex)
        swap(ref .writing, ref .published)
        .fresh = true
    }

    // Publishes an empty frame: only the emitters draw.
    mtd clear()
    {
        discard .begin()
        .publish()
    }

    // Changes the budget of the frames begun from now on.
    mtd setBudget(budget: Budget)
    {
        Sync.scopedLock(ref .mutex)
        .budget = budget
    }

    // Adds an emitter, which must live until it is removed or the overlay is released.
    mtd addEmitter(emitter: IEmitter)
    {
        Sync.scopedLock(ref .mutex)
        .emitters.add(emitter)
    }

    // Removes an emitter added before.
    mtd removeEmitter(emitter: IEmitter)
    {
        Sync.scopedLock(ref .mutex)
        for i in .emitters.count
        {
            if .emitters[i] == emitter
            {
                .emitters.removeAtOrdered(i)
                return
            }
        }
    }

    // Registers a mesh to draw as a [[Prism.DebugDraw.Shape]], from its triangles: `indices`,
    // three a face, into `positions`.
    //
    // Its edges are its outline and its creases: faces that lie in one plane draw no edge between
    // them. The mesh is copied, and drawn from the next frame on. Any thread may register.
    mtd registerShape(positions: [..] const Vector3, indices: [..] const u32)->Shape
    {
        let geometry = Memory.new!{ShapeGeometry}()
        buildMesh(geometry, positions, indices)
        Sync.scopedLock(ref .mutex)
        .shapes.add(geometry)
        .shapesSeq += 1
        return {BuiltinShapes + cast(u32, .shapes.count - 1)}
    }

    // Forgets a shape registered before: instances of it draw nothing from the next frame on.
    //
    // The identifier of a released shape is never given again.
    mtd releaseShape(shape: Shape)
    {
        Sync.scopedLock(ref .mutex)
        if shape.id < BuiltinShapes or shape.id - BuiltinShapes >= .shapes.count
        {
            return
        }

        let index = shape.id - BuiltinShapes
        Memory.delete(.shapes[index])
        .shapes[index] = null
        .shapesSeq     += 1
    }

    // Copies the records of `frame` into a batch drawn every frame from the next one on, until it
    // is removed, and returns it; a batch added hidden waits for
    // [[Prism.DebugDraw.Overlay.showBatch]].
    //
    // Every writer of `frame` must have finished; the frame stays the caller's, and may be reset
    // and written again. Any thread may add a batch.
    mtd addBatch(frame: *const Frame, visible: bool = true)->Batch
    {
        let batch  = Memory.new!{RetainedBatch}()
        let blocks = cast(u64, frame.blockCount())
        batch.visible = visible
        batch.stats   = frameStats(frame)
        if blocks
        {
            batch.data.resize(RetainedBatch.byteCount(blocks))
            let data = unwrap batch.data.buffer
            batch.stats.bytes = packFrame(frame, ref batch.layout, data, data + RetainedBatch.stylesOffset(blocks), data + RetainedBatch.boundsOffset(blocks))
        }

        Sync.scopedLock(ref .mutex)
        .batches.add(batch)
        return {cast(u32, .batches.count)}
    }

    // Removes a batch: it is not drawn from the next frame on.
    mtd removeBatch(batch: Batch)
    {
        Sync.scopedLock(ref .mutex)
        if batch.id == 0 or batch.id > .batches.count
        {
            return
        }

        let retained = .batches[batch.id - 1]
        if retained
        {
            .removed.add(retained)
            .batches[batch.id - 1] = null
        }
    }

    // Shows or hides a batch, from the next frame on; a hidden batch keeps its device memory.
    mtd showBatch(batch: Batch, visible: bool)
    {
        Sync.scopedLock(ref .mutex)
        if batch.id == 0 or batch.id > .batches.count
        {
            return
        }

        let retained = .batches[batch.id - 1]
        if retained
        {
            retained.visible = visible
        }
    }

    // Places a batch in the scene by `transform`, from the next frame on.
    //
    // The records the batch holds in the scene move with it, those placed on the view do not. A
    // move writes none of the records again: only the transform reaches the device. A batch
    // starts where it was written, as the identity places it.
    mtd placeBatch(batch: Batch, transform: Matrix4x4)
    {
        Sync.scopedLock(ref .mutex)
        if batch.id == 0 or batch.id > .batches.count
        {
            return
        }

        let retained = .batches[batch.id - 1]
        if retained
        {
            for k in 3
            {
                retained.rows[k] = {transform.m[0, k], transform.m[1, k], transform.m[2, k], transform.m[3, k]}
            }

            retained.moved = true
        }
    }

    // Turns the culling of blocks on the GPU on or off, from the next frame on; it is on unless
    // turned off, on a device with compute pipelines.
    mtd setCulling(enabled: bool)
    {
        Sync.scopedLock(ref .mutex)
        .culling = enabled
    }

    // Returns what the last frame drawn held.
    mtd stats()->Stats
    {
        Sync.scopedLock(ref .mutex)
        return .lastStats
    }
}

impl IRenderOverlay for Overlay
{
    mtd impl declare(device: IDevice, context: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let budget = .takeFrame(context.frameIndex)
        let frame  = ref .frames[.reading]
        if not frame.capacity
        {
            frame.reset(budget)
        }

        frame.rewind()
        var writer = frame.writer()
        for emitter in .active
        {
            emitter.emit(context, ref writer)
        }

        var stats = frameStats(frame)
        stats.batches = cast(u32, .drawn.count)
        var argBlocks = frame.blockCount()
        for batch in .drawn
        {
            stats.add(batch.stats)
            argBlocks += batch.blockCount()
        }

        defer
        {
            Sync.scopedLock(ref .mutex)
            .lastStats = stats
        }

        if not .created
        {
            try .createPipelines(device, context)
        }

        .retireBatches(device, context)
        if not .supported or not argBlocks
        {
            return
        }

        stats.bytes += try .updateShapes(device, context)
        for batch in .drawn
        {
            stats.bytes += try batch.upload(device)
        }

        let blocks = frame.blockCount()
        let slot   = ref .slots[context.frameSlot]

        // A compute dispatch and a separate indirect-argument buffer cost more than testing a
        // handful of blocks directly, and consume another bindless buffer descriptor per slot.
        // Keep GPU culling for overlays large enough to benefit from it.
        let cull = .cull and .cullable and argBlocks >= 8
        try slot.reserve(device, blocks, cull ? 0 : argBlocks)
        stats.bytes += packFrame(frame, ref .layout, slot.data.buffer, slot.data.buffer + slot.stylesOffset(), slot.data.buffer + slot.boundsOffset())

        // The frame draws first in each group, then the batches in the order they were added.
        // Without the culling pass, the arguments are written here and every block is drawn.
        let args   = slot.data.buffer + slot.argsOffset()
        let ranges = .library.ranges.toSlice()
        .drawer.sources.clear()
        .culler.dispatches.clear()
        .drawer.sources.add(DrawSource{slot.records.index, slot.styles.index, .layout.groups, 0, 0})
        .culler.dispatches.add(CullDispatch{slot.bounds.index, blocks, 0, slot.styles.index, 0})
        var screenBlocks = .layout.screenBlockCount()
        if not cull
        {
            writeArgs(ref .layout, ranges, args)
        }

        var base = blocks
        for batch in .drawn where batch.blockCount()
        {
            screenBlocks += batch.layout.screenBlockCount()
            .drawer.sources.add(DrawSource{batch.records.index, batch.styles.index, batch.layout.groups, base, batch.placement()})
            .culler.dispatches.add(CullDispatch{batch.bounds.index, batch.blockCount(), base, batch.styles.index, batch.placement()})
            if not cull
            {
                writeArgs(ref batch.layout, ranges, args + cast(u64, base) * UploadSlot.StyleBytes)
            }

            base += batch.blockCount()
        }

        if cull
        {
            try slot.reserveCulled(device, argBlocks)
        }
        else
        {
            stats.bytes += cast(u64, argBlocks) * UploadSlot.StyleBytes
        }

        try slot.flush(device, blocks, cull ? 0 : argBlocks)

        let clip = clipDepth(context)
        with ref .drawer
        {
            .buffer              = cull ? slot.culled : slot.buffer
            .argsOffset          = cull ? 0 : slot.argsOffset()
            .push.viewProjection = context.viewProjection
            .push.eye            = {context.eye.x, context.eye.y, context.eye.z, clip}
            .push.viewport       = {cast(f32, context.width), cast(f32, context.height), 1, 1 / Math.max(context.exposure, 1e-6)}
            .push.edges          = me.library.edges.index
            .push.vertices       = me.library.vertices.index
            .push.glyphs         = me.font.glyphs.index
            .push.atlas          = me.font.atlas.index
            .push.sampler        = me.font.sampler.index
        }

        let buffer = graph.importBuffer("debug draw", slot.buffer)
        let shapes = graph.importBuffer("debug shapes", .library.buffer)
        var stored: Array!{OverlayBuffer}
        for batch in .drawn where batch.buffer.isValid()
        {
            stored.add(graph.importBuffer("debug batch", batch.buffer))
        }

        // The culling pass reads the bounds of every block and writes the arguments the draws read.
        var output: OverlayBuffer
        if cull
        {
            output = graph.importBuffer("debug draw arguments", slot.culled)
            with ref .culler
            {
                .push.viewProjection = context.viewProjection
                .push.viewport       = {cast(f32, context.width), cast(f32, context.height), clip, 0}
                .push.ranges         = me.library.table.index
                .push.args           = slot.culledTable.index
                .push.shapes         = cast(u32, me.library.ranges.count)
            }

            let pass = graph.addCompute("debug draw culling", ref .culler)
            graph.use(pass, buffer, .StorageRead)
            graph.use(pass, shapes, .StorageRead)
            for one in stored
            {
                graph.use(pass, one, .StorageRead)
            }

            graph.use(pass, output, .StorageWrite)
        }

        let arguments = cull ? output : buffer
        if screenBlocks < argBlocks
        {
            let pass = graph.addDraw("debug draw", ref .drawer)
            useDrawBuffers(graph, pass, buffer, arguments, shapes, stored.toSlice())
        }

        if screenBlocks
        {
            .screenDrawer.draw       = ref .drawer
            .screenDrawer.outputSize = {cast(f32, context.outputWidth), cast(f32, context.outputHeight)}
            let pass = graph.addScreenDraw("debug draw screen", ref .screenDrawer)
            useDrawBuffers(graph, pass, buffer, arguments, shapes, stored.toSlice())
        }
    }

    mtd impl release(device: IDevice)
    {
        for pipeline in .drawer.pipelines
        {
            device.destroyPipeline(pipeline)
        }

        if .culler.pipeline.isValid()
        {
            device.destroyPipeline(.culler.pipeline)
            .culler.pipeline = {}
        }

        for ref slot in .slots
        {
            slot.release(device)
        }

        .font.release(device)
        .library.release(device)
        for ref retired in .retired
        {
            retired.release(device)
        }

        .retired.clear()

        // Batches live on the device: releasing the overlay forgets them.
        for i in .batches.count
        {
            let batch = .batches[i]
            if batch
            {
                batch.release(device)
                Memory.delete(batch)
                .batches[i] = null
            }
        }

        for batch in .removed
        {
            Memory.delete(batch)
        }

        for retired in .dropping
        {
            retired.batch.release(device)
            Memory.delete(retired.batch)
        }

        .removed.clear()
        .dropping.clear()
        .drawn.clear()
        for i in SceneGroupCount
        {
            .drawer.pipelines[i] = {}
        }

        .created = false
    }
}

// Pipelines of one kind of record, by how they test depth.
#[Swag.NoDoc]
enum DepthPipeline: u8
{
    Test       // Kept where nearer than the scene.
    Front      // Kept everywhere.
    Hidden     // Kept where the scene is nearer, dimmed.
}

// The push constants of the debug draw shaders.
#[Swag.NoDoc]
struct DrawPush
{
    viewProjection: Matrix4x4
    eye:            Vector4     // Camera position, view depth where segments are clipped.
    viewport:       Vector4     // Width, height, alpha scale, color scale for the target.
    records:        u32         // Buffer descriptor of the records.
    styles:         u32         // Buffer descriptor of the block styles.
    edges:          u32         // Buffer descriptor of the edges of the shapes.
    vertices:       u32         // Buffer descriptor of the faces of the shapes.
    glyphs:         u32         // Buffer descriptor of the glyph table.
    atlas:          u32         // Texture descriptor of the font atlas.
    sampler:        u32         // Sampler descriptor of the font atlas.
    placement:      u32         // Block style entry where the rows of a batch's transform start, zero for none.
}

#assert(#sizeof(DrawPush) == 128)

// A run of blocks of one kind and depth mode, drawn by one indirect draw.
#[Swag.NoDoc]
struct DrawGroup
{
    start: u32     // First block, in upload order.
    count: u32     // Blocks.
}

// Depth modes and depth pipelines, in the order of their values.
#[Swag.NoDoc]
const DepthModes: [3] DepthMode = [.Test, .Front, .Xray]
#[Swag.NoDoc]
const DepthPipelines: [3] DepthPipeline = [.Test, .Front, .Hidden]

// Kinds of record, and groups of the blocks: by kind, then by depth mode.
#[Swag.NoDoc]
const KindCount = 6_u32
#[Swag.NoDoc]
const SceneGroupCount = KindCount * 3
#[Swag.NoDoc]
const GroupCount = SceneGroupCount + KindCount

// Kinds in the order they draw: faces first, under the lines and points, then rectangles, and
// glyphs last, over the backgrounds of text.
#[Swag.NoDoc]
const DrawOrder: [KindCount] RecordKind = [.Solid, .Line, .Wire, .Point, .Rect, .Glyph]

// Alpha of what the scene hides, drawn in the x-ray depth mode.
#[Swag.NoDoc]
const HiddenAlpha: f32 = 0.3

// The push constants of the culling shader.
#[Swag.NoDoc]
struct CullPush
{
    viewProjection: Matrix4x4
    viewport:       Vector4     // Width, height, view depth where segments are clipped, unused.
    bounds:         u32         // Buffer descriptor of the block bounds.
    ranges:         u32         // Buffer descriptor of the shape ranges.
    args:           u32         // Buffer descriptor of the arguments written.
    count:          u32         // Blocks.
    first:          u32         // First argument written.
    shapes:         u32         // Shape ranges.
    styles:         u32         // Buffer descriptor of the block styles.
    placement:      u32         // Block style entry where the rows of a batch's transform start, zero for none.
}

#assert(#sizeof(CullPush) == 112)

// The blocks of a frame or a batch the culling pass writes the arguments of.
#[Swag.NoDoc]
struct CullDispatch
{
    bounds:    u32     // Buffer descriptor of their bounds.
    count:     u32
    first:     u32     // First argument.
    styles:    u32     // Buffer descriptor of their block styles.
    placement: u32     // Block style entry of the transform that places them, zero for none.
}

// Invocations of the culling shader in a group.
#[Swag.NoDoc]
const CullGroupSize = 64_u32

// Records the culling pass: a dispatch a frame or a batch, an invocation a block.
#[Swag.NoDoc]
struct CullRecorder
{
    pipeline:   PipelineHandle
    dispatches: Array!{CullDispatch}
    push:       CullPush
}

impl IOverlayRecorder for CullRecorder
{
    mtd impl record(commands: *CommandList)
    {
        commands.setPipeline(.pipeline)
        for dispatch in .dispatches where dispatch.count
        {
            var push = .push
            push.bounds    = dispatch.bounds
            push.count     = dispatch.count
            push.first     = dispatch.first
            push.styles    = dispatch.styles
            push.placement = dispatch.placement
            commands.setPushConstants(push)
            commands.dispatch((dispatch.count + CullGroupSize - 1) / CullGroupSize)
        }
    }
}

// Records and block styles drawn from, as storage descriptors, with their groups of blocks,
// where their indirect arguments start in the upload buffer, in entries, and where the transform
// of a batch lies among its styles.
#[Swag.NoDoc]
struct DrawSource
{
    records:   u32
    styles:    u32
    groups:    [GroupCount] DrawGroup
    argsBase:  u32
    placement: u32     // Block style entry of the transform that places them, zero for none.
}

// Records the draws of a frame of debug geometry: what it reads was written by `declare`.
#[Swag.NoDoc]
struct DrawRecorder
{
    pipelines:  [SceneGroupCount] PipelineHandle     // By kind, then by depth pipeline.
    sources:    Array!{DrawSource}     // The frame, then the batches drawn.
    buffer:     BufferHandle
    argsOffset: u64
    push:       DrawPush
}

impl IOverlayRecorder for DrawRecorder
{
    mtd impl record(commands: *CommandList)
    {
        for drawn in DrawOrder
        {
            let kind = cast(u32, drawn)
            for depth in 3
            {
                for source in .sources
                {
                    let group = source.groups[kind * 3 + depth]
                    if not group.count
                    {
                        continue
                    }

                    // X-ray draws what the scene hides first, dimmed, then the rest as tested.
                    switch DepthModes[depth]
                    {
                    case .Test:
                        .draw(commands, kind, .Test, source, group, 1)

                    case .Front:
                        .draw(commands, kind, .Front, source, group, 1)

                    case .Xray:
                        .draw(commands, kind, .Hidden, source, group, HiddenAlpha)
                        .draw(commands, kind, .Test, source, group, 1)
                    }
                }
            }
        }
    }
}

#[Swag.NoDoc]
struct ScreenDrawRecorder
{
    draw:       maybe *const DrawRecorder
    outputSize: Vector2
}

impl IOverlayRecorder for ScreenDrawRecorder
{
    mtd impl record(commands: *CommandList)
    {
        let draws = unwrap .draw
        for drawn in DrawOrder
        {
            let kind = cast(u32, drawn)
            for source in draws.sources
            {
                let group = source.groups[SceneGroupCount + kind]
                if group.count
                {
                    draws.draw(commands, kind, .Front, source, group, 1, outputSize: .outputSize)
                }
            }
        }
    }
}

private impl DrawRecorder
{
    mtd const draw(commands: *CommandList, kind: u32, pipeline: DepthPipeline, source: DrawSource, group: DrawGroup, alpha: f32, outputSize: Vector2 = {})
    {
        var push = .push
        push.viewport.z = alpha
        if outputSize.x
        {
            push.viewport = {outputSize.x, outputSize.y, alpha, 1}
        }

        push.records   = source.records
        push.styles    = source.styles
        push.placement = source.placement
        commands.setPipeline(.pipelines[kind * 3 + cast(u32, pipeline)])
        commands.setPushConstants(push)
        commands.drawIndirect(.buffer, .argsOffset + cast(u64, source.argsBase + group.start) * UploadSlot.StyleBytes, group.count)
    }
}

private func useDrawBuffers(graph: *OverlayGraph, pass: OverlayPass, records, arguments, shapes: OverlayBuffer, batches: [..] const OverlayBuffer)
{
    graph.use(pass, records, .StorageRead)
    graph.use(pass, arguments, .IndirectArgument)
    graph.use(pass, shapes, .StorageRead)
    for batch in batches
    {
        graph.use(pass, batch, .StorageRead)
    }
}

// The upload buffer of one frame slot: records, block styles and indirect arguments.
#[Swag.NoDoc]
struct UploadSlot
{
    buffer:   BufferHandle
    data:     [..] u8 = []     // The buffer, mapped.
    capacity: u32              // Blocks of records the buffer holds.
    argCount: u32              // Indirect arguments the buffer holds, for the frame and the batches.
    records:  Descriptor       // The records, as storage.
    styles:   Descriptor       // The block styles, as storage.
    bounds:   Descriptor       // The block bounds, as storage.

    // The indirect arguments the culling pass writes, in device memory.
    culled:      BufferHandle
    culledTable: Descriptor     // As storage.
    culledCount: u32            // Indirect arguments it holds.
}

impl UploadSlot
{
    // Bytes of the records of one block.
    const BlockBytes = cast(u64, BlockRecords) * #sizeof(Record)

    // Bytes of the style and of the indirect arguments of one block.
    const StyleBytes = 16_u64

    // Bytes of the bounds of one block.
    const BoundsBytes = 48_u64

    // Offset of the block styles.
    mtd const stylesOffset()->u64 => cast(u64, .capacity) * BlockBytes

    // Offset of the block bounds, aligned for a storage descriptor after the styles.
    mtd const boundsOffset()->u64 => .stylesOffset() + alignStorage(cast(u64, .capacity) * StyleBytes)

    // Offset of the indirect arguments, aligned after the bounds.
    mtd const argsOffset()->u64 => .boundsOffset() + alignStorage(cast(u64, .capacity) * BoundsBytes)

    // Makes room for `blocks` blocks of records and `args` indirect arguments; the GPU has
    // finished with the slot.
    mtd reserve(device: IDevice, blocks, args: u32) fail
    {
        if .buffer.isValid() and blocks <= .capacity and args <= .argCount
        {
            return
        }

        func grow(count: u32)->u32
        {
            let result = Math.max(count, 16)
            return result + result / 2
        }

        let capacity = blocks > .capacity or not .capacity ? grow(blocks) : .capacity
        let argCount = args > .argCount or not .argCount ? grow(args) : .argCount
        .releaseUpload(device)
        .capacity = capacity
        .argCount = argCount
        let size = .argsOffset() + cast(u64, .argCount) * StyleBytes
        .buffer  = try device.createBuffer(BufferDesc{size: size, usage: .Storage | .Indirect, memory: .Upload}, [])
        .data    = try device.mapBuffer(.buffer)
        .records = try device.createBufferDescriptor(.buffer, 0, .stylesOffset())
        .styles  = try device.createBufferDescriptor(.buffer, .stylesOffset(), cast(u64, .capacity) * StyleBytes)
        .bounds  = try device.createBufferDescriptor(.buffer, .boundsOffset(), cast(u64, .capacity) * BoundsBytes)
    }

    // Makes room for `args` indirect arguments written by the culling pass; the GPU has finished
    // with the slot.
    mtd reserveCulled(device: IDevice, args: u32) fail
    {
        if args <= .culledCount
        {
            return
        }

        .releaseCulled(device)
        .culledCount = Math.max(args, 16)
        .culledCount += .culledCount / 2
        .culled      = try device.createBuffer(BufferDesc{size: cast(u64, .culledCount) * StyleBytes, usage: .Storage | .Indirect}, [])
        .culledTable = try device.createBufferDescriptor(.culled, 0, cast(u64, .culledCount) * StyleBytes)
    }

    // Makes the writes for `blocks` blocks of records and `args` indirect arguments visible to
    // the GPU.
    mtd flush(device: IDevice, blocks, args: u32) fail
    {
        if blocks
        {
            try device.flushBuffer(.buffer, 0, cast(u64, blocks) * BlockBytes)
            try device.flushBuffer(.buffer, .stylesOffset(), cast(u64, blocks) * StyleBytes)
            try device.flushBuffer(.buffer, .boundsOffset(), cast(u64, blocks) * BoundsBytes)
        }

        if args
        {
            try device.flushBuffer(.buffer, .argsOffset(), cast(u64, args) * StyleBytes)
        }
    }

    mtd release(device: IDevice)
    {
        .releaseUpload(device)
        .releaseCulled(device)
    }

    mtd releaseUpload(device: IDevice)
    {
        if not .buffer.isValid()
        {
            return
        }

        device.destroyDescriptor(.records)
        device.destroyDescriptor(.styles)
        device.destroyDescriptor(.bounds)
        device.destroyBuffer(.buffer)
        .buffer   = {}
        .data     = []
        .capacity = 0
        .argCount = 0
    }

    mtd releaseCulled(device: IDevice)
    {
        if not .culled.isValid()
        {
            return
        }

        device.destroyDescriptor(.culledTable)
        device.destroyBuffer(.culled)
        .culled      = {}
        .culledCount = 0
    }
}

private impl Overlay
{
    // Takes the frame last published when there is a new one, keeping its records while the
    // emitters write theirs, collects the emitters and the batches to draw with their transforms,
    // takes the batches removed, which frame `frameIndex` stops drawing, and returns the budget.
    mtd takeFrame(frameIndex: u64)->Budget
    {
        Sync.scopedLock(ref .mutex)
        if .fresh
        {
            swap(ref .reading, ref .published)
            .fresh = false
            .frames[.reading].keep()
        }

        .active.clear()
        .active.add(.emitters.toSlice())
        .drawn.clear()
        for batch in .batches where batch and batch.visible
        {
            .drawn.add(batch)
            if batch.moved
            {
                batch.placed  = batch.rows
                batch.shifted = false
                for k in 3
                {
                    batch.shifted = batch.shifted or batch.rows[k] != UnplacedRows[k]
                }

                batch.rewrite = true
                batch.moved   = false
            }
        }

        for batch in .removed
        {
            .dropping.add(RetiredBatch{batch, frameIndex})
        }

        .removed.clear()
        .cull = .culling
        return .budget
    }

    // Destroys the batches removed that no frame in flight reads any more.
    mtd retireBatches(device: IDevice, context: *const OverlayContext)
    {
        var i = .dropping.count
        while i
        {
            i -= 1
            if .dropping[i].frame + context.framesInFlight <= context.frameIndex
            {
                .dropping[i].batch.release(device)
                Memory.delete(.dropping[i].batch)
                .dropping.removeAt(i)
            }
        }
    }

    const Prelude    = #include("shaders/debug.glsl")
    const CullShader = #include("shaders/cull.comp")

    // Vertex and fragment shaders of each kind of record.
    const VertexShaders:   [KindCount] string = [#include("shaders/lines.vert"), #include("shaders/points.vert"), #include("shaders/rects.vert"), #include("shaders/glyphs.vert"), #include("shaders/wire.vert"), #include("shaders/solid.vert")]
    const FragmentShaders: [KindCount] string = [#include("shaders/lines.frag"), #include("shaders/points.frag"), #include("shaders/rects.frag"), #include("shaders/glyphs.frag"), #include("shaders/lines.frag"), #include("shaders/solid.frag")]

    // Creates the pipelines once, when the device can draw them, for the scene color of
    // `context`; screen draws, and a scene color of other samples, specialize them when drawn.
    mtd createPipelines(device: IDevice, context: *const OverlayContext) fail
    {
        .created = true
        let features = device.features()
        .supported = features.storageBuffers and features.indirect
        if not .supported
        {
            return
        }

        try .font.create(device)
        .cullable = features.compute
        if .cullable
        {
            .culler.pipeline = try device.createComputePipeline({shaders: {glslCompute: CullShader}, pushConstantBytes: cast(u32, #sizeof(CullPush))})
        }

        for kind in KindCount
        {
            var vertex   = String.from(cast(string, Prelude))
            var fragment = String.from(cast(string, Prelude))
            vertex   += VertexShaders[kind]
            fragment += FragmentShaders[kind]
            for depth in 3
            {
                var desc = PipelineDesc{shaders: {cast(string, vertex), cast(string, fragment)},
                                        cullMode: .None,
                                        depthWrite: false,
                                        depthCompare: .LessEqual,
                                        blend: .Alpha,
                                        attachments: context.sceneAttachments,
                                        pushConstantBytes: cast(u32, #sizeof(DrawPush))}
                switch DepthPipelines[depth]
                {
                case .Test:   break
                case .Front:  desc.depthTest = false
                case .Hidden: desc.depthCompare = .Greater
                }

                .drawer.pipelines[kind * 3 + depth] = try device.createPipeline(desc)
            }
        }
    }

    // Returns what `frame` holds, before its upload.
    func frameStats(frame: *const Frame)->Stats
    {
        var result: #returntype
        result.blocks  = frame.blockCount()
        result.dropped = frame.droppedCount()
        for i in result.blocks
        {
            let block = frame.block(i)
            switch block.kind
            {
            case .Line:  result.lines += block.used
            case .Point: result.points += block.used
            case .Rect:  result.rects += block.used
            case .Glyph: result.glyphs += block.used
            case .Wire:  result.wires += block.used / 2
            case .Solid: result.solids += block.used / 2
            }
        }

        return result
    }

    // Brings the shape buffer up to the registered shapes and returns the bytes uploaded.
    //
    // Shapes registered since are written after the others, and released ones emptied, in place;
    // when they do not fit, every shape is uploaded to a new buffer, and the previous one is kept
    // until no frame in flight reads it.
    mtd updateShapes(device: IDevice, context: *const OverlayContext)->u64 fail
    {
        var i = .retired.count
        while i
        {
            i -= 1
            if .retired[i].frame + context.framesInFlight <= context.frameIndex
            {
                .retired[i].release(device)
                .retired.removeAt(i)
            }
        }

        if .library.buffer.isValid() and .library.sequence == .shapesSequence()
        {
            return 0
        }

        var packing: ShapePacking
        if .gatherShapes(ref packing)
        {
            return try .library.append(device, ref packing)
        }

        var created = try ShapeBuffer.create(device, ref packing)
        swap(ref .library, ref created.buffer)
        if created.buffer.buffer.isValid()
        {
            created.buffer.frame = context.frameIndex
            .retired.add(#move created.buffer)
        }

        return created.bytes
    }

    // Returns the change of the registered shapes.
    mtd shapesSequence()->u32
    {
        Sync.scopedLock(ref .mutex)
        return .shapesSeq
    }

    // Gathers the shapes registered and released since the shape buffer was written, and returns
    // true when they fit in it; otherwise gathers every shape, built-in then registered.
    mtd gatherShapes(packing: *ShapePacking)->bool
    {
        Sync.scopedLock(ref .mutex)
        packing.sequence = .shapesSeq
        if .library.buffer.isValid()
        {
            let stored = cast(u32, .library.ranges.count)
            packing.edgeBase   = .library.edgeCount
            packing.vertexBase = .library.vertexCount
            for geometry, k in .shapes
            {
                let index = BuiltinShapes + cast(u32, k)
                if index >= stored
                {
                    if geometry
                    {
                        packing.add(geometry)
                    }
                    else
                    {
                        packing.ranges.add(ShapeRange{})
                    }
                }
                else if not geometry and not .library.ranges[index].isEmpty()
                {
                    packing.released.add(index)
                }
            }

            if .library.fits(packing)
            {
                return true
            }

            deref packing = ShapePacking{sequence: .shapesSeq}
        }

        for ref geometry in builtinShapes()
        {
            packing.add(geometry)
        }

        for geometry in .shapes
        {
            if geometry
            {
                packing.add(geometry)
            }
            else
            {
                packing.ranges.add(ShapeRange{})
            }
        }

        return false
    }

    // Returns the view depth where lines are clipped: half the near plane in perspective, none
    // in an orthographic projection, whose clip W is constant.
    func clipDepth(context: *const OverlayContext)->f32
    {
        let m = context.viewProjection.m
        let perspective = m[0, 3] != 0 or m[1, 3] != 0 or m[2, 3] != 0
        return perspective ? context.nearPlane * 0.5 : -Swag.F32.Max
    }
}

// Vertices drawn for each record.
#[Swag.NoDoc]
const RecordVertices = 6_u32

// The font atlas on the device: its texture, its sampler and its table of glyphs.
#[Swag.NoDoc]
struct FontResources
{
    texture:      TextureHandle
    samplerState: SamplerHandle
    table:        BufferHandle
    atlas:        Descriptor     // The atlas, sampled.
    sampler:      Descriptor     // Its sampler.
    glyphs:       Descriptor     // The glyph table, as storage.
}

impl FontResources
{
    // Uploads the debug font, when it was built.
    mtd create(device: IDevice) fail
    {
        let font = debugFont()
        if not font.ready or .texture.isValid()
        {
            return
        }

        // Each glyph: its corner and its size in the atlas, packed in 16 bits each, then its
        // edges from the pen.
        var table: [AtlasGlyphCount * 4] u32
        for glyph, i in font.glyphs
        {
            table[i * 4]     = cast(u32, glyph.x) | (cast(u32, glyph.y) << 16)
            table[i * 4 + 1] = cast(u32, glyph.width) | (cast(u32, glyph.height) << 16)
            table[i * 4 + 2] = cast #bit (u32, glyph.left)
            table[i * 4 + 3] = cast #bit (u32, glyph.top)
        }

        let bytes = Swag.makeSlice(cast(*const u8, ref table[0]), #sizeof(table))
        .table        = try device.createBuffer(BufferDesc{size: #sizeof(table), usage: .Storage}, bytes)
        .glyphs       = try device.createBufferDescriptor(.table, 0, 0)
        .texture      = try device.createTexture({width: font.width, height: font.height, format: .Rgba8, mipmaps: false}, font.pixels.toSlice())
        .atlas        = try device.createTextureDescriptor(.texture)
        .samplerState = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None})
        .sampler      = try device.createSamplerDescriptor(.samplerState)
    }

    mtd release(device: IDevice)
    {
        if .glyphs.isValid()
        {
            device.destroyDescriptor(.glyphs)
            device.destroyDescriptor(.atlas)
            device.destroyDescriptor(.sampler)
        }

        if .table.isValid()
        {
            device.destroyBuffer(.table)
        }

        if .texture.isValid()
        {
            device.destroyTexture(.texture)
        }

        if .samplerState.isValid()
        {
            device.destroySampler(.samplerState)
        }

        deref me = {}
    }
}

// Where the edges and faces of one shape lie in the shape buffer.
#[Swag.NoDoc]
struct ShapeRange
{
    firstEdge:   u32
    edgeCount:   u32
    firstVertex: u32
    vertexCount: u32     // Corners of its faces, three a triangle.
    radius:      f32     // Farthest point from its origin.
}

impl ShapeRange
{
    // Reports whether the range holds geometry.
    mtd const isEmpty()->bool => .edgeCount == 0 and .vertexCount == 0
}

// The edges and faces of shapes gathered for the device: every shape, or the shapes registered
// since the shape buffer was last written, placed after what it holds.
#[Swag.NoDoc]
struct ShapePacking
{
    ranges:     Array!{ShapeRange}     // By shape, from the first one the buffer does not hold.
    edges:      Array!{Vector4}        // Ends of the edges, two an edge.
    vertices:   Array!{Vector4}        // Corners of the faces, three a triangle.
    released:   Array!{u32}            // Shapes the buffer holds, released since.
    edgeBase:   u32                    // Ends of edges stored before `edges`.
    vertexBase: u32                    // Corners of faces stored before `vertices`.
    sequence:   u32                    // Change of the registered shapes gathered.
}

impl ShapePacking
{
    // Appends the edges and faces of `geometry`, as the next shape.
    mtd add(geometry: *const ShapeGeometry)
    {
        var radius: f32 = 0
        for point in geometry.edges
        {
            .edges.add(Vector4{point.x, point.y, point.z, 1})
            radius = Math.max(radius, point.length())
        }

        for point in geometry.triangles
        {
            .vertices.add(Vector4{point.x, point.y, point.z, 1})
            radius = Math.max(radius, point.length())
        }

        .ranges.add(ShapeRange{firstEdge: cast(u32, (.edgeBase + .edges.count - geometry.edges.count) / 2),
                               edgeCount: cast(u32, geometry.edges.count / 2),
                               firstVertex: cast(u32, .vertexBase + .vertices.count - geometry.triangles.count),
                               vertexCount: cast(u32, geometry.triangles.count),
                               radius: radius})
    }
}

// The shapes on the device: their edges, their faces, then where each shape lies in them, in one
// storage buffer of device memory. Each range is two `uvec4`: its first edge, edges, first vertex
// and vertices; then its radius.
//
// Each part keeps room past what it holds, so that shapes registered later are written in place
// after the others; a released shape keeps its room until the buffer is written again whole.
#[Swag.NoDoc]
struct ShapeBuffer
{
    buffer:         BufferHandle
    edges:          Descriptor             // The ends of the edges, as storage.
    vertices:       Descriptor             // The corners of the faces, as storage.
    table:          Descriptor             // The ranges, as storage.
    ranges:         Array!{ShapeRange}     // By shape.
    edgeCount:      u32                    // Ends of edges stored.
    vertexCount:    u32                    // Corners of faces stored.
    edgeCapacity:   u32
    vertexCapacity: u32
    rangeCapacity:  u32
    sequence:       u32     // Change of the registered shapes it holds.
    frame:          u64     // Frame it was replaced in.
}

impl ShapeBuffer
{
    // Bytes of one range in the table.
    const RangeBytes = 32_u64

    // Offsets of the faces and of the ranges.
    mtd const vertexStart()->u64 => alignStorage(cast(u64, .edgeCapacity) * #sizeof(Vector4))
    mtd const tableStart()->u64  => alignStorage(.vertexStart() + cast(u64, .vertexCapacity) * #sizeof(Vector4))

    // Reports whether the shapes of `packing` fit after those stored.
    mtd const fits(packing: *const ShapePacking)->bool
    {
        return .edgeCount + packing.edges.count <= .edgeCapacity and
               .vertexCount + packing.vertices.count <= .vertexCapacity and
               .ranges.count + packing.ranges.count <= .rangeCapacity
    }

    // Uploads every shape of `packing`, with room for half as many again; returns the buffer
    // and the bytes uploaded.
    func create(device: IDevice, packing: *ShapePacking)->{buffer: ShapeBuffer, bytes: u64} fail
    {
        func room(count: u64)->u32
        {
            let result = cast(u32, Math.max(count, 1))
            return result + result / 2
        }

        var result: #returntype
        let shapes = ref result.buffer
        shapes.edgeCapacity   = room(packing.edges.count)
        shapes.vertexCapacity = room(packing.vertices.count)
        shapes.rangeCapacity  = room(packing.ranges.count)

        // The upload stops at the last range; the room past it starts as zeros.
        let tableStart = shapes.tableStart()
        let tableBytes = cast(u64, shapes.rangeCapacity) * RangeBytes
        var bytes: Array!{u8}
        bytes.resize(tableStart + packing.ranges.count * RangeBytes)
        let target = unwrap bytes.buffer
        if packing.edges.count
        {
            Memory.copy(target, unwrap packing.edges.buffer, cast(u64, packing.edges.count) * #sizeof(Vector4))
        }

        if packing.vertices.count
        {
            Memory.copy(target + shapes.vertexStart(), unwrap packing.vertices.buffer, cast(u64, packing.vertices.count) * #sizeof(Vector4))
        }

        writeRanges(packing.ranges.toSlice(), target + tableStart)
        shapes.edgeCount   = cast(u32, packing.edges.count)
        shapes.vertexCount = cast(u32, packing.vertices.count)
        shapes.sequence    = packing.sequence
        shapes.ranges      = #move packing.ranges
        shapes.buffer      = try device.createBuffer(BufferDesc{size: tableStart + tableBytes, usage: .Storage}, bytes.toSlice())
        shapes.edges       = try device.createBufferDescriptor(shapes.buffer, 0, cast(u64, shapes.edgeCapacity) * #sizeof(Vector4))
        shapes.vertices    = try device.createBufferDescriptor(shapes.buffer, shapes.vertexStart(), cast(u64, shapes.vertexCapacity) * #sizeof(Vector4))
        shapes.table       = try device.createBufferDescriptor(shapes.buffer, tableStart, tableBytes)
        result.bytes       = bytes.count
        return result
    }

    // Writes the shapes of `packing` after those stored, and empties the ranges of the shapes it
    // released; they must fit. Returns the bytes written.
    mtd append(device: IDevice, packing: *ShapePacking)->u64 fail
    {
        var table: Array!{u8}
        table.resize(packing.ranges.count * RangeBytes)
        if table.count
        {
            writeRanges(packing.ranges.toSlice(), unwrap table.buffer)
        }

        var bytes = 0_u64
        bytes += try .write(device, cast(u64, .edgeCount) * #sizeof(Vector4), packing.edges.toSlice())
        bytes += try .write(device, .vertexStart() + cast(u64, .vertexCount) * #sizeof(Vector4), packing.vertices.toSlice())
        bytes += try .write(device, .tableStart() + cast(u64, .ranges.count) * RangeBytes, table.toSlice())

        let empty: [8] u32        = [0, 0, 0, 0, 0, 0, 0, 0]
        let zeros: [..] const u32 = empty
        for shape in packing.released
        {
            .ranges[shape] = {}
            bytes += try .write(device, .tableStart() + cast(u64, shape) * RangeBytes, zeros)
        }

        .edgeCount   += cast(u32, packing.edges.count)
        .vertexCount += cast(u32, packing.vertices.count)
        .sequence    = packing.sequence
        .ranges.add(packing.ranges.toSlice())
        return bytes
    }

    // Writes the bytes of `values` from byte `offset`, unless there are none, and returns their
    // size.
    mtd write!{T}(device: IDevice, offset: u64, values: [..] const T)->u64 fail
    {
        if not values.count
        {
            return 0
        }

        let bytes = Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))
        try device.writeBuffer(.buffer, offset, bytes)
        return bytes.count
    }

    // Writes `ranges` to `target`, in the layout of the table.
    func writeRanges(ranges: [..] const ShapeRange, target: [*] u8)
    {
        for range, i in ranges
        {
            let entry: [8] u32 = [range.firstEdge, range.edgeCount, range.firstVertex, range.vertexCount, cast #bit (u32, range.radius), 0, 0, 0]
            Memory.copy(target + i * RangeBytes, ref entry[0], RangeBytes)
        }
    }

    mtd release(device: IDevice)
    {
        if not .buffer.isValid()
        {
            return
        }

        device.destroyDescriptor(.edges)
        device.destroyDescriptor(.vertices)
        device.destroyDescriptor(.table)
        device.destroyBuffer(.buffer)
        deref me = {}
    }
}
