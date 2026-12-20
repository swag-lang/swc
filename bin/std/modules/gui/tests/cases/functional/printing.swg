#global private

using Core, Core.Math, Pixel, Gui.Print

struct SourcePaper
{
    size: Point
}

impl IPageSource for SourcePaper
{
    mtd impl pageCount()->u64 => 1
    mtd impl pageSize(_: u64)->Point fail => .size
    mtd impl renderPage(_: u64, _: f32, _: Rectangle)->Image fail => {}
}

#test
{
    var source   = SourcePaper{size: {792, 612}}
    var document = Document{kind: .Pages, pages: ref source}
    let standard = PrintDlg.initialPageSetup(ref document)
    Swag.require(standard.paper == .A4 and not standard.landscape and standard.margin == 36)

    document.useSourcePaper = true
    let landscape = PrintDlg.initialPageSetup(ref document)
    Swag.require(landscape.paper == .Letter and landscape.landscape and landscape.margin == 0)
    source.size = {612, 1008}
    let legal = PrintDlg.initialPageSetup(ref document)
    Swag.require(legal.paper == .Legal and not legal.landscape and legal.margin == 0)

    source.size = {800, 600}
    let fallback = PrintDlg.initialPageSetup(ref document)
    Swag.require(fallback.paper == standard.paper and
                 fallback.landscape == standard.landscape and
                 fallback.margin == standard.margin)
}

#test
{
    let size  = paperSize(.Letter)
    let setup = PageSetup{paper: .Letter, landscape: true, margin: 18}
    let sheet = pdfSheet(setup)
    Swag.require(sheet.size == Point{size.y, size.x})

    var document: Document
    document.image    = Image.create(100, 400, .RGB8)
    document.imageDpi = 72
    document.image.fill(Color.fromArgb(Argb.Red))

    let printable = Sheet{size: {220, 300}, imageable: {24, 6, 190, 288}}
    var layout    = expect prepare(ref document, printable, setup)
    Swag.require(layout.content == Rectangle{24, 18, 178, 264})
    Swag.require(layout.fitsPrinter({{220.1, 300}, printable.imageable}))
    Swag.require(not layout.fitsPrinter({printable.size, {30, 6, 184, 288}}))
    Swag.require(not layout.fitsPrinter({{230, 300}, printable.imageable}))

    let sizeInPoints = expect layout.sourceSize(0)
    let fitted       = layout.pagePlacement(sizeInPoints)
    Swag.require(Math.isEqualEpsilon(fitted.width, 66, 0.001))
    Swag.require(Math.isEqualEpsilon(fitted.height, 264, 0.001))
    Swag.require(not expect layout.clips(0, 1))
    var image = expect layout.render(0, 72)
    Swag.require(image.isValid() and image.width == 220 and image.height == 300)
    Swag.require(image.pixelColor(110, 150).r == 255 and image.pixelColor(110, 150).g == 0)
    Swag.require(image.pixelColor(28, 150).g == 255)

    layout.placement = .Actual
    Swag.require(expect layout.clips(0, 1))
    Swag.require(layout.pagePlacement(sizeInPoints).height == 400)
    image = expect layout.render(0, 72)
    Swag.require(image.pixelColor(110, 0).g == 255 and image.pixelColor(110, 150).g == 0)
}

// A default printer may be asleep or offline. Showing the preview needs only the paper settings.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 760)
    defer host.shutdown()

    var previewed = false
    host.app.sigFrame += func|host = ref host, ref previewed|(app)
    {
        if app.modalSurfaces.isEmpty()
        {
            return
        }

        if app.modalSurfaces.back().view() is Dialog as dlg
        {
            let tr    = strings()
            let title = dlg.title.text.toString()
            switch
            {
            case title == tr.print_Title:
                Swag.require(host.clickModalButton(PrintDlg.PreviewButton))

            case title == tr.print_Preparing:
                break

            case title == tr.print_Preview:
                previewed = true
                Swag.require(host.clickModalButton(Dialog.BtnCancel))

            default:
                Swag.require(false, title)
            }
        }
    }

    var document: Document
    document.name  = "Capture"
    document.image = Image.create(36, 20, .RGB8)
    let devices: [1] Printer = [{name: "Offline Printer", id: "swag-testing-nonexistent-printer", isDefault: true}]
    PrintDlg.showDocument(ref host.surface, ref document, "", devices)
    Swag.require(previewed)
}

