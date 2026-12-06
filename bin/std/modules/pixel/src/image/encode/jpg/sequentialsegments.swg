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
    private mtd writeEntropyFragment!{HalfHeight: bool}(first, end: u32, result: *EntropyFragment)
    {
        const McuHeight = HalfHeight ? 16_u32 : 8_u32
        .stream    = ref result.bytes
        .outCount  = 0
        .bitBuffer = 0
        .bitCount  = 0
        var dcy, dccb, dccr: s16
        if first
        {
            // Recreate the three DC predictors at the end of the preceding MCU row.
            let width   = cast(u32, .imageX)
            let x       = (width - 1) & ~15_u32
            let y       = first - McuHeight
            let pixels  = unwrap .pixels
            let source  = pixels + (cast(u32, .imageY) - 1 - y) * .stride + cast(u64, x) * .pixelSize
            let columns = width - x
            var cb, cr: [64] s16
            if columns == 16
            {
                .writeMcu!{HalfHeight, true, false, true}(source, 16, McuHeight, cb, cr, ref dcy, ref dccb, ref dccr)
            }
            else
            {
                .writeMcu!{HalfHeight, false, false, true}(source, columns, McuHeight, cb, cr, ref dcy, ref dccb, ref dccr)
            }

            // One MCU emits less than the staging buffer size, so no bytes have escaped.
            .outCount  = 0
            .bitBuffer = 0
            .bitCount  = 0
        }

        .encodeSubsampledRows!{HalfHeight, false, true}(first, end, ref dcy, ref dccb, ref dccr)
        .flushEntropyBytes!{true}()
        .flushStaged()
        result.tailBits = .bitCount
        result.tail     = cast(u32, (.bitBuffer & ((1_u64 << .bitCount) - 1)))
    }

    mtd tryEncodeSubsampledFragments!{HalfHeight: bool}()->bool
    {
        const McuHeight    = HalfHeight ? 16_u32 : 8_u32
        const BlocksPerMcu = HalfHeight ? 6_u64 : 4_u64
        const MaxWorkers   = 4_u32
        const ScratchBytes = 8_u64 * 1024 * 1024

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

        let columns = (cast(u64, .imageX) + 15) / 16
        let height  = cast(u32, .imageY)
        let rows    = (height + McuHeight - 1) / McuHeight

        // The bound includes one code plus amplitude per coefficient, each up to 27 bits.
        const BytesPerBlock = 64 * 27 / 8
        let rowsPerBatch = cast(u32, ScratchBytes / (columns * BlocksPerMcu * BytesPerBlock))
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
                let first        = (start + cast(u32, (index * count / fragmentCount))) * McuHeight
                let end          = Math.min(height, (start + cast(u32, ((index + 1) * count / fragmentCount))) * McuHeight)
                var localEncoder = deref encoder
                localEncoder.writeEntropyFragment!{HalfHeight}(first, end, output)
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
