#global public
#global namespace DebugDraw

using Core, Core.Math, Swag

// How debug geometry is tested against the depth of the scene.
enum DepthMode: u8
{
    Test      // Hidden where the scene is in front, like the scene's own geometry.
    Front     // Drawn over everything.
    Xray      // Drawn as `Test`, and dimmed where the scene hides it.
}

// Footprint of a point on screen.
enum PointShape: u8
{
    Square      // A filled square.
    Disc        // A filled disc.
    Ring        // The outline of a disc.
    Diamond     // A square turned by 45 degrees.
}

// How a run of records is drawn: shared by every record of a block.
struct Style
{
    public
    {
        depth:        DepthMode = .Test     // Test against the depth of the scene.
        fadeDistance: f32      // Distance from the camera where records have faded out; zero never fades.
        screen:       bool     // Positions are pixels from the top left of the view, drawn in front of everything.
    }
}

impl Style
{
    // Returns the style of records placed in pixels on the view, in front of the scene.
    func onScreen()->Style => {depth: .Front, screen: true}

    // Reports whether records of both styles may share a block.
    mtd const opEquals(other: Style)->bool => .depth == other.depth and .fadeDistance == other.fadeDistance and .screen == other.screen
}

// How many records a frame of debug geometry may hold.
//
// Records are reserved in blocks of [[Prism.DebugDraw.BlockRecords]]: a frame holds at most
// `maxRecords` rounded up to whole blocks, shared by every writer, and drops what goes past it.
struct Budget
{
    public
    {
        maxRecords: u32     // Records of one frame, all writers together; a shape takes two. Zero for a share of the memory of the machine, 1,048,576 records at least.
    }
}

impl Budget
{
    // Records that a frame may hold on any machine.
    const MinRecords = 1_u64 << 20

    // Returns the number of blocks the budget allows, at least one.
    mtd const blockCount()->u32
    {
        let records = Math.max(.maxRecords ? cast(u64, .maxRecords) : Hardware.itemShare(MinRecords, 1024), BlockRecords)
        return cast(u32, (records + BlockRecords - 1) / BlockRecords)
    }
}

// What one frame of debug geometry held.
struct Stats
{
    public
    {
        lines:   u64     // Line records drawn.
        points:  u64     // Point records drawn.
        rects:   u64     // Rectangle records drawn, text backgrounds included.
        glyphs:  u64     // Glyph records drawn.
        wires:   u64     // Shapes drawn as wire.
        solids:  u64     // Shapes drawn as solid.
        blocks:  u32     // Blocks the records used.
        batches: u32     // Retained batches drawn, counted in the records above.
        dropped: u64     // Records dropped past the budget.
        bytes:   u64     // Bytes uploaded for the GPU.
    }
}

internal impl Stats
{
    // Adds the records of `other`, without its bytes.
    mtd add(other: Stats)
    {
        .lines  += other.lines
        .points += other.points
        .rects  += other.rects
        .glyphs += other.glyphs
        .wires  += other.wires
        .solids += other.solids
        .blocks += other.blocks
    }
}

// Records of one block, and the number of records of a block.
const BlockRecords = Shading.BlockRecords

// Kind of record a block holds.
#[Swag.NoDoc]
enum RecordKind: u8
{
    Line
    Point
    Rect
    Glyph
    Wire      // Shapes drawn as their edges, two records a shape.
    Solid     // Shapes drawn as their faces, two records a shape.
}

// One record as the shaders read it: two `uvec4`.
//
// A line holds its two ends, its packed color and its width in pixels; a point holds its center,
// its packed color, its size in pixels and its shape. A rectangle holds its anchor, its packed
// color, its top left corner in pixels from the anchor and its width, and its height; a glyph
// holds its anchor, its packed color, its pen position in pixels from the anchor and its glyph,
// and its size in pixels.
#[Swag.NoDoc]
struct Record
{
    a:     Vector3
    color: u32
    b:     Vector3
    width: f32
}

#assert(#sizeof(Record) == 32)

// A block of records of one kind, style and shape, written by one writer at a time.
#[Swag.NoDoc]
struct Block
{
    kind:    RecordKind
    style:   Style
    shape:   u32     // Shape of the instances of a wire or solid block.
    used:    u32
    low:     Vector3     // Corner of the box around the anchors of the records, or the origins of the shapes.
    high:    Vector3
    reach:   f32     // Largest scale of the shapes, which their own radius multiplies.
    pixels:  f32     // Farthest the records reach from their anchors, in pixels.
    records: [BlockRecords] Record
}

