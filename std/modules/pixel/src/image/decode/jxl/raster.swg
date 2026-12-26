//! Format: JPEG XL floating-point planes.
//! Role: Stores reconstructed components and serves mirrored rows to the neighborhood filters.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd
using Swag, Core

internal alias ColorPlanes = [3] FloatPlane

internal struct FloatPlane
{
    width, height: u32     // Visible samples.
    stride, rows:  u32     // Allocated samples, padded to whole blocks.
    samples:       Array!{f32}
}

impl FloatPlane
{
    #[Swag.Inline]
    internal mtd row(y: u32)->[..] f32 => .samples.toSlice()[cast(u64, y) * .stride until (cast(u64, y) + 1) * .stride]

    #[Swag.Inline]
    internal mtd const row(y: u32)->[..] const f32 => .samples.toSlice()[cast(u64, y) * .stride until (cast(u64, y) + 1) * .stride]

    // Returns the rows that hold visible samples.
    internal mtd visible()->[..] f32 => .samples.toSlice()[until cast(u64, .stride) * .height]

    internal mtd clear()
    {
        Slice.clear(.samples.toSlice())
    }

    internal mtd const clone()->FloatPlane
    {
        var result = makePlane(.width, .height)
        for y in .height
        {
            Slice.copy(result.row(y)[until .width], .row(y)[until .width])
        }

        return #move result
    }
}

// The samples start undefined. Rows hold whole vectors of eight samples.
internal func makePlane(width, height: u32, paddedWidth = 0_u32, paddedHeight = 0_u32)->FloatPlane
{
    let stride = (Math.max(width, paddedWidth) + 7) & ~7_u32
    let rows   = Math.max(height, paddedHeight)
    var result = FloatPlane{width: width, height: height, stride: stride, rows: rows}
    let area   = cast(u64, stride) * rows
    result.samples.resizeUninitialized(area)
    return #move result
}

// Holds the rows of one lane in the three color planes. The rows keep the numbers that they have in the planes.
internal struct ColorRows
{
    #[Swag.View]
    first: [..] f32 = []
    #[Swag.View]
    second: [..] f32 = []
    #[Swag.View]
    third:   [..] f32 = []
    strides: [3] u32
    width:   u32
    lane:    u32

    // First row of the lane, and the one after its last row.
    start, end: u32
}

impl ColorRows
{
    // Returns a row of one of the planes.
    #[Swag.Inline]
    internal mtd const row(channel, y: u32)->[..] f32
        where result from .first
        where result from .second
        where result from .third
    {
        let from = cast(u64, y - .start) * .strides[channel]
        let end  = from + .strides[channel]
        switch channel
        {
        case 0:  return .first[from until end]
        case 1:  return .second[from until end]
        default: return .third[from until end]
        }
    }
}

// Returns the rows of each lane, for a plane that at most `lanes` of them share.
internal func rowsByLane(height, lanes: u32)->u32 => Math.max((height + lanes - 1) / lanes, 1)

// Runs `work.runLane` with the rows of each lane of the three planes, which have the same size.
internal func runColorLanes!{T}(work: *const T, colors: *ColorPlanes, lanes: u32)
    where lends work
    where lends colors
{
    func run(work: *const T, red, green, blue: *FloatPlane, lanes: u32)
        where lends work
        where lends red
        where lends green
        where lends blue
    {
        let width   = red.width
        let height  = red.height
        let rows    = rowsByLane(height, lanes)
        let strides = [red.stride, green.stride, blue.stride]
        let first   = Swag.partsOf(red.visible(), cast(u64, rows) * strides[0])
        let second  = Swag.partsOf(green.visible(), cast(u64, rows) * strides[1])
        let third   = Swag.partsOf(blue.visible(), cast(u64, rows) * strides[2])
        parallel for |const first, const second, const third, work, const strides, width, height, rows| lane in first.count()
        {
            let start = cast(u32, lane) * rows
            let part  = ColorRows{first[lane], second[lane], third[lane], strides, width, cast(u32, lane), start, Math.min(start + rows, height)}
            work.runLane(ref part)
        }
    }

    run(work, ref (deref colors)[0], ref (deref colors)[1], ref (deref colors)[2], lanes)
}

