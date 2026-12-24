#global internal

using Core, Pixel

// Owns one stable CPU layout. The print plan keeps it at a fixed address until the last page.
#[Swag.NoCopy]
struct HtmlPrintLayout
{
    document: HtmlDocument
    pool:     HtmlValuePool
    fonts:    FontCache
    theme:    Theme
    images:   HtmlImageCache
    layout:   HtmlLayout
    pages:    Array!{HtmlPageSlice}
}

// The header rows of one table, and the table they head.
private struct HtmlPrintHeader
{
    tableTop:    f32
    tableBottom: f32
    top:         f32
    bottom:      f32
    left:        f32
    width:       f32
}

impl HtmlPrintLayout
{
    const PointsPerPixel   = 72.0_f32 / 96.0_f32
    const MaxSourceBytes   = 32 * 1024 * 1024_u64
    private const MaxNodes = 262_144_u64
    private const MaxPages = 2_048_u64

    mtd prepare(source: string, content: Math.Point, readerMode: bool) fail
    {
        let viewport = Math.Point{content.x / PointsPerPixel, content.y / PointsPerPixel}
        discard try .prepareLayout(source, viewport, readerMode)
        try .paginate(viewport.y)
    }

    mtd prepareLayout(source: string, viewport: Math.Point, readerMode: bool)->u32 fail
    {
        if source.count > MaxSourceBytes
        {
            fail Errors.OverflowError{}
        }

        try Print.checkCancelled()
        .document = HtmlDocument.create()
        var parser: HtmlParser
        parser.start(ref .document)
        const ChunkSize = 64 * 1024_u64
        var offset = 0_u64
        while offset < source.count
        {
            let end = Math.min(offset + ChunkSize, source.count)
            parser.feed(source[offset until end])
            if .document.nodes.count > MaxNodes
            {
                fail Errors.OverflowError{}
            }

            offset = end
            try Print.checkCancelled()
        }

        parser.finish()

        var sheet: HtmlStyleSheet
        sheet.parse("q::before { content: open-quote } q::after { content: close-quote }")
        for ref node, index in .document.nodes where node.kind == .Element and node.tag == .Style
        {
            try Print.checkCancelled()
            discard .document.appendInlineStyleSheet(cast(u32, index), ref sheet)
        }

        if readerMode
        {
            sheet.parse(HtmlReaderStyleSheet)
        }

        .theme.setupDocumentFonts(ref .fonts)
        var defaults = htmlStyleDefaults(ref .theme, ref .theme.colors, {})
        defaults.background = Color.fromArgb(Argb.White)
        var resolver: HtmlStyleResolver
        resolver.resolve(ref .document, ref sheet, ref .pool, defaults, viewport, false, parser.htmlElement)
        try Print.checkCancelled()
        .layout.build(ref .document, ref resolver, ref .theme, ref .images)
        .layout.layout(viewport.x, viewport.y)
        return parser.bodyElement
    }

