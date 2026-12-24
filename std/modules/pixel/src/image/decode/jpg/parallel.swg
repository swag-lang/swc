//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Role: This file renders independent spans of rows of a large image on several workers.
//
#global namespace Jpg

using Swag, Core

internal const ScanLanes = 4

// Smaller images decode before the workers can help.
private const ParallelPixels = 256 * 1024

impl Decoder
{
    // Returns how many workers share the image. A small image stays on the caller.
    mtd const parallelLanes()->u64
    {
        if cast(u64, .imageSizeX) * cast(u64, .imageSizeY) < ParallelPixels
        {
            return 1
        }

        return Math.min(cast(u64, Swag.workerCount()), ScanLanes)
    }

    // Prepares a decoder that renders rows of the scan or of the coefficients of `source`.
    // It borrows the input, the tables, and the coefficients, but owns its row buffers.
    private mtd borrow(source: *const Decoder) fail
    {
        .decOptions           = source.decOptions
        .stream               = source.stream
        .streamLen            = source.streamLen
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
        for index in .blocksPerMcu where not .progressiveFlag
        {
            .baselineBlocks[index].previousDc = ref .lastDcVal[source.mcuOrg[index]]
        }
    }

    // Decodes a span of lines, counted from the top of the image.
    mtd decodeLines!{Rgb: bool}(pixels: [*] u8, keepGray: bool, firstLine: s32 = 0, lineCount: s32 = 0) fail
        where ends .metadata
    {
        if keepGray
        {
            try .decodeGrayPixels(pixels, firstLine, lineCount)
        }
        else
        {
            try .decodePixels!{Rgb}(pixels, firstLine, lineCount)
        }
    }

    // Decodes one span of rows that ends at a restart marker or at the end of the image.
    private mtd decodeRestartChunk!{Rgb: bool}(pixels: [*] u8, keepGray: bool, chunk: RestartChunk) fail
    {
        let first = chunk.firstMcuRow * .maxMcuSizeY
        let last  = Math.min(chunk.lastMcuRow * .maxMcuSizeY, .imageSizeY)
        .totalLinesLeft = .imageSizeY - first
        try .decodeLines!{Rgb}(pixels, keepGray, first, last - first)

        // Finishing at a chunk boundary still validates the restart marker
        // reached by the entropy decoder, exactly as the serial path does.
        if last != .imageSizeY
        {
            try .restartProcess()
        }
    }

    private mtd decodeRestartChunks!{Rgb: bool}(pixels: [*] u8, keepGray: bool, plan: [..] const RestartChunk) fail
    {
        // The first damaged chunk of the file decides the error, whichever worker fails first.
        var errors: [ScanLanes] Swag.Error
        let source: *const Decoder = me
        let shared = ref errors
        var group:  Swag.TaskGroup
        for chunk, index in plan where index
        {
            group.spawn(func|source, pixels, keepGray, chunk, shared, index|()
            {
                catch
                {
                    var decoder: Decoder
                    try decoder.borrow(source)
                    decoder.streamSeek     = chunk.entropyOffset
                    decoder.nextRestartNum = chunk.nextMarker
                    decoder.prepareInBuffer()
                    decoder.primeEntropyBits()
                    try decoder.decodeRestartChunk!{Rgb}(pixels, keepGray, deref chunk)
                } as e
                {
                    cast([*] Swag.Error, shared)[index].capture(e)
                }
            })
        }

        try .decodeRestartChunk!{Rgb}(pixels, keepGray, plan[0])
        group.wait()
        for ref error in errors
        {
            try error.raise()
        }
    }

    // Finished coefficients render in any order. `joined` holds them for a sequential scan.
    private mtd renderCoefficients!{Rgb: bool}(pixels: [*] u8, keepGray: bool, lanes: u64, joined: maybe *const JoinedLanes = null) fail
    {
        let source: *const Decoder = me
        let rows    = cast(u64, .mcusPerCol)
        let batches = Math.min(rows, lanes * 4)
        try parallel for |source, joined, pixels, keepGray, rows, batches| batch in batches
        {
            let first = cast(s32, batch * rows / batches)
            let last  = cast(s32, (batch + 1) * rows / batches)
            var decoder: Decoder
            try decoder.borrow(source)

            // The entropy-coded data has already been read to its end.
            decoder.progressiveFlag = true
            decoder.rowSource       = source
            decoder.rowLanes        = joined
            decoder.laneMcuRow      = first
            for component in decoder.compsInFrame
            {
                decoder.blockMcuY[component] = first * (decoder.compsInFrame == 1 ? 1 : decoder.compSampV[component])
            }

            let firstLine = first * decoder.maxMcuSizeY
            let lastLine  = Math.min(last * decoder.maxMcuSizeY, decoder.imageSizeY)
            decoder.totalLinesLeft = decoder.imageSizeY - firstLine
            try decoder.decodeLines!{Rgb}(pixels, keepGray, firstLine, lastLine - firstLine)
        }
    }

    // Decodes the whole image on several workers, or returns false and leaves the scan untouched.
    mtd decodeParallel!{Rgb: bool}(pixels: [*] u8, file: [..] const u8, keepGray: bool)->bool fail
        where ends .metadata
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