// Converts any integer. Each half stays within the range that the exponent trick represents exactly.
#[Swag.Inline]
internal func toFloats(value: S32x8)->F32x8
{
    let low  = cast #bit(U32x8, value) & 0xFFFF_u32
    let high = value >> 16
    let base = cast #bit(F32x8, low | 0x4B00_0000_u32) - 8388608_f32
    return base + (cast #bit(F32x8, high + 0x4B40_0000_s32) - 12582912_f32) * 65536_f32
}

internal func mirror(position: s32, size: u32)->u32
{
    let limit  = cast(s32, size)
    var result = position
    while result < 0 or result >= limit
    {
        result = result < 0 ? -result - 1 : 2 * limit - 1 - result
    }

    return cast(u32, result)
}

internal const RingPadding = 4_u32

// A rolling copy of the unfiltered rows around the current one, so that a filter can work in place.
internal struct RowRing
{
    border, slots, stride: u32
    width, height:         u32
    pitch, start:          u32     // Samples from one row to the next one, and first row that the ring serves.
    next:                  u32     // First row not copied yet.
    end:                   u32     // Rows from here on were copied to the tail beforehand.
    rows, tail:            Array!{f32}
}

impl RowRing
{
    // Returns a copied row, whose sample 0 comes after `RingPadding` mirrored ones.
    #[Swag.Inline]
    mtd slot(y: u32)->[..] f32
    {
        let first = cast(u64, y % .slots) * .stride
        return .rows.toSlice()[first until first + .stride]
    }

    // Makes every row within the border of `y` available. Rows are requested in increasing order.
    //
    // `lines` starts with the first row of the strip.
    internal mtd advance(lines: [..] const f32, y: u32)
    {
        let limit = Math.min(y + .border + 1, .height)
        while .next < limit
        {
            if .next < .end
            {
                copyMirrored(lines[cast(u64, .next - .start) * .pitch to], .slot(.next), .width)
            }
            else
            {
                let source = cast(u64, .next - .end) * .stride
                Slice.copy(.slot(.next), .tail.toSlice()[source until source + .stride])
            }

            .next += 1
        }
    }

    #[Swag.Inline]
    internal mtd at(y, delta: s32)->[..] const f32 => .slot(mirror(y + delta, .height))

    // Returns the rows around `y` from top to bottom. Entries beyond the window repeat its last row.
    internal mtd window(y: u32)->[7] [..] const f32
    {
        let center = cast(s32, y)
        let border = cast(s32, .border)
        return [.at(center, -border),
                .at(center, Math.min(1 - border, border)),
                .at(center, Math.min(2 - border, border)),
                .at(center, Math.min(3 - border, border)),
                .at(center, Math.min(4 - border, border)),
                .at(center, Math.min(5 - border, border)),
                .at(center, Math.min(6 - border, border))]
    }
}

// Returns a ring that holds the rows owned by the neighbors of the strip, before any strip changes them.
//
// `lines` starts with the first row of the plane.
internal func openRing(lines: [..] const f32, pitch, width, height, start, end, border: u32)->RowRing
    where result from nothing
{
    var ring: RowRing
    ring.border = border
    ring.slots  = 2 * border + 1
    ring.stride = ((width + 7) & ~7_u32) + 2 * RingPadding
    ring.width  = width
    ring.height = height
    ring.pitch  = pitch
    ring.start  = start
    ring.end    = end
    ring.rows.resizeUninitialized(cast(u64, ring.slots) * ring.stride)
    ring.next = start - Math.min(start, border)
    while ring.next < start
    {
        copyMirrored(lines[cast(u64, ring.next) * pitch to], ring.slot(ring.next), width)
        ring.next += 1
    }

    let after = Math.min(height - end, border)
    if after
    {
        ring.tail.resizeUninitialized(cast(u64, after) * ring.stride)
        for i in after
        {
            copyMirrored(lines[cast(u64, end + i) * pitch to], ring.tail.toSlice()[cast(u64, i) * ring.stride until (cast(u64, i) + 1) * ring.stride], width)
        }
    }

    return #move ring
}

func copyMirrored(source: [..] const f32, target: [..] f32, width: u32)
{
    Slice.copy(target[RingPadding until RingPadding + width], source[until width])
    for i in RingPadding
    {
        let distance = cast(s32, i)
        target[RingPadding - 1 - i]     = source[mirror(-1 - distance, width)]
        target[RingPadding + width + i] = source[mirror(cast(s32, width) + distance, width)]
    }
}
