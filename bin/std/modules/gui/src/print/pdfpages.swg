#global internal
#global namespace Print

using Core, Pixel

// The print workflow can consume PDF pages without requiring a PDF reader for image or text jobs.
interface IPdfPages
{
    mtd pageCount()->u64
    mtd pageSize(index: u64)->Math.Point fail
    mtd renderPage(index: u64, scale: f32, region: Math.Rectangle)->Image fail
}

// Borrows the reader for the lifetime of the modal print workflow and its jobs.
struct PdfPages
{
    late reader: *Pdf.Reader
}

impl IPdfPages for PdfPages
{
    mtd impl pageCount()->u64 => .reader.pageCount()
    mtd impl pageSize(index: u64)->Math.Point fail => try .reader.pageSize(index)

    mtd impl renderPage(index: u64, scale: f32, region: Math.Rectangle)->Image fail
    {
        let page = try .reader.loadPage(index)
        try checkCancelled()
        return try page.render({scale: scale, sourceRect: region})
    }
}