    // Page boundaries avoid laid-out text lines and replaced objects when they fit the paper.
    // Overlapping content can leave no safe break. In that case the next band starts at the same
    // boundary where the preceding one ends, so even oversized content remains available.
    private mtd paginate(height: f32) fail
    {
        let end = .layout.documentHeight
        if not Math.isFinite(end) or Math.ceil(end / height) > MaxPages
        {
            fail Errors.OverflowError{}
        }

        var spans: Array!{HtmlPageSlice}
        for ref box, index in .layout.boxes
        {
            if (index & 255) == 0
            {
                try Print.checkCancelled()
            }

            let style = .layout.constStyle(box.style)
            if not style.visible
            {
                continue
            }

            if box.kind == .Replaced
            {
                spans.add({box.rect.y, box.rect.bottom()})
            }

            for line in box.lines
            {
                spans.add({line.top, line.top + line.height})
            }
        }

        var headers: Array!{HtmlPrintHeader}
        for ref box in .layout.boxes where box.kind == .Table
        {
            var header = HtmlPrintHeader{box.rect.y, box.rect.bottom(), 0, 0, box.rect.x, box.rect.width}
            var first  = true
            for row in box.children
            {
                let rowBox = .layout.boxes[row]
                if rowBox.kind != .TableRow or rowBox.node == HtmlNoNode
                {
                    break
                }

                let parent = .document.constNode(rowBox.node).parent
                if parent == HtmlNoNode or .document.constNode(parent).tag != .THead
                {
                    break
                }

                if first
                {
                    header.top = rowBox.rect.y
                    first      = false
                }

                header.bottom = rowBox.rect.bottom()
            }

            if header.bottom > header.top
            {
                headers.add(header)
            }
        }

        spans.sort(func(first, second) => first.top <=> second.top)
        var merged: Array!{HtmlPageSlice}
        for span in spans
        {
            if merged.isEmpty() or span.top >= merged.back().bottom - 0.01
            {
                merged.add(span)
            }
            else
            {
                let last = merged.backPtr()
                last.bottom = Math.max(last.bottom, span.bottom)
            }
        }

        var top   = 0.0_f32
        var index = 0_u64
        while top < end
        {
            try Print.checkCancelled()

            // A table that continues on this page repeats its header rows above the slice,
            // as long as they leave room for body rows.
            var page = HtmlPageSlice{top, 0}
            var best = HtmlPrintHeader{}
            var seen = false
            for header in headers where header.tableTop < top - 0.5 and
                                        top < header.tableBottom - 0.5 and
                                        header.bottom <= top + 0.5 and
                                        header.bottom - header.top < height * 0.5 and
                                        (not seen or header.tableTop >= best.tableTop)
            {
                best = header
                seen = true
            }

            var room = height
            if seen
            {
                page.headerTop    = best.top
                page.headerBottom = best.bottom
                page.headerLeft   = best.left
                page.headerWidth  = best.width
                room = height - (best.bottom - best.top)
            }

            var bottom = Math.min(top + room, end)
            while index < merged.count and merged[index].bottom <= bottom + 0.01
            {
                index += 1
            }

            if bottom < end and
               index < merged.count and
               merged[index].top > top + 0.5 and
               merged[index].top < bottom
            {
                bottom = merged[index].top
            }

            page.bottom = bottom
            .pages.add(page)
            top = bottom
            if .pages.count > MaxPages
            {
                fail Errors.OverflowError{}
            }
        }

        if .pages.isEmpty()
        {
            .pages.add({})
        }
    }

    mtd draw(painter: *Painter, content: Math.Rectangle, index: u64)
        where ends painter
    {
        let page = .pages[index]
        let band = Math.Rectangle{0, page.top, .layout.viewport.x, page.bottom - page.top}
        if band.height <= 0
        {
            return
        }

        var top = content.y
        if page.headerBottom > page.headerTop
        {
            let header = Math.Rectangle{page.headerLeft, page.headerTop, page.headerWidth, page.headerBottom - page.headerTop}
            let clip   = Math.Rectangle{content.x + header.x * PointsPerPixel, top, header.width * PointsPerPixel, header.height * PointsPerPixel}
            .paintBand(painter, clip, header, content.x, top)
            top += header.height * PointsPerPixel
        }

        .paintBand(painter, {content.x, top, content.width, band.height * PointsPerPixel}, band, content.x, top)
    }

    // Draws the source interval `band` with its top-left at `left`, `top` on the page, clipped to `clip`.
    private mtd paintBand(painter: *Painter, clip: Math.Rectangle, band: Math.Rectangle, left, top: f32)
    {
        painter.pushClippingSurfaceRect(clip)
        defer painter.popClippingRect()
        painter.pushTransform()
        defer painter.popTransform()
        var transform = Math.Transform2.createScale(PointsPerPixel, PointsPerPixel, 0, 0)
        transform.multiply(Math.Transform2.createTranslation(left, top - band.y * PointsPerPixel))
        painter.setTransform(transform)

        var html = HtmlPainter{layout: ref .layout, painter, renderer: painter.renderer(), images: ref .images,
                               visible: band, canvasVisible: band, transformOverflowClips: true}
        html.paint()
    }
}

