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
    created:      bool                       // Whether the device capabilities and font are ready.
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
        where .emitters keeps emitter
        where ends .emitters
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
        where ends .shapes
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
        where ends .batches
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
        where ends .removed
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

// Returns a stage of the debug draw shaders written in Swag.
private func debugShader(entry, name: string, source: [..] const u8)->string
{
    return kept(swagStage(entry, [SwagCommon, #run swagFile("debug.swg", #include("shaders/debug.swg")), swagFile(name, source)]))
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

        .retireBatches(device, context)
        if not argBlocks
        {
            return
        }

        if not .created
        {
            let features = device.features()
            .supported = features.storageBuffers and features.indirect
            .cullable  = features.compute
            if .supported
            {
                var font: FontResources
                defer #fail font.release(device)
                try font.create(device)
                .font = #move font
            }

            .created = true
        }

        if not .supported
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
            if not .culler.pipeline.isValid()
            {
                .culler.pipeline = try device.createComputePipeline({shaders: CullRecorder.Shaders, pushConstantBytes: cast(u32, #sizeof(Shading.CullPush))})
            }

            try slot.reserveCulled(device, argBlocks)
        }
        else
        {
            stats.bytes += cast(u64, argBlocks) * UploadSlot.StyleBytes
        }

        try .prepareDrawPipelines(device, context)
        try slot.flush(device, blocks, cull ? 0 : argBlocks)

        let clip = clipDepth(context)
        with ref .drawer
        {
            .buffer              = cull ? slot.culled : slot.buffer
            .argsOffset          = cull ? 0 : slot.argsOffset()
            .push.viewProjection = deref cast(*const Shading.Columns4x4, ref context.viewProjection)
            .push.eye            = [context.eye.x, context.eye.y, context.eye.z, clip]
            .push.viewport       = [cast(f32, context.width), cast(f32, context.height), 1, 1 / Math.max(context.exposure, 1e-6)]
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

        let storedSlice = stored.toSlice()

        // The culling pass reads the bounds of every block and writes the arguments the draws read.
        var output: OverlayBuffer
        if cull
        {
            output = graph.importBuffer("debug draw arguments", slot.culled)
            with ref .culler
            {
                .push.viewProjection = deref cast(*const Shading.Columns4x4, ref context.viewProjection)
                .push.viewport       = [cast(f32, context.width), cast(f32, context.height), clip, 0]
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
            useDrawBuffers(graph, pass, buffer, arguments, shapes, storedSlice)
        }

        if screenBlocks
        {
            .screenDrawer.draw       = ref .drawer
            .screenDrawer.outputSize = {cast(f32, context.outputWidth), cast(f32, context.outputHeight)}
            let pass = graph.addScreenDraw("debug draw screen", ref .screenDrawer)
            useDrawBuffers(graph, pass, buffer, arguments, shapes, storedSlice)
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

    const Prelude = #run shaderText(#include("shaders/debug.glsl"))

    // Vertex and fragment shaders of each kind of record.
    const DebugShaderNames: [6] string         = ["lines", "points", "rects", "glyphs", "wire", "solid"]
    const VertexShaders:    [KindCount] string = [#run shaderText(#include("shaders/lines.vert")), #run shaderText(#include("shaders/points.vert")), #run shaderText(#include("shaders/rects.vert")), #run shaderText(#include("shaders/glyphs.vert")), #run shaderText(#include("shaders/wire.vert")), #run shaderText(#include("shaders/solid.vert"))]
    const FragmentShaders:  [KindCount] string = [#run shaderText(#include("shaders/lines.frag")), #run shaderText(#include("shaders/points.frag")), #run shaderText(#include("shaders/rects.frag")), #run shaderText(#include("shaders/glyphs.frag")), #run shaderText(#include("shaders/lines.frag")), #run shaderText(#include("shaders/solid.frag"))]

    const SwagLines: [..] const u8 = #include("shaders/lines.swg")

    const VertexSwag: [KindCount] string = [
        #run debugShader("placeLine", "lines.swg", SwagLines),
        #run debugShader("placePoint", "points.swg", #include("shaders/points.swg")),
        #run debugShader("placeRect", "rects.swg", #include("shaders/rects.swg")),
        #run debugShader("placeGlyph", "glyphs.swg", #include("shaders/glyphs.swg")),
        #run debugShader("placeShapeEdge", "lines.swg", SwagLines),
        #run debugShader("placeShapeFace", "solid.swg", #include("shaders/solid.swg"))]
    const FragmentSwag: [KindCount] string = [
        #run debugShader("paintLine", "lines.swg", SwagLines),
        #run debugShader("paintPoint", "points.swg", #include("shaders/points.swg")),
        #run debugShader("paintRect", "rects.swg", #include("shaders/rects.swg")),
        #run debugShader("paintGlyph", "glyphs.swg", #include("shaders/glyphs.swg")),
        #run debugShader("paintLine", "lines.swg", SwagLines),
        #run debugShader("paintFace", "solid.swg", #include("shaders/solid.swg"))]

    // Creates the first pipeline for each kind and depth test the frame or its batches draw.
    // Screen draws share the front pipeline. X-ray draws use both hidden and tested pipelines.
    mtd prepareDrawPipelines(device: IDevice, context: *const OverlayContext) fail
    {
        var needed: [SceneGroupCount] bool
        for ref source in .drawer.sources
        {
            for kind in KindCount
            {
                let base   = kind * DepthModes.count
                let tested = base + cast(u32, DepthPipeline.Test)
                let front  = base + cast(u32, DepthPipeline.Front)
                let hidden = base + cast(u32, DepthPipeline.Hidden)
                let xray   = source.groups[base + cast(u32, DepthMode.Xray)].count != 0
                needed[tested] = needed[tested] or xray or source.groups[base + cast(u32, DepthMode.Test)].count != 0
                needed[front]  = needed[front] or
                                 source.groups[base + cast(u32, DepthMode.Front)].count != 0 or
                                 source.groups[SceneGroupCount + kind].count != 0
                needed[hidden] = needed[hidden] or xray
            }
        }

        for kind in KindCount
        {
            var vertex, fragment: String
            for pipeline, depth in DepthPipelines
            {
                let index = kind * DepthPipelines.count + depth
                if not needed[index] or .drawer.pipelines[index].isValid()
                {
                    continue
                }

                if vertex.isEmpty()
                {
                    vertex   = String.from(Prelude)
                    fragment = String.from(Prelude)
                    vertex   += VertexShaders[kind]
                    fragment += FragmentShaders[kind]
                }

                var desc = PipelineDesc{shaders: {cast(string, vertex), cast(string, fragment), swagVertex: VertexSwag[kind], swagFragment: FragmentSwag[kind], name: DebugShaderNames[kind]},
                                        cullMode: .None,
                                        depthWrite: false,
                                        depthCompare: .LessEqual,
                                        blend: .Alpha,
                                        attachments: context.sceneAttachments,
                                        pushConstantBytes: cast(u32, #sizeof(Shading.DebugPush))}
                switch pipeline
                {
                case .Test:   break
                case .Front:  desc.depthTest = false
                case .Hidden: desc.depthCompare = .Greater
                }

                .drawer.pipelines[index] = try device.createPipeline(desc)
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
        return context.isOrthographic() ? -Swag.F32.Max : context.nearPlane * 0.5
    }
}

// Vertices drawn for each record.
#[Swag.NoDoc]
const RecordVertices = 6_u32
