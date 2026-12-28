//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Role: This file decodes the scans of a large progressive image on several workers.
//
#global namespace Jpg

using Swag, Core

// Bounds the decoders kept for a stream that holds many small scans.
private const MaxQueuedScans = 16

// The rows of a scan that later scans can refine.
#[Swag.NoCopy]
internal struct ScanProgress
{
    mutex:    Mutex
    advanced: Condition
    rows:     AtomicValue!{s32}
}

internal impl ScanProgress
{
    mtd publish(rows: s32)
    {
        .mutex.lock()
        defer .mutex.unlock()
        .rows.store(rows)
        .advanced.wakeAll()
    }

    mtd waitFor(rows: s32)
    {
        if .rows.load() >= rows
        {
            return
        }

        .mutex.lock()
        defer .mutex.unlock()
        while .rows.load() < rows
        {
            .advanced.wait(ref .mutex)
        }
    }
}

private struct QueuedScan
{
    decoder:  Decoder
    progress: ScanProgress
    error:    Swag.Error
}

private impl QueuedScan
{
    mtd run()
    {
        catch .decoder.decodeProgressiveScan() as e { .error.capture(e) }

        // A scan that failed must not block the scans that follow it.
        .progress.publish(Swag.S32.Max)
    }
}

private struct ScanQueue
{
    scans: Array!{QueuedScan}
    next:  AtomicValue!{u64}
}

private impl ScanQueue
{
    // Runs the scans in file order. A scan that waits for a previous one never holds the last free
    // worker, because the previous scan already runs.
    mtd runLane()
    {
        for
        {
            let index = .next.add(1)
            if index >= .scans.count
            {
                return
            }

            .scans[index].run()
        }
    }

    // Decodes the queued scans and raises the error of the first one that failed.
    mtd flush(laneCount: u64) fail
    {
        if .scans.isEmpty()
        {
            return
        }

        let queue = me
        .next.store(0)
        var group: Swag.TaskGroup
        for _ in 1 until Math.min(laneCount, .scans.count)
        {
            group.spawn(func|queue|() { queue.runLane() })
        }

        .runLane()
        try group.join()
        for ref scan in .scans
        {
            try scan.error.raise()
        }

        .scans.clear()
    }

    // Copies the state that decodes the current scan of `source`.
    mtd add(source: *const Decoder)
    {
        // Running scans hold the addresses of the ones before them.
        .scans.reserve(MaxQueuedScans)
        let scan     = .scans.emplaceInitAddress()
        let progress = ref scan.progress
        with scan.decoder
        {
            .rowSource       = source
            .scanProgress    = progress
            .stream          = source.stream
            .streamLen       = source.streamLen
            .streamSeek      = source.entropyStart
            .compSampH       = source.compSampH
            .compSampV       = source.compSampV
            .compsInFrame    = source.compsInFrame
            .compsInScan     = source.compsInScan
            .compList        = source.compList
            .compDcTab       = source.compDcTab
            .compAcTab       = source.compAcTab
            .mcuOrg          = source.mcuOrg
            .blocksPerMcu    = source.blocksPerMcu
            .mcusPerRow      = source.mcusPerRow
            .mcusPerCol      = source.mcusPerCol
            .spectralStart   = source.spectralStart
            .spectralEnd     = source.spectralEnd
            .successiveLow   = source.successiveLow
            .successiveHigh  = source.successiveHigh
            .progressiveFlag = true
            .sequentialFlag  = source.sequentialFlag
            .arithmeticFlag  = source.arithmeticFlag
            .conditioning    = source.conditioning
            .entropyStart    = source.entropyStart
            for index in .compsInScan where not .arithmeticFlag
            {
                let component = .compList[index]
                if .spectralStart == 0
                {
                    .h[.compDcTab[component]] = source.h[.compDcTab[component]]
                }

                if .spectralEnd
                {
                    .h[.compAcTab[component]] = source.h[.compAcTab[component]]
                }
            }

            .prepareInBuffer()
            .primeEntropyBits()
        }

        // Scans that change the same coefficients keep their order. The AC scans of a component
        // also share the masks of its blocks.
        for ref earlier in .scans.toSlice()[until .scans.count - 1].reversed()
        {
            let previous = ref earlier.decoder
            let related  = scan.decoder.sequentialFlag ?
                           scan.decoder.sharesComponent(previous) :
                           scan.decoder.spectralStart ?
                           previous.spectralStart != 0 and previous.compList[0] == scan.decoder.compList[0] :
                           previous.spectralStart == 0
            if related
            {
                scan.decoder.previousScan     = ref earlier.progress
                scan.decoder.previousScanRows = previous.compsInScan == scan.decoder.compsInScan and previous.mcusPerCol == scan.decoder.mcusPerCol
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
    // Waits until the previous scan has finished the coefficients of a row.
    mtd beginScanRow(row: s32)
    {
        .previousScan?.waitFor(.previousScanRows ? row + 1 : Swag.S32.Max)
    }

    private mtd const sharesComponent(other: *const Decoder)->bool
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

    mtd endScanRow(row: s32) => .scanProgress?.publish(row + 1)

    // Moves the input to the marker that ends the current scan.
    private mtd skipScan()
    {
        let bytes  = Swag.makeSlice(unwrap .stream, cast(u64, .streamLen))
        let marker = markerOffset(bytes, cast(u64, .entropyStart))
        .streamSeek = cast(s32, marker < bytes.count ? marker - 1 : bytes.count)
        .eofReached = 0
        .prepareInBuffer()
    }

    // Decodes every scan of a progressive image into its coefficients.
    mtd decodeProgressiveScans() fail
        where ends .metadata
    {
        let laneCount = .parallelLanes()
        var queue: ScanQueue
        for
        {
            var error: Swag.Error
            let found = catch .initScan() into error orelse false

            // Restart markers do not end a scan, so only the decoder of the scan finds its end.
            let queued = found and
                         laneCount > 1 and
                         not .restartInterval and
                         .entropyStart >= 0 and
                         .entropyStart < .streamLen
            if not queued or queue.scans.count == MaxQueuedScans
            {
                try queue.flush(laneCount)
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
                try .decodeProgressiveScan()
                if .arithmeticFlag
                {
                    .skipScan()
                }
            }

            .primeMarkerBits()
        }
    }
}