// A measured line beginning in a body block.
public struct HtmlMeasuredLine
{
    public
    {
        block:  u64     // Index of the direct body div.
        offset: u64     // UTF-8 byte offset in the supplied markup.
        top:    f32     // CSS pixels from the top of the measured block.
    }
}

private struct HtmlSourceCursor
{
    node = HtmlNoNode
    raw:     u64
    decoded: u64
}

private impl HtmlSourceCursor
{
    mtd resolve(document: *const HtmlDocument, item: *const HtmlInlineItem)->u64
    {
        let text = document.constNode(item.node)
        if not (text.text.start & HtmlBuiltText)
        {
            return cast(u64, text.text.start) + item.sourceStart
        }

        if .node != item.node or item.sourceStart < .decoded
        {
            .node    = item.node
            .raw     = text.sourceOffset
            .decoded = 0
        }

        let source = document.source()
        while .decoded < item.sourceStart and .raw < source.count and source[.raw] != '<'_u8
        {
            if source[.raw] == '&'_u8
            {
                let entity = htmlDecodeEntity(source, .raw)
                if entity.eat
                {
                    var encoded: [4] u8
                    .decoded += Utf8.encodeRune(encoded, entity.first)
                    if entity.second
                    {
                        .decoded += Utf8.encodeRune(encoded, entity.second)
                    }

                    .raw += entity.eat
                    continue
                }
            }

            .raw     += 1
            .decoded += 1
        }

        return .decoded == item.sourceStart ? .raw : Swag.U64.Max
    }
}

public impl HtmlView
{
    // Measures the height in CSS pixels of each direct div child of a document's body.
    //
    // The viewport uses CSS pixels. Measurements use the CPU document fonts without creating
    // a window or loading external resources. Missing layout boxes have height zero.
    // The source is bounded to 32 MiB. Invalid dimensions fail with [[Core.Errors.BadParameterError]].
    // When `lineStarts` is supplied, appends the measured line boundaries after line one of
    // each direct paragraph in the requested blocks. A line with no source text has no boundary.
    func measureBodyBlocks(source: string, viewport: Math.Point, lineStarts: maybe *Array!{HtmlMeasuredLine} = null, firstLineBlock = 0_u64)->Array!{f32} fail
        where ends lineStarts
    {
        if not Math.isFinite(viewport.x) or
           not Math.isFinite(viewport.y) or
           viewport.x <= 0 or
           viewport.x > 16_384 or
           viewport.y <= 0 or
           viewport.y > 16_384
        {
            fail Errors.BadParameterError{}
        }

        var plan:    HtmlPrintLayout
        let body = try plan.prepareLayout(source, viewport, false)
        var heights: #returntype
        if body != HtmlNoNode
        {
            for child in plan.document.children(body) where plan.document.constNode(child).tag == .Div
            {
                let box = plan.layout.nodeBox.tryFind(child)
                if lineStarts and box and heights.count >= firstLineBlock
                {
                    var cursor: HtmlSourceCursor
                    let top = plan.layout.boxes[box.value].rect.y
                    for paragraph in plan.document.children(child) where plan.document.constNode(paragraph).tag == .P
                    {
                        let paragraphBox = plan.layout.nodeBox.tryFind(paragraph)
                        if not paragraphBox
                        {
                            continue
                        }

                        let measured = ref plan.layout.boxes[paragraphBox.value]
                        for line, index in measured.lines where index
                        {
                            for itemIndex in line.first until line.last
                            {
                                let item = ref measured.items[itemIndex]
                                if item.kind != .Text or item.node == HtmlNoNode
                                {
                                    continue
                                }

                                let offset = cursor.resolve(ref plan.document, item)
                                if offset != Swag.U64.Max
                                {
                                    lineStarts.add({heights.count, offset, line.top - top})
                                }

                                break
                            }
                        }
                    }
                }

                heights.add(box ? plan.layout.boxes[box.value].rect.height : 0)
            }
        }

        return heights
    }
}