// Work that finishes during the first frame keeps the owner visible without opening a progress sheet.
#test
{
    if Swag.workerCount() == 0
    {
        return
    }

    var host: Testing.HeadlessHost
    host.setup(240, 120)
    defer host.shutdown()

    var entered: Swag.AtomicFlag
    var quiet = false
    host.app.sigFrame += func|host = ref host, ref entered, ref quiet|(app)
    {
        if entered.isRaised()
        {
            return
        }

        quiet = app.modalSurfaces.isEmpty() and
                host.surface.isDisabled and
                not host.surface.hasDisabledTint()
        discard entered.raise()
        Swag.drainWork()
    }

    let ready = expect PrintDlg.runWork(ref host.surface, strings().print_Preparing, func|ref entered|()->bool fail
    {
        for 2000
        {
            if entered.isRaised()
            {
                return true
            }

            Threading.Thread.sleep(1_ms)
        }

        return false
    })
    host.app.sigFrame.clear()
    Swag.require(ready and quiet and not host.surface.isDisabled)
}

// A task that returns a value after the Cancel button was pressed cannot expose that value.
#test
{
    if Swag.workerCount() == 0
    {
        return
    }

    var host: Testing.HeadlessHost
    host.setup(960, 760)
    defer host.shutdown()

    var clicked = false
    host.app.sigFrame += func|host = ref host, ref clicked|(app)
    {
        if not clicked and not app.modalSurfaces.isEmpty()
        {
            clicked = true
            let cancel = unwrap app.modalSurfaces.back().view().childById(Dialog.BtnCancel)
            host.clickWnd(cancel)
        }
    }

    var failure: Swag.Error
    discard catch PrintDlg.runWork(ref host.surface, strings().print_Preparing, func()->bool fail
    {
        for 2000
        {
            if Swag.isCancelled()
            {
                return true
            }

            Threading.Thread.sleep(1_ms)
        }

        return false
    }) into failure
    Swag.require(clicked)
    if failure.value() is PrintError as reason
    {
        Swag.require(reason.kind == .Cancelled)
    }
    else
    {
        Swag.require(false)
    }
}

