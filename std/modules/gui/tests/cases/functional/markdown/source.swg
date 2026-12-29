#global private

using Core, Pixel

private func settle(host: *Testing.HeadlessHost, view: *Markdown.View)
{
    for _ in 2_048 where view.isLoading()
    {
        host.fireTimers()
        host.pump()
    }

    Swag.require(not view.isLoading())
}

private func paragraphs(count: u64)->Markdown.Source
{
    var result: #returntype
    for index in count
    {
        result.text += Format.toString("## Section %\n\nParagraph number % of the document.\n\n", index, index)
    }

    return result
}

// A short document in memory is laid out to its end; its images are the ones it names by index.
#test
{
    let red    = Image.create(2, 2, .RGBA8, [0xFF_u8, 0, 0, 0xFF, 0xFF, 0, 0, 0xFF, 0xFF, 0, 0, 0xFF, 0xFF, 0, 0, 0xFF])
    let bytes  = expect Png.encodeToBytes(red)
    var source = paragraphs(200)
    source.images.add("data:image/png;base64,unused")
    source.images.add(Format.toString("data:image/png;base64,%", Base64.encode(bytes.toSlice())))
    source.text += "Before ![Figure](data:1) after ![Unknown](data:9).\n"

    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let view = Markdown.View.createSource(ref host.root, #move source)
    view.dockStyle = .Center
    host.root.applyLayout()
    settle(ref host, view)
    Swag.require(not view.hasUnloadedSource() and view.blocks.count == 401 and view.residentStart == 0)

    let last = view.blocks.backPtr()
    Swag.require(last.inline!.images.entries.count >= 1)
    Swag.require(last.inline.images.entries[0].naturalSize == Math.Vector2{2, 2})
    view.selectAll()
    let text = view.selectedText()
    Swag.require(Utf8.startsWith(text, "Section 0\nParagraph number 0") and Utf8.contains(text, "Paragraph number 199"))
}

// A long one keeps windows for the blocks around the viewport only, wherever the reader goes,
// while the selection covers the whole source.
#[Swag.TestTag("stress")]
#test
{
    const Sections = 20_000_u64
    let source   = paragraphs(Sections)
    let headings = Markdown.parseHeadings(source.text)
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    var owned = source
    let view  = Markdown.View.createSource(ref host.root, #move owned)
    view.dockStyle = .Center
    host.root.applyLayout()
    settle(ref host, view)
    Swag.require(view.hasUnloadedSource() and view.blocks.count < 400)

    for section in [Sections - 1, Sections / 2, 0]
    {
        Swag.require(view.revealHeading(headings[section].sourceOffset))
        settle(ref host, view)
        host.paint()
        Swag.require(view.readingOffset() == headings[section].sourceOffset or section == Sections - 1)
        Swag.require(view.blocks.count < 1_000, Format.toString("% blocks", view.blocks.count))
    }

    // The selection outlives the windows that showed it.
    view.selectAll()
    Swag.require(view.hasSelection() and not view.selectionSource.limited)
    Swag.require(view.revealHeading(headings[Sections / 2].sourceOffset))
    settle(ref host, view)
    Swag.require(view.hasSelection() and view.selectionInInline(0).has)
    let text = view.selectedText()
    Swag.require(Utf8.startsWith(text, "Section 0\n") and
                 Utf8.contains(text.toString(), Format.toString("Paragraph number % of", Sections - 1).toString()))
    view.clearSelection()
    Swag.require(not view.hasSelection())
}
