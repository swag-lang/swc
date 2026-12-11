#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel

// A search over a streamed document lands on the box that draws the match, wherever it is in the
// file and however much of it has been read.
#[Swag.TestTag("stress")]
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let fileName      = Path.combine(tempDirectory.toString(), Format.toString("gui_html_stream_%.html", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    let fixture       = expect File.readAllText(htmlFixturePath())
    let query         = "distant html verification marker"
    let fixtureOffset = Utf8.indexOf(fixture.toString(), query)
    Swag.require(fixtureOffset != Swag.U64.Max)

    var source: String = "<html><body>"
    for 24_000
    {
        source += "<h2>Streamed section</h2><p>A paragraph stays outside the resident window.</p>"
    }

    let offset = source.length + fixtureOffset
    source += fixture
    for 5_000
    {
        source += "<p>A trailing paragraph keeps the document large.</p>"
    }

    source += "</body></html>"
    Swag.require(source.length >= 2 * 1024 * 1024)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(960, 680)

    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(960, 680)
    view.applyLayout()
    let revealed = view.revealFileOffset(offset, query)
    Swag.require(revealed)

    var steps = 0_u32
    while view.isLoading() and steps < 4_000
    {
        view.streamStep()
        steps += 1
    }

    Swag.require(not view.isLoading())
    Swag.require(view.pendingSearch.isEmpty())
    Swag.require(view.searchNode != HtmlNoNode)
    Swag.require(Utf8.contains(view.document.textOf(view.searchNode), query))
    Swag.require(view.searchEnd - view.searchStart == query.count)

    // The match is what the viewport shows, not an estimate of where it might be.
    let box = view.boxOfNode(view.searchNode)
    Swag.require(box != HtmlNoNode)
    let top      = view.layout.constBox(box).rect.y + (view.virtualSource ? view.virtualOrigin : 0)
    let position = view.scroll.scrollPosition().y
    Swag.require(top >= position and top <= position + view.scroll.paddedClientRect().height)
}

// Progressive refreshes spread out fourfold, so a large generated page does not repeatedly
// rebuild almost the same prefix while the reader is still interacting with it.
#[Swag.TestTag("stress")]
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let fileName      = Path.combine(tempDirectory.toString(), Format.toString("gui_html_refresh_%.html", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    var source: String = "<style>pre { color: #102030 }</style><pre>"
    for 2_400
    {
        source += "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ repeated source line\n"
    }

    source += "</pre>"
    Swag.require(source.length > 192 * 1024)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(640, 360)
    view.applyLayout()
    let firstParseCount = view.sheet.parseCount
    Swag.require(firstParseCount == 2)     // the built-in rules, then the document's own sheet
    while view.bytesRead < 192 * 1024
    {
        view.streamStep()
    }

    Swag.require(view.nextRefresh == view.bytesRead * 4)
    Swag.require(view.sheet.parseCount == firstParseCount)
    view.rebuild()
    Swag.require(view.sheet.parseCount == firstParseCount)
    view.stopLoading()
}

// A real generated Rustdoc page keeps its full production scale. Its highlighted source expands
// to hundreds of thousands of nodes, and its structural selectors used to rescan tens of
// thousands of siblings for each match. Small documents cannot expose that failure mode.
#[Swag.TestTag("stress")]
#test
{
    let allocator = Swag.defaultAllocator()
    let initial   = allocator.stats()

    var host: Testing.HeadlessHost
    host.setup(960, 680)

    let path = guiFixturePath("html.rustdoc-large.html")
    let view = HtmlView.createFile(ref host.root, path)
    view.resize(960, 680)
    view.applyLayout()

    Swag.require(view.fileSize == 8_224_706)
    Swag.require(view.virtualSource)
    Swag.require(view.sourceDone)
    Swag.require(view.virtualWindowEnd - view.virtualWindowStart < 256 * 1024)
    Swag.require(view.document.nodes.count < 20_000)
    Swag.require(view.layout.boxes.count < 10_000)
    Swag.require(view.layout.styles.count < 10_000)
    Swag.require(view.virtualHeight > view.layout.documentHeight * 10)

    // Visiting the middle replaces the resident document instead of appending to it. Returning
    // to the same source offset materializes the same bounded window and the same pixels.
    let middle   = view.fileSize / 2
    var revealed = view.revealFileOffset(middle, "")
    Swag.require(revealed)
    let middleStart = view.virtualWindowStart
    let middleEnd   = view.virtualWindowEnd
    let first       = Hash.hashBytes32(host.render(view).pixels.toSlice())
    Swag.require(middleStart < middle and middleEnd > middle)
    Swag.require(middle - middleStart > (middleEnd - middleStart) / 4)
    Swag.require(middleEnd - middle > (middleEnd - middleStart) / 4)
    Swag.require(not view.virtualPendingSeek)
    Swag.require(view.document.nodes.count < 20_000)

    revealed = view.revealFileOffset(view.virtualContentStart, "")
    Swag.require(revealed)
    revealed = view.revealFileOffset(middle, "")
    Swag.require(revealed)
    Swag.require(view.virtualWindowStart == middleStart and view.virtualWindowEnd == middleEnd)
    let second = Hash.hashBytes32(host.render(view).pixels.toSlice())
    Swag.require(second == first)

    let resident = allocator.stats()
    Swag.require(resident.sizeAlloc < initial.sizeAlloc + 128 * 1024 * 1024)
}

// The document limit is inclusive at EOF: a legacy-encoded source whose decoded content is
// exactly 48 MiB must not be reported as cut merely because the final bounded read meets it.
// A final chunk that decodes past the same limit must still report truncation, including at EOF.
func writeHtmlAtDecodedSize(fileName: string, decodedSize: u64) fail
{
    let prefix = "<html><head><meta charset=\"windows-1252\"></head><body>"
    let suffix = "</body></html>"
    var stream = expect File.open(fileName, .CreateNew, .Write, .Zero)
    try stream.writeAll(cast([..] const u8, prefix))

    // Windows-1252 byte 0x80 decodes to a three-byte UTF-8 euro sign. Closed comments keep
    // that expanded source out of the document tree while still exercising the real decoder,
    // stream chunking, parser and decoded-byte limit. Write bounded blocks, not a huge string.
    const EuroBytes = 16 * 1024_u64
    var comment: Array!{u8}
    for character in "<!--"
    {
        comment.add(character)
    }

    for EuroBytes
    {
        comment.add(0x80)
    }

    for character in "-->"
    {
        comment.add(character)
    }

    let blockDecodedSize = 7 + EuroBytes * 3
    let prefixSize       = cast([..] const u8, prefix).count
    let suffixSize       = cast([..] const u8, suffix).count
    var remaining        = decodedSize - prefixSize - suffixSize
    var fullBlocks       = remaining / blockDecodedSize
    var tailSize         = remaining - fullBlocks * blockDecodedSize
    if tailSize < 7
    {
        fullBlocks -= 1
        tailSize   += blockDecodedSize
    }

    for fullBlocks
    {
        try stream.writeAll(comment.toSlice())
    }

    comment.clear()
    for character in "<!--"
    {
        comment.add(character)
    }

    let tailEuroCount = (tailSize - 7) / 3
    for tailEuroCount
    {
        comment.add(0x80)
    }

    for character in "-->"
    {
        comment.add(character)
    }

    try stream.writeAll(comment.toSlice())

    let trailingSpaces = (tailSize - 7) % 3
    for trailingSpaces
    {
        try stream.writeAll(cast([..] const u8, " "))
    }

    try stream.writeAll(cast([..] const u8, suffix))
    stream.close()
}

#[Swag.TestTag("stress")]
#test
{
    const DocumentLimit = 48 * 1024 * 1024_u64

    for decodedSize in [DocumentLimit, DocumentLimit + 3]
    {
        let path = Testing.tempFilePath("html_limit-", ".html")
        defer discard catch File.delete(path)
        expect writeHtmlAtDecodedSize(path, decodedSize)

        let info = expect File.info(path)
        Swag.require(info.size > 2 * 1024 * 1024 and info.size < DocumentLimit)

        var host: Testing.HeadlessHost
        host.setup(640, 360)

        let view = HtmlView.createFile(ref host.root, path)
        view.resize(640, 360)
        view.applyLayout()
        Swag.require(view.encoding == Text.Encoding.Windows1252 and not view.virtualSource)

        var steps = 0_u32
        while view.isLoading() and steps < 3_000
        {
            view.streamStep()
            steps += 1
        }

        Swag.require(not view.isLoading() and view.bytesRead == decodedSize)
        let truncated = view.findText("too large to be displayed in full")
        Swag.require(truncated == (decodedSize > DocumentLimit))
        view.destroy()
        host.pump()
    }
}

// Large ordinary HTML is bounded too, even when it has no generated-source `<pre>` shape. The
// generic window may start at a recovery boundary, but it must never make file size become DOM
// size and revisiting one byte offset must choose the same resident source.
#[Swag.TestTag("stress")]
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let fileName      = Path.combine(tempDirectory.toString(), Format.toString("gui_html_large_window_%.html", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    var source: String = "<html><head><style>p { margin: 4px }</style></head><body>"
    for index in 28_000
    {
        source += Format.toString("<p id='row-%'>Paragraph % carries enough ordinary HTML to exercise a generic resident window.</p>\n", index, index)
    }

    source += "</body></html>"
    Swag.require(source.length > 2 * 1024 * 1024)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(720, 480)

    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(720, 480)
    view.applyLayout()
    Swag.require(view.virtualSource and not view.virtualPreformatted)
    Swag.require(view.document.nodes.count < 20_000)

    let middle   = view.fileSize / 2
    var revealed = view.revealFileOffset(middle, "")
    Swag.require(revealed)
    let residentStart = view.virtualWindowStart
    let residentEnd   = view.virtualWindowEnd
    Swag.require(residentStart < middle and residentEnd > middle)
    Swag.require(view.document.nodes.count < 20_000)
    revealed = view.revealFileOffset(view.virtualContentStart, "")
    Swag.require(revealed)
    revealed = view.revealFileOffset(middle, "")
    Swag.require(revealed)
    Swag.require(view.virtualWindowStart == residentStart and view.virtualWindowEnd == residentEnd)
}

// A virtual HTML document follows the latest scrollbar position through repeated long seeks and
// reversals. Revisiting a stop must materialize the same source window and the same pixels.
#[Swag.TestTag("stress")]
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let fileName      = Path.combine(tempDirectory.toString(), Format.toString("gui_html_virtual_scrub_%.html", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    var source: String = "<html><body><style>p { margin: 4px } h2 { color: #2255aa }</style>"
    for index in 32_000
    {
        source += Format.toString("<h2>Scrub section %</h2><p>Unique paragraph % keeps a virtual seek visible and deterministic.</p>\n", index, index)
    }

    source += "</body></html>"
    Swag.require(source.length > 2 * 1024 * 1024)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(720, 480)
    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(720, 480)
    view.applyLayout()
    Swag.require(view.virtualSource and view.virtualHeight > 0)

    // Returning to the resident window before the timer fires cancels the obsolete long seek.
    let residentY = view.scroll.scrollPosition().y
    view.scroll.setScrollPos(0, view.virtualHeight * 0.85)
    Swag.require(view.virtualPendingSeek)
    view.scroll.setScrollPos(0, residentY)
    Swag.require(not view.virtualPendingSeek)

    // Two gestures before the timer fires coalesce to the newest request.
    view.scroll.setScrollPos(0, view.virtualHeight * 0.85)
    view.scroll.setScrollPos(0, view.virtualHeight * 0.15)
    Swag.require(view.virtualPendingSeek and view.loadTimer != null)
    host.fireTimer(view.loadTimer)
    let lowOffset = view.virtualContentStart + cast(u64, (0.15 * cast(f32, (view.fileSize - view.virtualContentStart))))
    Swag.require(view.virtualWindowStart <= lowOffset and view.virtualWindowEnd >= lowOffset)
    Swag.require(not view.virtualPendingSeek)

    let ratios = [0.15_f32, 0.75_f32, 0.35_f32, 0.9_f32]
    var firstPass: [4] u32
    for ratio, index in ratios
    {
        view.scroll.setScrollPos(0, view.virtualHeight * ratio)
        var image = host.render(view)
        Swag.require(not view.virtualPendingSeek)
        Swag.require(view.layout.boxes.count > 1)
        firstPass[index] = Hash.hashBytes32(image.pixels.toSlice())
    }

    for index in ratios.count
    {
        let reverse = ratios.count - index - 1
        view.scroll.setScrollPos(0, view.virtualHeight * ratios[reverse])
        var image = host.render(view)
        Swag.require(not view.virtualPendingSeek)
        Swag.require(Hash.hashBytes32(image.pixels.toSlice()) == firstPass[reverse])
    }
}

// A hostile document nested thousands of elements deep flattens at the depth bound instead of
// walking the recursive passes off the native stack, and its content stays readable.
#[Swag.TestTag("stress")]
#test
{
    var source: String
    for 4000
    {
        source += "<div>"
    }

    source += "deep text"

    let document = parseDocument(source.toString())
    Swag.require(Utf8.contains(document.textContent(0).toString(), "deep text"))

    var deepest = 0_u64
    for index in document.nodes.count
    {
        var depth = 0_u64
        var walk  = document.constNode(cast(u32, index)).parent
        while walk != HtmlNoNode
        {
            depth += 1
            walk  = document.constNode(walk).parent
        }

        deepest = Math.max(deepest, depth)
    }

    Swag.require(deepest <= HtmlMaxElementDepth + 1)

    // The whole pipeline survives the same document: styling, box building, layout, painting.
    var host: Testing.HeadlessHost
    host.setup(320, 240)

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(320, 240)
    view.applyLayout()
    view.rebuild()
    host.paint(view)
    Swag.require(Utf8.contains(view.document.textContent(0).toString(), "deep text"))
}
