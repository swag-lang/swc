#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// A damaged CBZ keeps its parser category and detail when the worker reports failure to the host.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-comic-damaged-", ".cbz")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "not a ZIP archive")

    var host: HeadlessHost
    host.setup(640, 360)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)

    let index = window.activeChoiceIndex
    Swag.require(window.choices[index].key == "comic")
    let failed = ref window.instances[index]
    Swag.require(failed.failureDiagnostic.kind == .InvalidContent)
    Swag.require(not failed.failureDiagnostic.detail.isEmpty(), failed.failureDiagnostic.detail)
    let error = expect cast(*ViewerErrorView, window.currentView)
    Swag.require(error.reasonLabel.text() == failed.failureDiagnostic.text())
}

// Listing and opening the first page report different phases. A later turn keeps the reader open.
#test
{
    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("cbz/sample.cbz"), false)
    let view    = assume cast(*Comic.Panel, window.currentView)
    let session = ref window.instances[window.activeChoiceIndex]
    let read    = unwrap session.readLoadingProgress
    let overlay = unwrap session.needsLoadingOverlay
    Swag.require(read().phase == .ReadingFirstPage and read().percent == -1 and not overlay())
    view.turn(1)
    Swag.require(not overlay())
    completeQueuedViewerFile(ref host, window)

    var entered = Sync.Event.create()
    var release = Sync.Event.create()
    var cancelled: u32
    view.openingPage = true
    view.load.start(func|ref entered, ref release, ref cancelled|()->Comic.Book fail
    {
        entered.signal()
        release.wait()
        if Swag.isCancelled()
        {
            Atomic.set(ref cancelled, 1)
        }

        return {}
    },
                    view)
    defer release.signal()
    entered.wait()
    window.updateLoadingIndicator()
    expireViewerLoadingDelay(window)
    Swag.require(read().phase == .IndexingDocument and overlay())
    Swag.require(window.loadingOverlay.detail.text() == "Reading document structure")

    window.openFile(scopeTestFixturePath("md/sample.md"), remember: false)
    host.fireTimer(window.startupTimer)
    window.choiceLoad.task.wait()
    host.pump()
    Swag.require(window.awaitingRetirement and view.load.task.isCancelled())

    release.signal()
    completeQueuedViewerFile(ref host, window)
    Swag.require(Atomic.get(ref cancelled) == 1 and not window.loadingOverlay.isLocallyVisible())
    Swag.require(window.choices[window.activeChoiceIndex].key == "markdown")
}

// Comic pages follow natural filename order and leave non-image archive members out of navigation.
#test
{
    let fileName = scopeTestFixturePath("cbz/sample.cbz")
    let book     = expect Comic.Book.load(fileName)
    Swag.require(book.pages.count == 2)
    Swag.require(book.archive.entries[book.pages[0]].path == "2.png")
    Swag.require(book.archive.entries[book.pages[1]].path == "10.png")

    let page = expect Archive.Zip.loadEntry(fileName, ref book.archive.entries[book.pages[0]])
    Swag.require(page.count > 0)
}

// The first image opens as a page, and the reader can turn to the second one.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cbz/sample.cbz"), false)
    let view   = assume cast(*Comic.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.book.pages.count == 2 and view.activePage == 0)
    Swag.require(not view.status.isVisible())
    Swag.require(Path.lowercaseExtension(view.previewFile) == ".png", view.previewFile)
    let embedded = assume cast(*EmbeddedViewer, view.embedded)
    Swag.require(embedded.choices.count == 1 and embedded.choices[0].key == "image")
    Swag.require(not embedded.viewerMenu.isLocallyVisible())

    // A page stays while a worker still filters its picture, here and in the tests below.
    Swag.drainWork()
    view.turn(1)
    Swag.require(view.activePage == 1)
    Swag.drainWork()
    host.pump()
    Swag.require(not view.status.isVisible())
    Swag.require(view.pageLabel.text() == Viewer.pageReading(.Page, 1, 2))
}

