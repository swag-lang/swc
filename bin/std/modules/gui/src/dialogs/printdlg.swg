#global namespace PrintDlg

using Core, Pixel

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
// file as needed, so it must remain available until the workflow ends.
public func printPdf(from: *Surface, fileName: string)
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

    var pages = Print.PdfPages{reader: ref reader}
    printPages(from, ref pages, name, fileName)
}

// Opens the standard print workflow for pages supplied by the caller.
//
// `name` proposes the job and PDF file name. When `sourcePath` names the input document, PDF
// export excludes that path. `pages` stays available until the modal call returns.
public func printPages(from: *Surface, pages: Print.IPageSource, name: string, sourcePath: string = "")
{
    var document: Print.Document
    document.kind  = .Pages
    document.name  = name
    document.pages = pages
    show(from, ref document, sourcePath)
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
