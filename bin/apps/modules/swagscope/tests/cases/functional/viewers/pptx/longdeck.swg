#global private

using Core, Gui, Viewers

const LongDeckSlides = 300_u64

func longDeck()->String
{
    var order: String = "<p:presentation><p:sldIdLst>"
    var links: String = "<Relationships>"
    var parts: Array!{ZipFixtureEntry}
    for i in LongDeckSlides
    {
        order += Format.toString("""<p:sldId id="%" r:id="s%"/>""", 256 + i, i)
        links += Format.toString("""<Relationship Id="s%" Type="relationships/slide" Target="slides/s%.xml"/>""", i, i)
        var part: ZipFixtureEntry
        part.name = Format.toString("ppt/slides/s%.xml", i)
        part.plain.add(cast([..] const u8, Format.toString("<p:sld><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Slide number %</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>", i + 1).toSlice()))
        part.packed = part.plain
        parts.add(part)
    }

    order += "</p:sldIdLst></p:presentation>"
    links += "</Relationships>"
    for source in [{name: "ppt/presentation.xml", text: order}, {name: "ppt/_rels/presentation.xml.rels", text: links}]
    {
        var part: ZipFixtureEntry
        part.name = source.name
        part.plain.add(source.text.toSlice())
        part.packed = part.plain
        parts.add(part)
    }

    let file = Testing.tempFilePath("scope-long-deck-", ".pptx")
    discard expect File.writeAllBytes(file, buildZipEntries(parts.toSlice()).toSlice())
    return file
}

func longDrawing()->String
{
    var pages: String
    for i in LongDeckSlides
    {
        pages += Format.toString("""<draw:page draw:name="Slide %"><draw:frame><draw:text-box><text:p>Slide number %</text:p></draw:text-box></draw:frame></draw:page>""", i + 1, i + 1)
    }

    return odpTestPackage(pages)
}

func finishDecoding(host: *Testing.HeadlessHost, view: *Pptx.Panel)
{
    while view.decoding.isPending()
    {
        view.decoding.task.wait()
        host.pump()
    }
}

func decodedSlides(view: *Pptx.Panel)->u64
{
    var count = 0_u64
    for ref page in view.presentation.slides where not page.deferred
    {
        count += 1
    }

    return count
}

// A long deck names every slide but holds the content of a bounded part of them. A distant slide is
// read when it opens, and the slides far from it leave memory once the budget is spent.
#test
{
    for drawing in [false, true]
    {
        let file = drawing ? longDrawing() : longDeck()
        defer discard catch File.delete(file)
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, file, false)
        let view   = assume cast(*Pptx.Panel, window.currentView)
        Swag.require(view.presentation.slides.count == LongDeckSlides and view.slide == 0)
        finishDecoding(ref host, view)
        Swag.require(decodedSlides(view) <= Pptx.OpeningSlides + 1)
        Swag.require(Utf8.contains(view.presentation.slides[299].title, "Slide") and view.presentation.slides[299].deferred)

        // The budget is already spent, so the opening slides go away when the last one arrives.
        view.decodedBytes = Pptx.DecodedSlidesBytes * 4
        view.sendCommandEvent("scope.pptx.last")
        Swag.require(view.slide == 299 and view.isLoading())
        finishDecoding(ref host, view)
        Swag.require(not view.isLoading() and view.view != null)
        Swag.require(view.view.findText("Slide number 300"))
        Swag.require(view.presentation.slides[0].deferred and decodedSlides(view) <= 3)

        view.turn(-1)
        finishDecoding(ref host, view)
        Swag.require(view.slide == 298 and view.view.findText("Slide number 299"))

        // The printer reads the slides that left memory from the same package.
        var printed = Pptx.PrintPages.capture(ref view.presentation)
        let pages: Gui.Print.IPageSource = ref printed
        Swag.require(pages.pageCount() == LongDeckSlides)
        let size = expect pages.pageSize(150)
        Swag.require((expect pages.renderPage(150, 0.25, {0, 0, size.x, size.y})).isValid())
    }
}

// A slide whose package changed says so and leaves the rest of the deck readable.
#test
{
    let file = longDeck()
    defer discard catch File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    window.stopTimer(ref window.fileWatchTimer)
    finishDecoding(ref host, view)
    discard expect File.writeAllText(file, "replaced")

    view.showSlide(200)
    finishDecoding(ref host, view)
    Swag.require(view.presentation.slides[200].failure.count and Utf8.contains(view.presentation.slides[200].failure, Pptx.texts().err_Changed))
    Swag.require(view.view!.findText("This presentation changed"))
    view.showSlide(1)
    Swag.require(view.view.findText("Slide number 2"))
}
