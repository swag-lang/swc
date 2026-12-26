#global public
#global namespace DebugDraw

using Core, Core.Math

/*
Debug geometry written once and drawn every frame until removed, such as the bounds or the
collision meshes of a static scene: a retained batch of an [[Prism.DebugDraw.Overlay]].

A batch is written like a frame, into a [[Prism.DebugDraw.Frame]] the caller owns, by as many
writers as it has jobs, then copied by [[Prism.DebugDraw.Overlay.addBatch]]:

```swag
var frame: DebugDraw.Frame
frame.reset({maxRecords: 1 << 22})
var writer = frame.writer()
for bounds in sceneBounds
{
    writer.box(bounds, {0.3, 0.8, 1, 1})
}

let batch = overlay.addBatch(ref frame)
```

The overlay uploads the records of a batch once, to a buffer of their own in device memory, and
from then on writes only its indirect arguments each frame: sixteen bytes a block of 256 records.
A batch draws through the same pipelines and indirect draws as the frames, after them in each
group, and is counted in their [[Prism.DebugDraw.Stats]].

Geometry that moves as one, such as the collision mesh of a moving body, is written once in its
own space and placed with [[Prism.DebugDraw.Overlay.placeBatch]]: a move sends the transform to
the device, and none of the records again.
*/
struct Batch
{
    public id: u32     // From one, in the order of the batches added; zero names no batch.
}

// A block of records as it was laid out for the device.
#[Swag.NoDoc]
struct PackedBlock
{
    kind:  RecordKind
    shape: u32
    used:  u32
}

// The blocks of a frame or a batch in upload order. Screen groups follow the scene groups.
#[Swag.NoDoc]
struct PackedLayout
{
    blocks: Array!{PackedBlock}     // By position in the upload.
    groups: [GroupCount] DrawGroup
}

internal impl PackedLayout
{
    mtd const screenBlockCount()->u32 => cast(u32, .blocks.count) - .groups[SceneGroupCount].start
}

// The rows of the transform that leaves a batch where it was written.
#[Swag.NoDoc]
const UnplacedRows: [3] Vector4 = [{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}]

// A batch added to an overlay, and its copy on the device once uploaded.
//
// The rows of the transform that places it follow its block styles, where the shaders read them.
#[Swag.NoDoc]
struct RetainedBatch
{
    layout:  PackedLayout
    data:    Array!{u8}     // Its records, block styles and block bounds, until uploaded.
    stats:   Stats          // What it draws; `bytes` is the size of its upload.
    visible: bool        = true
    rows:    [3] Vector4 = UnplacedRows     // Transform that places it, set under the overlay's lock.
    moved:   bool     // Whether `rows` changed since the device thread took them.

    // Owned by the device thread.
    placed:   [3] Vector4 = UnplacedRows     // Transform of the frames declared.
    shifted:  bool     // Whether `placed` moves the batch.
    rewrite:  bool     // Whether `placed` must reach the device.
    uploaded: bool
    buffer:   BufferHandle
    records:  Descriptor     // The records, as storage.
    styles:   Descriptor     // The block styles, then the rows of the transform, as storage.
    bounds:   Descriptor     // The bounds the culling tests and the shape of each block, as storage.
}

impl RetainedBatch
{
    // Bytes of the rows of the transform.
    const PlacementBytes = 48_u64

    // Returns the number of blocks.
    mtd const blockCount()->u32 => cast(u32, .layout.blocks.count)

    // Returns the entry of the block styles where the rows of the transform start, zero when the
    // batch stays where it was written.
    mtd const placement()->u32 => .shifted ? .blockCount() : 0

    // Returns where the block styles start, where the rows of the transform start, and where the
    // block bounds start, for `blocks`.
    func stylesOffset(blocks: u64)->u64    => blocks * UploadSlot.BlockBytes
    func placementOffset(blocks: u64)->u64 => stylesOffset(blocks) + blocks * UploadSlot.StyleBytes
    func boundsOffset(blocks: u64)->u64    => stylesOffset(blocks) + alignStorage(blocks * UploadSlot.StyleBytes + PlacementBytes)

    // Returns the bytes of a batch of `blocks` blocks.
    func byteCount(blocks: u64)->u64 => boundsOffset(blocks) + blocks * UploadSlot.BoundsBytes

