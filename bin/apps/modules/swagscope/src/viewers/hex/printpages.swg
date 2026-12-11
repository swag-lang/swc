#global internal
#global namespace Viewers.Hex

using Core, Gui, Pixel

// Print the conventional byte grid at a fixed physical size. This width keeps 16-digit offsets
// and 16 bytes per row inside A4 and Letter with the standard print margins.
private const PrintPageSize     = Math.Point{520, 600}
private const PrintRowPitch     = 12.0_f32
private const PrintFontSize     = 10.0_f32
private const PrintBytesPerRow  = 16_u64
private const PrintBytesPerPage = PrintBytesPerRow * cast(u64, PrintPageSize.y / PrintRowPitch)

struct PrintPages
{
    fileName: String
    fileSize: u64
    stream:   File.FileStream
}

impl PrintPages
{
    private mtd const count()->u64 => .fileSize ? (.fileSize - 1) / PrintBytesPerPage + 1 : 1

    private mtd const checkIndex(index: u64) fail
    {
        if index >= .count()
        {
            fail Errors.BadParameterError{}
        }
    }

    // Reads only the content of this page. The first render opens the reader on the print worker.
    mtd readPage(index: u64)->Pdf.Page fail
    {
        try .checkIndex(index)
        var page = Pdf.Page.create(PrintPageSize.x, PrintPageSize.y)
        if not .fileSize
        {
            return page
        }

        if not .stream.isOpen()
        {
            var source = try File.openReadLive(.fileName)
            if try source.size() != .fileSize
            {
                fail Errors.InvalidFormatError{}
            }

            .stream = #move source
        }

        let start = index * PrintBytesPerPage
        var bytes: [PrintBytesPerPage] u8
        let range = bytes[until Math.min(.fileSize - start, PrintBytesPerPage)]
        if not try .stream.readExactAt(start, range)
        {
            fail Errors.InvalidFormatError{}
        }

        let digits = .fileSize > 0xFFFF_FFFF ? 16_u64 : 8_u64
        let dump   = formatDump(range, start, PrintBytesPerRow, digits)
        for line, row in Tokenize.split(dump, '\n'_u8, removeEmpty: true)
        {
            page.addText(line, 0, cast(f32, row) * PrintRowPitch, PrintFontSize, font: .Courier)
        }

        return page
    }
}

impl Gui.Print.IPageSource for PrintPages
{
    mtd impl pageCount()->u64 => .count()

    mtd impl pageSize(index: u64)->Math.Point fail
    {
        try .checkIndex(index)
        return PrintPageSize
    }

    mtd impl renderPage(index: u64, scale: f32, region: Math.Rectangle)->Image fail
    {
        let page = try .readPage(index)
        return try page.render({scale: scale, sourceRect: region})
    }
}