// The page readout accepts a one-based page number and rejects values outside the book.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cbz/sample.cbz"), false)
    let view   = assume cast(*Comic.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.goToTypedPage("0") == false)
    Swag.require(view.goToTypedPage("3") == false)
    Swag.require(view.goToTypedPage("page") == false)
    window.sendCommandEvent("scope.comic.goToPage", ["page: 3"])
    Swag.require(view.activePage == 0 and not window.lens.isOpen())
    Swag.drainWork()
    window.sendCommandEvent("scope.comic.goToPage", ["page:", "2"])
    Swag.drainWork()
    host.pump()
    Swag.require(view.activePage == 1 and view.pageLabel.text() == Viewer.pageReading(.Page, 1, 2))

    view.previousButton.sigPressed.call(view.previousButton)
    Swag.require(view.activePage == 0 or view.pendingPage == 0)
}

// Horizontal keys follow Western order by default and reverse for manga reading.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cbz/sample.cbz"), false)
    let view   = assume cast(*Comic.Panel, window.instances[window.activeChoiceIndex].view)

    Swag.drainWork()
    view.rightToLeft = true
    var nextPage = KeyEvent{kind: .Pressed, key: .Left}
    view.sendEvent(ref nextPage)
    Swag.require(view.activePage == 1)

    var previousPage = KeyEvent{kind: .Pressed, key: .Right}
    view.sendEvent(ref previousPage)
    Swag.require(view.activePage == 0 or view.pendingPage == 0)
    Swag.drainWork()
    host.pump()
    Swag.require(view.activePage == 0)
}

// Nested image paths and mixed PNG/JPEG pages still follow natural archive order.
#test
{
    let book = expect Comic.Book.load(scopeTestFixturePath("cbz/nested.cbz"))
    Swag.require(book.pages.count == 2)
    Swag.require(book.archive.entries[book.pages[0]].path == "chapter/2.png")
    Swag.require(book.archive.entries[book.pages[1]].path == "chapter/10.jpg")
    let pngBytes = expect Archive.Zip.loadEntry(scopeTestFixturePath("cbz/nested.cbz"), ref book.archive.entries[book.pages[0]])
    let jpgBytes = expect Archive.Zip.loadEntry(scopeTestFixturePath("cbz/nested.cbz"), ref book.archive.entries[book.pages[1]])
    let pngPage  = expect Image.decode("chapter/2.png", pngBytes.toSlice())
    let jpgPage  = expect Image.decode("chapter/10.jpg", jpgBytes.toSlice())
    Swag.require(pngPage.width == 96 and pngPage.height == 128)
    Swag.require(jpgPage.width == 96 and jpgPage.height == 128)
}

// A licensed short comic keeps all three real pages readable in archive order.
#test
{
    let fileName = scopeTestFixturePath("cbz/peppercarrot-ep01.cbz")
    let book     = expect Comic.Book.load(fileName)
    Swag.require(book.pages.count == 3)
    Swag.require(book.archive.entries[book.pages[0]].path == "01.jpg")
    Swag.require(book.archive.entries[book.pages[2]].path == "03.jpg")

    let entry = ref book.archive.entries[book.pages[2]]
    let bytes = expect Archive.Zip.loadEntry(fileName, entry)
    let image = expect Image.decode(entry.path, bytes.toSlice())
    Swag.require(image.isValid())
}

// A complete fifteen-page comic opens at the beginning and jumps to its final page on demand.
#test
{
    var host: HeadlessHost
    let fileName = scopeTestFixturePath("cbz/peppercarrot-ep36.cbz")
    let window   = framedViewerWindow(ref host, fileName, false)
    let view     = assume cast(*Comic.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.book.pages.count == 15 and view.activePage == 0)
    Swag.require(view.book.archive.entries[view.book.pages[0]].path == "01.jpg")
    Swag.require(view.book.archive.entries[view.book.pages[14]].path == "15.jpg")

    Swag.drainWork()
    Swag.require(view.goToTypedPage("15"))
    Swag.drainWork()
    host.pump()
    Swag.require(view.activePage == 14 and view.pageLabel.text() == Viewer.pageReading(.Page, 14, 15))
}

