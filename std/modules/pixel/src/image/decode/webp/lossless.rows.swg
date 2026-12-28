//! Format: WebP still-image decoder component.
//! Role: This file shares the VP8L inverse transforms of a large image between workers.
//
#global namespace Webp

using Swag, Core

private const PartPixels      = 128 * 1024
private const PredictionLanes = 4

// The blocks have to repay the lock and the wake that announce each one.
private const BandRows     = 32
private const MinSlabWidth = 256
private const MaxSlabs     = 16

// Returns how many parts share rows that need no result from each other.
func losslessPartCount(width, rows: s32)->s32
{
    let parts = cast(u64, width) * cast(u64, rows) / PartPixels
    return cast(s32, Math.clamp(parts, 1, cast(u64, Swag.workerCount()) * 2))
}

// Returns the first row of `part`.
func losslessPartRow(part: u64, parts, rows: s32)->s32 => cast(s32, part * cast(u64, rows) / cast(u64, parts))

func losslessInverseCrossColor(transform: *const LosslessTransform, pixels: *Array!{u8}, height: s32)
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
#[Swag.NoCopy]
private struct PredictionBands
{
    transform: *const LosslessTransform
    pixels:    [..] u32
    height:    s32
    slabs:     s32
    next:      AtomicValue!{u64}
    finished:  Array!{AtomicValue!{s32}}     // Completed slabs of each band.
    mutex:     Mutex
    advanced:  Condition
}

private impl PredictionBands
{
    mtd publish(band: u64, slabs: s32)
    {
        .mutex.lock()
        defer .mutex.unlock()
        .finished[band].store(slabs)
        .advanced.wakeAll()
    }

    mtd waitFor(band: u64, slabs: s32)
    {
        if .finished[band].load() >= slabs
        {
            return
        }

        .mutex.lock()
        defer .mutex.unlock()
        while .finished[band].load() < slabs
        {
            .advanced.wait(ref .mutex)
        }
    }

    // Decodes bands in order. The band above always runs already, so that a wait ends even when a
    // single worker is free.
    mtd run()
    {
        let width     = .transform.oldWidth
        let slabWidth = width / .slabs
        for
        {
            let band = .next.add(1)
            if band >= .finished.count
            {
                return
            }

            let firstRow = cast(s32, band) * BandRows
            let lastRow  = Math.min(firstRow + BandRows, .height)
            for slab in .slabs
            {
                if band
                {
                    .waitFor(band - 1, Math.min(slab + 2, .slabs))
                }

                for y in firstRow until lastRow
                {
                    let shift = y - firstRow
                    let first = slab == 0 ? 0 : slab * slabWidth - shift
                    let last  = slab == .slabs - 1 ? width : (slab + 1) * slabWidth - shift
                    losslessPredictSpan(.transform, .pixels, y, first, last)
                }

                .publish(band, slab + 1)
            }
        }
    }
}

func losslessInversePredictor(transform: *const LosslessTransform, pixels: *Array!{u8}, height: s32)
{
    let width = transform.oldWidth
    if width == 0 or height == 0
    {
        return
    }

    let data  = losslessWords(pixels)
    let slabs = Math.min(width / MinSlabWidth, MaxSlabs)
    let bands = (height - 1) / BandRows + 1
    let lanes = Math.min(cast(s32, Swag.workerCount()), PredictionLanes, (slabs + 1) / 2, bands)
    if lanes < 2 or cast(u64, width) * cast(u64, height) < 2 * PartPixels
    {
        for y in height
        {
            losslessPredictSpan(transform, data, y, 0, width)
        }

        return
    }

    var work = PredictionBands{transform: transform, pixels: data, height: height, slabs: slabs}
    work.finished.resize(bands)
    let shared = ref work
    var group: Swag.TaskGroup
    for _ in 1 until lanes
    {
        group.spawn(func|shared|() { shared.run() })
    }

    work.run()
    group.wait()
}

// Reverses the order of the rows, with the inverse of the subtract-green transform when `ADD_GREEN` is true.
func losslessFlipRows!{ADD_GREEN: bool}(pixels: *Array!{u8}, width, height: s32)
{
    using Math.Simd

    let data  = cast([*] u32, pixels.storage())
    let parts = losslessPartCount(width, height / 2)
    parallel for |data, width, height, parts| part in parts
    {
        for y in losslessPartRow(part, parts, height / 2) until losslessPartRow(part + 1, parts, height / 2)
        {
            let upper = data + cast(u64, y) * cast(u64, width)
            let lower = data + cast(u64, (height - y - 1)) * cast(u64, width)
            var x: s32
            while width - x >= 4
            {
                let top    = load(upper + x)
                let bottom = load(lower + x)
                #static if ADD_GREEN
                {
                    store(upper + x, cast #bit(U32x4, losslessAddGreen(cast #bit(U8x16, bottom))))
                    store(lower + x, cast #bit(U32x4, losslessAddGreen(cast #bit(U8x16, top))))
                }
                else
                {
                    store(upper + x, bottom)
                    store(lower + x, top)
                }

                x += 4
            }

            for column in x until width
            {
                #static if ADD_GREEN
                {
                    let top = upper[column]
                    upper[column] = losslessAddGreen(lower[column])
                    lower[column] = losslessAddGreen(top)
                }
                else
                {
                    swap(ref upper[column], ref lower[column])
                }
            }
        }
    }

    #static if ADD_GREEN
    {
        if height & 1
        {
            let center = data + cast(u64, height >> 1) * cast(u64, width)
            losslessInverseSubtractGreenSpan(Swag.makeSlice(cast([*] u8, center), cast(u64, width) * 4))
        }
    }
}
