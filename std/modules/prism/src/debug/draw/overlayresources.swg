#global public
#global namespace DebugDraw

using Core, Core.Math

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
        where ends .edges
        where ends .ranges
        where ends .vertices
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
        where ends .ranges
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