// A colon and a page number in the lens turn to that page; a page past the last offers nothing.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cbz/sample.cbz"), false)
    let view   = assume cast(*Comic.Panel, window.instances[window.activeChoiceIndex].view)
    window.lens.open(":2")
    host.finishAnimations()
    let section = unwrap window.lens.results.sections[0]
    Swag.require(section.entries[0].title == Format.toString(appStrings().lens_GoToPage, 2))
    let arguments = CommandLine.argumentViews(section.entries[0].arguments.toSlice())
    window.sendCommandEvent(section.entries[0].commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(view.activePage == 1 or view.pendingPage == 1)

    window.lens.open(":3")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.isEmpty())
    window.lens.close()
    host.finishAnimations()
}

// The page rows of the lens stop at the ends of the book, and teach the arrow that turns the way
// the book reads: a manga turns forward with the left one.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cbz/sample.cbz"), false)
    let view   = assume cast(*Comic.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.activePage == 0)

    func pageRows(window: *ViewerWindow, host: *HeadlessHost)->struct {previousDisabled: bool, nextDisabled: bool, nextKey: String}
    {
        var result: #returntype
        window.lens.open()
        host.finishAnimations()
        defer
        {
            window.lens.close()
            host.finishAnimations()
        }

        for section in window.lens.results.sections
        {
            for ref entry in section!.entries
            {
                if entry.title == Comic.texts().ui_Previous
                {
                    result.previousDisabled = entry.disabled
                }
                else if entry.title == Comic.texts().ui_Next
                {
                    result.nextDisabled = entry.disabled
                    result.nextKey      = entry.shortcut
                }
                else if entry.title == Comic.texts().ui_RightToLeft
                {
                    Swag.require(entry.shortcut.isEmpty(), "no key toggles the reading direction")
                }
            }
        }

        return result
    }

    let leftToRight = pageRows(window, ref host)
    Swag.require(leftToRight.previousDisabled and not leftToRight.nextDisabled)
    Swag.require(leftToRight.nextKey == Input.formatKeyShortcut(.None, .Right))

    view.rightToLeft = true
    let rightToLeft = pageRows(window, ref host)
    Swag.require(rightToLeft.nextKey == Input.formatKeyShortcut(.None, .Left))
}

// First and Last are named lens actions and work from the page with their default keys.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cbz/peppercarrot-ep01.cbz"), false)
    let view   = assume cast(*Comic.Panel, window.currentView)

    func checkBoundary(window: *ViewerWindow, host: *HeadlessHost, name: string, key: Input.Key, disabled: bool)
    {
        window.lens.open(name)
        host.finishAnimations()
        defer
        {
            window.lens.close()
            host.finishAnimations()
        }

        for section in window.lens.results.sections
        {
            for ref entry in section!.entries where entry.title == name
            {
                Swag.require(entry.disabled == disabled and entry.shortcut == Input.formatKeyShortcut(.Control, key))
                return
            }
        }

        Swag.require(false, name)
    }

    checkBoundary(window, ref host, Comic.texts().ui_First, .Home, true)
    checkBoundary(window, ref host, Comic.texts().ui_Last, .End, false)
    view.setFocus()
    host.keyPress(.End, .Control)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.activePage == 2)
    checkBoundary(window, ref host, Comic.texts().ui_Last, .End, true)

    view.setFocus()
    host.keyPress(.Home, .Control)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.activePage == 0)
}

// Keeps a worker busy.
struct Gate
{
    entered: Sync.Event
    task:    Swag.Task!{u32}
}

