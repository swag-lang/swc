#global namespace PrintDlg

using Core, Pixel, Swag

// Opens the standard print workflow for a still image.
//
// The image is borrowed for the duration of the modal call. `dpi` defines its physical
// size at 100%. The caller supplies the proposed job and PDF file name in `name`.
public func printImage(from: *Surface, image: Image, name: string, dpi = 96.0_f32)
{
    var document: Print.Document
    document.kind     = .Image
    document.name     = name
    document.image    = image
    document.imageDpi = dpi
    show(from, ref document, "")
}

// Opens the standard print workflow for a PDF file.
//
// The preview uses the document's page boxes and rotation. The modal call reads the source
// file as needed, so it must remain available until the workflow ends. `quarterTurns` turns every
// page clockwise from there, as [[Gui.Pdf.Reader.setRotation]] does.
public func printPdf(from: *Surface, fileName: string, quarterTurns = 0_u32)
{
    let name   = Path.fileName(fileName) orelse ""
    var reader = #move catch runWork(from, strings().print_Preparing, func|fileName|()->Pdf.Reader fail
    {
        return try Pdf.Reader.open(fileName)
    }) as e
    {
        reportError(from, e)
        return
    }

    reader.setRotation(quarterTurns)
    var pages = Print.PdfPages{reader: ref reader}
    printPages(from, ref pages, name, fileName)
}

// Opens the standard print workflow for pages supplied by the caller.
//
// `name` proposes the job and PDF file name. When `sourcePath` names the input document, PDF
// export excludes that path. `pages` stays available until the modal call returns.
//
// Set `useSourcePaper` for pages with their own margins. An A4, Letter, or Legal first page
// sets the initial paper and orientation with zero extra margins. The dialog's controls remain
// editable. An unavailable or unsupported first-page size keeps the standard print defaults.
public func printPages(from: *Surface, pages: Print.IPageSource, name: string, sourcePath: string = "", useSourcePaper = false)
{
    var document: Print.Document
    document.kind  = .Pages
    document.name  = name
    document.pages = pages
    document.useSourcePaper = useSourcePaper
    show(from, ref document, sourcePath)
}

// Reflows an in-memory HTML document at the selected printable size and opens the print dialog.
//
// Inline CSS and embedded data images are supported. External resources are ignored. Input is
// limited to 32 MiB, 262,144 document nodes and 2,048 output pages. `name` proposes the job and
// PDF file name. If `sourcePath` names the input document, PDF export excludes that path.
public func printHtml(from: *Surface, html, name: string, sourcePath: string = "")
{
    var document: Print.Document
    document.kind = .Html
    document.name = name
    document.text = html
    show(from, ref document, sourcePath)
}

// Reads a local HTML file into an owned document and opens the paginated print workflow.
//
// `encoding` describes the source bytes. `readerMode` applies the normal HTML reading style.
// The file and its decoded text are each limited to 32 MiB. Inline styles and data images are
// supported, with pagination and file-output rules as in [[Gui.PrintDlg.printHtml]].
public func printHtmlFile(from: *Surface, fileName: string, encoding: Text.Encoding, readerMode = false)
{
    var document: Print.Document
    document.kind       = .Html
    document.name       = Path.fileName(fileName) orelse ""
    document.readerMode = readerMode
    document.text       = #move catch runWork(from, strings().print_Preparing, func|fileName, encoding|()->String fail
    {
        return try readHtmlSource(fileName, encoding)
    }) as e
    {
        reportError(from, e)
        return
    }

    show(from, ref document, fileName)
}

// Opens the print workflow for a local UTF-8 Markdown document.
//
// The print projection keeps headings, emphasis, lists, code and tables. Display math is
// printed as source. Raw HTML uses the same offline rendering rules as [[Gui.PrintDlg.printHtml]].
// Input is limited to 1 MiB, 8,192 lines and 16 KiB per line. PDF export excludes `fileName`.
public func printMarkdownFile(from: *Surface, fileName: string)
{
    var document: Print.Document
    document.kind = .Html
    document.name = Path.fileName(fileName) orelse ""
    document.text = #move catch runWork(from, strings().print_Preparing, func|fileName|()->String fail
    {
        let source = try readHtmlSource(fileName, .Utf8, Markdown.MaxPrintSource)
        return try Markdown.projectForPrint(source)
    }) as e
    {
        reportError(from, e)
        return
    }

    show(from, ref document, fileName)
}

internal func readHtmlSource(fileName: string, encoding: Text.Encoding, limit = HtmlPrintLayout.MaxSourceBytes)->String fail
{
    var input   = try File.openReadRegular(fileName)
    let version = try input.version()
    if version.size() > limit
    {
        fail Errors.OverflowError{}
    }

    var bytes: Array!{u8}
    bytes.resize(version.size())
    const Chunk = 256 * 1024_u64
    var offset = 0_u64
    while offset < bytes.count
    {
        try Print.checkCancelled()
        let next = Math.min(offset + Chunk, bytes.count)
        if not (try input.readExactAt(offset, bytes[offset until next]))
        {
            fail Print.PrintError{.InvalidPage}
        }

        offset = next
    }

    if not version.sameVersion(try input.version())
    {
        fail Print.PrintError{.InvalidPage}
    }

    try Print.checkCancelled()
    let start  = Text.hasBom(bytes.toSlice(), encoding) ? Text.bomLength(encoding) : 0_u64
    let result = Text.decode(bytes[start until bytes.count], encoding)
    if result.count > limit
    {
        fail Errors.OverflowError{}
    }

    return result
}

// Opens the standard print workflow for a plain text file.
//
// `encoding` is the file's encoding. Output uses a fixed-pitch font, with `tabWidth` measured
// in spaces and lines wrapped within the printable width.
public func printText(from: *Surface, fileName: string, encoding: Text.Encoding = .Utf8, tabWidth = 4_u32)
{
    let name = Path.fileName(fileName) orelse ""
    var document: Print.Document
    document.kind     = .Text
    document.name     = name
    document.tabWidth = Math.max(tabWidth, 1)
    document.text     = #move catch runWork(from, strings().print_Preparing, func|fileName, encoding|()->String fail
    {
        return try File.readAllText(fileName, encoding)
    }) as e
    {
        reportError(from, e)
        return
    }

    show(from, ref document, fileName)
}
