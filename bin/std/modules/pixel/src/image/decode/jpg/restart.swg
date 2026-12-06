//! Format: JPEG.
//! Role: Schedules the independent restart intervals of large sequential scans.

#global namespace Jpg

using Swag, Core

private const RestartLanes = 4

private struct RestartChunk
{
    entropyOffset, firstMcuRow, lastMcuRow, nextMarker: s32
}

private func gcd(a, b: s32)->s32
{
    var left  = a
    var right = b
    while right
    {
        let remainder = left % right
        left  = right
        right = remainder
    }

    return left
}

impl Decoder
{
    // One restart interval can straddle rows. The smallest independently
    // decodable row span is the first common multiple of both boundaries.
    mtd restartPlan(bytes: [..] const u8, lanes: s32)->Array!{RestartChunk}
    {
        let quantum = .restartInterval / gcd(.restartInterval, .mcusPerRow)
        let units   = (.mcusPerCol + quantum - 1) / quantum
        let rows    = ((units + lanes - 1) / lanes) * quantum
        if rows >= .mcusPerCol or .entropyStart < 0
        {
            return {}
        }

        let restartCount = (.mcusPerRow * .mcusPerCol - 1) / .restartInterval
        let restartStep  = rows * .mcusPerRow / .restartInterval
        var position     = cast(u64, .entropyStart)
        var seen         = 0
        var result: #returntype
        result.add({.entropyStart, 0, rows, 0})
        while position < bytes.count
        {
            let at = Slice.findLinear(bytes[position to], 0xFF_u8)
            if at == U64.Max
            {
                return {}
            }

            position += at + 1
            while position < bytes.count and bytes[position] == 0xFF
            {
                position += 1
            }

            if position == bytes.count
            {
                return {}
            }

            let marker = bytes[position]
            position += 1
            if marker == 0
            {
                continue
            }

            if marker == 0xD9
            {
                return seen == restartCount ? #move result : Array!{RestartChunk}{}
            }

            if marker != 0xD0 + cast(u8, seen & 7) or seen == restartCount
            {
                return {}
            }

            seen += 1
            if seen % restartStep == 0
            {
                let first = result.count * cast(u64, rows)
                result.add({cast(s32, position), cast(s32, first), Math.min(cast(s32, first) + rows, .mcusPerCol), seen & 7})
            }
        }

        return {}
    }

    mtd decodeRestartChunk(image: *Image, chunk: RestartChunk) fail
    {
        let first = chunk.firstMcuRow * .maxMcuSizeY
        let last  = Math.min(chunk.lastMcuRow * .maxMcuSizeY, .imageSizeY)
        .totalLinesLeft = .imageSizeY - first
        try .decodePixels!{false}(image.pixels.storage(), first, last - first)

        // Finishing at a chunk boundary still validates the restart marker
        // reached by the entropy decoder, exactly as the serial path does.
        if last != .imageSizeY
        {
            try .restartProcess()
        }
    }

    mtd decodeParallelRestarts(image: *Image, bytes: [..] const u8)->bool fail
    {
        if .progressiveFlag or
           not .restartInterval or
           .compsInFrame != 3 or
           .compsInScan != 3 or
           image.byteCount < 16 * 1024 * 1024
        {
            return false
        }

        let lanes = cast(s32, Math.min(Swag.workerCount(), RestartLanes))
        if lanes < 2
        {
            return false
        }

        try checkDecodeCancellation()
        let plan = .restartPlan(bytes, lanes)
        if plan.count < 2
        {
            return false
        }

        var options = .decOptions
        options.decodeMetadata = false
        var group: Swag.TaskGroup
        for chunk in plan.toSlice()[1 to]
        {
            group.spawn(func|bytes, ref options, image, chunk|() fail
            {
                var decoder: Decoder
                try decoder.init(bytes, options)
                try decoder.start()
                decoder.streamSeek     = chunk.entropyOffset
                decoder.eofReached     = 0
                decoder.temFlag        = 0
                decoder.nextRestartNum = chunk.nextMarker
                decoder.prepareInBuffer()
                decoder.primeEntropyBits()
                try decoder.decodeRestartChunk(image, chunk)
            })
        }

        try .decodeRestartChunk(image, plan[0])
        try group.join()
        return true
    }
}
