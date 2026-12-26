//! Shares the chunks of an OpenEXR part between workers.
//! Each chunk has its own samples in the output, which the coordinates that the file stores decide:
//! no checker can prove it, so this source is the only one of the decoder that is not strict.
//
#global namespace Exr

using Core, Core.Errors, Core.Math

impl Part
{
    mtd const decodeBatches(buffer: [..] const u8, level: Level, index: u32, multipart: bool, linesPerChunk: u64, largePacking: bool, options: DecodeOptions, image: *Image, layout: *const ScanlineLayout, toLinear: [..] const u16, seenChunks: *Array!{bool}) fail
        where ends seenChunks
    {
        let count = .levelChunkCount(level)
        var chunks: Array!{ScanlineChunk}
        chunks.reserve(count)
        var indexError:      Swag.Error
        var compressedBytes: u64
        for chunkIndex in count
        {
            catch
            {
                let chunk = try .readChunk(buffer, level, chunkIndex, index, multipart, linesPerChunk, seenChunks, options.maxDecodedBytes)
                if chunk.pixels.count < chunk.expected
                {
                    compressedBytes += chunk.pixels.count
                }

                chunks.add(chunk)
            } into indexError
            if not indexError.isEmpty()
            {
                break
            }
        }

        let workers = chunks.count >= 2 and (largePacking or compressedBytes >= .parallelCompressedBytes()) ? Swag.workerCount() : 0
        if workers <= 1
        {
            var scratch: ScanlineScratch = {}
            var caches:  ScanlineCaches
            for chunk in chunks
            {
                let cacheable = .isCacheable(deref chunk, deref layout)
                if cacheable and caches.copyRepeated(image, deref chunk)
                {
                    continue
                }

                try .writeScanlineChunk(image, chunk.pixels, chunk.region, deref layout, toLinear, ref scratch)
                if cacheable
                {
                    caches.remember(deref chunk)
                }
            }

            try indexError.raise()
            return
        }

        // Aligned and unique block starts make worker output rows disjoint. Each batch owns
        // its scratch and records its first error, so failures are reported in file order.
        const MaxBatches = 8_u64
        let batches = Math.min(chunks.count, Math.min(cast(u64, workers) * 2, MaxBatches))
        let part    = me
        let table   = ref toLinear
        let work:   [..] const ScanlineChunk = chunks.toSlice()
        var ends:   [MaxBatches + 1] u64
        var errors: [MaxBatches] Swag.Error
        .partitionScanlineBatches(work, compressedBytes, batches, ends)
        parallel for |part, image, layout, table, work, ref ends, ref errors| batch in batches
        {
            var scratch: ScanlineScratch = {}
            var caches:  ScanlineCaches
            let first = ends[batch]
            let end   = ends[batch + 1]
            for chunkIndex in first until end
            {
                let chunk     = work[chunkIndex]
                let cacheable = part.isCacheable(chunk, deref layout)
                if cacheable and caches.copyRepeated(image, chunk)
                {
                    continue
                }

                catch part.writeScanlineChunk(image, chunk.pixels, chunk.region, deref layout, deref table, ref scratch) as e
                {
                    errors[batch].capture(e)
                    break
                }

                if cacheable
                {
                    caches.remember(chunk)
                }
            }
        }

        for batch in batches
        {
            try errors[batch].raise()
        }

        try indexError.raise()
    }

    // Copies the chunks of `work` to the channels that they hold samples of.
    //
    // Chunks cover disjoint samples. Each batch keeps its own scratch and first error, which
    // is reported in file order.
    mtd const copyBatches(work: SampleWork) fail
    {
        const MaxBatches = 8_u64
        let batches = Math.min(work.chunks.count, Math.min(cast(u64, Swag.workerCount()) * 2, MaxBatches))
        let part    = me
        if batches <= 1
        {
            try part.copyChunks(work, 0, work.chunks.count)
            return
        }

        let shared = ref work
        var errors: [MaxBatches] Swag.Error
        parallel for |part, shared, batches, ref errors| batch in batches
        {
            catch part.copyChunks(deref shared, shared.chunks.count * batch / batches, shared.chunks.count * (batch + 1) / batches) as e
            {
                errors[batch].capture(e)
            }
        }

        for batch in batches
        {
            try errors[batch].raise()
        }
    }
}

// Runs `task` over ranges of chunks, on workers when the packed data is large, and reports the first
// error in file order.
func runDeepBatches(chunks: [..] const DeepChunk, task: func||(u64, u64) fail) fail
{
    const MaxBatches    = 8_u64
    const ParallelBytes = 128_u64 * 1024
    var packedBytes: u64
    for chunk in chunks
    {
        packedBytes += chunk.samples.count + chunk.counts.count
    }

    let workers = Swag.workerCount()
    if packedBytes < ParallelBytes or workers <= 1 or chunks.count < 2
    {
        try task(0, chunks.count)
        return
    }

    let batches = Math.min(chunks.count, Math.min(cast(u64, workers) * 2, MaxBatches))
    let count   = chunks.count
    let run     = ref task
    var errors: [MaxBatches] Swag.Error
    parallel for |run, count, batches, ref errors| batch in batches
    {
        catch (deref run)(count * batch / batches, count * (batch + 1) / batches) as e
        {
            errors[batch].capture(e)
        }
    }

    for batch in batches
    {
        try errors[batch].raise()
    }
}
