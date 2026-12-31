#global #[Swag.StrictSafety]
#global public
#global namespace Viewer

using Core

const LineCountScanLimit = 64 * 1024 * 1024_u64     // Bytes one answer of [[Viewer.LineCounter]] may read.
private const LineEstimateSampleCount = 16_u64
private const LineEstimateSampleSize  = 4 * 1024_u64

// Numbers the lines of a text file a viewer shows one window at a time, so a line-number gutter
// keeps counting the lines of the whole file whichever window is resident.
//
// Each answer counts CR, LF, and CRLF from the closest line start already numbered, so walking
// through a file reads every byte about once.
struct LineCounter
{
    numberedOffset: u64         // Byte offset at the start of `numberedLine`.
    numberedLine:   u64 = 1     // Exact whole-file line number at `numberedOffset`.
}

impl LineCounter
{
    // Forgets every offset already numbered, for a file whose bytes or encoding changed.
    mtd reset()
    {
        .numberedOffset = 0
        .numberedLine   = 1
    }

    internal mtd const anchorAt(offset, contentStart: u64)->struct {start: u64, line: u64}
    {
        if offset >= .numberedOffset and .numberedOffset >= contentStart
        {
            return {.numberedOffset, .numberedLine}
        }

        return {contentStart, 1}
    }

    // Returns the number of the line holding byte `offset` of `fileName`, whose text is encoded as
    // `encoding` from byte `contentStart` on, or zero when the file cannot be read there or the
    // answer would read more than `scanLimit` bytes.
    //
    // CR, LF, and CRLF each end one line; bytes in a line ending belong to the preceding line.
    // `offset` must lie on a unit boundary of `encoding` counted from `contentStart`, as any window
    // a text reader decodes from does.
    mtd lineAt(fileName: string, offset: u64, encoding = Text.Encoding.Utf8, contentStart = 0_u64, scanLimit = LineCountScanLimit)->u64
    {
        let {start, line} = .anchorAt(offset, contentStart)
        if offset < start
        {
            return offset == 0 ? 1 : 0
        }

        if offset - start > scanLimit
        {
            return 0
        }

        let readLimit = start > Swag.U64.Max - scanLimit ? Swag.U64.Max : start + scanLimit
        let scan      = .scan(fileName, encoding, start, line, offset, Swag.U64.Max, readLimit)
        if scan.failed or scan.atEnd
        {
            return 0
        }

        .numberedOffset = scan.lineStart
        .numberedLine   = scan.line
        return scan.line
    }

    // Returns the offset of the first byte of line `line` of `fileName`, whose text is encoded as
    // `encoding` from byte `contentStart` on. A line past the last one answers the start of the
    // last line, as a typed position past the end names the end. CR, LF, and CRLF each end one
    // line, and the returned offset follows the complete line ending.
    //
    // Returns `Swag.U64.Max` when `line` is zero, the file cannot be read, or the answer would read
    // more than [[Viewer.LineCountScanLimit]] past the closest line already numbered.
    mtd offsetOfLine(fileName: string, line: u64, encoding = Text.Encoding.Utf8, contentStart = 0_u64)->u64
    {
        if not line
        {
            return Swag.U64.Max
        }

        if line == 1
        {
            return contentStart
        }

        var start     = contentStart
        var startLine = 1_u64
        if line >= .numberedLine and .numberedOffset >= contentStart
        {
            start     = .numberedOffset
            startLine = .numberedLine
        }

        if line == startLine
        {
            return start
        }

        let readLimit = start > Swag.U64.Max - LineCountScanLimit ? Swag.U64.Max : start + LineCountScanLimit
        let scan      = .scan(fileName, encoding, start, startLine, readLimit, line, readLimit)
        if scan.failed or (scan.line != line and not scan.atEnd)
        {
            return Swag.U64.Max
        }

        .numberedOffset = scan.lineStart
        .numberedLine   = scan.line
        return scan.lineStart
    }

