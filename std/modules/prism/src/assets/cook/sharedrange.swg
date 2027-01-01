#global internal
#global namespace Cook

using Core, Swag

// Returns the largest index read whole from a shared pack: a part of the memory of the machine, and 64 MiB at least.
func maxSharedIndexBytes()->u64 => Hardware.memoryShare(64 * 1024 * 1024, 64)

// Shared files are stored behind the worker even when their logical bytes can
// be read in place. A blocked mount must never be opened by the render process.
impl Streaming.ISource for CacheTier
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        var first = 0_u64
        while first < reads.count
        {
            let path = reads[first].resource
            var end = first + 1
            while end < reads.count and reads[end].resource == path
            {
                end += 1
            }

            let job = Memory.new!{TierJob}()
            job.kind = .Range
            job.path = path
            job.rangeReads.add(reads[first until end])
            job.rangeCompletion = completions
            .post(job)
            first = end
        }
    }
}

impl CacheTier
{
    mtd readRanges(job: *TierJob)
    {
        if not .isOffline()
        {
            if Swag.jit()
            {
                catch readRangesInProcess(job)
            }
            else
            {
                catch .runRanges(job)
            }
        }

        if not job.found
        {
            for read in job.rangeReads
            {
                read.setFailed("the shared cook range could not be read")
            }
        }

        let queue = unwrap job.rangeCompletion
        queue.push(job.rangeReads.toSlice())
    }
}

private func readRangesInProcess(job: *TierJob) fail
{
    var reader = try SharedPackReader.open(job.path)
    for read in job.rangeReads
    {
        try reader.readRange(read.offset, read.destination[until read.size])
    }
    job.found = true
}

func matchesSharedPack(path: string, producer, key: u64, progress: maybe *AtomicValue!{u64} = null)
    ->struct {found: bool, compressed: bool} fail
{
    var reader = try SharedPackReader.open(path)
    var header: [Streaming.Pack.HeaderSize] u8
    try reader.readRange(0, header, progress)
    let size = try Streaming.Pack.Index.indexSize(header)
    if size < header.count or size > maxSharedIndexBytes() or size > reader.size
    {
        return {false, false}
    }

    var prefix: Array!{u8}
    prefix.resizeUninitialized(size)
    Slice.copy(prefix.toSlice()[until header.count], header)
    try reader.readRange(header.count, prefix.toSlice()[header.count to], progress)
    let index = try Streaming.Pack.Index.parse(prefix.toSlice())
    return {index.producer == producer and index.key == key and index.fileSize() == reader.size, reader.codec != .None}
}

impl Cache
{
    mtd packTier(path: string)->maybe *CacheTier
    {
        let directory = Path.directoryName(path) orelse ""
        for tier in .tiers where tier.shared and tier.path == directory
        {
            return tier
        }
        return null
    }

    mtd packFiles(path: string, local: Streaming.ISource)->Streaming.ISource
    {
        if let tier = .packTier(path)
        {
            return tier
        }
        return local
    }

    mtd readPackPrefix(path: string, limit = U64.Max)->Array!{u8} fail
    {
        if let tier = .packTier(path)
        {
            let source: Streaming.ISource = tier
            var header: [Streaming.Pack.HeaderSize] u8
            try readPackRange(source, path, 0, header)
            let size = try Streaming.Pack.Index.indexSize(header)
            if size < header.count or size > Math.min(limit, maxSharedIndexBytes())
            {
                fail Errors.InvalidFormatError{}
            }

            var prefix: Array!{u8}
            prefix.resizeUninitialized(size)
            Slice.copy(prefix.toSlice()[until header.count], header)
            if size > header.count
            {
                try readPackRange(source, path, header.count, prefix.toSlice()[header.count to])
            }
            return #move prefix
        }

        return try Streaming.Pack.Index.readPrefix(path, limit)
    }
}

func readPackRange(source: Streaming.ISource, path: string, offset: u64, destination: [..] u8) fail
{
    var read = Streaming.Read{resource: String.from(path), offset, size: destination.count,
                              outputSize: destination.count, destination}
    var completions: Streaming.CompletionQueue
    let reads: [1] *Streaming.Read = [ref read]
    source.submit(reads, ref completions)
    let queue = ref completions
    helpUntil(func|queue|()->bool => queue.pending.load() != 0 and queue.active.load() == 0)
    if read.failed
    {
        fail Errors.InvalidFormatError{Errors.mkString(read.error)}
    }
    try read.unpackChunks()
}
