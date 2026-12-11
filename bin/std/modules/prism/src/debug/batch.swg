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

// The blocks of a frame or a batch in upload order, grouped by kind, then by depth mode.
#[Swag.NoDoc]
struct PackedLayout
{
    blocks: Array!{PackedBlock}     // By position in the upload.
    groups: [GroupCount] DrawGroup
}

// A batch added to an overlay, and its copy on the device once uploaded.
#[Swag.NoDoc]
struct RetainedBatch
{
    layout:   PackedLayout
    data:     Array!{u8}     // Its records, then its block styles, until uploaded.
    stats:    Stats          // What it draws; `bytes` is the size of its upload.
    visible:  bool = true
    uploaded: bool
    buffer:   BufferHandle
    records:  Descriptor     // The records, as storage.
    styles:   Descriptor     // The block styles, as storage.
}

impl RetainedBatch
{
    // Returns the number of blocks.
    mtd const blockCount()->u32 => cast(u32, .layout.blocks.count)

    // Uploads the records and the styles once, then forgets the copy in memory.
    mtd upload(device: IDevice) fail
    {
        if .uploaded or not .blockCount()
        {
            return
        }

        let stylesOffset = cast(u64, .blockCount()) * UploadSlot.BlockBytes
        .buffer   = try device.createBuffer(BufferDesc{size: .data.count, usage: .Storage}, .data.toSlice())
        .records  = try device.createBufferDescriptor(.buffer, 0, stylesOffset)
        .styles   = try device.createBufferDescriptor(.buffer, stylesOffset, cast(u64, .blockCount()) * UploadSlot.StyleBytes)
        .uploaded = true
        .data     = {}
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

// Copies the blocks of `frame` to `records` and their styles to `styles`, block after block,
// grouped by kind and depth mode, and lays them out in `layout`; returns the bytes written.
internal func packFrame(frame: *const Frame, layout: *PackedLayout, records, styles: [*] u8)->u64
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
        bytes += recordBytes + UploadSlot.StyleBytes
    }

    return bytes
}

// Writes the indirect arguments of the blocks of `layout` to `args`, the shapes found in
// `ranges`.
internal func writeArgs(layout: *const PackedLayout, ranges: [..] const ShapeRange, args: [*] u8)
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

// Returns the group of `block`: its kind, then its depth mode.
internal func groupOf(block: *const Block)->u32 => cast(u32, block.kind) * 3 + cast(u32, block.style.depth)