// A page asked for while a worker still filters the one before is loading, and is then shown.
#test
{
    if not Swag.workerCount()
    {
        return
    }

    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("cbz/peppercarrot-ep01.cbz"), false)
    let view   = assume cast(*Comic.Panel, window.currentView)
    Swag.require(view.activePage == 0 and not view.isLoading())

    // Every worker is busy when the paint at another size asks for a filtered page.
    var release: Sync.Event
    release.init(manual: true, initState: false)
    var gates: Array!{Gate}
    gates.resize(Swag.workerCount())
    for ref gate in gates
    {
        gate.entered = Sync.Event.create()
        gate.task.submit(func|gate, ref release|()->u32
        {
            gate.entered.signal()
            release.wait()
            return 0
        })
    }

    for ref gate in gates
    {
        gate.entered.wait()
    }

    window.resize(720, 480)
    host.settleAnimations(window)

    view.setFocus()
    host.keyPress(.End, .Control)
    let isLoading = view.isLoading()
    let page      = view.activePage
    release.signal()
    for ref gate in gates
    {
        gate.task.wait()
    }

    Swag.require(isLoading and page == 0)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.activePage == 2 and not view.isLoading())
}

// A `ComicInfo.xml` at the root of the book is read for the information sheet, and a manga that
// says it reads from right to left turns its pages that way from the start.
#test
{
    let page = expect File.readAllBytes(scopeTestFixturePath("png/sample.png"))
    const Info = """
        <?xml version="1.0"?>
        <ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
        <Title>The Potion of Flight</Title>
        <Series>Pepper &amp; Carrot</Series>
        <Number>1</Number>
        <Writer>David Revoy</Writer>
        <Year>2014</Year>
        <Manga>YesAndRightToLeft</Manga>
        </ComicInfo>
        """
    let bytes    = storedZipBytes([{name: "ComicInfo.xml", bytes: cast([..] const u8, Info)}, {name: "01.png", bytes: page.toSlice()}, {name: "02.png", bytes: page.toSlice()}])
    let fileName = Gui.Testing.tempFilePath("scope-comic-info-", ".cbz")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    let book = expect Comic.Book.load(fileName)
    Swag.require(book.pages.count == 2 and book.info.title == "The Potion of Flight")
    Swag.require(book.info.series == "Pepper & Carrot" and book.info.number == "1" and book.info.rightToLeft)

    // The Explorer cover needs only the page order, and leaves the description unread.
    let cover = expect Comic.Book.loadPages(fileName)
    Swag.require(cover.pages.count == 2 and cover.info.isEmpty() and not cover.info.rightToLeft)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let view   = assume cast(*Comic.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.rightToLeft)
    let sheet = InfoSheet.create(ref host.surfaceWnd)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(Utf8.contains(text, "2 pages"), text)
    Swag.require(Utf8.contains(text, "Title\nThe Potion of Flight") and Utf8.contains(text, "Author\nDavid Revoy"), text)
    Swag.require(Utf8.contains(text, "Series\nPepper & Carrot") and Utf8.contains(text, "Published\n2014"), text)
}

// The `__MACOSX` tree and the `._` members of a ZIP made on macOS are neither pages nor the cover.
#test
{
    let page     = expect File.readAllBytes(scopeTestFixturePath("png/sample.png"))
    let resource = cast([..] const u8, "Mac OS X resource fork")
    let bytes    = storedZipBytes([{name: "__MACOSX/._01.png", bytes: resource}, {name: "__MACOSX/01.png", bytes: resource}, {name: "._01.png", bytes: resource},
                                   {name: "chapter/._02.png", bytes: resource}, {name: "chapter/01.png", bytes: page.toSlice()}, {name: "chapter/02.png", bytes: page.toSlice()}])
    let fileName = Gui.Testing.tempFilePath("scope-comic-macos-", ".cbz")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    let book = expect Comic.Book.load(fileName)
    Swag.require(book.pages.count == 2)
    Swag.require(book.archive.entries[book.pages[0]].path == "chapter/01.png")
    Swag.require(book.archive.entries[book.pages[1]].path == "chapter/02.png")
}

