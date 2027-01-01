//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Role: This file decodes the scans of a large progressive image on several workers.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core

// Decoders kept on any machine for a stream that holds many small scans. More workers keep more.
private const MinQueuedScans = 16

// The rows of a scan that later scans can refine.
#[Swag.NoCopy]
internal struct ScanProgress
{
    mutex:    Mutex
    advanced: Condition
    rows:     AtomicValue!{s32}
    #[Swag.GuardedBy("mutex")]
    error: Swag.Error
}

internal impl ScanProgress
{
    mtd publish(rows: s32)
    {
        Sync.scopedLock(ref .mutex)
        .rows.store(rows)
        .advanced.wakeAll()
    }

    // Keeps the error of the scan.
    mtd capture(error: maybe any)
    {
        Sync.scopedLock(ref .mutex)
        .error.capture(error)
    }

    // Raises the error of the scan, when it has one.
    mtd raise() fail
    {
        Sync.scopedLock(ref .mutex)
        try .error.raise()
    }

    // Waits until the scan has finished this number of rows. The scan already runs, and only waits for earlier ones, so that
    // this ends whatever the number of workers.
    mtd waitFor(rows: s32)
    {
        if .rows.load() >= rows
        {
            return
        }

        Sync.scopedLock(ref .mutex)
        while .rows.load() < rows
        {
            #[Swag.Trusted("The earlier scan already runs, and gives its last row even when it fails")]
            {
                .advanced.wait(ref .mutex)
            }
        }
    }
}

internal struct QueuedScan
{
    state:            ScanState
    h:                [MaxHuffTables] HuffTables
    mcuOrg:           [MaxBlocksPerMcu] u32
    blocksPerMcu:     u32
    previousScan:     u32
    previousScanRows: bool
}

private impl QueuedScan
{
    // Decodes the scan `index` of `source`, and publishes its rows in `queue`.
    mtd const run(source: *const Decoder, queue: *const ScanQueue, index: u64)
    {
        var decoder: Decoder
        decoder.stream           = source.stream
        decoder.streamSeek       = .state.entropyStart
        decoder.scan             = .state
        decoder.h                = .h
        decoder.mcuOrg           = .mcuOrg
        decoder.blocksPerMcu     = .blocksPerMcu
        decoder.scanIndex        = cast(u32, index)
        decoder.previousScan     = .previousScan
        decoder.previousScanRows = .previousScanRows
        decoder.prepareInBuffer()
        decoder.primeEntropyBits()
        catch decoder.decodeProgressiveScan(source.componentPlanes(), queue) as e { queue.progressOf(index).capture(e) }

        // A scan that failed must not block the scans that follow it.
        queue.progressOf(index).publish(Swag.S32.Max)
    }
}

internal struct ScanQueue
{
    scans:    Array!{QueuedScan}
    progress: Array!{ScanProgress}     // One for each scan that the queue may hold.
}

private impl ScanQueue
{
    // Returns the progress of a scan, for the lanes that run together.
    mtd const progressOf(index: u64)->*ScanProgress
        where result from .progress
    {
        #[Swag.Trusted("A progress has a lock, what it guards, and an atomic number")]
        {
            return cast #unconst(*ScanProgress, ref .progress[index])
        }
    }

    // Runs the scans of `source` in file order. A scan that waits for a previous one never holds the last free
    // worker, because the previous scan already runs.
    mtd const runLane(source: *const Decoder, next: *AtomicValue!{u64})
    {
        for
        {
            let index = next.add(1)
            if index >= .scans.count
            {
                return
            }

            .scans[index].run(source, me, index)
        }
    }

    // Decodes the queued scans of `source`, and raises the error of the first one that failed.
    mtd flush(laneCount: u64, source: *const Decoder) fail
        where ends .scans
        where lends me
        where lends source
    {
        if .scans.isEmpty()
        {
            return
        }

        var count: AtomicValue!{u64}
        let next = ref count
        let queue: *const ScanQueue = me
        var group: Swag.TaskGroup
        for _ in 1 until Math.min(laneCount, .scans.count)
        {
            group.spawn(func|queue, source, next|() { queue.runLane(source, next) })
        }

        queue.runLane(source, next)
        try group.join()
        for index in .scans.count
        {
            try .progress[index].raise()
        }

        .scans.clear()
    }

