#global internal

using Core, Pixel

public impl HtmlView
{
    // Renders a region of an in-memory HTML document at a fixed layout size.
    //
    // `viewport` and `region` use CSS pixels. `scale` is the number of output pixels per CSS
    // pixel. The region is clipped to the viewport. The returned image owns its pixels.
    //
    // Each call uses a separate CPU renderer with light paper defaults and a selectable canvas
    // ground. With `colors`, unstyled content inherits those theme colors and the canvas uses
    // the theme's view ground. Inline styles and embedded images are supported. External
    // resources are ignored. The source limit is 48 MiB.
    // Each viewport dimension is limited to 16,384 CSS pixels. The output limit is 24 million
    // pixels and 8,192 pixels per axis. Invalid geometry fails with [[Core.Errors.BadParameterError]].
    // Resource limits fail with [[Core.Errors.OverflowError]]. Cancellation returns an empty image.
    func renderFixedImage(source: string, viewport: Math.Point, region: Math.Rectangle, scale: f32, paper = Color.fromArgb(Argb.White),
                          colors: maybe *const ThemeColors = null)->Image fail
    {
        if not Math.isFinite(viewport.x) or
           not Math.isFinite(viewport.y) or
           viewport.x <= 0 or
           viewport.y <= 0 or
           not Math.isFinite(region.x) or
           not Math.isFinite(region.y) or
           not Math.isFinite(region.width) or
           not Math.isFinite(region.height) or
           not Math.isFinite(scale) or
           scale <= 0
        {
            fail Errors.BadParameterError{}
        }

        let tile   = Math.Rectangle.intersect(region, {0, 0, viewport.x, viewport.y})
        let width  = Math.ceil(tile.width * scale)
        let height = Math.ceil(tile.height * scale)
        if width <= 0 or height <= 0
        {
            fail Errors.BadParameterError{}
        }

        if source.count > 48 * 1024 * 1024 or
           viewport.x > 16_384 or
           viewport.y > 16_384 or
           width > 8192 or
           height > 8192 or
           width * height > 24_000_000
        {
            fail Errors.OverflowError{}
        }

        if Swag.isCancelled()
        {
            return {}
        }

        var document = HtmlDocument.create()
        var parser: HtmlParser
        parser.start(ref document)
        parser.feed(source)
        parser.finish()

        var sheet: HtmlStyleSheet
        sheet.parse("q::before { content: open-quote } q::after { content: close-quote }")
        for ref node, index in document.nodes where node.kind == .Element and node.tag == .Style
        {
            discard document.appendInlineStyleSheet(cast(u32, index), ref sheet)
        }

        if Swag.isCancelled()
        {
            return {}
        }

        var canvas = try ImageCanvas.create(cast(s32, width), cast(s32, height))
        let ground = colors ? colors.view_Bk : paper
        canvas.clear(ground)
        let painter  = ref canvas.painter
        let renderer = painter.renderer()

        var theme: Theme
        theme.setupDocumentFonts(renderer)
        var defaults = htmlStyleDefaults(ref theme, colors ? colors : ref theme.colors, {})
        defaults.background = ground
        var pool:     HtmlValuePool
        var resolver: HtmlStyleResolver
        resolver.resolve(ref document, ref sheet, ref pool, defaults, viewport, false, parser.htmlElement)

        var images: HtmlImageCache
        defer images.release()
        var layout: HtmlLayout
        layout.build(ref document, ref resolver, ref theme, ref images)
        layout.layout(viewport.x, viewport.y)
        if Swag.isCancelled()
        {
            return {}
        }

        var transform = Math.Transform2.createScale(scale, scale, 0, 0)
        transform.multiply(Math.Transform2.createTranslation(-tile.x * scale, -tile.y * scale))
        var html = HtmlPainter{layout: ref layout, painter, renderer, images: ref images, visible: tile,
                               canvasVisible: tile, hasDocumentTransform: true, documentTransform: transform,
                               transformOverflowClips: true}
        html.paint()
        return try canvas.toImage()
    }
}