    // Estimates a byte offset for a line when an exact scan is too costly.
    //
    // The estimate samples at most 64 KiB in sixteen evenly spaced windows. It does not change
    // the exact line anchor. Returns [[Swag.U64.Max]] when the file cannot be sampled or the
    // samples contain no line breaks, so the caller can distinguish an unavailable estimate.
    mtd estimateOffsetOfLine(fileName: string, line: u64, encoding = Text.Encoding.Utf8, contentStart = 0_u64)->u64
    {
        if not line
        {
            return Swag.U64.Max
        }

        if line == 1
        {
            return contentStart
        }

        var file = catch File.openReadLive(fileName) { return Swag.U64.Max }
        defer file.close()
        let fileSize = catch file.size() { return Swag.U64.Max }
        if fileSize <= contentStart
        {
            return Swag.U64.Max
        }

        let available  = fileSize - contentStart
        let unit       = Text.unitSize(encoding)
        let sampleSize = Math.min(LineEstimateSampleSize, available / unit * unit)
        if not sampleSize
        {
            return Swag.U64.Max
        }

        let feedIndex         = encoding == .Utf16Be or encoding == .Utf32Be ? unit - 1 : 0
        let lastStart         = fileSize - sampleSize
        let intervals         = LineEstimateSampleCount - 1
        var sampledBytes      = 0_u64
        var sampledLineBreaks = 0_u64
        var buffer: Array!{u8}
        buffer.resize(sampleSize)

        for sample in LineEstimateSampleCount
        {
            let span     = lastStart - contentStart
            let relative = span / intervals * sample + span % intervals * sample / intervals
            let start    = contentStart + relative / unit * unit
            discard catch file.seek(.Begin, start) { return Swag.U64.Max }
            let count = catch file.read(buffer.toSlice()) { return Swag.U64.Max }
            if count % unit
            {
                return Swag.U64.Max
            }

            sampledBytes += count
            let source = buffer.toSlice()

            var at         = 0_u64
            var previousCr = false
            while at < count
            {
                let marker = encodedLineBreak(source, at, unit, feedIndex)
                if marker == '\r' or (marker == '\n' and not previousCr)
                {
                    sampledLineBreaks += 1
                }

                previousCr = marker == '\r'

                at += unit
            }
        }

        if not sampledLineBreaks
        {
            return Swag.U64.Max
        }

        let bytesPerLine   = Math.max(sampledBytes / sampledLineBreaks, unit)
        let countedLines   = available / bytesPerLine
        let estimatedLines = countedLines == Swag.U64.Max ? countedLines : countedLines + 1
        let uncertainty    = Math.max(8, estimatedLines / 20)
        if line > estimatedLines and line - estimatedLines > uncertainty
        {
            return Swag.U64.Max
        }

        let lineDelta      = line - 1
        let lastOffset     = available - 1
        let relativeOffset = lineDelta > lastOffset / bytesPerLine ? lastOffset : lineDelta * bytesPerLine
        let offset         = contentStart + relativeOffset
        return contentStart + (offset - contentStart) / unit * unit
    }
}

// Where a line-break count of a [[Viewer.LineCounter]] stopped.
private struct LineScan
{
    line:      u64      // Number of the line the scan stopped in.
    lineStart: u64      // Offset of the first byte of that line.
    atEnd:     bool     // Whether the scan stopped because the file ended.
    failed:    bool     // Whether the file could not be read.
}

impl LineCounter
{
    // Counts the line breaks of `fileName` from `start`, which begins line `line`, and stops at
    // byte `limit`, at the end of the file, or as soon as line `target` begins, whichever comes
    // first.
    //
    // CR, LF, and CRLF each end one line. A marker is one encoded unit, never a byte that happens
    // to be 10 or 13 inside a wider character.
    private mtd const scan(fileName: string, encoding: Text.Encoding, start, line, limit, target, readLimit: u64)->LineScan
    {
        var result: #returntype
        result.line      = line
        result.lineStart = start

        var file = catch File.openReadLive(fileName)
        {
            result.failed = true
            return result
        }

        defer file.close()
        discard catch file.seek(.Begin, start)

        let unit      = Text.unitSize(encoding)
        let feedIndex = encoding == .Utf16Be or encoding == .Utf32Be ? unit - 1 : 0
        let fileSize  = catch file.size()
        {
            result.failed = true
            return result
        }

        let chunkSize = 64 * 1024_u64
        var buffer: Array!{u8}
        buffer.resize(chunkSize)
        var position     = start
        var pendingCr    = false
        var pendingCrEnd = start
        while position < limit and result.line < target
        {
            if Swag.isCancelled()
            {
                result.failed = true
                return result
            }

            let wanted = Math.min(limit - position, chunkSize)
            let count  = catch file.read(buffer.toSlice()[until wanted])
            {
                result.failed = true
                return result
            }

            if not count
            {
                result.atEnd = true
                break
            }

            if count % unit
            {
                result.failed = true
                return result
            }

            let source = buffer.toSlice()
            var index  = 0_u64
            while index < count and result.line < target
            {
                let marker = encodedLineBreak(source, index, unit, feedIndex)
                if pendingCr
                {
                    if marker == '\n'
                    {
                        result.line      += 1
                        result.lineStart = position + index + unit
                        pendingCr        = false
                        index            += unit
                        continue
                    }

                    result.line      += 1
                    result.lineStart = pendingCrEnd
                    pendingCr        = false
                    if result.line >= target
                    {
                        break
                    }
                }

                if marker == '\r'
                {
                    pendingCr    = true
                    pendingCrEnd = position + index + unit
                }
                else if marker == '\n'
                {
                    result.line      += 1
                    result.lineStart = position + index + unit
                }

                index += unit
            }

            position += count
        }

        // A CR starts a line break unless the next encoded unit is LF. At a requested byte
        // boundary, inspect the following unit so offsets between CR and LF remain on the old line.
        if pendingCr and result.line < target
        {
            var pairedWithLf = false
            if pendingCrEnd == limit and limit < fileSize
            {
                if readLimit - limit < unit
                {
                    result.failed = true
                    return result
                }

                discard catch file.seek(.Begin, limit)
                var lookahead: Array!{u8}
                lookahead.resize(unit)
                let lookaheadCount = catch file.read(lookahead.toSlice())
                {
                    result.failed = true
                    return result
                }

                pairedWithLf = lookaheadCount == unit and encodedLineBreak(lookahead.toSlice(), 0, unit, feedIndex) == '\n'
            }

            if not pairedWithLf
            {
                result.line      += 1
                result.lineStart = pendingCrEnd
            }
        }

        return result
    }
}