#test
{
    var document: Document
    document.kind = .Text
    document.text = "First\trow\r\n\rSecond row\n"
    for 40
    {
        document.text += "Long ligne accentuée qui traverse la zone imprimable.\n"
    }

    let size   = Point{180, 110}
    let layout = expect prepare(ref document, {size, {0, 0, size.x, size.y}}, {margin: 12})
    Swag.require(layout.pageCount > 3)
    Swag.require(layout.rows[0] == TextRow{0, 9})
    Swag.require(layout.rows[1] == TextRow{11, 11})
    let range = expect PrintDlg.parseRange(" 2 - 3 ", layout.pageCount)
    Swag.require(range.first == 1 and range.end == 3)
    var rejected: Swag.Error
    discard catch PrintDlg.parseRange("3-2", layout.pageCount) into rejected
    Swag.require(rejected.value() is PrintError)

    let folder = Testing.tempFilePath("gui-print-range-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    var fileName = String.from("printed")

    // On Linux the target itself is valid. The old temporary name exceeded NAME_MAX.
    for #os == Swag.TargetOs.Linux ? 232 : 0
    {
        fileName += "x"
    }

    fileName += ".pdf"
    let target = Path.combine(folder, fileName)
    expect savePdf(ref layout, {first: range.first, end: range.end}, target)
    var reader = expect Pdf.Reader.open(target)
    Swag.require(reader.pageCount() == 2)
    Swag.require((expect reader.pageSize(0)) == size)
    let page   = expect reader.loadPage(0)
    let image  = expect page.render()
    var hasInk = false
    for y in image.height
    {
        for x in image.width where image.pixelColor(x, y).r < 100
        {
            hasInk = true
        }
    }

    Swag.require(hasInk)
}

// The primary action exports directly to Documents by default and keeps the folder after a failed write.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 760)
    defer host.shutdown()

    let root     = Env.getSpecialDirectory(.UserDocuments)
    let name     = Format.toString("gui-print-dialog-%", Guid64.random())
    let fileName = Format.toString("%.pdf", name)
    let target   = Path.combine(root, fileName)
    defer discard catch File.delete(target)

    host.clickModalButtonWhenShown(Dialog.BtnOk, maxFrames: 600)
    host.withModalEdit(strings().print_Range, "2")
    host.thenClickModalButton(Dialog.BtnOk)
    if #os == Swag.TargetOs.Linux
    {
        // The editor accepts this name, but the filesystem rejects the rename.
        let save = host.autoStages.backPtr()
        save.file = fileName
        for 252
        {
            save.file += "x"
        }

        host.thenClickModalButton(Dialog.BtnOk)     // Dismiss the write error.
        host.thenClickModalButton(Dialog.BtnOk)
        host.autoStages.backPtr().file = fileName
    }

    var document: Document
    document.kind = .Text
    document.name = name
    for i in 75
    {
        document.text.appendFormat("Report entry %.\n", i + 1)
    }

    let devices: Array!{Printer}
    PrintDlg.showDocument(ref host.surface, ref document, "", devices.toSlice())
    host.pump()
    Swag.require(host.autoHandled, host.autoFailure)
    var reader = expect Pdf.Reader.open(target)
    Swag.require(reader.pageCount() == 1)
}

#test
{
    let source = Testing.tempFilePath("gui-print-source-", ".pdf")
    let target = Testing.tempFilePath("gui-print-output-", ".pdf")
    defer
    {
        discard catch File.delete(source)
        discard catch File.delete(target)
    }

    var pdf = Pdf.Document.create()
    for color in [Argb.Red, Argb.Green, Argb.Blue]
    {
        var image = Image.create(3, 2, .RGB8)
        image.fill(Color.fromArgb(color))
        var page = Pdf.Page.create(150, 100)
        page.addImage(image, 0, 0, 150, 100)
        pdf.addPage(#move page)
    }

    expect pdf.save(source)

    var sourceReader = #move expect Pdf.Reader.open(source)
    var pages        = PdfPages{reader: ref sourceReader}
    var document: Document
    document.kind  = .Pages
    document.pages = ref pages
    let size   = Point{160, 140}
    let layout = expect prepare(ref document, {size, {0, 0, size.x, size.y}}, {margin: 12})
    Swag.require(layout.pageCount == 3)

    let preview = expect layout.render(1, 72)
    Swag.require(preview.pixelColor(80, 70).g == 128)

    expect savePdf(ref layout, {first: 1, end: 3}, target)
    var reader = expect Pdf.Reader.open(target)
    Swag.require(reader.pageCount() == 2)

    let first       = expect reader.loadPage(0)
    let firstPixels = expect first.render()
    Swag.require(firstPixels.pixelColor(80, 70).g == 128 and firstPixels.pixelColor(80, 70).b == 0)
    let last       = expect reader.loadPage(1)
    let lastPixels = expect last.render()
    Swag.require(lastPixels.pixelColor(80, 70).b == 255 and lastPixels.pixelColor(80, 70).r == 0)

    var failure: Swag.Error
    discard catch {try savePdf(ref layout, {first: 3, end: 4}, target)} into failure
    Swag.require(failure.value() is PrintError)
    let preserved = expect Pdf.Reader.open(target)
    Swag.require(preserved.pageCount() == 2)
}