    // Uploads the records, the styles, the transform and the bounds once, then forgets the copy
    // in memory; afterwards writes only the transform, when it moved. Returns the bytes written.
    mtd upload(device: IDevice)->u64 fail
    {
        let blocks = cast(u64, .blockCount())
        if not blocks
        {
            return 0
        }

        let rows = Swag.makeSlice(cast([*] const u8, ref .placed[0]), PlacementBytes)
        if .uploaded
        {
            if not .rewrite
            {
                return 0
            }

            try device.writeBuffer(.buffer, placementOffset(blocks), rows)
            .rewrite = false
            return PlacementBytes
        }

        Memory.copy((unwrap .data.buffer) + placementOffset(blocks), rows.buffer, PlacementBytes)
        .buffer   = try device.createBuffer(BufferDesc{size: .data.count, usage: .Storage}, .data.toSlice())
        .records  = try device.createBufferDescriptor(.buffer, 0, stylesOffset(blocks))
        .styles   = try device.createBufferDescriptor(.buffer, stylesOffset(blocks), blocks * UploadSlot.StyleBytes + PlacementBytes)
        .bounds   = try device.createBufferDescriptor(.buffer, boundsOffset(blocks), blocks * UploadSlot.BoundsBytes)
        .uploaded = true
        .rewrite  = false
        .data     = {}
        return .stats.bytes
    }

    mtd release(device: IDevice)
    {
        if not .buffer.isValid()
        {
            return
        }

        device.destroyDescriptor(.records)
        device.destroyDescriptor(.styles)
        device.destroyDescriptor(.bounds)
        device.destroyBuffer(.buffer)
        .buffer = {}
    }
}

// A batch removed or forgotten, with the frame after which no frame in flight reads it.
#[Swag.NoDoc]
struct RetiredBatch
{
    batch: *RetainedBatch
    frame: u64
}

// Returns `bytes` rounded up to the alignment of a storage descriptor's offset.
internal func alignStorage(bytes: u64)->u64 => (bytes + 255) & ~255_u64

// Copies the blocks of `frame` to `records`, their styles to `styles` and their bounds to
// `bounds`, block after block, grouped by kind and depth mode, and lays them out in `layout`;
// returns the bytes written.
//
// The bounds of a block are three `uvec4`: its flags, shape and records; the low corner of its
// anchors and the largest scale of its shapes; the high corner and how far its records reach on
// screen, in pixels.
internal func packFrame(frame: *const Frame, layout: *PackedLayout, records, styles, bounds: [*] u8)->u64
    where ends layout.blocks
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
        layout.groups[i] = {start, next[i]}
        next[i] = start
        start   += layout.groups[i].count
    }

    layout.blocks.resize(blocks)
    var bytes = 0_u64
    for i in blocks
    {
        let block    = frame.block(i)
        let group    = groupOf(block)
        let position = next[group]
        next[group] += 1
        layout.blocks[position] = {block.kind, block.shape, block.used}

        let recordBytes = cast(u64, block.used) * #sizeof(Record)
        Memory.copy(records + cast(u64, position) * UploadSlot.BlockBytes, ref block.records[0], recordBytes)

        let flags = cast(u32, block.kind) |
                    (cast(u32, block.style.depth) << 8) |
                    ((block.style.screen ? 1_u32 : 0) << 16)
        let style: [4] u32 = [cast #bit (u32, block.style.fadeDistance), flags, block.used, 0]
        Memory.copy(styles + cast(u64, position) * UploadSlot.StyleBytes, ref style[0], UploadSlot.StyleBytes)

        let box: [12] u32 = [flags, block.shape, block.used, 0,
                             cast #bit (u32, block.low.x), cast #bit (u32, block.low.y), cast #bit (u32, block.low.z), cast #bit (u32, block.reach),
                             cast #bit (u32, block.high.x), cast #bit (u32, block.high.y), cast #bit (u32, block.high.z), cast #bit (u32, block.pixels)]
        Memory.copy(bounds + cast(u64, position) * UploadSlot.BoundsBytes, ref box[0], UploadSlot.BoundsBytes)
        bytes += recordBytes + UploadSlot.StyleBytes + UploadSlot.BoundsBytes
    }

    return bytes
}

// Writes the indirect arguments of the blocks of `layout` to `args`, the shapes found in
// `ranges`.
internal func writeArgs(layout: *const PackedLayout, ranges: [..] const Shading.ShapeRange, args: [*] u8)
{
    for block, position in layout.blocks
    {
        // Vertex count, instance count, first vertex, first instance: a block of shapes draws
        // its shape once an instance, its records two an instance.
        var draw: [4] u32
        switch block.kind
        {
        case .Wire, .Solid:
            if block.shape < ranges.count
            {
                let range     = ranges[block.shape]
                let instances = block.used / 2
                let first     = cast(u32, position) * BlockRecords / 2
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
            draw = [block.used * RecordVertices, 1, cast(u32, position) * BlockRecords * RecordVertices, 0]
        }

        Memory.copy(args + position * UploadSlot.StyleBytes, ref draw[0], UploadSlot.StyleBytes)
    }
}

// Returns the group of `block`: by kind and depth mode in the scene, or by kind on screen.
internal func groupOf(block: *const Block)->u32
{
    let kind = cast(u32, block.kind)
    return block.style.screen ? SceneGroupCount + kind : kind * 3 + cast(u32, block.style.depth)
}
