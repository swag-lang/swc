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

Each frame is copied into an upload buffer of its frame slot, block after block, grouped by kind
and depth mode. The shaders pull the records from it, six vertices a record, and each group is
one indirect draw over its blocks, a block of shapes drawing its shape once a shape, in one pass of the render graph that reads the buffer as
storage and as indirect arguments. The overlay draws nothing on a device without native bindless
tables, storage buffers and indirect draws.
*/
#[Swag.NoCopy]
struct Overlay
{
    mutex:     Swag.Mutex     // Guards the frame exchange, the budget, the emitters and the stats.
    frames:    [3] Frame
    writing:   u32 = 0     // Frame of the producer.
    published: u32 = 1     // Frame last published.
    reading:   u32 = 2     // Frame of the device thread.
    fresh:     bool        // Whether the published frame is newer than the one read.
    budget:    Budget
    emitters:  Array!{IEmitter}
    lastStats: Stats
    shapes:    Array!{maybe *ShapeGeometry}     // Registered shapes, from [[BuiltinShapes]]; null once released.
    shapesSeq: u32     // Changes of the registered shapes.

    // Owned by the device thread.
    active:    Array!{IEmitter}     // Emitters of the frame being declared.
    slots:     [FrameRing.MaxFramesInFlight] UploadSlot
    drawer:    DrawRecorder
    font:      FontResources
    library:   ShapeBuffer
    retired:   Array!{ShapeBuffer}     // Shape buffers the frames in flight may still read.
    created:   bool     // Whether the pipelines were created.
    supported: bool     // Whether the device can draw them.
}

impl Overlay
{
    mtd opDrop()
    {
        for shape in .shapes
        {
            Memory.delete(shape)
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
        let budget = .takeFrame()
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
        defer
        {
            Sync.scopedLock(ref .mutex)
            .lastStats = stats
        }

        if not .created
        {
            try .createPipelines(device)
        }

        let blocks = frame.blockCount()
        if not .supported or not blocks
        {
            return
        }

        try .updateShapes(device, context)
        let slot = ref .slots[context.frameSlot]
        try slot.reserve(device, blocks)
        stats.bytes = .upload(frame, slot)
        try slot.flush(device, blocks)

        with ref .drawer
        {
            .buffer              = slot.buffer
            .argsOffset          = slot.argsOffset()
            .push.viewProjection = context.viewProjection
            .push.eye            = {context.eye.x, context.eye.y, context.eye.z, clipDepth(context)}
            .push.viewport       = {cast(f32, context.width), cast(f32, context.height), 1, 1 / Math.max(context.exposure, 1e-6)}
            .push.records        = slot.records.index
            .push.styles         = slot.styles.index
            .push.edges          = me.library.edges.index
            .push.vertices       = me.library.vertices.index
            .push.glyphs         = me.font.glyphs.index
            .push.atlas          = me.font.atlas.index
            .push.sampler        = me.font.sampler.index
        }

        let buffer = graph.importBuffer("debug draw", slot.buffer)
        let shapes = graph.importBuffer("debug shapes", .library.buffer)
        let pass   = graph.addDraw("debug draw", ref .drawer)
        graph.use(pass, buffer, .StorageRead)
        graph.use(pass, buffer, .IndirectArgument)
        graph.use(pass, shapes, .StorageRead)
    }

    mtd impl release(device: IDevice)
    {
        for pipeline in .drawer.pipelines
        {
            device.destroyPipeline(pipeline)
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
        for i in GroupCount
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
    viewport:       Vector4     // Width, height, alpha scale, inverse exposure.
    records:        u32         // Buffer descriptor of the records.
    styles:         u32         // Buffer descriptor of the block styles.
    edges:          u32         // Buffer descriptor of the edges of the shapes.
    vertices:       u32         // Buffer descriptor of the faces of the shapes.
    glyphs:         u32         // Buffer descriptor of the glyph table.
    atlas:          u32         // Texture descriptor of the font atlas.
    sampler:        u32         // Sampler descriptor of the font atlas.
    pad2:           u32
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
const GroupCount = KindCount * 3

// Kinds in the order they draw: faces first, under the lines and points, then rectangles, and
// glyphs last, over the backgrounds of text.
#[Swag.NoDoc]
const DrawOrder: [KindCount] RecordKind = [.Solid, .Line, .Wire, .Point, .Rect, .Glyph]

// Alpha of what the scene hides, drawn in the x-ray depth mode.
#[Swag.NoDoc]
const HiddenAlpha: f32 = 0.3

// Records the draws of a frame of debug geometry: what it reads was written by `declare`.
#[Swag.NoDoc]
struct DrawRecorder
{
    pipelines:  [GroupCount] PipelineHandle     // By kind, then by depth pipeline.
    groups:     [GroupCount] DrawGroup          // By kind, then by depth mode.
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
                let group = .groups[kind * 3 + depth]
                if not group.count
                {
                    continue
                }

                // X-ray draws what the scene hides first, dimmed, then the rest as tested.
                switch DepthModes[depth]
                {
                case .Test:
                    .draw(commands, kind, .Test, group, 1)

                case .Front:
                    .draw(commands, kind, .Front, group, 1)

                case .Xray:
                    .draw(commands, kind, .Hidden, group, HiddenAlpha)
                    .draw(commands, kind, .Test, group, 1)
                }
            }
        }
    }
}

private impl DrawRecorder
{
    mtd draw(commands: *CommandList, kind: u32, pipeline: DepthPipeline, group: DrawGroup, alpha: f32)
    {
        var push = .push
        push.viewport.z = alpha
        commands.setPipeline(.pipelines[kind * 3 + cast(u32, pipeline)])
        commands.setPushConstants(push)
        commands.drawIndirect(.buffer, .argsOffset + cast(u64, group.start) * 16, group.count)
    }
}

// The upload buffer of one frame slot: records, block styles and indirect arguments.
#[Swag.NoDoc]
struct UploadSlot
{
    buffer:   BufferHandle
    data:     [..] u8 = []     // The buffer, mapped.
    capacity: u32              // Blocks the buffer holds.
    records:  Descriptor       // The records, as storage.
    styles:   Descriptor       // The block styles, as storage.
}

impl UploadSlot
{
    // Bytes of the records of one block.
    const BlockBytes = cast(u64, BlockRecords) * #sizeof(Record)

