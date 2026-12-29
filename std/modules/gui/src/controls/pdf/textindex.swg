#global #[Swag.StrictSafety]
#global internal
#global namespace Pdf

using Core, Core.Math, Pixel

// How far two runs may sit apart vertically, as a share of the taller one, and still be read as
// one line; and the horizontal gap, as a share of the run height, past which two runs on one
// line are two words rather than one split by kerning.
private const TextLineOverlap = 0.5_f32
private const TextWordGap     = 0.18_f32

// One code of a run: the byte range it decoded to inside the run's text, and the horizontal
// span it covers in the item's local units.
struct TextCode
{
    byteStart: u32
    byteEnd:   u32
    x0, x1:    f32
}

// The part of [[Pdf.TextIndex.text]] one page item contributed, with the geometry to put any
// slice of it back on the page.
struct TextRun
{
    item:      u32     // Index of the page item.
    textStart: u64     // Byte range this run holds inside the page text.
    textEnd:   u64
    rect:      Rectangle     // Page-space bounding rectangle.

    // Per-code geometry only exists for an upright run: a rotated or sheared one keeps its
    // bounding rectangle and answers at run granularity.
    axisAligned: bool
    originX:     f32     // Page-space x of the run's local origin.
    scaleX:      f32     // Local-to-page horizontal scale.
    codes:       Array!{TextCode}     // Per-code spans, in text order.
}

// The text of one page in reading order, with the geometry to hit-test, select, and highlight
// it. Runs are ordered as they read — lines from top to bottom, each line from left to right —
// and the page text inserts one space per word gap and one line feed per line break, which is
// the plain-text shape a search or a copy expects.
//
// The runs are laid out on the page turned the way most of its text reads upright, so a table set
// sideways, or a page a reader turned, keeps its lines, and a page's text is the same whatever
// turn it is displayed through.
struct TextIndex
{
    text: String
    runs: Array!{TextRun}

    quarterTurns: u32       // Clockwise turns from the displayed page to the page the runs are laid out on.
    pageSize:     Point     // Size of the displayed page.
}

// Reading-order construction state for one run.
private struct TextRunSeed
{
    run:           TextRun
    text:          string = ""
    yCenter:       f32
    height:        f32
    x:             f32
    lineOrder:     u64
    vertical:      bool
    columnEnd, em: f32
}

