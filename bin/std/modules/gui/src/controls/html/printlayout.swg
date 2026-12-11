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

impl HtmlPrintLayout
{
    const PointsPerPixel   = 72.0_f32 / 96.0_f32
    const MaxSourceBytes   = 32 * 1024 * 1024_u64
    private const MaxNodes = 262_144_u64
    private const MaxPages = 2_048_u64

    mtd prepare(source: string, content: Math.Point, readerMode: bool) fail
    {
        if source.count > MaxSourceBytes
        {
            fail Errors.OverflowError{}
        }

        try Print.checkCancelled()
        let viewport = Math.Point{content.x / PointsPerPixel, content.y / PointsPerPixel}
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
        try .paginate(viewport.y)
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
            var bottom = Math.min(top + height, end)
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

            .pages.add({top, bottom})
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
    {
        let page = .pages[index]
        let band = Math.Rectangle{0, page.top, .layout.viewport.x, page.bottom - page.top}
        if band.height <= 0
        {
            return
        }

        painter.pushClippingSurfaceRect({content.x, content.y, content.width, band.height * PointsPerPixel})
        defer painter.popClippingRect()
        painter.pushTransform()
        defer painter.popTransform()
        var transform = Math.Transform2.createScale(PointsPerPixel, PointsPerPixel, 0, 0)
        transform.multiply(Math.Transform2.createTranslation(content.x, content.y - page.top * PointsPerPixel))
        painter.setTransform(transform)

        var html = HtmlPainter{layout: ref .layout, painter, renderer: painter.renderer(), images: ref .images,
                               visible: band, canvasVisible: band, transformOverflowClips: true}
        html.paint()
    }
}
