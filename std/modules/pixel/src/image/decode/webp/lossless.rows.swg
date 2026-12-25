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
        let span = spans[index]
        losslessInverseSubtractGreenSpan(span.buffer, span.count)
    }
}

// A prediction reads the pixel to its left and three pixels above it. Workers therefore decode
// bands of rows from the left to the right, each one a slab behind the band above. A slab moves
// one column to the left on each row, which keeps the pixel above and to the right ready.
#[Swag.NoCopy]
private struct PredictionBands
{
    transform: *const LosslessTransform
    data:      [*] u32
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
                    losslessPredictSpan(.transform, .data, y, first, last)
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

    let data  = cast([*] u32, pixels.storage())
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

    var work = PredictionBands{transform: transform, data: data, height: height, slabs: slabs}
    work.finished.resize(bands)
    let shared = ref work
    var group: Swag.TaskGroup
    for 1 until lanes
    {
        group.spawn(func|shared|() { shared.run() })
    }

    work.run()
    group.wait()
}
