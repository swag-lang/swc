#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

// The package spine, not ZIP order or manifest order, determines the chapters.
#test
{
    let book = expect Epub.Book.load(scopeTestFixturePath("epub/sample.epub"))
    Swag.require(book.chapters.count == 2)
    Swag.require(book.chapters[0].path == "OEBPS/one.xhtml")
    Swag.require(book.chapters[1].path == "OEBPS/two.xhtml")
    Swag.require(File.exists(Path.combine(book.root, book.chapters[0].path)))
}

// Book and current-chapter scopes use the shared search callbacks and keep source offsets for jumps.
#test
{
    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true)
    let view    = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
    let session = ref window.instances[window.activeChoiceIndex]
    Swag.require(session.collectMatches != null and session.revealMatch != null and session.searchBounds != null)
    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(session.collectMatches, "Paragraph 0.", ref matches)

    Swag.require(matches.count == 2)
    Swag.require(matches[0].major == 0 and matches[1].major == 1)
    Swag.require(matches[0].length == "Paragraph 0.".count and matches[1].length == "Paragraph 0.".count)
    Swag.require(view.chapter == 0 and view.revealSearchMatch(matches[1], "Paragraph 0."))
    Swag.require(view.chapter == 1)

    matches.clear()
    collectViewerMatches(session.collectMatches, "chapter: Paragraph 0.", ref matches)
    Swag.require(matches.count == 1 and matches[0].major == 1)
    matches.clear()
    collectViewerMatches(session.collectMatches, "chapitre: Paragraph 0.", ref matches)
    Swag.require(matches.count == 1 and matches[0].major == 1)
    matches.clear()
    collectViewerMatches(session.collectMatches, "book: Paragraph 0.", ref matches)
    Swag.require(matches.count == 2 and matches[0].major == 0 and matches[1].major == 1)
    matches.clear()
    collectViewerMatches(session.collectMatches, "livre: Paragraph 0.", ref matches)
    Swag.require(matches.count == 2 and matches[0].major == 0 and matches[1].major == 1)

    var presentation: Viewer.SearchPresentation
    view.describeSearch(ref presentation)
    Swag.require(Utf8.contains(presentation.toolTip, "chapter: text") and Utf8.contains(presentation.toolTip, "book: text"))
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    view.describeSearch(ref presentation)
    Swag.require(Utf8.contains(presentation.toolTip, "chapitre: texte") and Utf8.contains(presentation.toolTip, "livre: texte"))
}

// An EPUB starts with its first chapter and can move to the next one.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/sample.epub"), true)
    let view   = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.book.chapters.count == 2 and view.chapter == 0)
    Swag.require(view.view != null and view.contents.count == 2)
    view.turn(1)
    Swag.require(view.chapter == 1 and view.chapterLabel.text() == Viewer.pageReading(.Chapter, 1, 2))
}

// A nested package root and chapter path remain inside the extracted book.
#test
{
    let book = expect Epub.Book.load(scopeTestFixturePath("epub/nested.epub"))
    Swag.require(book.chapters.count == 1 and book.chapters[0].path == "OPS/chapters/part.xhtml")
    Swag.require(File.exists(Path.combine(book.root, book.chapters[0].path)))
}

// A published, public-domain book uses a larger, illustrated EPUB 3 package.
#test
{
    let book = expect Epub.Book.load(scopeTestFixturePath("epub/christmas-carol.epub"))
    Swag.require(book.chapters.count == 4)
    Swag.require(Utf8.contains(book.chapters[0].path, "wrap0000.xhtml"))
    Swag.require(Utf8.contains(book.chapters[1].path, "46-h-0.htm.xhtml"))
    let chapter = expect File.readAllText(Path.combine(book.root, book.chapters[1].path))
    Swag.require(Utf8.contains(chapter, "Scrooge"))

    // Its Dublin Core metadata names it, and the information sheet says so.
    Swag.require(Utf8.startsWith(book.metadata.title.toString(), "A Christmas Carol in Prose"), book.metadata.title)
    Swag.require(book.metadata.creators == "Charles Dickens" and book.metadata.language == "en", book.metadata.creators)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/christmas-carol.epub"), false)
    let view   = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
    let sheet  = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(Utf8.contains(text, "4 chapters") and
                 Utf8.contains(text, "Author\nCharles Dickens") and
                 Utf8.contains(text, "Language\nen"),
                 text)
}