    // Copies the state that decodes the current scan of `source`.
    mtd add(source: *const Decoder)
        where ends .scans
    {
        let index = .scans.count
        .progress[index].rows.store(0)
        .scans.resize(index + 1)
        let scan = ref .scans[index]
        scan.state        = source.scan
        scan.state.progressiveFlag = true
        scan.mcuOrg       = source.mcuOrg
        scan.blocksPerMcu = source.blocksPerMcu
        scan.previousScan = NoScan
        for index in source.compsInScan where not source.arithmeticFlag
        {
            let component = source.compList[index]
            if source.spectralStart == 0
            {
                scan.h[source.compDcTab[component]] = source.h[source.compDcTab[component]]
            }

            if source.spectralEnd
            {
                scan.h[source.compAcTab[component]] = source.h[source.compAcTab[component]]
            }
        }

        // Scans that change the same coefficients keep their order. The AC scans of a component
        // also share the masks of its blocks.
        for distance in index
        {
            let earlier  = index - 1 - distance
            let previous = ref .scans[earlier].state
            let related  = source.sequentialFlag ?
                           source.sharesComponent(previous) :
                           source.spectralStart ?
                           previous.spectralStart != 0 and previous.compList[0] == source.compList[0] :
                           previous.spectralStart == 0
            if related
            {
                scan.previousScan     = cast(u32, earlier)
                scan.previousScanRows = previous.compsInScan == source.compsInScan and previous.mcusPerCol == source.mcusPerCol
                break
            }
        }
    }
}

// Returns the offset of the code of the first marker at or after `start`, or the size of the input.
internal func markerOffset(bytes: [..] const u8, start: u64)->u64
{
    var offset = start
    while offset < bytes.count
    {
        let found = Slice.findLinear(bytes[offset to], 0xFF_u8)
        if found == U64.Max
        {
            break
        }

        offset += found + 1
        while offset < bytes.count and bytes[offset] == 0xFF
        {
            offset += 1
        }

        if offset < bytes.count and bytes[offset]
        {
            return offset
        }

        offset += 1
    }

    return bytes.count
}

impl Decoder
{
    // Returns the coefficients of a component.
    mtd const blocksOf(component: u32)->[..] const s16
        where result from .coefficients
    {
        let plane = ref .planes[component]
        let count = cast(u64, plane.blockNumX) * cast(u64, plane.blockNumY)
        return .coefficients.toSlice()[plane.first * 64 until (plane.first + count) * 64]
    }

    // Returns where the scans put the coefficients of each component.
    private mtd const componentPlanes()->[MaxComponents] ScanPlane
        where result from .coefficients or .nonzeroAc
    {
        var result: #returntype
        for component in .compsInFrame
        {
            let plane = ref .planes[component]
            let count = cast(u64, plane.blockNumX) * cast(u64, plane.blockNumY)
            #[Swag.Trusted("The scans that run together change different coefficients, or wait for the row of the one before them")]
            {
                result[component].values    = cast #unconst([..] s16, .blocksOf(component))
                result[component].nonzeroAc = cast #unconst([..] u64, .nonzeroAc.toSlice()[plane.first until plane.first + count])
            }

            result[component].width = cast(u64, plane.blockNumX)
        }

        return result
    }

    // Waits until the previous scan has finished the coefficients of a row.
    mtd beginScanRow(queue: maybe *const ScanQueue, row: s32)
    {
        if queue and .previousScan != NoScan
        {
            queue.progressOf(.previousScan).waitFor(.previousScanRows ? row + 1 : Swag.S32.Max)
        }
    }

    private mtd const sharesComponent(other: *const ScanState)->bool
    {
        for index in .compsInScan
        {
            for earlier in other.compsInScan
            {
                if .compList[index] == other.compList[earlier]
                {
                    return true
                }
            }
        }

        return false
    }

    mtd endScanRow(queue: maybe *const ScanQueue, row: s32)
    {
        if queue
        {
            queue.progressOf(.scanIndex).publish(row + 1)
        }
    }

    // Moves the input to the marker that ends the current scan.
    private mtd skipScan()
    {
        let marker = markerOffset(.stream, cast(u64, .entropyStart))
        .streamSeek = cast(s32, marker < .stream.count ? marker - 1 : .stream.count)
        .eofReached = 0
        .prepareInBuffer()
    }

    // Decodes every scan of a progressive image into its coefficients.
    mtd decodeProgressiveScans() fail
        where ends .metadata
    {
        let laneCount = .parallelLanes()
        var queue: ScanQueue
        queue.progress.resize(Math.max(laneCount * 2, MinQueuedScans))
        for
        {
            var error: Swag.Error
            let found = catch .initScan() into error orelse false

            // Restart markers do not end a scan, so only the decoder of the scan finds its end.
            let queued = found and
                         laneCount > 1 and
                         not .restartInterval and
                         .entropyStart >= 0 and
                         .entropyStart < .streamSize()
            if not queued or queue.scans.count == queue.progress.count
            {
                try queue.flush(laneCount, me)
            }

            try error.raise()
            if not found
            {
                return
            }

            if queued
            {
                queue.add(me)
                .skipScan()
            }
            else
            {
                try .decodeProgressiveScan(.componentPlanes(), null)
                if .arithmeticFlag
                {
                    .skipScan()
                }
            }

            .primeMarkerBits()
        }
    }
}
