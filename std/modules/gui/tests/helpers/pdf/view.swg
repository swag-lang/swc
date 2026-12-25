#global internal

using Swag, Core

// Renders until every page the viewport shows has been decoded and published.
//
// Pages are decoded on a worker, so what one frame shows depends on what has landed by then. A
// test asks for the settled state instead of the first frame, which is also what a reader sees.
func settlePdfView(host: *Gui.Testing.HeadlessHost, view: *Gui.PdfView)
{
    Threading.waitUntil("the pages of the viewport", func|host, view|()->bool
    {
        discard host.render()
        host.fireTimers()

        let range = view.visibleRange()
        for index in range.first to range.last where not view.cache.isResident(index)
        {
            return false
        }

        return not view.cache.isLoading() and not view.preparing
    })
}

// Returns the rectangle one page occupies in the view's canvas, which is what a pointer aims at.
func pdfPageRectOnScreen(view: *Gui.PdfView, index: u64)->Math.Rectangle
{
    let rect   = view.pageRect(index)
    let origin = view.documentOrigin()
    return Math.Rectangle{origin.x + rect.x, origin.y + rect.y, rect.width, rect.height}
}