// A spine reference names the first manifest item with its identifier; one naming no item, or an
// item that is not a document, makes the book unreadable.
#test
{
    func loadSpine(spine: string)->Swag.Error
    {
        const Container = """<?xml version="1.0"?>
<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
        const Manifest  = """<item id="a" href="first.xhtml" media-type="application/xhtml+xml"/>
<item id="a" href="second.xhtml" media-type="application/xhtml+xml"/>
<item id="p" href="picture.png" media-type="image/png"/>"""
        let package = Format.toString("<package><manifest>%</manifest><spine>%</spine></package>", Manifest, spine)
        let page    = "<html><body>page</body></html>"
        let bytes   = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                      {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                      {name: "book.opf", bytes: package.toSlice()},
                                      {name: "first.xhtml", bytes: cast([..] const u8, page)},
                                      {name: "second.xhtml", bytes: cast([..] const u8, page)},
                                      {name: "picture.png", bytes: cast([..] const u8, page)}])
        let fileName = Gui.Testing.tempFilePath("scope-epub-spine-", ".epub")
        defer discard catch File.delete(fileName)
        expect File.writeAllBytes(fileName, bytes.toSlice())

        var loadError: Swag.Error
        catch
        {
            let book = try Epub.Book.load(fileName)
            Swag.require(book.chapters.count == 2 and
                         book.chapters[0].path == "first.xhtml" and
                         book.chapters[1].path == "first.xhtml")
        } into loadError
        return loadError
    }

    Swag.require(loadSpine("""<itemref idref="a"/><itemref idref="a"/>""").value() == null)
    Swag.require(loadSpine("""<itemref idref="a"/><itemref idref="b"/>""").value() is Errors.InvalidFormatError)
    Swag.require(loadSpine("""<itemref idref="p"/>""").value() is Errors.UnsupportedFormatError)
}

// A root package path cannot escape its archive.
#test
{
    var loadError: Swag.Error
    discard catch Epub.Book.load(scopeTestFixturePath("epub/damaged.epub")) into loadError
    Swag.require(loadError.value() is Errors.InvalidFormatError)
}

// The cover takes precedence over the first spine page and fits the requested side.
#test
{
    let path  = scopeTestFixturePath("epub/christmas-carol.epub")
    let cover = expect Epub.loadThumbnailSource(path)
    Swag.require(Utf8.endsWith(cover.coverPath.toString(), "_cover.jpg") and cover.bytes.count > 0)

    let plugin = Epub.viewerPlugin()
    let image  = expect plugin.thumbnail!(path, 128)
    Swag.require(image.isValid() and image.height == 128 and image.width < image.height)
}

// Without a cover, the Explorer shows parsed text from the first spine page, independent of
// manifest order. The plugin also honors smaller thumbnail sizes on this path.
#test
{
    let path  = scopeTestFixturePath("epub/sample.epub")
    var service: ThumbnailService
    let image = expect service.render(path)
    Swag.require(image.width == 256 and image.height == 320 and service.renderer.bodyFont == null)

    const Chapter = "<html><body><h1>First chapter</h1><p>A readable EPUB page.</p></body></html>"
    var content = HtmlView.extractText(Chapter)
    content.trim()
    var renderer = expect ThumbnailRenderer.create()
    let expected = expect renderer.renderContent("EPUB", content)
    Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))

    let plugin = Epub.viewerPlugin()
    let small  = expect plugin.thumbnail!(path, 128)
    Swag.require(small.isValid() and small.height == 128 and small.width < small.height)
}

// A damaged EPUB declines the plugin image and keeps the shared neutral card.
#test
{
    let path   = scopeTestFixturePath("epub/damaged.epub")
    let plugin = Epub.viewerPlugin()
    Swag.require(not (expect plugin.thumbnail!(path, 320)).isValid())

    var service: ThumbnailService
    let image = expect service.render(path)
    Swag.require(image.isValid() and service.renderer.bodyFont != null)
}

// A retired preview does not decode a valid book after cancellation.
#test
{
    let fixture      = scopeTestFixturePath("epub/sample.epub")
    let path: string = fixture
    var task: Swag.Task!{bool}
    let self         = ref task
    task.submit(func|self, path|()->bool
    {
        self.cancel()
        let plugin = Epub.viewerPlugin()
        let image  = catch plugin.thumbnail!(path, 320) { return false }
        return not image.isValid()
    })

    Swag.require(expect task.take())
}

// A chapter beyond the preview budget declines the plugin image before loading the entry.
#[Swag.TestTag("stress")]
#test
{
    const Container = """<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
    const Package   = """<package><manifest><item id="first" href="first.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="first"/></spine></package>"""
    var source = String.from("<html><body><p>First chapter.</p><!--")
    for 4_096
    {
        source += "Filler keeps the encoded chapter larger than the preview budget and remains invisible."
    }

    source += "--></body></html>"
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "book.opf", bytes: cast([..] const u8, Package)},
                                {name: "first.xhtml", bytes: source.toSlice()}])
    let path = tempFilePath("scope-epub-thumbnail-", ".epub")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())

    let plugin = Epub.viewerPlugin()
    Swag.require(not (expect plugin.thumbnail!(path, 320)).isValid())
}
