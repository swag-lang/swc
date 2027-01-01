//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Role: Encode independent scan fragments and join their bits before byte stuffing.
//
#global namespace Jpg

using Core

impl Writer
{
    #[Swag.Inline]
    private mtd writeFragmentRows!{Units: ScanUnits}(first, end, left: u32, dcy, dccb, dccr: *s16)
    {
        #static if Units == .Gray or Units == .Full
        {
            .encodeUnitRows!{Units, true}(first, end, left, dcy, dccb, dccr)
        }
        else
        {
            .encodeSubsampledRows!{Units == .Quarter, false, true}(first, end, left, dcy, dccb, dccr)
        }
    }

    // Encodes the rows from `first` until `end`. The bits that fill no byte stay in the accumulator.
    private mtd writeEntropyFragment!{Units: ScanUnits}(first, end: u32)
        where ends .stream
    {
        const UnitWidth  = Units == .Gray or Units == .Full ? 8_u32 : 16_u32
        const UnitHeight = Units == .Quarter ? 16_u32 : 8_u32
        .stream.clear()
        .outCount  = 0
        .bitBuffer = 0
        .bitCount  = 0
        var dcy, dccb, dccr: s16
        if first
        {
            // Recreate the DC predictors at the end of the preceding row of units.
            let last = (cast(u32, .imageX) - 1) & ~(UnitWidth - 1)
            .writeFragmentRows!{Units}(first - UnitHeight, first, last, ref dcy, ref dccb, ref dccr)

            // One unit emits less than the staging buffer size, so no bytes have escaped.
            .outCount  = 0
            .bitBuffer = 0
            .bitCount  = 0
        }

        .writeFragmentRows!{Units}(first, end, 0, ref dcy, ref dccb, ref dccr)
        .flushEntropyBytes!{true}()
        .flushStaged()
    }

    // Appends the scan rows that another writer encoded, whose first byte continues the last one of this writer.
    private mtd appendFragment(part: *const Writer)
        where ends .stream
        where .stream apart from part
    {
        for bucket in part.stream
        {
            .appendRawEntropy(bucket.bytes())
        }

        if part.bitCount
        {
            .appendEntropyBits(part.bitCount, cast(u32, (part.bitBuffer & ((1_u64 << part.bitCount) - 1))))
        }
    }

    // Encodes the scan on several workers, or returns false without writing anything.
    mtd tryEncodeFragments!{Units: ScanUnits}()->bool
        where ends .stream
    {
        const UnitWidth     = Units == .Gray or Units == .Full ? 8_u64 : 16_u64
        const UnitHeight    = Units == .Quarter ? 16_u32 : 8_u32
        const BlocksPerUnit = Units == .Gray ? 1_u64 : Units == .Full ? 3_u64 : Units == .Half ? 4_u64 : 6_u64

        let allocator = Memory.workerAllocator()
        if not allocator or Swag.jit()
        {
            return false
        }

        let columns = (cast(u64, .imageX) + UnitWidth - 1) / UnitWidth
        let height  = cast(u32, .imageY)
        let rows    = (height + UnitHeight - 1) / UnitHeight

        // The bound includes one code plus amplitude per coefficient, each up to 27 bits.
        const BytesPerBlock = 64 * 27 / 8
        let rowsPerBatch = cast(u32, Math.min(Hardware.freeMemoryShare(8 * 1024 * 1024, 64) / (columns * BlocksPerUnit * BytesPerBlock), rows))

        // Each worker takes several rows, or joining its bits costs more than it saves.
        let workers = Math.min(Swag.workerCount(), Math.max(rowsPerBatch / 8, 4))
        if workers < 3 or rowsPerBatch < workers
        {
            return false
        }

        var parts: Array!{Writer}
        parts.resize(workers)
        for ref part in parts
        {
            .sharePicture(part)
            part.stream.allocator   = allocator
            part.stream.granularity = 65_536
        }

        for var start = 0_u32; start < rows; start += rowsPerBatch
        {
            let count = Math.min(rowsPerBatch, rows - start)

            // One fragment per runner caps the work even on a larger worker pool.
            let fragmentCount = Math.min(count, workers)
            parallel for |ref parts, start, count, fragmentCount, height| index in fragmentCount
            {
                let first = (start + cast(u32, (index * count / fragmentCount))) * UnitHeight
                let end   = Math.min(height, (start + cast(u32, ((index + 1) * count / fragmentCount))) * UnitHeight)
                parts[index].writeEntropyFragment!{Units}(first, end)
            }

            for i in fragmentCount
            {
                .appendFragment(ref parts[i])
            }
        }

        return true
    }
}