    // Bytes of the style and of the indirect arguments of one block.
    const StyleBytes = 16_u64

    // Offset of the block styles.
    mtd const stylesOffset()->u64 => cast(u64, .capacity) * BlockBytes

    // Offset of the indirect arguments, aligned for a storage descriptor after the styles.
    mtd const argsOffset()->u64 => .stylesOffset() + ((cast(u64, .capacity) * StyleBytes + 255) & ~255_u64)

    // Makes room for `blocks` blocks; the GPU has finished with the slot.
    mtd reserve(device: IDevice, blocks: u32) fail
    {
        if blocks <= .capacity
        {
            return
        }

        .release(device)
        .capacity = Math.max(blocks, 16)
        .capacity = Math.max(.capacity, .capacity + .capacity / 2)
        let size = .argsOffset() + cast(u64, .capacity) * StyleBytes
        .buffer  = try device.createBuffer(BufferDesc{size: size, usage: .Storage | .Indirect, memory: .Upload}, [])
        .data    = try device.mapBuffer(.buffer)
        .records = try device.createBufferDescriptor(.buffer, 0, .stylesOffset())
        .styles  = try device.createBufferDescriptor(.buffer, .stylesOffset(), cast(u64, .capacity) * StyleBytes)
    }

    // Makes the writes for `blocks` blocks visible to the GPU.
    mtd flush(device: IDevice, blocks: u32) fail
    {
        try device.flushBuffer(.buffer, 0, cast(u64, blocks) * BlockBytes)
        try device.flushBuffer(.buffer, .stylesOffset(), cast(u64, blocks) * StyleBytes)
        try device.flushBuffer(.buffer, .argsOffset(), cast(u64, blocks) * StyleBytes)
    }

    mtd release(device: IDevice)
    {
        if not .buffer.isValid()
        {
            return
        }

        device.destroyDescriptor(.records)
        device.destroyDescriptor(.styles)
        device.destroyBuffer(.buffer)
        deref me = {}
    }
}

private impl Overlay
{
    // Takes the frame last published when there is a new one, keeping its records while the
    // emitters write theirs, collects the emitters, and returns the budget.
    mtd takeFrame()->Budget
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
        return .budget
    }

