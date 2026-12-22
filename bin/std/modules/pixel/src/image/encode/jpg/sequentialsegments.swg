//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Role: Encode independent scan fragments and join their bits before byte stuffing.
//
#global namespace Jpg

using Core

private struct EntropyFragment
{
    bytes:    ConcatBuffer
    tail:     u32
    tailBits: u32
}

impl Encoder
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

    private mtd writeEntropyFragment!{Units: ScanUnits}(first, end: u32, result: *EntropyFragment)
    {
        const UnitWidth  = Units == .Gray or Units == .Full ? 8_u32 : 16_u32
        const UnitHeight = Units == .Quarter ? 16_u32 : 8_u32
        .stream    = ref result.bytes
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
        result.tailBits = .bitCount
        result.tail     = cast(u32, (.bitBuffer & ((1_u64 << .bitCount) - 1)))
    }

    // Encodes the scan on several workers, or returns false without writing anything.
    mtd tryEncodeFragments!{Units: ScanUnits}()->bool
    {
        const UnitWidth     = Units == .Gray or Units == .Full ? 8_u64 : 16_u64
        const UnitHeight    = Units == .Quarter ? 16_u32 : 8_u32
        const BlocksPerUnit = Units == .Gray ? 1_u64 : Units == .Full ? 3_u64 : Units == .Half ? 4_u64 : 6_u64
        const MaxWorkers    = 4_u32
        const ScratchBytes  = 8_u64 * 1024 * 1024

        let allocator = Swag.getContext().allocator
        let allocatorType: typeinfo = Swag.Allocator
        if not allocator or Swag.kindOf(allocator) != allocatorType or Swag.jit()
        {
            return false
        }

        let workers = Math.min(Swag.workerCount(), MaxWorkers)
        if workers < 3
        {
            return false
        }

        let columns = (cast(u64, .imageX) + UnitWidth - 1) / UnitWidth
        let height  = cast(u32, .imageY)
        let rows    = (height + UnitHeight - 1) / UnitHeight

        // The bound includes one code plus amplitude per coefficient, each up to 27 bits.
        const BytesPerBlock = 64 * 27 / 8
        let rowsPerBatch = cast(u32, ScratchBytes / (columns * BlocksPerUnit * BytesPerBlock))
        if Math.min(rows, rowsPerBatch) < workers
        {
            return false
        }

        let encoder:   *const Encoder = me
        var fragments: [MaxWorkers] EntropyFragment
        let parts = cast([*] EntropyFragment, fragments)
        for var start = 0_u32; start < rows; start += rowsPerBatch
        {
            let count = Math.min(rowsPerBatch, rows - start)

            // One fragment per runner caps the work even on a larger worker pool.
            let fragmentCount = Math.min(count, workers)
            for i in fragmentCount
            {
                parts[i].bytes.clear()
            }

            parallel for |encoder, parts, start, count, fragmentCount, height, allocator| index in fragmentCount
            {
                let output = parts + index
                output.bytes.allocator   = allocator
                output.bytes.granularity = 65_536
                let first        = (start + cast(u32, (index * count / fragmentCount))) * UnitHeight
                let end          = Math.min(height, (start + cast(u32, ((index + 1) * count / fragmentCount))) * UnitHeight)
                var localEncoder = deref encoder
                localEncoder.writeEntropyFragment!{Units}(first, end, output)
            }

            for i in fragmentCount
            {
                let fragment = parts + i
                for bucket in fragment.bytes
                {
                    .appendRawEntropy(unwrap bucket.data, bucket.count)
                }

                if fragment.tailBits
                {
                    .appendEntropyBits(fragment.tailBits, fragment.tail)
                }
            }
        }

        return true
    }
}
