#global #[Swag.StrictSafety]
#global public
#global namespace Print

using Core, Pixel

// Supplies independently renderable pages to the shared print dialog. The dialog borrows the
// source for the modal call and invokes its methods serially on background work. Keep page counts
// and dimensions stable until that call returns.
interface IPageSource
{
    // Returns the number of pages in document order.
    mtd pageCount()->u64

    // Returns the dimensions of the zero-based page in points (1/72 inch).
    mtd pageSize(index: u64)->Math.Point fail
        where ends any Pdf.Reader.parser

    // Rasterizes the page region at `scale` pixels per point.
    //
    // The region is in points. Rendering can wait for page data. Long operations
    // should yield to cancellation when [[Swag.isCancelled]] reports it.
    mtd renderPage(index: u64, scale: f32, region: Math.Rectangle)->Image fail
        where ends any Pdf.Reader.parser
        where waits
}