// One member of a RAR5 book built by a test. A member that is not stored keeps the first
// compression method, with a version Scope does not decode.
private struct RarMember
{
    name:    string
    bytes:   [..] const u8
    decoded: bool = true
}

private func appendRarBlock(archive: *Array!{u8}, header: [..] const u8, data: [..] const u8)
{
    Swag.require(header.count < 128)
    var sized: Array!{u8}
    sized.add(cast(u8, header.count))
    sized.add(header)
    var crc = Hash.Crc32.compute(sized.toSlice())
    for _ in 4
    {
        archive.add(cast(u8, crc & 0xFF))
        crc >>= 8
    }

    archive.add(sized.toSlice())
    archive.add(data)
}

// Writes a RAR5 archive whose members carry a CRC-32. Sizes and names stay below 16 KiB and 64 bytes.
private func rarBytes(members: [..] const RarMember)->Array!{u8}
{
    var result: Array!{u8}
    result.add(cast([..] const u8, "Rar!\x1a\x07\x01\x00"))
    appendRarBlock(ref result, [1_u8, 0, 0], [])
    for member in members
    {
        Swag.require(member.bytes.count < 16384 and member.name.count < 64)
        let size = [cast(u8, (member.bytes.count & 0x7F) | 0x80), cast(u8, member.bytes.count >> 7)]
        var header: Array!{u8}
        header.add([2_u8, 2])
        header.add(size)
        header.add(4_u8)
        header.add(size)
        header.add(0_u8)
        var crc = Hash.Crc32.compute(member.bytes)
        for _ in 4
        {
            header.add(cast(u8, crc & 0xFF))
            crc >>= 8
        }

        // The compression word: stored, or method 3 of version 1.
        if member.decoded
        {
            header.add(0_u8)
        }
        else
        {
            header.add([0x81_u8, 0x03])
        }

        header.add(0_u8)
        header.add(cast(u8, member.name.count))
        header.add(cast([..] const u8, member.name))
        appendRarBlock(ref result, header.toSlice(), member.bytes)
    }

    appendRarBlock(ref result, [5_u8, 0, 0], [])
    return result
}

// A `.cbr` opens its stored RAR5 pages like any comic, gives Explorer its cover and page count,
// and names the page whose compression Scope does not decode.
#test
{
    let page     = expect File.readAllBytes(scopeTestFixturePath("png/sample.png"))
    let bytes    = rarBytes([{name: "__MACOSX/._2.png", bytes: page.toSlice()}, {name: "10.png", bytes: page.toSlice(), decoded: false},
                             {name: "2.png", bytes: page.toSlice()}])
    let fileName = Gui.Testing.tempFilePath("scope-comic-rar-", ".cbr")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    let book = expect Comic.Book.load(fileName)
    Swag.require(book.pages.count == 2)
    Swag.require(book.archive.entries[book.pages[0]].path == "2.png")
    Swag.require((expect Archive.Zip.loadEntry(fileName, ref book.archive.entries[book.pages[0]])).toSlice() == page.toSlice())

    let plugin = Comic.viewerPlugin()
    let cover  = expect plugin.thumbnail!(fileName, 64)
    Swag.require(cover.isValid() and Math.max(cover.width, cover.height) <= 64)

    var entry = Swagscope.ExplorerEntry{name: "book.cbr", path: fileName, size: bytes.count}
    Swag.require(Swagscope.probeEntry(ref entry) and entry.pages == 2)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "comic")
    let view = assume cast(*Comic.Panel, window.currentView)
    Swag.require(view.activePage == 0 and not view.status.isVisible())

    Swag.drainWork()
    view.turn(1)
    completeQueuedViewerFile(ref host, window)
    let error = expect cast(*ViewerErrorView, window.currentView)
    Swag.require(Utf8.contains(error.reasonLabel.text(), Archive.texts().err_ForeignMethod), error.reasonLabel.text())
}