// Records the exact prefix visited by a line-number batch. A CR stays unresolved until the
// following encoded unit is known, including when a batch stops between CR and LF.
internal struct LineNumberCursor
{
    offset:    u64
    line:      u64 = 1
    pendingCr: bool
}

internal struct LineNumberBatch
{
    cursor:  LineNumberCursor
    numbers: Array!{u64}
}

private impl LineNumberCursor
{
    mtd count(bytes: [..] const u8, start, end, unit, markerIndex: u64)
    {
        while .offset < end
        {
            let marker = encodedLineBreak(bytes, .offset - start, unit, markerIndex)
            if marker == '\n' or .pendingCr
            {
                .line += 1
            }

            .pendingCr = marker == '\r'
            .offset    += unit
        }
    }
}

// Numbers sorted, unit-aligned offsets from an already counted prefix. It visits no more than
// the byte budget, plus one encoded unit of lookahead per read. An incomplete batch returns the
// updated cursor and only the line numbers it reached.
internal func readLineNumbers(source: *File.FileStream,
                              size: u64,
                              encoding: Text.Encoding,
                              offsets: [..] const u64,
                              cursor: LineNumberCursor,
                              byteBudget: u64)->LineNumberBatch fail
{
    var result: #returntype
    result.cursor = cursor
    if not offsets.count
    {
        return result
    }

    let unit     = Text.unitSize(encoding)
    let markerAt = encoding == .Utf16Be or encoding == .Utf32Be ? unit - 1 : 0
    let fileEnd  = size - size % unit
    let last     = offsets[offsets.count - 1]
    let budget   = byteBudget - byteBudget % unit
    if not budget or
       cursor.offset % unit or
       offsets[0] < cursor.offset or
       last < offsets[0] or
       last > fileEnd or
       last % unit
    {
        fail Errors.InvalidFormatError{}
    }

    const ChunkBytes = 64 * 1024_u64
    let scanEnd = cursor.offset + Math.min(last - cursor.offset, budget)
    var bytes: Array!{u8}
    bytes.resize(ChunkBytes + unit)
    var index: u64
    while index < offsets.count and not Swag.isCancelled()
    {
        let start = result.cursor.offset
        let end   = start + Math.min(scanEnd - start, ChunkBytes)
        let piece = bytes.toSlice()[until end - start + Math.min(fileEnd - end, unit)]
        if piece.count and not (try source.readExactAt(start, piece))
        {
            fail Errors.InvalidFormatError{}
        }

        while index < offsets.count and offsets[index] <= end
        {
            let target = offsets[index]
            if target < result.cursor.offset or target % unit
            {
                fail Errors.InvalidFormatError{}
            }

            result.cursor.count(piece, start, target, unit, markerAt)

            // Bytes in a CRLF pair still belong to the preceding line. At EOF or before any
            // other encoded unit the pending CR has already started the next line.
            let paired = target < fileEnd and encodedLineBreak(piece, target - start, unit, markerAt) == '\n'
            result.numbers.add(result.cursor.line + (result.cursor.pendingCr and not paired ? 1 : 0))
            index += 1
        }

        result.cursor.count(piece, start, end, unit, markerAt)
        if end == scanEnd
        {
            break
        }
    }

    return result
}

// Returns the ASCII CR or LF marker in one encoded text unit, or zero for any other unit.
private func encodedLineBreak(bytes: [..] const u8, at, unit, markerIndex: u64)->u8
{
    let marker = bytes[at + markerIndex]
    if marker != '\r' and marker != '\n'
    {
        return 0
    }

    for byte in unit where byte != markerIndex and bytes[at + byte] != 0
    {
        return 0
    }

    return marker
}
