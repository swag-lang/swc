#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Pptx

using Core, Gui, Pixel

// Copies the visible slides or drawing pages so the print worker owns a stable document. The worker
// decodes a deferred slide while it prints it, and keeps none of them.
struct PrintPages
{
    deck:     Presentation
    viewport: Math.Point
    cache:    SlideCache
}

impl PrintPages
{
    const PointsPerCssPixel = 72.0_f32 / 96.0_f32

    func capture(presentation: *const Presentation)->PrintPages
    {
        var result: #returntype
        result.viewport = {presentation.width, presentation.height}
        result.deck.slides.add(presentation.slides.toSlice())
        result.deck.package = presentation.package
        result.deck.drawing = presentation.drawing
        return result
    }
}

impl Gui.Print.IPageSource for PrintPages
{
    mtd impl pageCount()->u64 => .deck.slides.count

    mtd impl pageSize(index: u64)->Math.Point fail
    {
        if index >= .deck.slides.count
        {
            fail Errors.BadParameterError{}
        }

        return {.viewport.x * PointsPerCssPixel, .viewport.y * PointsPerCssPixel}
    }

    mtd impl renderPage(index: u64, scale: f32, region: Math.Rectangle)->Image fail
    {
        discard try .pageSize(index)
        if Swag.isCancelled()
        {
            return {}
        }

        var html: String
        if .deck.slides[index].deferred
        {
            let page = try .deck.decodeSlide(index, ref .cache)
            html = page.canvasHtml(.viewport.x, .viewport.y)
        }
        else
        {
            html = .deck.slides[index].canvasHtml(.viewport.x, .viewport.y)
        }

        let tile = Math.Rectangle{region.x / PointsPerCssPixel, region.y / PointsPerCssPixel,
                                  region.width / PointsPerCssPixel, region.height / PointsPerCssPixel}
        return try HtmlView.renderFixedImage(html, .viewport, tile, scale * PointsPerCssPixel)
    }
}
