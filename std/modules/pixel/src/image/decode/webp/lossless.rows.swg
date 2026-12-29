//! Format: WebP still-image decoder component.
//! Role: This file shares the VP8L inverse transforms of a large image between workers.
//
#global #[Swag.StrictSafety]
#global namespace Webp

using Swag, Core

private const PartPixels      = 128 * 1024
private const PredictionLanes = 4

// The blocks have to repay the wait of each one.
private const BandRows     = 32
private const MinSlabWidth = 256
private const MaxSlabs     = 16

// Returns how many parts share rows that need no result from each other.
func losslessPartCount(width, rows: s32)->s32
{
    let parts = cast(u64, width) * cast(u64, rows) / PartPixels
    return cast(s32, Math.clamp(parts, 1, cast(u64, Swag.workerCount()) * 2))
}

func losslessInverseCrossColor(transform: *const LosslessTransform, pixels: *Array!{u8}, height: s32)
    where lends transform
    where lends pixels
{
    let parts = losslessPartCount(transform.oldWidth, height)
    let rows  = (height + parts - 1) / parts
    let bands = Swag.partsOf(pixels.toSlice(), cast(u64, transform.oldWidth) * 4 * cast(u64, Math.max(rows, 1)))
    parallel for |transform, bands, rows| band in bands.count()
    {
        losslessInverseCrossColorRows(transform, bands[band], cast(s32, band) * rows)
    }
}

func losslessInverseSubtractGreen(pixels: *Array!{u8})
    where lends pixels
{
    let count = cast(s32, pixels.count / 4)
    let parts = losslessPartCount(count, 1)
    let spans = Swag.partsOf(pixels.toSlice(), Math.max(cast(u64, (count + parts - 1) / parts), 1) * 4)
    parallel for |spans| index in spans.count()
    {
        losslessInverseSubtractGreenSpan(spans[index])
    }
}

// A prediction reads the pixel to its left and three pixels above it. Workers therefore decode
// bands of rows from the left to the right, each one a slab behind the band above. A slab moves
// one column to the left on each row, which keeps the pixel above and to the right ready.
func losslessInversePredictor(transform: *const LosslessTransform, pixels: *Array!{u8}, height: s32)
    where lends transform
    where lends pixels
{
    let width = transform.oldWidth
    if width == 0 or height == 0
    {
        return
    }

    let data   = losslessWords(pixels)
    let stride = cast(u64, width)
    let slabs  = Math.min(width / MinSlabWidth, MaxSlabs)
    let bands  = (height - 1) / BandRows + 1
    let lanes  = Math.min(cast(s32, Swag.workerCount()), PredictionLanes, (slabs + 1) / 2, bands)
    if lanes < 2 or stride * cast(u64, height) < 2 * PartPixels
    {
        losslessPredictFirst(data[0 until stride])
        for y in 1 until height
        {
            let start = cast(u64, y) * stride
            let row   = data[start until start + stride]
            let above = data[start - stride until start]
            losslessPredictSpan(transform, row, above, 0, y, 0, width, losslessAddPixel(row[0], above[0]))
        }

        return
    }

    // The pixel above and to the right of the last one of a row is the first one of this row. The first slab writes it, so the last one
    // has a copy.
    var firsts: Array!{u32}
    firsts.resize(height)
    var first = 0xFF000000_u32
    for ref copy, y in firsts
    {
        first      = losslessAddPixel(data[cast(u64, y) * stride], first)
        deref copy = first
    }

    // A slab reaches this far on the left of its first column: the shift of its last row, and the pixel before it.
    const Reach = BandRows + 1
    let slabWidth = (width + slabs - 1) / slabs
    let copies    = firsts.toSlice()
    var front: Threading.Wavefront
    front.init(cast(u32, slabs), cast(u32, bands))
    let areas = front.areasOf(data, stride, cast(u32, slabWidth), BandRows, Reach, 1)
    front.run(cast(u32, lanes), func|transform, copies, const areas, slabs, slabWidth|(cell)
    {
        let slab = cast(s32, cell.column())
        var area: Threading.WaveArea!{u32}
        #[Swag.Trusted("The lanes run the cells that touch one after the other, so no other cell has this area meanwhile")]
        {
            area = areas[cell]
        }

        let above  = area.rowsAbove()
        let origin = slab * slabWidth - cast(s32, area.columnsBefore())
        let top    = cast(s32, cell.row()) * BandRows
        for line in cast(s32, area.count()) - cast(s32, above)
        {
            let y     = top + line
            let shift = line + 1
            let from  = slab == 0 ? 0 : slab * slabWidth - shift
            let stop  = slab == slabs - 1 ? transform.oldWidth : (slab + 1) * slabWidth - shift
            let row   = area[cast(u32, line) + above]
            if y == 0
            {
                losslessPredictLeft(row, from - origin, stop - origin)
                continue
            }

            losslessPredictSpan(transform, row, area[cast(u32, line) + above - 1], origin, y, from, stop, copies[y])
        }
    })
}

// Reverses the order of the rows, with the inverse of the subtract-green transform when `ADD_GREEN` is true.
func losslessFlipRows!{ADD_GREEN: bool}(pixels: *Array!{u8}, width, height: s32)
    where lends pixels
{
    if width == 0 or height == 0
    {
        return
    }

    let data   = losslessWords(pixels)
    let stride = cast(u64, width)
    let half   = cast(u64, height / 2)
    let parts  = cast(u64, losslessPartCount(width, height / 2))
    let rows   = Math.max((half + parts - 1) / parts, 1)

    // The upper side also has the middle row of an odd number of rows.
    let sides  = Swag.splitAt(data, (cast(u64, height) - half) * stride)
    let uppers = Swag.partsOf(sides.before[0 until half * stride], rows * stride)
    let lowers = Swag.partsOf(sides.after[0 until half * stride], rows * stride, half % rows * stride)
    parallel for |const uppers, const lowers, stride| part in uppers.count()
    {
        let upper = uppers[part]
        let lower = lowers.fromEnd(part)
        let count = upper.count / stride
        for y in count
        {
            losslessSwapRows!{ADD_GREEN}(upper[y * stride until (y + 1) * stride], lower[(count - 1 - y) * stride until (count - y) * stride])
        }
    }

    #static if ADD_GREEN
    {
        if height & 1
        {
            let center = pixels.toSlice()[half * stride * 4 until (half + 1) * stride * 4]
            losslessInverseSubtractGreenSpan(center)
        }
    }
}

private func losslessSwapRows!{ADD_GREEN: bool}(upper, lower: [..] u32)
{
    using Math.Simd

    let count = Math.min(upper.count, lower.count)
    var x: u64
    while count - x >= 4
    {
        let top    = Slice.loadAt!{U32x4}(upper, x)
        let bottom = Slice.loadAt!{U32x4}(lower, x)
        #static if ADD_GREEN
        {
            Slice.storeAt(upper, x, cast #bit(U32x4, losslessAddGreen(cast #bit(U8x16, bottom))))
            Slice.storeAt(lower, x, cast #bit(U32x4, losslessAddGreen(cast #bit(U8x16, top))))
        }
        else
        {
            Slice.storeAt(upper, x, bottom)
            Slice.storeAt(lower, x, top)
        }

        x += 4
    }

    for column in x until count
    {
        let top    = upper[column]
        let bottom = lower[column]
        #static if ADD_GREEN
        {
            upper[column] = losslessAddGreen(bottom)
            lower[column] = losslessAddGreen(top)
        }
        else
        {
            upper[column] = bottom
            lower[column] = top
        }
    }
}
