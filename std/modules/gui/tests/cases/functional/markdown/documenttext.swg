#global private

using Core, Pixel

private func readWhole(source: string)->Markdown.DocumentText
{
    var result: #returntype
    var offset: u64
    while offset < source.count
    {
        let part = Markdown.readText(source, ref offset)
        for block in part.blocks
        {
            result.blocks.add({block.sourceOffset, block.start + result.text.length})
        }

        result.text += part.text
    }

    return result
}

private func settle(host: *Testing.HeadlessHost, view: *Markdown.View)
{
    for _ in 2_048 where view.isLoading()
    {
        host.fireTimers()
        host.pump()
    }

    Swag.require(not view.isLoading())
}

private func reveal(host: *Testing.HeadlessHost, view: *Markdown.View, content: *const Markdown.DocumentText, start, length: u64)->Math.Rectangle
{
    var block = content.blocks[0]
    for candidate in content.blocks where candidate.start <= start
    {
        block = deref candidate
    }

    Swag.require(view.revealText(block.sourceOffset, start - block.start, length))
    settle(host, view)
    var bounds: Math.Rectangle
    Swag.require(view.searchMatchRect(ref bounds))
    Swag.require(bounds.y >= 0 and bounds.bottom() <= 480 and bounds.width > 2)
    return bounds
}

// The text reads as the view shows it: a phrase crosses markup, and never a cell or a block.
#test
{
    const Source = """

        # Main *title*

        A [linked](https://example.test/hidden) word.

        | Name | Count |
        | --- | --- |
        | north | 12 |
        | south |

        1. first
        2. second

        ```text
        let value = 1
        ```

        """
    let content = readWhole(Source)
    let text    = content.text.toString()
    Swag.require(Utf8.contains(text, "Main title\n") and Utf8.contains(text, "A linked word.\n"), text)
    Swag.require(Utf8.contains(text, "Name\nCount\nnorth\n12\nsouth\n\n"), text)
    Swag.require(Utf8.contains(text, "1. first\n2. second") and Utf8.contains(text, "let value = 1"), text)
    Swag.require(not Utf8.contains(text, "hidden") and content.blocks.count == 5)

    // Every word is marked where it was read, whatever holds it.
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    var source = Markdown.Source{text: Source}
    let view   = Markdown.View.createSource(ref host.root, #move source)
    view.dockStyle = .Center
    host.root.applyLayout()
    settle(ref host, view)
    var above = 0.0_f32
    for word in ["title", "linked word", "Name", "north", "south", "second", "value"]
    {
        let bounds = reveal(ref host, view, ref content, Utf8.indexOf(text, word), word.count)
        let top    = bounds.y + view.scroll.scrollPosition().y
        Swag.require(top >= above, word)
        above = top
    }

    view.clearSearchHighlight()
    var bounds: Math.Rectangle
    Swag.require(not view.searchMatchRect(ref bounds))
    Swag.require(not view.revealText(Source.count, 0, 1))
}

// A distant passage of a long document is laid out where it is asked for, and scrolling away and back
// keeps its mark. A passage far inside a tall block is brought into view as well.
#test
{
    var source: Markdown.Source
    for index in 12_000_u64
    {
        source.text += Format.toString("## Section %\n\nParagraph number % of the document.\n\n", index, index)
    }

    source.text += "```text\n"
    for index in 400_u64
    {
        source.text += Format.toString("line %\n", index)
    }

    source.text += "```\n\nLast words.\n"
    let content = readWhole(source.text)
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let view = Markdown.View.createSource(ref host.root, #move source)
    view.dockStyle = .Center
    host.root.applyLayout()
    settle(ref host, view)
    let text = content.text.toString()
    for passage in ["Paragraph number 6500", "line 250", "Last words", "Paragraph number 3 "]
    {
        discard reveal(ref host, view, ref content, Utf8.indexOf(text, passage), passage.count)
        Swag.require(view.blocks.count < content.blocks.count / 2)
    }

    let passage  = "Paragraph number 6500"
    let shown    = reveal(ref host, view, ref content, Utf8.indexOf(text, passage), passage.count)
    let position = view.scroll.scrollPosition()
    for _ in 40
    {
        view.scroll.setScrollPos(0, view.scroll.scrollPosition().y + 400)
        settle(ref host, view)
    }

    var bounds: Math.Rectangle
    for _ in 60 where not view.searchMatchRect(ref bounds) or bounds.y < 0
    {
        view.scroll.setScrollPos(0, view.scroll.scrollPosition().y - 400)
        settle(ref host, view)
    }

    Swag.require(view.searchMatchRect(ref bounds) and bounds.width == shown.width)
    Swag.require(position.y > 0)
}
