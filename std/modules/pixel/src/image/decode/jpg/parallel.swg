//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Role: This file renders independent spans of rows of a large image on several workers.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core

// Smaller images decode before the workers can help.
private const ParallelPixels = 256 * 1024

// Pixels that a worker needs to repay its start.
private const LanePixels = 64 * 1024

// What the workers of restart chunks share.
private struct RestartWork
{
    #[Swag.View]
    source: *const Decoder
    #[Swag.View]
    plan:     [..] const RestartChunk
    keepGray: bool
}

impl Decoder
{
    // Returns how many workers share the image. A small image stays on the caller.
    mtd const parallelLanes()->u64
    {
        let pixels = cast(u64, .imageSizeX) * cast(u64, .imageSizeY)
        if pixels < ParallelPixels
        {
            return 1
        }

        return Math.min(cast(u64, Swag.workerCount()), pixels / LanePixels)
    }

    // Prepares a decoder that renders rows of the scan or of the coefficients of `source`.
    // It borrows the input, the tables, and the coefficients, but owns its row buffers.
    private mtd borrow(source: *const Decoder, stream: [..] const u8) fail
        where .stream keeps stream
        where ends .scanLine0
        where ends .scanLine1
        where ends .sampleBuf
    {
        .decOptions           = source.decOptions
        .stream               = stream
        .imageSizeX           = source.imageSizeX
        .imageSizeY           = source.imageSizeY
        .progressiveFlag      = source.progressiveFlag
        .hasJfifMarker        = source.hasJfifMarker
        .hasAdobeMarker       = source.hasAdobeMarker
        .adobeTransform       = source.adobeTransform
        .mapCmyk              = source.mapCmyk
        .simpleCmyk           = source.simpleCmyk
        .cmykMasks            = source.cmykMasks
        .cmykSamples          = source.cmykSamples
        .hasCmykColorKey      = source.hasCmykColorKey
        .keepsInks            = source.keepsInks
        .cmykColorKeyCanMatch = source.cmykColorKeyCanMatch
        .cmykColorKeyMinimum  = source.cmykColorKeyMinimum
        .cmykColorKeyMaximum  = source.cmykColorKeyMaximum
        .compsInFrame         = source.compsInFrame
        .compIdent            = source.compIdent
        .compSampH            = source.compSampH
        .compSampV            = source.compSampV
        .compQuant            = source.compQuant
        try .initFrame()

        .compsInScan     = source.compsInScan
        .compList        = source.compList
        .blocksPerMcu    = source.blocksPerMcu
        .mcusPerRow      = source.mcusPerRow
        .mcusPerCol      = source.mcusPerCol
        .restartInterval = source.restartInterval
        .restartsLeft    = source.restartInterval
        .baselineBlocks  = source.baselineBlocks
    }

    // Decodes the next lines to `rows`, from the last one.
    mtd decodeLines!{Rgb: bool}(source: maybe *const ScanTables, lanes: maybe *const JoinedLanes, rows: Swag.Tile!{u8}, keepGray: bool) fail
        where ends .metadata
        where .metadata apart from source, lanes, rows
    {
        if keepGray
        {
            try .decodeGrayPixels(source, lanes, rows)
        }
        else
        {
            try .decodePixels!{Rgb}(source, lanes, rows)
        }
    }

    // Returns the rows of the lines from `first` on, until `last`. The picture is stored from the bottom.
    private mtd const rowsOf(first, last: s32, stride: u64)->Swag.Rect2
    {
        let end = Math.min(last, .imageSizeY)
        return {0, cast(u32, .imageSizeY - end), cast(u32, stride), cast(u32, end - first)}
    }

    private mtd const strideOf(keepGray: bool)->u64 => cast(u64, .imageSizeX) * (keepGray ? 1_u64 : (.hasCmykColorKey ? 4_u64 : 3_u64))

    // Decodes one span of rows that ends at a restart marker or at the end of the image, to `rows`, which has these rows.
    private mtd decodeRestartChunk!{Rgb: bool}(source: *const ScanTables, rows: Swag.Tile!{u8}, keepGray: bool, chunk: RestartChunk) fail
    {
        let first = chunk.firstMcuRow * .maxMcuSizeY
        let last  = Math.min(chunk.lastMcuRow * .maxMcuSizeY, .imageSizeY)
        .totalLinesLeft = .imageSizeY - first
        try .decodeLines!{Rgb}(source, null, rows, keepGray)

        // Finishing at a chunk boundary still validates the restart marker
        // reached by the entropy decoder, exactly as the serial path does.
        if last != .imageSizeY
        {
            try .restartProcess()
        }
    }