// Returns a display color packed as RGBA8, red in the low byte; channels are clamped.
func packColor(color: Vector4)->u32
{
    func channel(value: f32)->u32 => cast(u32, Math.clamp(value, 0, 1) * 255 + 0.5)
    return channel(color.x) | (channel(color.y) << 8) | (channel(color.z) << 16) | (channel(color.w) << 24)
}

/*
The debug geometry of one frame, written by any number of [[Prism.DebugDraw.Writer]]s at once.

Records live in blocks of [[Prism.DebugDraw.BlockRecords]] that writers reserve with one atomic
add, then fill alone: writing a record takes no lock. Blocks are allocated on first use and kept
for the next frames, so a steady stream of geometry allocates nothing. Past the budget, blocks are
refused and their records counted as dropped.
*/
#[Swag.NoCopy]
struct Frame
{
    blocks:   Array!{maybe *Block}     // Allocated blocks, in reservation order; null when not yet used.
    capacity: u32     // Blocks the budget allows.
    cursor:   u32     // Blocks reserved, possibly past `capacity`.
    base:     u32     // Blocks a [[Prism.DebugDraw.Frame.rewind]] keeps.
    dropped:  u64     // Records refused past the budget.
    keptDrop: u64     // Records refused before the last [[Prism.DebugDraw.Frame.keep]].
}

impl Frame
{
    mtd opDrop()
    {
        for block in .blocks
        {
            Memory.delete(block)
        }
    }

    // Returns a writer that adds records to the frame.
    //
    // Use one writer per thread; writers of one frame may run at the same time.
    mtd writer()->Writer => {frame: me}

    // Returns the number of blocks in use.
    mtd const blockCount()->u32 => Math.min(.cursor, .capacity)

    // Returns the number of records dropped past the budget.
    mtd const droppedCount()->u64 => .dropped

    // Returns the number of records held.
    mtd const recordCount()->u64
    {
        var result: u64
        for i in .blockCount()
        {
            result += .block(i).used
        }

        return result
    }

    // Forgets every record, and takes `budget` for the next ones.
    mtd reset(budget: Budget)
        where ends .blocks
    {
        let capacity = budget.blockCount()
        if capacity > .blocks.count
        {
            let previous = .blocks.count
            .blocks.resize(capacity)
            for i in previous until capacity
            {
                .blocks[i] = null
            }
        }

        .capacity = capacity
        .cursor   = 0
        .base     = 0
        .dropped  = 0
        .keptDrop = 0
    }

    // Marks the records held as kept by [[Prism.DebugDraw.Frame.rewind]].
    mtd keep()
    {
        .base     = .blockCount()
        .keptDrop = .dropped
    }

    // Forgets the records added since the last [[Prism.DebugDraw.Frame.keep]].
    mtd rewind()
    {
        .cursor  = .base
        .dropped = .keptDrop
    }
}

internal impl Frame
{
    // Returns block `index`, below [[Prism.DebugDraw.Frame.blockCount]].
    mtd const block(index: u32)->*Block => unwrap .blocks[index]

    // Reserves a block for records of `kind` and `shape` drawn with `style`, or returns null past
    // the budget.
    mtd reserve(kind: RecordKind, style: Style, shape: u32)->maybe *Block
    {
        let index = Swag.atomicAdd(ref .cursor, 1)
        if index >= .capacity
        {
            return null
        }

        // The index belongs to this writer alone, so its block is allocated without a lock.
        var block = .blocks[index]
        if not block
        {
            block = Memory.new!{Block}()
            .blocks[index] = block
        }

        block.kind   = kind
        block.style  = style
        block.shape  = shape
        block.used   = 0
        block.low    = {Swag.F32.Max, Swag.F32.Max, Swag.F32.Max}
        block.high   = {-Swag.F32.Max, -Swag.F32.Max, -Swag.F32.Max}
        block.reach  = 0
        block.pixels = 0
        return block
    }

    // Counts `count` records refused past the budget.
    mtd drop(count: u64)
    {
        discard Swag.atomicAdd(ref .dropped, count)
    }
}

/*
Adds records to a [[Prism.DebugDraw.Frame]], from one thread.

A writer keeps a few blocks open, one per kind and style it writes, and reserves a new block when
one fills up; records of a kind and style written together share blocks. A writer that the frame
refuses a block drops its records and counts them. Writers hold nothing that needs closing: the
records are in the frame as soon as they are written.
*/
struct Writer
{
    frame: *Frame
    open:  [OpenBlocks] maybe *Block
    next:  u32     // Open block replaced when every one is taken.
}

impl Writer
{
    private const OpenBlocks = 4_u32

