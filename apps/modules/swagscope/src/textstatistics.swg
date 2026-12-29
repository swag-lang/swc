#global internal

using Core

enum TextStatisticsExtent
{
    Unknown
    Exact
    Sampled
}

// Byte, line, word, and decoded Unicode scalar counts of one text, and how its lines end.
struct TextStatistics
{
    bytes:       u64
    lines:       u64
    words:       u64
    characters:  u64
    lf:          u64      // Lines ended by a lone line feed.
    crlf:        u64      // Lines ended by a carriage return and a line feed.
    cr:          u64      // Lines ended by a lone carriage return.
    unended:     bool     // Whether the text stops on a line with no line break after it.
    longest:     u64      // Characters of the longest line, its line break left out.
    longestLine: u64      // First line with the longest content, one-based; zero when there is none.
    controls:    u64      // Control characters other than a tabulation and the line breaks.
    replaced:    u64      // U+FFFD characters, which is what bytes the encoding cannot read become.
    extent:      TextStatisticsExtent
}

impl TextStatistics
{
    // Names how the lines end: one convention alone, `LF`, or each one with its count, the most
    // frequent first, `CRLF 12 · LF 3`. Empty for a text without a line break.
    mtd const lineEnds()->String
    {
        var ends: [3] struct {name: string, count: u64} = [{name: "LF", count: .lf}, {name: "CRLF", count: .crlf}, {name: "CR", count: .cr}]
        var kinds = 0_u32
        for end in ends where end.count
        {
            kinds += 1
        }

        var result: #returntype
        if kinds == 0
        {
            return result
        }

        // The three counts are sorted by hand: a selection over three entries reads plainly.
        for _ in 3
        {
            var best = Swag.U64.Max
            for end, index in ends where end.count and (best == Swag.U64.Max or end.count > ends[best].count)
            {
                best = index
            }

            if best == Swag.U64.Max
            {
                break
            }

            if result.count
            {
                result += " · "
            }

            result += ends[best].name
            if kinds > 1
            {
                result += Format.toString(" %", ends[best].count)
            }

            ends[best].count = 0
        }

        return result
    }
}

// Counts lines, words, and Unicode scalars across chunks, keeping word boundaries and CRLF pairs intact.
struct TextStatisticsCounter
{
    totals:             TextStatistics
    inWord:             bool
    sawRune:            bool
    previousCr:         bool
    endedWithLineBreak: bool
    lineLength:         u64     // Characters of the line being read so far.
    lineNumber:         u64 = 1
}

impl TextStatisticsCounter
{
    // Counts `text`, the next chunk of the stream.
    mtd append(text: string, sourceBytes: u64 = 0)
    {
        const VectorSize = #sizeof(Math.Simd.U8x16)
        let space = Math.Simd.splat(0x20_u8)
        let del   = Math.Simd.splat(0x7F_u8)
        .totals.bytes += sourceBytes
        var scan = 0_u64
        while scan < text.count
        {
            // A run of printable non-space ASCII has one scalar per byte and stays in the
            // current word and line. Keep controls, whitespace and UTF-8 in the ordinary path.
            if text.count - scan >= VectorSize and text[scan] > 0x20 and text[scan] < 0x7F
            {
                let bytes   = Math.Simd.load(text.buffer + scan)
                let special = Math.Simd.bitmask((bytes <= space) | (bytes >= del))
                let length  = special ? cast(u64, Math.trailingZeros(special)) : VectorSize
                if not .inWord
                {
                    .totals.words += 1
                }

                .inWord             = true
                .sawRune            = true
                .previousCr         = false
                .endedWithLineBreak = false
                .lineLength         += length
                .totals.characters  += length
                scan                += length
                continue
            }

            let {c, eat} = Utf8.decodeRune(text[scan to])
            scan += eat
            if not .sawRune and c == '\uFEFF'
            {
                continue
            }

            .sawRune = true
            .totals.characters += 1
            if c == '\r' or c == '\n'
            {
                if .lineLength > .totals.longest
                {
                    .totals.longest     = .lineLength
                    .totals.longestLine = .lineNumber
                }

                .lineLength = 0
                let startsNextLine = c == '\r' or not .previousCr
                if startsNextLine
                {
                    .totals.lines += 1
                    .lineNumber   += 1
                }

                // A carriage return counts alone until the line feed that pairs it arrives,
                // possibly in the next chunk.
                if c == '\r'
                {
                    .totals.cr += 1
                }
                else if .previousCr
                {
                    .totals.cr   -= 1
                    .totals.crlf += 1
                }
                else
                {
                    .totals.lf += 1
                }

                .previousCr         = c == '\r'
                .endedWithLineBreak = true
                .inWord             = false
                continue
            }

            .previousCr         = false
            .endedWithLineBreak = false
            .lineLength         += 1
            if c == 0xFFFD
            {
                .totals.replaced += 1
            }
            else if c != '\t' and (c < 0x20 or (c >= 0x7F and c < 0xA0))
            {
                .totals.controls += 1
            }

            if Unicode.isSpace(c)
            {
                .inWord = false
                continue
            }

            if not .inWord
            {
                .totals.words += 1
            }

            .inWord = true
        }
    }

    // Returns the counts, closing a last line that does not end with a line break.
    mtd const finish(extent: TextStatisticsExtent = .Unknown)->TextStatistics
    {
        var result = .totals
        if .lineLength > result.longest
        {
            result.longest     = .lineLength
            result.longestLine = .lineNumber
        }

        result.extent = extent
        if .sawRune and not .endedWithLineBreak
        {
            result.lines   += 1
            result.unended = true
        }

        return result
    }

    // Counts the bytes, lines, and words of a UTF-8 file, read in chunks.
    //
    // A count asked to stop returns what it has so far; its owner no longer shows it.
    func loadUtf8(fileName: string)->TextStatistics fail => try countFile(fileName, 0, .Utf8)

    // Counts a file with the same decoder and BOM offset as its editor.
    func countFile(fileName: string, start: u64, encoding: Text.Encoding)->TextStatistics fail
    {
        var stream = try File.openReadLive(fileName)
        try stream.seek(.Begin, start)
        var counter: TextStatisticsCounter
        counter.totals.bytes = start
        while not Swag.isCancelled()
        {
            let previousPosition = try stream.position()
            let chunk = try stream.readTextChunk(256 * 1024, encoding)
            if chunk.isEmpty()
            {
                return counter.finish(.Exact)
            }

            let position = try stream.position()
            counter.append(chunk, position - previousPosition)
        }

        return counter.finish()
    }
}