    private mtd decodeRestartChunks!{Rgb: bool}(pixels: [..] u8, keepGray: bool, plan: [..] const RestartChunk) fail
        where lends me
        where lends pixels
        where lends plan
    {
        var places: Array!{Swag.Rect2}
        places.resize(plan.count)
        let stride = .strideOf(keepGray)
        for chunk, index in plan
        {
            places[index] = .rowsOf(chunk.firstMcuRow * .maxMcuSizeY, chunk.lastMcuRow * .maxMcuSizeY, stride)
        }

        let rects = try placeRects(pixels, stride, places.toSlice(), "JPEG spans of rows meet or exceed the image")

        // The first damaged chunk of the file decides the error, whichever worker fails first.
        var errors: Array!{Swag.Error}
        errors.resize(plan.count)
        let slots  = Swag.partsOf(errors.toSlice(), 1)
        let shared = RestartWork{me, plan, keepGray}
        let work   = ref shared
        parallel for |const rects, work, slots| index in rects.count()
        {
            catch
            {
                let chunk = work.plan[index]
                var decoder: Decoder
                try decoder.borrow(work.source, work.source.stream)
                decoder.streamSeek     = chunk.entropyOffset
                decoder.nextRestartNum = chunk.nextMarker
                decoder.prepareInBuffer()
                decoder.primeEntropyBits()
                try decoder.decodeRestartChunk!{Rgb}(ref work.source.tables, rects[index], work.keepGray, chunk)
            } as e
            {
                slots[index][0].capture(e)
            }
        }

        for ref error in errors
        {
            try error.raise()
        }
    }

    // Finished coefficients render in any order. `joined` holds them for a sequential scan.
    private mtd renderCoefficients!{Rgb: bool}(pixels: [..] u8, keepGray: bool, lanes: u64, joined: maybe *const JoinedLanes = null) fail
        where lends me
        where lends pixels
        where lends joined
    {
        let source: *const Decoder = me
        let rows = cast(u64, .mcusPerCol)
        let batches = Math.min(rows, lanes * 4)
        let stride  = .strideOf(keepGray)
        var places: Array!{Swag.Rect2}
        places.resize(batches)
        for batch in batches
        {
            let first = cast(s32, batch * rows / batches)
            let last  = cast(s32, (batch + 1) * rows / batches)
            places[batch] = .rowsOf(first * .maxMcuSizeY, last * .maxMcuSizeY, stride)
        }

        let rects = try placeRects(pixels, stride, places.toSlice(), "JPEG spans of rows meet or exceed the image")

        try parallel for |const rects, source, joined, keepGray, rows, batches| batch in batches
        {
            var decoder: Decoder
            try decoder.renderMcuRows!{Rgb}(source, ref source.tables, joined, source.stream, cast(s32, batch * rows / batches), rects[batch], keepGray)
        }
    }

    // Renders the rows of MCUs from `first` on to `rows`, with the coefficients of `source` or of its lanes.
    private mtd renderMcuRows!{Rgb: bool}(source: *const Decoder, tables: *const ScanTables, joined: maybe *const JoinedLanes, stream: [..] const u8, first: s32, rows: Swag.Tile!{u8}, keepGray: bool) fail
        where .stream keeps stream
        where ends .metadata
        where ends .scanLine0
        where ends .scanLine1
        where ends .sampleBuf
        where .metadata apart from rows, tables, joined
        where .scanLine0 apart from rows, tables, joined
        where .scanLine1 apart from rows, tables, joined
        where .sampleBuf apart from rows, tables, joined
    {
        try .borrow(source, stream)

        // The entropy-coded data has already been read to its end.
        .progressiveFlag = true
        .laneMcuRow      = first
        for component in .compsInFrame
        {
            .blockMcuY[component] = first * (.compsInFrame == 1 ? 1 : .compSampV[component])
        }

        .totalLinesLeft = .imageSizeY - first * .maxMcuSizeY
        try .decodeLines!{Rgb}(tables, joined, rows, keepGray)
    }

    // Decodes the whole image on several workers, or returns false and leaves the scan untouched.
    mtd decodeParallel!{Rgb: bool}(pixels: [..] u8, file: [..] const u8, keepGray: bool)->bool fail
        where ends .metadata
        where lends me
        where lends pixels
        where lends file
    {
        let lanes = .parallelLanes()
        if lanes < 2
        {
            return false
        }

        try checkDecodeCancellation()
        if .progressiveFlag
        {
            try .renderCoefficients!{Rgb}(pixels, keepGray, lanes)
            return true
        }

        if .compsInScan != .compsInFrame
        {
            return false
        }

        if .restartInterval
        {
            let plan = .restartPlan(file, cast(s32, lanes))
            if plan.count >= 2
            {
                try .decodeRestartChunks!{Rgb}(pixels, keepGray, plan.toSlice())
            }

            return plan.count >= 2
        }

        var joined: JoinedLanes
        if not try .decodeLanes(ref joined, file, lanes)
        {
            return false
        }

        try .renderCoefficients!{Rgb}(pixels, keepGray, lanes, ref joined)
        return true
    }
}