    const Prelude = #include("shaders/debug.glsl")

    // Vertex and fragment shaders of each kind of record.
    const VertexShaders:   [KindCount] string = [#include("shaders/lines.vert"), #include("shaders/points.vert"), #include("shaders/rects.vert"), #include("shaders/glyphs.vert"), #include("shaders/wire.vert"), #include("shaders/solid.vert")]
    const FragmentShaders: [KindCount] string = [#include("shaders/lines.frag"), #include("shaders/points.frag"), #include("shaders/rects.frag"), #include("shaders/glyphs.frag"), #include("shaders/lines.frag"), #include("shaders/solid.frag")]

    // Creates the pipelines once, when the device can draw them.
    mtd createPipelines(device: IDevice) fail
    {
        .created = true
        let features = device.features()
        .supported = features.bindless == .Native and features.storageBuffers and features.indirect
        if not .supported
        {
            return
        }

        try .font.create(device)

        // The entries the push constants name; a device of the native model only checks them.
        let slots: [6] DescriptorSlot = [{name: "DebugTable", kind: .Buffer, offset: 96},
                                         {name: "DebugTable", kind: .Buffer, offset: 100},
                                         {name: "DebugTable", kind: .Buffer, offset: 104},
                                         {name: "DebugTable", kind: .Buffer, offset: 108},
                                         {name: "DebugTable", kind: .Buffer, offset: 112},
                                         {name: "debugTextures", kind: .Texture, offset: 116, samplerOffset: 120}]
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
                                        pushConstantBytes: cast(u32, #sizeof(DrawPush)),
                                        descriptorSlots: slots}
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

    // Copies the blocks of `frame` into `slot`, grouped by kind and depth mode, with their styles
    // and indirect arguments, and returns the bytes written.
    mtd upload(frame: *Frame, slot: *UploadSlot)->u64
    {
        let blocks = frame.blockCount()
        var next: [GroupCount] u32
        for i in blocks
        {
            next[groupOf(frame.block(i))] += 1
        }

        var start = 0_u32
        for i in GroupCount
        {
            .drawer.groups[i] = {start, next[i]}
            next[i] = start
            start   += .drawer.groups[i].count
        }

        var bytes  = 0_u64
        let styles = slot.stylesOffset()
        let args   = slot.argsOffset()
        for i in blocks
        {
            let block    = frame.block(i)
            let group    = groupOf(block)
            let position = next[group]
            next[group] += 1

            let recordBytes = cast(u64, block.used) * #sizeof(Record)
            Memory.copy(slot.data.buffer + cast(u64, position) * UploadSlot.BlockBytes, ref block.records[0], recordBytes)

            let flags = cast(u32, block.kind) |
                        (cast(u32, block.style.depth) << 8) |
                        ((block.style.screen ? 1_u32 : 0) << 16)
            let style: [4] u32 = [cast #bit (u32, block.style.fadeDistance), flags, block.used, 0]
            Memory.copy(slot.data.buffer + styles + cast(u64, position) * UploadSlot.StyleBytes, ref style[0], UploadSlot.StyleBytes)

            // Vertex count, instance count, first vertex, first instance: a block of shapes draws
            // its shape once an instance, its records two an instance.
            var draw: [4] u32
            switch block.kind
            {
            case .Wire, .Solid:
                if block.shape < .library.ranges.count
                {
                    let range     = .library.ranges[block.shape]
                    let instances = block.used / 2
                    let first     = position * BlockRecords / 2
                    if block.kind == .Wire
                    {
                        draw = [range.edgeCount * RecordVertices, instances, range.firstEdge * RecordVertices, first]
                    }
                    else
                    {
                        draw = [range.vertexCount, instances, range.firstVertex, first]
                    }
                }

            default:
                draw = [block.used * RecordVertices, 1, position * BlockRecords * RecordVertices, 0]
            }

            Memory.copy(slot.data.buffer + args + cast(u64, position) * UploadSlot.StyleBytes, ref draw[0], UploadSlot.StyleBytes)
            bytes += recordBytes + 2 * UploadSlot.StyleBytes
        }

        return bytes
    }

    // Returns the group of `block`: its kind, then its depth mode.
    func groupOf(block: *const Block)->u32 => cast(u32, block.kind) * 3 + cast(u32, block.style.depth)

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

    // Uploads the shapes again when the registered ones changed, keeping the previous buffer
    // until no frame in flight reads it.
    mtd updateShapes(device: IDevice, context: *const OverlayContext) fail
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
            return
        }

        var packing: ShapePacking
        .packShapes(ref packing)
        var fresh = try ShapeBuffer.create(device, ref packing)
        swap(ref .library, ref fresh)
        if fresh.buffer.isValid()
        {
            fresh.frame = context.frameIndex
            .retired.add(#move fresh)
        }
    }

    // Returns the change of the registered shapes.
    mtd shapesSequence()->u32
    {
        Sync.scopedLock(ref .mutex)
        return .shapesSeq
    }

    // Gathers the edges and faces of every shape, built-in then registered.
    mtd packShapes(packing: *ShapePacking)
    {
        Sync.scopedLock(ref .mutex)
        packing.sequence = .shapesSeq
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
        var table: [GlyphCount * 4] u32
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
}

// The edges and faces of every shape, gathered for the device.
#[Swag.NoDoc]
struct ShapePacking
{
    ranges:   Array!{ShapeRange}     // By shape.
    edges:    Array!{Vector4}        // Ends of the edges, two an edge.
    vertices: Array!{Vector4}        // Corners of the faces, three a triangle.
    sequence: u32     // Change of the registered shapes gathered.
}

impl ShapePacking
{
    // Appends the edges and faces of `geometry`, as the next shape.
    mtd add(geometry: *const ShapeGeometry)
    {
        .ranges.add(ShapeRange{firstEdge: cast(u32, .edges.count / 2),
                               edgeCount: cast(u32, geometry.edges.count / 2),
                               firstVertex: cast(u32, .vertices.count),
                               vertexCount: cast(u32, geometry.triangles.count)})
        for point in geometry.edges
        {
            .edges.add(Vector4{point.x, point.y, point.z, 1})
        }

        for point in geometry.triangles
        {
            .vertices.add(Vector4{point.x, point.y, point.z, 1})
        }
    }
}

// The shapes on the device: their edges, then their faces, in one storage buffer.
#[Swag.NoDoc]
struct ShapeBuffer
{
    buffer:   BufferHandle
    edges:    Descriptor             // The ends of the edges, as storage.
    vertices: Descriptor             // The corners of the faces, as storage.
    ranges:   Array!{ShapeRange}     // By shape.
    sequence: u32                    // Change of the registered shapes it holds.
    frame:    u64                    // Frame it was replaced in.
}

impl ShapeBuffer
{
    // Uploads `packing`.
    func create(device: IDevice, packing: *ShapePacking)->ShapeBuffer fail
    {
        let edgeBytes   = cast(u64, Math.max(packing.edges.count, 1)) * #sizeof(Vector4)
        let vertexStart = (edgeBytes + 255) & ~255_u64
        let vertexBytes = cast(u64, Math.max(packing.vertices.count, 1)) * #sizeof(Vector4)
        var bytes: Array!{u8}
        bytes.resize(vertexStart + vertexBytes)
        let target = unwrap bytes.buffer
        if packing.edges.count
        {
            Memory.copy(target, unwrap packing.edges.buffer, cast(u64, packing.edges.count) * #sizeof(Vector4))
        }

        if packing.vertices.count
        {
            Memory.copy(target + vertexStart, unwrap packing.vertices.buffer, cast(u64, packing.vertices.count) * #sizeof(Vector4))
        }

        var result: ShapeBuffer
        result.sequence = packing.sequence
        result.ranges   = #move packing.ranges
        result.buffer   = try device.createBuffer(BufferDesc{size: bytes.count, usage: .Storage}, bytes.toSlice())
        result.edges    = try device.createBufferDescriptor(result.buffer, 0, edgeBytes)
        result.vertices = try device.createBufferDescriptor(result.buffer, vertexStart, vertexBytes)
        return result
    }

    mtd release(device: IDevice)
    {
        if not .buffer.isValid()
        {
            return
        }

        device.destroyDescriptor(.edges)
        device.destroyDescriptor(.vertices)
        device.destroyBuffer(.buffer)
        deref me = {}
    }
}