impl TextIndex
{
    // Indexes every upright and rotated text item of a page.
    func build(page: *const Page, includeRuns = true)->TextIndex
    {
        var result: #returntype
        result.pageSize     = {page.width, page.height}
        result.quarterTurns = uprightTurns(page)

        var seeds: Array!{TextRunSeed}
        for ref item, itemIndex in page.items
        {
            if item.kind != .Text or item.text.isEmpty()
            {
                continue
            }

            var seed = seedRun(page, item, cast(u32, itemIndex), includeRuns, result.quarterTurns)
            if seed.run.rect.width <= 0 or seed.run.rect.height <= 0
            {
                continue
            }

            seeds.add(#move seed)
        }

        // Lines from top to bottom, then left to right inside a line: content-stream order is
        // paint order, which places a page's header after its watermark and its columns in
        // whatever order the writer emitted them.
        seeds.sort(func(a, b)
        {
            if a.yCenter < b.yCenter
            {
                return -1
            }

            if a.yCenter > b.yCenter
            {
                return 1
            }

            if a.x < b.x
            {
                return -1
            }

            if a.x > b.x
            {
                return 1
            }

            return 0
        })

        var lineStart = 0_u64
        var scan      = 0_u64
        while scan < seeds.count
        {
            // A line ends where the next run no longer overlaps it vertically.
            var lineEnd = scan + 1
            if seeds[scan].vertical
            {
                while lineEnd < seeds.count and continuesColumn(seeds[lineEnd - 1], seeds[lineEnd])
                {
                    lineEnd += 1
                }

                result.emitLine(ref seeds, scan, lineEnd, lineStart != 0, includeRuns)
                lineStart = 1
                scan      = lineEnd
                continue
            }

            var lineBottom = seeds[scan].yCenter + seeds[scan].height * TextLineOverlap
            while lineEnd < seeds.count and
                  not seeds[lineEnd].vertical and
                  seeds[lineEnd].yCenter < lineBottom
            {
                lineBottom = Math.max(lineBottom, seeds[lineEnd].yCenter + seeds[lineEnd].height * TextLineOverlap)
                lineEnd    += 1
            }

            sortLineByX(seeds.toSlice()[scan until lineEnd])
            result.emitLine(ref seeds, scan, lineEnd, lineStart != 0, includeRuns)
            lineStart = 1
            scan      = lineEnd
        }

        return result
    }

    // Returns how many clockwise quarter turns bring most of the page's text upright.
    private func uprightTurns(page: *const Page)->u32
    {
        var weights: [4] u64
        var first = Swag.U32.Max
        for ref item in page.items where item.kind == .Text and not item.text.isEmpty()
        {
            let m = item.transform
            if m.m11 * m.m22 - m.m12 * m.m21 <= 0
            {
                continue
            }

            // A baseline running down the page needs three turns, one running up needs one.
            var turns = 0_u32
            if Math.abs(m.m12) > Math.abs(m.m11)
            {
                turns = m.m12 > 0 ? 3 : 1
            }
            else if m.m11 < 0
            {
                turns = 2
            }

            weights[turns] += item.text.length
            if first == Swag.U32.Max
            {
                first = turns
            }
        }

        // The direction of the first run settles a tie the same way however the page is turned.
        var result = first == Swag.U32.Max ? 0_u32 : first
        for turns in 4_u32 where weights[turns] > weights[result]
        {
            result = turns
        }

        return result
    }

    private func continuesColumn(previous, next: *const TextRunSeed)->bool
    {
        let em = Math.min(previous.em, next.em)
        return next.vertical and
               Math.abs(previous.x - next.x) <= em * 0.125 and
               Math.abs(previous.columnEnd - next.yCenter) <= em * 0.75
    }

    // Appends one line's runs to the page text, separating words by the gaps between them.
    private mtd emitLine(seeds: *Array!{TextRunSeed}, first, last: u64, breakBefore, includeRuns: bool)
    {
        if breakBefore
        {
            .text += "\n"
        }

        var previousRight = seeds[first].run.rect.right()
        for index in first until last
        {
            let seed = ref seeds[index]
            if index != first and not seed.vertical
            {
                let gap = seed.run.rect.x - previousRight
                if gap > seed.run.rect.height * TextWordGap and
                   not .text.isEmpty() and
                   .text.back() != ' '_u8 and
                   seed.text[0] != ' '_u8
                {
                    .text += " "
                }
            }

            let textStart = .text.length
            .text         += seed.text
            previousRight = Math.max(previousRight, seed.run.rect.right())
            if includeRuns
            {
                var run = #move seed.run
                run.textStart = textStart
                run.textEnd   = .text.length
                .runs.add(#move run)
            }
        }
    }

    private func sortLineByX(line: [..] TextRunSeed)
    {
        if line.count < 2
        {
            return
        }

        // Vertically overlapping labels can join most of a map into one line. Sort the
        // range in place, retaining its previous order when two labels share a column.
        for ref seed, index in line
        {
            seed.lineOrder = index
        }

        Slice.sort(line, func(a, b: TextRunSeed)->s32
        {
            if a.x < b.x
            {
                return -1
            }

            if a.x > b.x
            {
                return 1
            }

            return a.lineOrder <=> b.lineOrder
        })
    }

    // Builds the geometry of one text item.
    private func seedRun(page: *const Page, item: *const Item, itemIndex: u32, includeRuns: bool, quarterTurns: u32)->TextRunSeed
    {
        var result: #returntype
        result.run.item = itemIndex
        result.text     = item.text.toString()

        var m = item.transform
        switch quarterTurns
        {
        case 1:  m.multiply(Transform2{0, 1, -1, 0, page.height, 0})
        case 2:  m.multiply(Transform2{-1, 0, 0, -1, page.width, page.height})
        case 3:  m.multiply(Transform2{0, -1, 1, 0, 0, page.width})
        default: break
        }

        let axisAligned = Math.abs(m.m12) < 0.001 and Math.abs(m.m21) < 0.001 and m.m11 > 0 and m.m22 > 0

        // The local box of the run: the origin sits one em above the baseline, so the run
        // occupies local y in [0, fontSize].
        var codes: Array!{TextCode}
        let vertical = item.verticalOffsets.hasValues()
        let local    = vertical ? item.verticalTextBounds() : Rectangle{0, 0, itemLocalWidth(page, item, axisAligned and includeRuns ? ref codes : null), item.fontSize}

        if axisAligned and not vertical
        {
            result.run.axisAligned = true
            result.run.originX     = m.tx
            result.run.scaleX      = m.m11
            result.run.rect        = Math.Rectangle{m.tx, m.ty, local.width * m.m11, item.fontSize * m.m22}
            result.run.codes       = #move codes
        }
        else
        {
            // A rotated run keeps the bounding box of its transformed corners.
            var minX              = Swag.F32.Max
            var minY              = Swag.F32.Max
            var maxX              = -Swag.F32.Max
            var maxY              = -Swag.F32.Max
            let cornersX: [4] f32 = [local.x, local.right(), local.x, local.right()]
            let cornersY: [4] f32 = [local.y, local.y, local.bottom(), local.bottom()]
            for corner in 4
            {
                let px = m.m11 * cornersX[corner] + m.m21 * cornersY[corner] + m.tx
                let py = m.m12 * cornersX[corner] + m.m22 * cornersY[corner] + m.ty
                minX = Math.min(minX, px)
                minY = Math.min(minY, py)
                maxX = Math.max(maxX, px)
                maxY = Math.max(maxY, py)
            }

            result.run.rect = Math.Rectangle{minX, minY, maxX - minX, maxY - minY}
        }

        result.yCenter = result.run.rect.vertCenter()
        result.height  = result.run.rect.height
        result.x       = result.run.rect.x
        if vertical and axisAligned
        {
            var advance: f32
            for amount in item.textAdvances
            {
                advance += amount
            }

            result.vertical  = true
            result.x         = m.tx
            result.em        = item.fontSize * m.m22
            result.yCenter   = m.ty + result.em
            result.columnEnd = result.yCenter + advance * m.m22
        }

        return result
    }

    // Returns the local width of a run and fills its per-code spans.
    //
    // A run whose font resource is missing has no decoded codes; its geometry is estimated from
    // the standard face the decoder matched, one rune per code.
    private func itemLocalWidth(page: *const Page, item: *const Item, codes: maybe *Array!{TextCode})->f32
    {
        var x = 0.0_f32
        if item.textCodes.count and
           item.textCodes.count == item.textAdvances.count and
           item.fontIndex < page.fonts.count
        {
            if not codes
            {
                for advance in item.textAdvances
                {
                    x += advance
                }

                return x
            }

            let font      = ref page.fonts[item.fontIndex]
            var byteStart = 0_u64
            for code, index in item.textCodes
            {
                let codeString = font.codeText(code)
                let byteEnd    = Math.min(byteStart + codeString.length, item.text.length)
                codes.add(TextCode{cast(u32, byteStart), cast(u32, byteEnd), x, x + item.textAdvances[index]})
                x         += item.textAdvances[index]
                byteStart = byteEnd
            }

            // The decoded text and the codes can disagree on a malformed file; keep the byte
            // ranges inside the text whatever happened.
            if byteStart < item.text.length and codes.count
            {
                codes.backPtr().byteEnd = cast(u32, item.text.length)
            }

            return x
        }

        let source = item.text.toString()
        var scan   = 0_u64
        while scan < source.count
        {
            let {c: value, eat} = Utf8.decodeRune(source[scan to])
            let advance         = item.standardFont.glyphWidth(value) * item.fontSize
            codes?.add(TextCode{cast(u32, scan), cast(u32, (scan + eat)), x, x + advance})
            x    += advance
            scan += eat
        }

        return x
    }

    // Returns the byte offset in the page text nearest a page-space point, with how far the
    // answering run was. `Swag.U64.Max` when the page holds no text.
    mtd const positionAt(displayed: Point)->struct { offset: u64, distance: f32 }
    {
        let point = turnedPagePoint(displayed, .pageSize, .quarterTurns)
        var result: #returntype
        result.offset   = Swag.U64.Max
        result.distance = Swag.F32.Max

        for run in .runs
        {
            var dx = 0.0_f32
            if point.x < run.rect.x
            {
                dx = run.rect.x - point.x
            }
            else if point.x > run.rect.right()
            {
                dx = point.x - run.rect.right()
            }

            var dy = 0.0_f32
            if point.y < run.rect.y
            {
                dy = run.rect.y - point.y
            }
            else if point.y > run.rect.bottom()
            {
                dy = point.y - run.rect.bottom()
            }

            // A run on the pointed line beats every run of another line, however close.
            let distance = dy * 4096 + dx
            if distance >= result.distance
            {
                continue
            }

            result.distance = distance
            result.offset   = .offsetInRun(run, point.x)
        }

        return result
    }

    private mtd const offsetInRun(run: *const TextRun, pageX: f32)->u64
    {
        if not run.axisAligned or not run.codes.count or run.scaleX <= 0
        {
            return pageX < run.rect.horzCenter() ? run.textStart : run.textEnd
        }

        let localX = (pageX - run.originX) / run.scaleX
        for code in run.codes
        {
            if localX >= code.x1
            {
                continue
            }

            let middle = (code.x0 + code.x1) * 0.5
            return run.textStart + (localX < middle ? code.byteStart : code.byteEnd)
        }

        return run.textEnd
    }

    // Appends the page-space rectangles covering a byte range of the page text.
    mtd const rangeRects(start, end: u64, rects: *Array!{Rectangle})
        where ends rects
    {
        if end <= start
        {
            return
        }

        for run in .runs
        {
            if end <= run.textStart or start >= run.textEnd
            {
                continue
            }

            var rect = run.rect
            if run.axisAligned and run.codes.count and (start > run.textStart or end < run.textEnd)
            {
                var x0 = Swag.F32.Max
                var x1 = -Swag.F32.Max
                let lo = start > run.textStart ? start - run.textStart : 0
                let hi = end < run.textEnd ? end - run.textStart : run.textEnd - run.textStart
                for code in run.codes
                {
                    if code.byteEnd <= lo or code.byteStart >= hi
                    {
                        continue
                    }

                    x0 = Math.min(x0, code.x0)
                    x1 = Math.max(x1, code.x1)
                }

                if x1 <= x0
                {
                    continue
                }

                rect.x     = run.originX + x0 * run.scaleX
                rect.width = (x1 - x0) * run.scaleX
            }

            rects.add(.displayedRect(rect))
        }
    }

    // Returns where a rectangle of the page the runs are laid out on stands on the displayed page.
    private mtd const displayedRect(rect: Rectangle)->Rectangle
    {
        let size = .quarterTurns & 1 ? Point{.pageSize.y, .pageSize.x} : .pageSize
        return turnedPageRect(rect, size, 4 - .quarterTurns)
    }

    // Returns the word around a byte offset of the page text, the double-click gesture.
    mtd const wordRangeAt(offset: u64)->struct { start: u64, end: u64 }
    {
        var result: #returntype
        let source = .text.toString()
        if not source.count
        {
            return result
        }

        var starts: Array!{u64}
        var words:  Array!{bool}
        var scan = 0_u64
        while scan < source.count
        {
            let {c: value, eat} = Utf8.decodeRune(source[scan to])
            starts.add(scan)
            words.add(Unicode.isLetterOrDigit(value) or value == '_'_rune)
            scan += eat
        }

        starts.add(scan)
        let position  = Math.min(offset, source.count - 1)
        var runeIndex = 0_u64
        for i in words.count where starts[i] <= position
        {
            runeIndex = i
        }

        var lo = runeIndex
        var hi = runeIndex
        if words[runeIndex]
        {
            while lo and words[lo - 1]
            {
                lo -= 1
            }

            while hi + 1 < words.count and words[hi + 1]
            {
                hi += 1
            }
        }

        result.start = starts[lo]
        result.end   = starts[hi + 1]
        return result
    }
}
