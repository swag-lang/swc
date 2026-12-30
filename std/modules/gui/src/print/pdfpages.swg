#global #[Swag.StrictSafety]
#global internal
#global namespace Print

using Core, Pixel

// Borrows the reader for the lifetime of the modal print workflow and its jobs.
struct PdfPages
{
    #[Swag.View]
    late reader: *Pdf.Reader
}

impl IPageSource for PdfPages
{
    mtd impl pageCount()->u64 => .reader.pageCount()
    mtd impl pageSize(index: u64)->Math.Point fail
        where ends any Pdf.Reader.parser => try .reader.pageSize(index)

    mtd impl renderPage(index: u64, scale: f32, region: Math.Rectangle)->Image fail
        where ends any Pdf.Reader.parser
        where waits
    {
        var page = try .reader.loadPage(index)
        try checkCancelled()
        return try page.render({scale: scale, sourceRect: region})
    }
}
