//! Format: JPEG XL floating-point planes.
//! Role: Stores reconstructed components and serves mirrored rows to the neighborhood filters.

#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd
using Swag, Core

internal struct FloatPlane
{
    width, height: u32     // Visible samples.
    stride, rows:  u32     // Allocated samples, padded to whole blocks.
    samples:       Array!{f32}
}

impl FloatPlane
{
    #[Swag.Inline]
    internal mtd const row(y: u32)->[*] f32 => .samples.storage() + cast(u64, y) * .stride

    internal mtd clear()
    {
        if .samples.count
        {
            Memory.clear(.samples.storage(), .samples.count * #sizeof(f32))
        }
    }

    internal mtd const clone()->FloatPlane
    {
        var result = makePlane(.width, .height)
        for y in .height
        {
            Memory.copy(result.row(y), .row(y), cast(u64, .width) * #sizeof(f32))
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
    result.samples.reserve(area)
    result.samples.resizeUninitialized(area)
    return #move result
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

const RingPadding = 4_u32

// A rolling copy of the unfiltered rows around the current one, so that a filter can work in place.
internal struct RowRing
{
    border, slots, stride: u32
    width, height:         u32
    next:                  u32     // First row not copied yet.
    end:                   u32     // Rows from here on were copied to the tail beforehand.
    rows, tail:            Array!{f32}
}

impl RowRing
{
    // Copies the rows owned by the neighbors of the strip before any strip changes them.
    internal mtd open(plane: *const FloatPlane, start, end, border: u32)
        where ends .rows
        where ends .tail
    {
        .border = border
        .slots  = 2 * border + 1
        .stride = ((plane.width + 7) & ~7_u32) + 2 * RingPadding
        .width  = plane.width
        .height = plane.height
        .end    = end
        .rows.reserve(cast(u64, .slots) * .stride)
        .next = start - Math.min(start, border)
        while .next < start
        {
            copyMirrored(plane.row(.next), .slot(.next), .width)
            .next += 1
        }

        let after = Math.min(plane.height - end, border)
        if after
        {
            .tail.reserve(cast(u64, after) * .stride)
            for i in after
            {
                copyMirrored(plane.row(end + i), .tail.storage() + i * .stride + RingPadding, .width)
            }
        }
    }

    #[Swag.Inline]
    mtd slot(y: u32)->[*] f32 => .rows.storage() + cast(u64, y % .slots) * .stride + RingPadding

    // Makes every row within the border of `y` available. Rows are requested in increasing order.
    internal mtd advance(plane: *const FloatPlane, y: u32)
    {
        let limit = Math.min(y + .border + 1, .height)
        while .next < limit
        {
            if .next < .end
            {
                copyMirrored(plane.row(.next), .slot(.next), .width)
            }
            else
            {
                let source = .tail.storage() + (.next - .end) * .stride
                Memory.copy(.slot(.next) - RingPadding, source, cast(u64, .stride) * #sizeof(f32))
            }

            .next += 1
        }
    }

    #[Swag.Inline]
    internal mtd at(y, delta: s32)->[*] const f32 => .slot(mirror(y + delta, .height))

    // Returns the rows around `y` from top to bottom. Entries beyond the window repeat its last row.
    internal mtd window(y: u32)->[7] [*] const f32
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

func copyMirrored(source: [*] const f32, target: [*] f32, width: u32)
{
    Memory.copy(target, source, cast(u64, width) * #sizeof(f32))
    for i in RingPadding
    {
        let distance = cast(s32, i)
        (target - 1 - i)[0] = source[mirror(-1 - distance, width)]
        target[width + i]   = source[mirror(cast(s32, width) + distance, width)]
    }
}
