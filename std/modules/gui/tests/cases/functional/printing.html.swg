#global private

using Core, Core.Math, Pixel, Gui.Print

// Print reads the selected encoding and owns a stable, BOM-free copy of the source.
#test
{
    let path = Testing.tempFilePath("gui-html-print-source-", ".html")
    defer discard catch File.delete(path)
    const Source: [18] u8 = [0xFF, 0xFE, '<'_u8, 0, 'p'_u8, 0, '>'_u8, 0, 0xE9, 0,
                             '<'_u8, 0, '/'_u8, 0, 'p'_u8, 0, '>'_u8, 0]
    discard expect File.writeAllBytes(path, Source)
    let text = expect PrintDlg.readHtmlSource(path, .Utf16Le)
    expect File.delete(path)
    Swag.require(text == "<p>é</p>")
}

// Reader View uses the same page-furniture rules in print as on the screen.
#test
{
    var document = Document{kind: .Html, text: #raw "<nav style='height:1200px'>Links</nav><main>Article</main>"}
    let paper    = Sheet{{150, 110}, {0, 0, 150, 110}}
    let styled   = expect prepare(ref document, paper, {margin: 15})
    Swag.require(styled.pageCount > 1)

    document.readerMode = true
    let reading = expect prepare(ref document, paper, {margin: 15})
    Swag.require(reading.pageCount == 1)
}

// Print the complete projection, with each sheet's printable width and independent page range.
#test
{
    const Source = #raw """

        <html><body style="margin:0">
        <div style="height:120px;background:#ff0000"></div>
        <table style="width:100%;height:80px;background:#00ff00"><tr><td>Middle page</td></tr></table>
        <div style="height:94px;background:#0000ff">Later content</div>
        </body></html>

        """
    var document = Document{kind: .Html, text: Source}
    let setup    = PageSetup{margin: 15}
    let paper    = Sheet{{150, 110}, {0, 0, 150, 110}}
    let layout   = expect prepare(ref document, paper, setup)
    Swag.require(layout.pageCount >= 3 and not expect layout.clips(0, layout.pageCount))
    Swag.require(layout.content == Rectangle{15, 15, 120, 80})

    let first = expect layout.render(0, 72)
    let last  = expect layout.render(layout.pageCount - 1, 144)
    Swag.require(first.pixelColor(20, 20) == Argb.Red)
    Swag.require(first.pixelColor(14, 20) == Argb.White)
    Swag.require(last.pixelColor(40, 35) == Argb.Blue)
    Swag.require(last.pixelColor(28, 35) == Argb.White)
    Swag.require(last.width == 300 and last.height == 220)

    let tall   = Sheet{{150, 310}, {0, 0, 150, 310}}
    let reflow = expect prepare(ref document, tall, setup)
    Swag.require(reflow.pageCount == 1)

    let output = Testing.tempFilePath("gui-html-print-range-", ".pdf")
    defer discard catch File.delete(output)
    expect Print.writePdf(ref layout, {first: layout.pageCount - 1, end: layout.pageCount}, output)
    let pdf = expect Pdf.Reader.open(output)
    Swag.require(pdf.pageCount() == 1)
}

// A row near the band boundary starts on the next page instead of bisecting the text.
#test
{
    var document = Document{kind: .Html, text: #raw """

        <body style="margin:0"><div style="height:90px"></div>
        <p style="margin:0;line-height:24px;color:#070">One line of text</p></body>

        """}
    let paper    = Sheet{{90, 75}, {0, 0, 90, 75}}
    let layout   = expect prepare(ref document, paper, {margin: 0})
    let pages    = (unwrap layout.html).pages.toSlice()
    Swag.require(pages.count == 2)
    Swag.require(pages[0].top == 0 and pages[0].bottom == 90)
    Swag.require(pages[1].top == 90 and pages[1].bottom >= 114)
}

// A table that continues on a later page repeats its header rows above the body rows it shows
// there, and a table without header rows does not.
#test
{
    var rows: String
    for index in 6
    {
        rows += Format.toString("<tr style=\"background:#0000ff\"><td>Row %</td></tr>", index + 1)
    }

    const Style = "<style>td{height:40px;line-height:40px;padding:0;border:0}</style>"
    var document = Document{kind: .Html, text: Format.toString("%<body style=\"margin:0\"><table style=\"width:100%%;border-collapse:collapse\"><thead><tr style=\"background:#ff0000\"><td style=\"height:20px;line-height:20px\">Head</td></tr></thead><tbody>%</tbody></table></body>", Style, rows)}
    let paper    = Sheet{{150, 110}, {0, 0, 150, 110}}
    let layout   = expect prepare(ref document, paper, {margin: 15})
    let pages    = (unwrap layout.html).pages.toSlice()
    Swag.require(layout.pageCount == 3 and pages.count == 3)
    Swag.require(pages[0].headerBottom == pages[0].headerTop)
    Swag.require(pages[1].headerBottom - pages[1].headerTop == 20 and pages[2].headerBottom - pages[2].headerTop == 20)
    Swag.require(pages[1].top >= pages[0].bottom and pages[1].bottom - pages[1].top <= 86.7)

    let second = expect layout.render(1, 72)
    Swag.require(second.pixelColor(20, 20) == Argb.Red)
    Swag.require(second.pixelColor(20, 36) == Argb.Blue)

    document.text = Format.toString("%<body style=\"margin:0\"><table style=\"width:100%%;border-collapse:collapse\"><tbody>%</tbody></table></body>", Style, rows)
    let plain = expect prepare(ref document, paper, {margin: 15})
    let flat  = (unwrap plain.html).pages.toSlice()
    Swag.require(flat.count >= 2 and flat[1].headerBottom == flat[1].headerTop)
    let again = expect plain.render(1, 72)
    Swag.require(again.pixelColor(20, 20) == Argb.Blue)
}