    // Adds a line from `a` to `b`, `width` pixels wide.
    mtd line(a, b: Vector3, color: Vector4, width: f32 = 1, style: Style = {})
    {
        .add(.Line, style, Record{a: a, color: packColor(color), b: b, width: width})
    }

    // Adds a line between each pair of `points`, in order; a last point without a pair is ignored.
    mtd lines(points: [..] const Vector3, color: Vector4, width: f32 = 1, style: Style = {})
    {
        let packed = packColor(color)
        for i in points.count / 2
        {
            .add(.Line, style, Record{a: points[i * 2], color: packed, b: points[i * 2 + 1], width: width})
        }
    }

    // Adds lines joining `points` in order, and the last back to the first when `closed`.
    mtd polyline(points: [..] const Vector3, color: Vector4, width: f32 = 1, closed: bool = false, style: Style = {})
    {
        if points.count < 2
        {
            return
        }

        let packed = packColor(color)
        for i in points.count - 1
        {
            .add(.Line, style, Record{a: points[i], color: packed, b: points[i + 1], width: width})
        }

        if closed and points.count > 2
        {
            .add(.Line, style, Record{a: points[points.count - 1], color: packed, b: points[0], width: width})
        }
    }

    // Adds a point at `position`, `size` pixels across.
    mtd point(position: Vector3, color: Vector4, size: f32 = 4, shape: PointShape = .Square, style: Style = {})
    {
        .add(.Point, style, pointRecord(position, packColor(color), size, shape))
    }

    // Adds a point at each of `positions`.
    mtd points(positions: [..] const Vector3, color: Vector4, size: f32 = 4, shape: PointShape = .Square, style: Style = {})
    {
        let packed = packColor(color)
        for position in positions
        {
            .add(.Point, style, pointRecord(position, packed, size, shape))
        }
    }
}

internal impl Writer
{
    // Returns the record of a point; the shape goes where a line keeps its second end.
    func pointRecord(position: Vector3, color: u32, size: f32, shape: PointShape)->Record
    {
        return {a: position, color: color, b: {cast(f32, cast(u32, shape)), 0, 0}, width: size}
    }

    // Appends `record` to the open block of `kind` and `style`, reserving one when needed.
    mtd add(kind: RecordKind, style: Style, record: Record)
    {
        let block = .room(kind, style, 0, 1)
        if not block
        {
            return
        }

        block.records[block.used] = record
        block.used += 1

        // The box the culling tests: anchors, and how far from them the records draw on screen.
        enclose(block, record.a)
        switch kind
        {
        case .Line:
            enclose(block, record.b)
            block.pixels = Math.max(block.pixels, record.width * 0.5 + 1)

        case .Point:
            block.pixels = Math.max(block.pixels, record.width * 0.5 + 1)

        case .Rect:
            block.pixels = Math.max(block.pixels, Math.abs(record.b.x) + Math.abs(record.b.y) + record.b.z + record.width)

        case .Glyph:
            block.pixels = Math.max(block.pixels, Math.abs(record.b.x) + Math.abs(record.b.y) + 2 * record.width)

        default:
            break
        }
    }

    // Grows the box of `block` to hold `point`.
    func enclose(block: *Block, point: Vector3)
    {
        block.low  = {Math.min(block.low.x, point.x), Math.min(block.low.y, point.y), Math.min(block.low.z, point.z)}
        block.high = {Math.max(block.high.x, point.x), Math.max(block.high.y, point.y), Math.max(block.high.z, point.z)}
    }

    // Returns an open block of `kind`, `style` and `shape` with room for `count` records,
    // reserving one when needed, or null when the frame drops them.
    mtd room(kind: RecordKind, style: Style, shape: u32, count: u32)->maybe *Block
    {
        // What is placed on the view is drawn over the scene.
        var used = style
        if used.screen
        {
            used.depth = .Front
        }

        for i in OpenBlocks
        {
            let open = .open[i]
            if open and open.kind == kind and open.shape == shape and open.style == used
            {
                if open.used + count <= BlockRecords
                {
                    return open
                }

                .open[i] = null
            }
        }

        let block = .frame.reserve(kind, used, shape)
        if not block
        {
            .frame.drop(count)
            return null
        }

        .place(block)
        return block
    }

    // Keeps `block` open, in a free place or in place of the oldest one.
    mtd place(block: *Block)
        where .frame keeps block
    {
        for i in OpenBlocks
        {
            if not .open[i]
            {
                .open[i] = block
                return
            }
        }

        .open[.next] = block
        .next        = (.next + 1) % OpenBlocks
    }
}
