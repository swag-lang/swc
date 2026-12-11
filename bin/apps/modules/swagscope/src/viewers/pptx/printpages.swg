#global internal
#global namespace Viewers.Pptx

using Core, Gui, Pixel

// Copies the visible slides or drawing pages so the print worker owns a stable document.
struct PrintPages
{
    slides:   Array!{SlidePage}
    viewport: Math.Point
}

impl PrintPages
{
    const PointsPerCssPixel = 72.0_f32 / 96.0_f32

    func capture(presentation: *const Presentation)->PrintPages
    {
        var result: #returntype
        result.viewport = {presentation.width, presentation.height}
        result.slides.add(presentation.slides.toSlice())
        return result
    }
}

impl Gui.Print.IPageSource for PrintPages
{
    mtd impl pageCount()->u64 => .slides.count

    mtd impl pageSize(index: u64)->Math.Point fail
    {
        if index >= .slides.count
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

        let html = .slides[index].canvasHtml(.viewport.x, .viewport.y)
        let tile = Math.Rectangle{region.x / PointsPerCssPixel, region.y / PointsPerCssPixel,
                                  region.width / PointsPerCssPixel, region.height / PointsPerCssPixel}
        return try HtmlView.renderFixedImage(html, .viewport, tile, scale * PointsPerCssPixel)
    }
}
