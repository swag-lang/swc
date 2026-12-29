#global private

using Swag, Core

// Entering a wider viewport keeps the visible paragraph, then recenters a capped reading column.
#test
{
    var source: String
    for index in 100
    {
        source += Format.toString("## Section %\n\nA long manuscript paragraph wraps on a small window and keeps its reading position when the window grows to cover a complete monitor. The same words should remain visible.\n\n", index)
    }

    var host: Testing.HeadlessHost
    host.setup(1440, 900)
    let view = Markdown.View.createText(ref host.root, source.toString())
    view.resize(640, 480)
    view.applyLayout()
    let anchor = view.blocks[31].wnd
    view.scroll.setScrollPos(0, anchor.position.y + anchor.position.height / 4)
    view.resize(1280, 720)
    view.applyLayout()
    Swag.require(Math.abs(view.scroll.scrollPosition().y - anchor.position.y - anchor.position.height / 4) < 1)
    let width    = anchor.position.width
    let position = view.scroll.scrollPosition()
    view.resize(1440, 900)
    view.applyLayout()
    Swag.require(anchor.position.width == width and view.scroll.scrollPosition() == position)
    Swag.require(Math.abs(anchor.position.horzCenter() - view.scroll.paddedClientRect().width / 2) <= 1)
    view.resize(640, 480)
    view.applyLayout()
    Swag.require(Math.abs(view.scroll.scrollPosition().y - anchor.position.y - anchor.position.height / 4) < 1)
}

// Reflow keeps the same block and relative position visible when typography or width changes.
#test
{
    var source: String
    for index in 120
    {
        source += Format.toString("## Section %\n\nA paragraph wraps across the reading column while its surrounding sections keep their identity.\n\n", index)
    }

    var host: Testing.HeadlessHost
    host.setup(720, 480)
    let view = Markdown.View.createText(ref host.root, source.toString())
    view.resize(720, 480)
    view.applyLayout()
    let anchor = view.blocks[30].wnd
    view.scroll.setScrollPos(0, anchor.position.y + anchor.position.height / 4)
    var style = view.documentStyle
    style.bodyFontSize     = 24
    style.heading2FontSize = 42
    style.maxContentWidth  = 400
    view.setDocumentStyle(style)
    Swag.require(Math.abs(view.scroll.scrollPosition().y - anchor.position.y - anchor.position.height / 4) < 1)
    style.maxContentWidth = 640
    view.setDocumentStyle(style)
    Swag.require(Math.abs(view.scroll.scrollPosition().y - anchor.position.y - anchor.position.height / 4) < 1)
    view.scroll.setScrollPos(0, 0)
    view.setDocumentStyle(Markdown.Style.theme())
    Swag.require(view.scroll.scrollPosition().y == 0)

    // Without a host zoom handler, a modified wheel retains ordinary document scrolling.
    host.setReducedMotion(true)
    host.mouseWheel({360, 240}, -1, .Control)
    let modifiedPosition = view.scroll.scrollPosition()
    view.scroll.setScrollPos(0, 0)
    host.mouseWheel({360, 240}, -1)
    Swag.require(modifiedPosition.y > 0 and view.scroll.scrollPosition() == modifiedPosition)
}

// A prose page submits text by line, keeping wheel repaint work independent of its word count.
#test
{
    var source: String
    for _ in 240
    {
        source += "word "
    }

    var host: Testing.HeadlessHost
    host.setup(720, 900, 1.5)
    let view = Markdown.View.createText(ref host.root, source.toString())
    view.resize(720, 900)
    view.applyLayout()
    var commands: u64
    view.wndFlags.add(.AfterChildrenPaint)
    view.hookOnEvent = func|count = ref commands|(_, evt)
    {
        if evt is PaintEvent as paint where paint.kind == .After
        {
            deref count = paint.paintContext.painter.commandBuffer.count
        }

        return false
    }

    var image = host.render(view)
    Swag.require(image.isValid() and commands > 0 and commands < 300)
    view.setPosition(0.5, 0.5, 720, 900)
    image = host.render(view)
    Swag.require(image.isValid() and commands > 0 and commands < 300)
}

// Blank lines inside a paired HTML container must not expose its comments or closing tags.
#test
{
    let source = "Before.\n<!-- opening\n\ncomment -->\n<div align=\"center\">\n\n<img src=\"one.svg\" width=\"49%\"> <img src=\"two.svg\" width=\"49%\">\n\n</div>\n\nAfter."
    let blocks = Markdown.parseBlocks(source)
    Swag.require(blocks.count == 3)
    Swag.require(blocks[0].kind == .Paragraph and blocks[0].text == "Before.")
    Swag.require(blocks[1].kind == .Html and Utf8.contains(blocks[1].text.toString(), "</div>"))
    Swag.require(blocks[2].kind == .Paragraph and blocks[2].text == "After.")
    Swag.require(Markdown.renderInline("Before <!-- hidden -->after.") == "Before after.")
    Swag.require(Markdown.renderInline("`<!-- visible -->`") == "<c><<!-- visible --></c>")
    let afterComment = Markdown.parseBlocks("<!-- hidden -->\n**Visible**\n\n</div>\n\nAfter.")
    Swag.require(afterComment.count == 2 and afterComment[0].text == "<b>Visible</b>")
}

// A chapter after several stream reads keeps Markdown parsing after a split horizontal rule.
#test
{
    let imagePath = Testing.tempFilePath("markdown_streamed_chapter-", ".svg")
    let fileName  = Testing.tempFilePath("markdown_streamed_html_chapter-", ".md")
    defer discard catch File.delete(imagePath)
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(imagePath, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\"/>")

    var source: String
    source.reserve(40 * 1024)
    for _ in 4
    {
        source += "<!--"
        for _ in 8_181
        {
            source += "x"
        }

        source += "-->\n\n"
    }

    source += "    \n\n---\n\n# 530 — Le premier chant\n\n"
    let imageName = unwrap Path.fileName(imagePath.toString())
    source += Format.toString("<div align=\"center\">\n\n<img src=\"%\" width=\"49%%\"> <img src=\"%\" width=\"49%%\">\n\n", imageName, imageName)
    source += "> *FIG. 10 — **Bourges au centre.** The caption keeps its Markdown formatting.*\n\n</div>\n\n"
    source += "## Tendre l'oreille\n\nThe next section remains a Markdown paragraph."
    let parsed = Markdown.parseBlocks(source.toString())
    var hasCaption: bool
    for ref block in parsed where block.kind == .Quote
    {
        hasCaption = Utf8.contains(block.text.toString(), "FIG. 10 — <b>Bourges au centre.")
    }

    Swag.require(hasCaption)
    discard expect File.writeAllBytes(fileName, cast([..] const u8, source.toString()))

    var host: Testing.HeadlessHost
    host.setup(720, 480)
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(720, 480)
    view.applyLayout()
    for _ in 64 where view.hasUnloadedSource()
    {
        host.fireTimers()
    }

    Swag.require(view.failureReason.isEmpty() and not view.hasUnloadedSource())
    Swag.require(view.findText("530 — Le premier chant"))
    Swag.require(view.findText("FIG. 10 — Bourges au centre."))
    Swag.require(view.findText("Tendre l'oreille"))
    Swag.require(not view.findText("# 530") and not view.findText("> *FIG."))
}

// The document image cache accepts local vectors as well as raster images.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("markdown_%.svg", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    let source = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"40\" height=\"20\" fill=\"#285078\"/></svg>"
    discard expect File.writeAllBytes(fileName, cast([..] const u8, source))
    var cache: HtmlImageCache
    cache.basePath = unwrap Path.directoryName(fileName.toString())
    let entry = cache.fetch(unwrap Path.fileName(fileName.toString()))
    Swag.require(entry != null and entry.loaded)
    Swag.require(entry.naturalSize == Math.Vector2{40, 20} and not entry.image.isValid())
    var host: Testing.HeadlessHost
    host.setup(80, 40)
    defer cache.release()
    let texture = cache.texture(host.app.renderer, unwrap Path.fileName(fileName.toString()), 40, 20)
    Swag.require(texture != null)
    Swag.require(cache.entries[0].image.width == 40 and cache.entries[0].image.height == 20)
    Swag.require(cache.entries[0].image.pixelColor(20, 10).argb == 0xFF285078)
}

// A standalone SVG uses its declared image dimensions, not the size of its internal view box.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("markdown_svg_size_%.svg", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    let source = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"464\" height=\"464\" viewBox=\"40 40 928 928\"><rect x=\"40\" y=\"40\" width=\"928\" height=\"928\" fill=\"#285078\"/></svg>"
    discard expect File.writeAllBytes(fileName, cast([..] const u8, source))

    var host: Testing.HeadlessHost
    host.setup(1000, 700)
    let view = Markdown.View.createText(ref host.root, Format.toString("![Figure](<%>)", fileName).toString())
    view.resize(1000, 700)
    view.applyLayout()
    let atom = ref view.blocks[0].inline!.atoms[0]
    Swag.require(atom.imageLoaded and atom.position.width == 464 and atom.position.height == 464)
    view.resize(360, 700)
    view.applyLayout()
    Swag.require(atom.position.width < 464 and atom.position.width == atom.position.height)
    view.resize(1000, 700)
    view.applyLayout()
    Swag.require(atom.position.width == 464 and atom.position.height == 464)

    var centered = view.documentStyle
    centered.imageAlignment = .Center
    view.setDocumentStyle(centered)
    let inline       = unwrap view.blocks[0].inline
    let centeredAtom = ref inline.atoms[0]
    Swag.require(Math.abs(centeredAtom.position.x - (inline.position.width - 464) * 0.5) < 1)
    Swag.require(centeredAtom.position.width == 464 and centeredAtom.position.height == 464)
    view.destroy()

    let mixed = Markdown.View.createText(ref host.root, Format.toString("![Figure](<%>) Caption.", fileName).toString(), centered)
    mixed.resize(1000, 700)
    mixed.applyLayout()
    Swag.require(mixed.blocks[0].inline!.atoms[0].position.x == 0)
}

// Local, embedded, reference and inline-HTML images share layout, search, and cache ownership.
#test
{
    const Embedded = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAACAAAAAgAQAAAABbAUdZAAAABGdBTUEAAYagMeiWXwAAAFtJREFUeJwtzLEJAzAMBdHr0gSySiALejRvkBU8gsGNCmFFB1Hx4IovqurSpIRszqklUwbnUzRXEuIRsiG/SyY9G0JzJSVei9qynm9qyjBpLp0pYW7pbzBl8L8fEIdJL9AvFMkAAAAASUVORK5CYII="
    let stem         = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("markdown_images_%", Guid64.random()).toString())
    let imagePath    = Format.toString("%.png", stem)
    let markdownPath = Format.toString("%.md", stem)
    defer discard catch File.delete(imagePath)
    defer discard catch File.delete(markdownPath)
    var picture = Pixel.Image.create(480, 120, .RGBA8)
    picture.fill(Pixel.Color.fromArgb(0xFF285078))
    expect picture.save(imagePath)

    let source = Format.toString("![Local figure](<%>)\n\n![Embedded](%)\n\n![Reference][figure] and <img src=\"%\" alt=\"Inline\">\n\n[figure]: <%>\n\n![Remote](https://example.com/image.png)\n\n![Missing](missing-image.png)", unwrap Path.fileName(imagePath.toString()), Embedded, unwrap Path.fileName(imagePath.toString()), unwrap Path.fileName(imagePath.toString()))
    discard expect File.writeAllBytes(markdownPath, cast([..] const u8, source.toString()))

    var host: Testing.HeadlessHost
    host.setup(640, 900)
    let view = Markdown.View.createFile(ref host.root, markdownPath)
    view.resize(640, 900)
    view.applyLayout()
    for _ in 64 where view.hasUnloadedSource()
    {
        host.fireTimers()
    }

    Swag.require(not view.hasUnloadedSource() and view.blocks.count == 5)
    for index in 3
    {
        Swag.require(view.blocks[index].inline!.atoms[0].imageLoaded)
    }

    Swag.require(view.blocks[2].inline!.images.entries.count == 1)
    Swag.require(view.blocks[3].inline!.images.entries.isEmpty())
    Swag.require(view.blocks[3].inline!.text() == "[Image: Remote]")
    Swag.require(not view.blocks[4].inline!.atoms[0].imageLoaded)
    Swag.require(view.findText("Local figure"))
    Swag.require(view.blocks[0].inline!.text() == "Local figure")
    view.clearSearchHighlight()

    view.resize(280, 900)
    view.applyLayout()
    view.layoutDocument()
    let narrow = view.blocks[0].inline!.atoms[0].position
    Swag.require(narrow.width <= view.blocks[0].wnd.position.width and narrow.width < 480)
    Swag.require(Math.abs(narrow.width / narrow.height - 4) < 0.01)
    view.resize(640, 900)
    view.applyLayout()
    view.layoutDocument()
    Swag.require(view.blocks[0].inline!.atoms[0].position.width == 480)
    discard host.render(view)
    Swag.require(view.blocks[0].inline!.images.entries[0].uploaded)
    view.destroy()

    let memory = Markdown.View.createText(ref host.root, Format.toString("![Absolute](<%>) ![Embedded](%)", imagePath, Embedded).toString())
    memory.resize(640, 900)
    memory.applyLayout()
    Swag.require(memory.blocks[0].inline!.images.entries.count == 2)
    for entry in memory.blocks[0].inline!.images.entries
    {
        Swag.require(entry.loaded)
    }
}

// A streamed figure is decoded before publication. Removing its source after preparation must
// not change its dimensions or make layout reopen it, for either Markdown or embedded HTML.
#test
{
    for embedded in 2
    {
        let imagePath = Testing.tempFilePath("markdown-prepared-", ".svg")
        defer discard catch File.delete(imagePath)
        let fileName = Testing.tempFilePath("markdown-prepared-", ".md")
        defer discard catch File.delete(fileName)
        discard expect File.writeAllBytes(imagePath, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\"><rect width=\"120\" height=\"60\"/></svg>")
        let source = embedded ? Format.toString("<div><img src=\"%\"></div>\n\n", imagePath) : Format.toString("![Figure](<%>)\n\n", imagePath)
        discard expect File.writeAllBytes(fileName, source.toString())
        var host: Testing.HeadlessHost
        host.setup(640, 480)
        host.app.deterministicStreaming = false
        let view = Markdown.View.createFile(ref host.root, fileName)
        view.resize(640, 480)
        view.applyLayout()
        let pending = view.preparePending()
        Swag.require(pending)
        discard view.prepareImages()
        view.imageTask.wait()
        Swag.require(view.blocks.isEmpty())
        expect File.delete(imagePath)
        view.streamStep()
        Swag.require(view.blocks.count == 1 and view.blocks[0].wnd.position.height > 0)
        let cache = embedded ? ref view.blocks[0].html!.images : ref view.blocks[0].inline!.images
        Swag.require(cache.entries.count == 1 and cache.entries[0].loaded)
        Swag.require(cache.entries[0].naturalSize == Math.Vector2{120, 60})
        Swag.require(not cache.entries[0].uploaded)
    }
}

// Replacing a streamed window joins image preparation before clearing its storage. The next
// window must decode its own resources, even when it references the same source name.
#test
{
    let imagePath = Testing.tempFilePath("markdown-replaced-", ".svg")
    defer discard catch File.delete(imagePath)
    let fileName = Testing.tempFilePath("markdown-replaced-", ".md")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(imagePath, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\"/>")
    discard expect File.writeAllBytes(fileName, Format.toString("![Figure](<%>)\n\n", imagePath).toString())
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    host.app.deterministicStreaming = false
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(640, 480)
    view.applyLayout()
    let pending = view.preparePending()
    Swag.require(pending)
    discard view.prepareImages()
    let revealed = view.revealFileOffset(0, "")
    Swag.require(revealed and not view.imageTask.isPending())
    discard expect File.writeAllBytes(imagePath, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"240\" height=\"80\"/>")
    host.app.deterministicStreaming = true
    host.fireTimer(view.loadTimer)
    Swag.require(view.blocks.count == 1)
    Swag.require(view.blocks[0].inline!.images.entries[0].naturalSize == Math.Vector2{240, 80})
}

// Streaming must retain a container whose opening comment and blank lines straddle a read.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("markdown_html_stream_%.md", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    var source = String.from("<!--\n")
    for _ in 900
    {
        source += "hidden note\n"
    }

    source += "\n-->\n<div align=\"center\">\n\n<p>Visible spread</p>\n\n</div>\n\nAfter."
    discard expect File.writeAllBytes(fileName, cast([..] const u8, source.toString()))
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(640, 480)
    view.applyLayout()
    for _ in 64 where view.hasUnloadedSource()
    {
        host.fireTimers()
    }

    Swag.require(not view.hasUnloadedSource() and view.blocks.count == 2)
    Swag.require(view.blocks[0].html != null)
    Swag.require(view.findText("Visible spread") and view.findText("After."))
    Swag.require(not view.findText("hidden note") and not view.findText("</div>"))
}

func markdownFixturePath()->String => guiTestFixturePath("markdown.comprehensive.md")

// The checked-in Markdown fixture exercises the extended block grammar from its canonical data
// directory, rather than rebuilding a second document inside the test source.
#test
{
    let source = expect File.readAllText(markdownFixturePath())
    let blocks = Markdown.parseBlocks(source.toString())

    Swag.require(blocks.count >= 10)
    Swag.require(blocks[0].kind == .Metadata)
    var hasTable: bool
    var hasMath:  bool
    var hasCode:  bool
    for ref block in blocks
    {
        hasTable = hasTable or block.kind == .Table
        hasMath  = hasMath or block.kind == .Math
        hasCode  = hasCode or block.kind == .Code
    }

    Swag.require(hasTable and hasMath and hasCode)
}

// Three-star delimiters distinguish thematic breaks from bold-italic spans.
#test
{
    Swag.require(Markdown.renderInline("***important***") == "<b><i>important</i></b>")
    Swag.require(Markdown.renderInline("___important___") == "<b><i>important</i></b>")

    let rules = Markdown.parseBlocks("***\n\n* * *\n\n___")
    Swag.require(rules.count == 3)
    for ref rule in rules
    {
        Swag.require(rule.kind == .Rule)
    }
}

// Nested emphasis consumes the complete delimiter run, including inside block quotes.
#test
{
    Swag.require(Markdown.renderInline("**bold and *italic***") == "<b>bold and <i>italic</i></b>")
    Swag.require(Markdown.renderInline("*italic and **bold***") == "<i>italic and <b>bold</b></i>")

    let blocks = Markdown.parseBlocks("> **bold and *italic***\n> *italic and **bold***")
    Swag.require(blocks.count == 1)
    Swag.require(blocks[0].kind == .Quote)
    Swag.require(blocks[0].text == "<b>bold and <i>italic</i></b>\n<i>italic and <b>bold</b></i>")
}

// Extended block syntax remains stable at the renderer boundary.
#test
{
    let source = "---\ntitle: Quality\n---\n\n# Heading\n\n[TOC]\n\n> [!WARNING]\n> Check **this**.\n\nA [reference][guide], a footnote[^one], H~2~O and x^2^.\n\n[guide]: https://example.com/guide\n[^one]: Footnote text.\n\n\\[\n\\frac{a}{b}\n\\]\n"
    let blocks = Markdown.parseBlocks(source)

    Swag.require(blocks.count == 7)
    Swag.require(blocks[0].kind == .Metadata)
    Swag.require(blocks[1].kind == .Heading1)
    Swag.require(blocks[2].kind == .TableOfContents)
    Swag.require(blocks[3].kind == .AlertWarning)
    Swag.require(blocks[4].kind == .Paragraph)
    Swag.require(blocks[5].kind == .Footnote)
    Swag.require(blocks[6].kind == .Math)
    Swag.require(Utf8.contains(blocks[4].text.toString(), "<a>reference</a><t>https://example.com/guide</t>"))
    Swag.require(Utf8.contains(blocks[4].text.toString(), "<sub>2</sub>"))
    Swag.require(Utf8.contains(blocks[4].text.toString(), "<sup>2</sup>"))
}

// A rejected display expression stays selectable as literal source while supported math still lays out.
#test
{
    const Source = #raw """

        $$\frac{a}{b}$$

        $$\unknown{<img>literal</img>}$$

        The next paragraph remains available.

        """
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let view = Markdown.View.createText(ref host.root, Source)
    view.resize(960, 640)
    view.applyLayout()
    Swag.require(view.blocks.count == 3 and view.blocks[0].kind == .Math)
    Swag.require(view.blocks[0].inline == null and view.blocks[0].wnd.position.height >= 64)
    Swag.require(view.blocks[1].kind == .Code and
                 view.blocks[1].inline!.text() == #raw "\unknown{<img>literal</img>}")
    Swag.require(view.blocks[2].inline!.text() == "The next paragraph remains available.")
    view.resize(600, 480)
    view.applyLayout()
    Swag.require(view.blocks[2].wnd.position.y >= view.blocks[1].wnd.position.bottom())
}

// A closing delimiter always ends its formula; following prose keeps its source address.
#test
{
    const Source = #raw """

        $$\frac{a}{b}$$ where the ratio is exact.

        $$x\$$y
        +z$$ then continue.

        \[a+b\] bracket form.

        $$empty opening
        Ordinary <text> follows.

        """
    let blocks = Markdown.parseBlocks(Source)
    Swag.require(blocks.count == 7)
    Swag.require(blocks[0].kind == .Math and blocks[0].text == #raw "\frac{a}{b}")
    Swag.require(blocks[1].kind == .Paragraph and blocks[1].text == "where the ratio is exact.")
    Swag.require(blocks[1].sourceOffset == Utf8.indexOf(Source, "where the ratio"))
    Swag.require(blocks[2].kind == .Math and blocks[2].text == "x\\$$y\n+z")
    Swag.require(blocks[3].kind == .Paragraph and blocks[3].text == "then continue.")
    Swag.require(blocks[3].sourceOffset == Utf8.indexOf(Source, "then continue"))
    Swag.require(blocks[4].kind == .Math and blocks[4].text == "a+b")
    Swag.require(blocks[5].kind == .Paragraph and blocks[5].text == "bracket form.")
    Swag.require(blocks[6].kind == .Code and Utf8.startsWith(blocks[6].text, "$$empty opening"))
    Swag.require(Utf8.contains(blocks[6].text, "Ordinary <<text> follows."))
}

// Soft-wrapped list items stay in their list, while nested blocks remain independently laid out
// beneath the item that owns them.
#test
{
    let source = "- Found while: a condition was evaluated over a\n  Core.String.\n- Evidence: the failure was observed at\n  src/Compiler/CodeGen/Ast/CodeGen.If.cpp:74.\n\n  ```swag\n  if box.count {\n      return 1\n  }\n  ```\n\n  A following paragraph still belongs beneath the evidence.\n- Next step: trace the condition."
    let blocks = Markdown.parseBlocks(source)

    Swag.require(blocks.count == 4)
    Swag.require(blocks[0].kind == .List)
    Swag.require(Utf8.contains(blocks[0].text.toString(), "a Core.String."))
    Swag.require(Utf8.contains(blocks[0].text.toString(), "at src/Compiler/CodeGen/Ast/CodeGen.If.cpp:74."))
    Swag.require(blocks[1].kind == .Code)
    Swag.require(blocks[2].kind == .Paragraph)
    Swag.require(blocks[3].kind == .List)

    let tasks = Markdown.parseBlocks("- [x] Complete\n- [ ] Pending")
    Swag.require(tasks.count == 1)
    Swag.require(Utf8.contains(tasks[0].text.toString(), "<lc>*</lc>"))
    Swag.require(Utf8.contains(tasks[0].text.toString(), "<lu>*</lu>"))
}

// A literal '<' survives the markup protocol losslessly, in text, code spans and entities alike.
#test
{
    Swag.require(Markdown.renderInline("a < b > c") == "a << b > c")
    Swag.require(Markdown.renderInline("`a < b`") == "<c>a << b</c>")
    Swag.require(Markdown.renderInline("2 &lt; 3 &gt; 1") == "2 << 3 > 1")

    var host: Testing.HeadlessHost
    host.setup(640, 240)

    let view = Markdown.View.createText(ref host.root, "a < b")
    view.resize(640, 240)
    view.applyLayout()
    view.layoutDocument()

    var rebuilt: String
    for ref atom in view.blocks[0].inline!.atoms where not atom.isSpace and not atom.isBreak
    {
        rebuilt += atom.text
    }

    Swag.require(rebuilt == "a<b")
    Swag.require(view.findText("a < b"))
}

// Link destinations keep their exact URL: titles are dropped, parentheses balance, and the angle
// form carries spaces — in the inline form and in a reference definition alike.
#test
{
    Swag.require(Markdown.renderInline("[x](https://e.com/guide \"Title\")") == "<a>x</a><t>https://e.com/guide</t>")
    Swag.require(Markdown.renderInline("[x](https://e.com/a(b)c)") == "<a>x</a><t>https://e.com/a(b)c</t>")
    Swag.require(Markdown.renderInline("[x](<https://e.com/a b>)") == "<a>x</a><t>https://e.com/a b</t>")

    let blocks = Markdown.parseBlocks("A [reference][guide].\n\n[guide]: https://e.com/guide \"Guide title\"")
    Swag.require(Utf8.contains(blocks[0].text.toString(), "<a>reference</a><t>https://e.com/guide</t>"))
}

// A longer code span quotes literal backticks, and a longer fence displays a shorter one.
#test
{
    Swag.require(Markdown.renderInline("``a `tick` b``") == "<c>a `tick` b</c>")

    let blocks = Markdown.parseBlocks("````\n```\ncode\n```\n````")
    Swag.require(blocks.count == 1)
    Swag.require(blocks[0].kind == .Code)
    Swag.require(Utf8.contains(blocks[0].text.toString(), "```"))
}

// A trailing backslash is a hard break, and '<br>' breaks a line even inside a table cell.
#test
{
    let blocks = Markdown.parseBlocks("line one\\\nline two")
    Swag.require(blocks.count == 1)
    Swag.require(blocks[0].text == "line one\nline two")
    Swag.require(Markdown.renderInline("cell<br>break") == "cell\nbreak")
}

// Inline HTML is tokenized by the HTML parser before its semantics join Markdown rich text.
#test
{
    Swag.require(Markdown.renderInline("Press <kbd>Ctrl</kbd> and <strong>go</strong>.") == "Press <c>Ctrl</c> and <b>go</b>.")
    Swag.require(Markdown.renderInline("**Use <span>HTML</span> inside emphasis**") == "<b>Use HTML inside emphasis</b>")
    Swag.require(Markdown.renderInline("<a href=\"https://example.com\">Example</a>") == "<a>Example</a><t>https://example.com</t>")
    Swag.require(Markdown.renderInline("<span>&amp;lt; &lt;tag&gt;</span>") == "&lt; <<tag>")
    Swag.require(Markdown.renderInline("<span>*&lt;tag&gt;*</span>") == "<i><<tag></i>")
}

// Raw HTML blocks use the HTML document engine, including the centered image pattern used by
// the repository README, instead of leaking their tags into Markdown text.
#test
{
    let source = "<p align=\"center\">\n    <img src=\"web/imgs/swag_icon.png\" width=\"120\" height=\"120\" alt=\"Swag\">\n</p>\n\n<h1 align=\"center\">Swag</h1>\n\nAfter."
    let blocks = Markdown.parseBlocks(source)
    Swag.require(blocks.count == 3)
    Swag.require(blocks[0].kind == .Html)
    Swag.require(blocks[1].kind == .Html)
    Swag.require(blocks[2].kind == .Paragraph)

    var host: Testing.HeadlessHost
    host.setup(720, 480)

    let view = Markdown.View.createText(ref host.root, source)
    view.resize(720, 480)
    view.applyLayout()
    view.layoutDocument()

    Swag.require(view.blocks.count == 3)
    Swag.require(view.blocks[0].html != null and view.blocks[1].html != null)
    var hasImage: bool
    var imageNode = HtmlNoNode
    var paragraph = HtmlNoNode
    for node, index in view.blocks[0].html!.document.nodes where node.tag == .Img
    {
        hasImage  = true
        imageNode = cast(u32, index)
    }

    for node, index in view.blocks[0].html!.document.nodes where node.tag == .P
    {
        paragraph = cast(u32, index)
    }

    Swag.require(hasImage)
    Swag.require(paragraph != HtmlNoNode and view.blocks[0].html!.layout.styleOfNode(paragraph).textAlign == .Center)
    Swag.require(imageNode != HtmlNoNode and view.blocks[0].html!.layout.styleOfNode(imageNode).width == HtmlLength.pixels(120))
    Swag.require(view.blocks[0].html!.layout.styleOfNode(imageNode).height == HtmlLength.pixels(120))
    Swag.require(view.blocks[1].html!.document.textContent(0) == "Swag")
    Swag.require(view.blocks[0].wnd.position.height > 0 and view.blocks[1].wnd.position.height > 0)
    Testing.assertContentFits(view)
}

// The scroll surface hidden inside an embedded HTML block must not consume a wheel event that no
// independently scrollable CSS region claimed; the Markdown document remains the scroll owner.
#test
{
    var source = String.from("<p align=\"center\"><b>Embedded HTML block</b></p>\n\n")
    for index in 64
    {
        source += Format.toString("Paragraph % remains below the embedded block.\n\n", index)
    }

    var host: Testing.HeadlessHost
    host.setup(640, 240)
    let view = Markdown.View.createText(ref host.root, source.toString())
    view.resize(640, 240)
    view.applyLayout()

    Swag.require(view.blocks[0].html != null)
    let point = view.blocks[0].html!.canvas.surfaceRect().center()
    host.mouseWheel(point, -1)
    host.finishAnimations()
    Swag.require(view.scroll.scrollPosition().y > 0)
}

// Wheel notches accumulate into a three-line glide, reverse immediately, and honor reduced motion.
#test
{
    var source: String
    for _ in 80
    {
        source += "A paragraph for smooth document navigation.\n\n"
    }

    var host: Testing.HeadlessHost
    host.setup(640, 240)
    host.setReducedMotion(false)
    let view = Markdown.View.createText(ref host.root, source.toString())
    view.resize(640, 240)
    view.applyLayout()
    let step = view.scroll.verticalScrollStep * 3
    host.mouseWheel({320, 120}, -1)
    Swag.require(view.scroll.scrollPosition().y == 0)
    Swag.require(Math.abs(view.scroll.scrollTarget().y - step) <= 1)
    host.advanceAnimations(0.04)
    let intermediate = view.scroll.scrollPosition().y
    Swag.require(intermediate > 0 and intermediate < step)
    host.mouseWheel({320, 120}, -1)
    Swag.require(Math.abs(view.scroll.scrollTarget().y - step * 2) <= 1)
    host.mouseWheel({320, 120}, 1)
    Swag.require(view.scroll.scrollTarget().y < intermediate)
    host.finishAnimations()
    Swag.require(view.scroll.scrollPosition() == view.scroll.scrollTarget())

    view.scroll.setScrollPos(0, 0)
    host.setReducedMotion(true)
    host.mouseWheel({320, 120}, -1)
    Swag.require(Math.abs(view.scroll.scrollPosition().y - step) <= 1)
    host.mouseWheel({320, 120}, 100)
    Swag.require(view.scroll.scrollPosition().y == 0)
}

// HTML fragments loaded from a Markdown file resolve local images beside that Markdown file.
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let stem          = Format.toString("gui_markdown_html_%", Guid64.random())
    let markdownPath  = Path.combine(tempDirectory.toString(), Format.toString("%.md", stem).toString())
    let imagePath     = Path.combine(tempDirectory.toString(), Format.toString("%.png", stem).toString())
    defer discard catch File.delete(markdownPath)
    defer discard catch File.delete(imagePath)

    var image = Pixel.Image.create(4, 3, .RGBA8)
    image.fill(Pixel.Color.fromArgb(0xFF285078))
    expect image.save(imagePath)
    let source = Format.toString("<p><img src=\"%\" width=\"80%%\" alt=\"Local\"></p>", Path.fileName(imagePath) orelse "")
    discard expect File.writeAllText(markdownPath, source)

    var host: Testing.HeadlessHost
    host.setup(320, 240)

    let view = Markdown.View.createFile(ref host.root, markdownPath)
    view.resize(320, 240)
    view.applyLayout()
    for _ in 64 where view.hasUnloadedSource()
    {
        host.fireTimers()
    }

    Swag.require(not view.hasUnloadedSource() and view.blocks.count == 1 and view.blocks[0].html != null)
    Swag.require(view.blocks[0].html!.images.entries.count == 1 and view.blocks[0].html!.images.entries[0].loaded)
    var imageNode = HtmlNoNode
    for node, index in view.blocks[0].html!.document.nodes where node.tag == .Img
    {
        imageNode = cast(u32, index)
    }

    Swag.require(imageNode != HtmlNoNode)
    Swag.require(view.blocks[0].html!.layout.styleOfNode(imageNode).width.kind == .Percent and view.blocks[0].html!.layout.styleOfNode(imageNode).width.value == 0.8)
}

// Ordered markers renumber from the first written value, per nesting level.
#test
{
    let blocks = Markdown.parseBlocks("1. a\n1. b\n1. c")
    Swag.require(blocks.count == 1)
    Swag.require(Utf8.contains(blocks[0].text.toString(), "<lm>1.</lm>"))
    Swag.require(Utf8.contains(blocks[0].text.toString(), "<lm>2.</lm>"))
    Swag.require(Utf8.contains(blocks[0].text.toString(), "<lm>3.</lm>"))

    let nested = Markdown.parseBlocks("3. a\n   1. x\n   1. y\n4. b")
    Swag.require(Utf8.contains(nested[0].text.toString(), "<lm>3.</lm>"))
    Swag.require(Utf8.contains(nested[0].text.toString(), "<lm>1.</lm>"))
    Swag.require(Utf8.contains(nested[0].text.toString(), "<lm>2.</lm>"))
    Swag.require(Utf8.contains(nested[0].text.toString(), "<lm>4.</lm>"))
}

// Underscore emphasis never closes inside a word.
#test
{
    Swag.require(Markdown.renderInline("_foo_bar_") == "<i>foo_bar</i>")
    Swag.require(Markdown.renderInline("snake_case_name") == "snake_case_name")
}

// Markdown escapes ASCII punctuation, but preserves a backslash before ordinary text.
#test
{
    Swag.require(Markdown.renderInline("\\*literal\\*") == "*literal*")
    Swag.require(Markdown.renderInline("\\$5") == "$5")
    Swag.require(Markdown.renderInline("\\\n") == "\n")
    Swag.require(Markdown.renderInline("\\alpha") == "\\alpha")
}

// Code blocks preserve the author's indentation; only the space a wrap leaves behind is dropped.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 240)

    let view = Markdown.View.createText(ref host.root, "```\nzero\n    four\n```")
    view.resize(640, 240)
    view.applyLayout()
    view.layoutDocument()

    Swag.require(view.blocks.count == 1)
    var zeroX = -1_f32
    var fourX = -1_f32
    for ref atom in view.blocks[0].inline!.atoms where atom.visible
    {
        if atom.text == "zero"
        {
            zeroX = atom.position.x
        }
        else if atom.text == "four"
        {
            fourX = atom.position.x
        }
    }

    Swag.require(zeroX >= 0 and fourX > zeroX)
}

// Returns the right edge of the last ink of every laid-out line of the first block.
func paragraphLineEdges(view: *Markdown.View)->Array!{f32}
{
    var result: #returntype
    var line = -1_f32
    for ref atom in view.blocks[0].inline!.atoms where atom.visible and not atom.isSpace
    {
        if atom.position.y != line
        {
            line = atom.position.y
            result.add(atom.position.right())
        }
        else
        {
            result[result.count - 1] = Math.max(result[result.count - 1], atom.position.right())
        }
    }

    return result
}

// A justified paragraph reaches the far edge of its column on every line a wrap ended, and leaves
// the line the paragraph ends on at its natural width.
//
// The space a wrap leaves at the end of a line is what makes this worth pinning: counted as one
// more gap it absorbs the whole stretch, and the last word of every line stops short of the edge
// while the paragraph still measures as justified.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 320)

    var style = Markdown.Style.theme()
    style.maxContentWidth = 280
    style.horizontalInset = 20

    let source = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen"
    let ragged = Markdown.View.createText(ref host.root, source, style)
    ragged.resize(420, 320)
    ragged.applyLayout()
    ragged.layoutDocument()

    style.paragraphAlignment = .Justify
    let flush = Markdown.View.createText(ref host.root, source, style)
    flush.resize(420, 320)
    flush.applyLayout()
    flush.layoutDocument()

    let raggedEdges = paragraphLineEdges(ragged)
    let flushEdges  = paragraphLineEdges(flush)
    Swag.require(raggedEdges.count == flushEdges.count and flushEdges.count >= 3)

    // Justification moves no word to another line: the wrap is decided before the stretch.
    Swag.require(ragged.blocks[0].inline!.layoutHeight == flush.blocks[0].inline!.layoutHeight)

    let last = flushEdges.count - 1
    for index in last
    {
        Swag.require(flushEdges[index] > raggedEdges[index])
        Swag.require(Math.abs(flushEdges[index] - flushEdges[0]) < 0.5)
    }

    Swag.require(flushEdges[last] == raggedEdges[last])
    Swag.require(flushEdges[last] < flushEdges[0] - 1)
}

// Returns the laid-out rectangle of one word of one block, in that block's own coordinates.
func markdownAtomRect(view: *Markdown.View, block: u64, word: string)->Math.Rectangle
{
    for ref atom in view.blocks[block].inline!.atoms where atom.visible and atom.text == word
    {
        return atom.position
    }

    return {}
}

// The document lets its text out: select all, copy, and give it back in reading order.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    expect Clipboard.resetFake()

    let view = Markdown.View.createText(ref host.root, "alpha beta\n\ngamma delta")
    view.resize(640, 480)
    view.applyLayout()
    view.layoutDocument()

    Swag.require(not view.hasSelection())
    view.selectAll()
    Swag.require(view.hasSelection())
    Swag.require(view.selectedText() == "alpha beta\ngamma delta")
    Swag.require(view.copySelection())
    Swag.require(Clipboard.getString() == "alpha beta\ngamma delta")

    view.clearSelection()
    Swag.require(not view.hasSelection())
    Swag.require(not view.copySelection())
}

// A drag selects what it crosses, blocks included, and stops on the byte it was released on
// rather than on the word holding it.
//
// The two ends are a block and an offset in that block's text, never a laid-out position, so the
// same selection survives the relayout a narrower reading measure forces.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)

    let view = Markdown.View.createText(ref host.root, "alpha beta\n\ngamma delta")
    view.resize(640, 480)
    view.applyLayout()
    view.layoutDocument()

    let alpha = markdownAtomRect(view, 0, "alpha")
    let beta  = markdownAtomRect(view, 0, "beta")
    let delta = markdownAtomRect(view, 1, "delta")
    Swag.require(alpha.width > 0 and beta.width > 0 and delta.width > 0)

    let first  = unwrap view.blocks[0].inline
    let second = unwrap view.blocks[1].inline
    host.drag(first.localToSurface(Math.Point{alpha.x + 1, alpha.vertCenter()}), second.localToSurface(Math.Point{delta.right(), delta.vertCenter()}))
    Swag.require(view.selectedText() == "alpha beta\ngamma delta")

    // The reading measure changes what the words sit on, not what was selected.
    var narrower = view.documentStyle
    narrower.maxContentWidth = 320
    view.setDocumentStyle(narrower)
    Swag.require(view.selectedText() == "alpha beta\ngamma delta")

    // A drag from the end of one word to the end of the next takes the space between them.
    host.drag(first.localToSurface(Math.Point{alpha.right(), alpha.vertCenter()}), first.localToSurface(Math.Point{markdownAtomRect(view, 0, "beta").right(), beta.vertCenter()}))
    Swag.require(view.selectedText() == " beta")

    host.doubleClick(first.localToSurface(Math.Point{alpha.horzCenter(), alpha.vertCenter()}))
    Swag.require(view.selectedText() == "alpha")

    // Pressing somewhere else drops it, the way every document viewer reads.
    host.click(first.localToSurface(Math.Point{alpha.x + 1, alpha.vertCenter()}))
    Swag.require(not view.hasSelection())
}

// A table copies as a table: one line per row, one tab between cells.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)

    let source = "| A | B |\n| --- | --- |\n| x | y |"
    let view   = Markdown.View.createText(ref host.root, source)
    view.resize(640, 480)
    view.applyLayout()
    view.layoutDocument()

    Swag.require(view.blocks.count == 1 and view.blocks[0].table != null)
    view.selectAll()
    Swag.require(view.selectedText() == "A\tB\nx\ty")
}

// A block a selection runs across, but that owns no text of its own, is taken whole: a formula
// comes out as the mathematics that produced it, since nothing else stands for it in plain text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(760, 620)

    let source = expect File.readAllText(markdownFixturePath())
    let view   = Markdown.View.createText(ref host.root, source.toString())
    view.resize(760, 620)
    view.applyLayout()
    view.layoutDocument()

    view.selectAll()
    let text = view.selectedText()
    Swag.require(Utf8.contains(text.toString(), "Markdown viewer fixture"))
    Swag.require(Utf8.contains(text.toString(), "\\frac{x}{2}"))
    Swag.require(Utf8.contains(text.toString(), "\\int_0^1 x^2"))
    Swag.require(Utf8.contains(text.toString(), "Independent scrolling"))
    Swag.require(Utf8.contains(text.toString(), "func answer()->u32 => 42"))

    // Nothing of the marked-up source reaches the clipboard: what comes out is what is read.
    Swag.require(not Utf8.contains(text.toString(), "<b>"))
    Swag.require(not Utf8.contains(text.toString(), "**bold**"))
}

// The selection is one band per line, not one per word.
//
// Painting it from each glyph's own box is what makes a selection look hatched: it breaks at every
// space, and every change of size inside a sentence gives its own height. The bands are taken from
// the line boxes instead, so consecutive lines abut exactly and a column crossing that boundary
// never shows the page through it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 260)

    var style = Markdown.Style.theme()
    style.maxContentWidth = 300
    style.horizontalInset = 20

    let view = Markdown.View.createText(ref host.root, "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen", style)
    view.resize(420, 260)
    view.applyLayout()
    view.layoutDocument()
    view.selectAll()

    var inline = unwrap view.blocks[0].inline
    Swag.require(inline.lines.count >= 3)
    for index in inline.lines.count - 1
    {
        Swag.require(Math.abs(inline.lines[index].top + inline.lines[index].height - inline.lines[index + 1].top) < 0.01)
    }

    var image = host.renderSettled(ref host.root)

    // A column an early word stands in, walked across the boundary between the first two lines.
    let ground = view.themeColors().view_Bk
    let column = inline.localToSurface(Math.Point{inline.atoms[0].position.x + 2, 0})
    let above  = inline.localToSurface(Math.Point{0, inline.lines[0].top + inline.lines[0].height - 3})
    let below  = inline.localToSurface(Math.Point{0, inline.lines[1].top + 3})
    Swag.require(below.y > above.y)
    for y in cast(s32, above.y) to cast(s32, below.y)
    {
        Swag.require(image.pixelColor(cast(s32, column.x), y) != ground)
    }
}

// The context menu and the keyboard reach the same two commands.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    expect Clipboard.resetFake()

    let view = Markdown.View.createText(ref host.root, "menu content")
    view.resize(640, 480)
    view.applyLayout()
    view.layoutDocument()

    host.clickPopupMenuItemWhenShown(Markdown.View.CtxSelectAll)
    view.showContextMenu({50, 50})
    host.pump()
    Swag.require(view.selectedText() == "menu content")
    Swag.require(view.selectAllLabel() == strings().edit_SelectAll and view.copySelectionLabel() == strings().edit_Copy)
    Swag.require(view.selectionToast == null)

    host.clickPopupMenuItemWhenShown(Markdown.View.CtxCopy)
    view.showContextMenu({50, 50})
    host.pump()
    Swag.require(Clipboard.getString() == "menu content")

    view.clearSelection()
    view.setFocus()
    host.keyPress(.A, .Control)
    Swag.require(view.selectedText() == "menu content")

    expect Clipboard.resetFake()
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == "menu content")

    host.keyPress(.Escape)
    Swag.require(not view.hasSelection())
}

// Find walks exact matches within and across blocks, wraps, and clears a missing query.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 240)

    let view = Markdown.View.createText(ref host.root, "alpha beta alpha\n\nalpha beta alpha")
    view.resize(640, 240)
    view.applyLayout()
    view.layoutDocument()

    Swag.require(view.findText("alpha"))
    var inline = unwrap view.blocks[0].inline
    Swag.require(inline.searchStart == 0 and inline.searchEnd == 5)
    var bounds: Math.Rectangle
    Swag.require(view.searchMatchRect(ref bounds) and bounds.width > 0 and bounds.width < inline.position.width)
    Swag.require(view.findText("ALPHA"))
    Swag.require(inline.searchStart == 11 and inline.searchEnd == 16)
    Swag.require(view.findText("alpha"))
    Swag.require(view.searchBlockIndex == 1)
    inline = unwrap view.blocks[1].inline
    Swag.require(inline.searchStart == 0 and inline.searchEnd == 5)
    Swag.require(view.findText("alpha"))
    Swag.require(inline.searchStart == 11 and inline.searchEnd == 16)
    Swag.require(view.findText("alpha"))
    Swag.require(view.searchBlockIndex == 0)
    inline = unwrap view.blocks[0].inline
    Swag.require(inline.searchStart == 0 and inline.searchEnd == 5)

    Swag.require(not view.findText("missing"))
    Swag.require(not view.searchMatchRect(ref bounds))
    Swag.require(view.findText("beta"))
    Swag.require(view.searchBlockIndex == 0)
    Swag.require(view.findText("alpha"))
    Swag.require(view.searchBlockIndex == 0)
    Swag.require(inline.searchStart == 0 and inline.searchEnd == 5)
}

// A file-offset reveal selects the requested repeated word rather than the first copy retained in
// its leading context window.
#test
{
    let fileName = Testing.tempFilePath("markdown-search-occurrence-", ".md")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "alpha beta alpha")

    var host: Testing.HeadlessHost
    host.setup(640, 240)

    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(640, 240)
    view.applyLayout()
    let revealed = view.revealFileOffset(11, "alpha")
    Swag.require(revealed)

    var bounds: Math.Rectangle
    for _ in 128 where not view.searchMatchRect(ref bounds)
    {
        host.fireTimers()
    }

    Swag.require(view.searchMatchRect(ref bounds))
    Swag.require(view.blocks[0].inline!.searchStart == 11 and view.blocks[0].inline!.searchEnd == 16)
}

// Repeated distant reveals replace every pending scroll/search target; a later occurrence cannot
// be pulled back to the page materialized for the previous one.
#test
{
    let fileName = Testing.tempFilePath("markdown-search-pages-", ".md")
    defer discard catch File.delete(fileName)

    const Query = "streamed-search-anchor"
    var source:  String
    var offsets: Array!{u64}
    for occurrence in 3
    {
        offsets.add(source.length)
        source += Query
        source += Format.toString(" occurrence %\n\n", occurrence + 1)
        for _ in 600
        {
            source += "A long Markdown paragraph separates this result from the next page.\n\n"
        }
    }

    expect File.writeAllBytes(fileName, source.toString())

    var host: Testing.HeadlessHost
    host.setup(720, 360)
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(720, 360)
    view.applyLayout()

    for target in offsets
    {
        let previousScroll = view.scroll.scrollPosition()
        let targetRevealed = view.revealFileOffset(target, Query)
        Swag.require(targetRevealed)
        if target != offsets[0]
        {
            // A search reveal waits for its rendered occurrence instead of exposing the byte-based
            // estimate that guides progressive loading.
            Swag.require(Math.abs(view.scroll.scrollPosition().y - previousScroll.y) < 1)
        }

        if target == offsets[2]
        {
            Swag.require(view.pendingSearchOccurrence == 0)
        }

        var bounds: Math.Rectangle
        for _ in 2_048 where not view.searchMatchRect(ref bounds)
        {
            host.fireTimers()
        }

        Swag.require(view.pendingSearch.isEmpty())
        Swag.require(view.searchBlockIndex < view.blocks.count)
        Swag.require(view.searchMatchRect(ref bounds))
        Swag.require(view.residentStart <= target and target < view.bytesRead)
        Swag.require(not view.pendingSeek and not view.hasPendingTarget and view.pendingSearch.isEmpty())
        let resident = view.residentStart
        for _ in 32
        {
            host.fireTimers()
        }

        Swag.require(view.residentStart == resident and view.searchMatchRect(ref bounds))
    }

    let previousRevealed = view.revealFileOffset(offsets[1], Query)
    Swag.require(previousRevealed)
    var previousBounds: Math.Rectangle
    for _ in 2_048 where not view.searchMatchRect(ref previousBounds)
    {
        host.fireTimers()
    }

    Swag.require(view.searchMatchRect(ref previousBounds) and
                 view.residentStart <= offsets[1] and
                 offsets[1] < view.bytesRead)
}

// Table columns size from their content instead of splitting the width evenly.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 360)

    let source = "| A | Description |\n| --- | --- |\n| x | A much longer description cell |"
    let view   = Markdown.View.createText(ref host.root, source)
    view.resize(720, 360)
    view.applyLayout()
    view.layoutDocument()

    Swag.require(view.blocks.count == 1)
    let table = unwrap view.blocks[0].table
    Swag.require(table.columnCount == 2)
    Swag.require(table.columnWidths[1] > table.columnWidths[0] * 2)
}

// Inline mathematics is parsed by Pixel instead of being approximated with Unicode text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 320)

    let view = Markdown.View.createText(ref host.root, "Inline $\\frac{x}{2}$ mathematics.")
    view.resize(640, 320)
    view.applyLayout()
    view.layoutDocument()

    Swag.require(view.blocks.count == 1)
    Swag.require(view.blocks[0].inline != null)
    var mathAtoms = 0_u32
    for ref atom in view.blocks[0].inline!.atoms where atom.isMath
    {
        mathAtoms += 1
    }

    Swag.require(mathAtoms == 1)
    Testing.assertContentFits(view)
}

// Find marks the visible words of a match, including one split by inline markup.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 240)

    let view = Markdown.View.createText(ref host.root, "Before **split search** result.")
    view.resize(640, 240)
    view.applyLayout()
    view.layoutDocument()

    Swag.require(view.findText("split search"))
    var hits = 0_u32
    for ref atom in view.blocks[0].inline!.atoms where atom.searchHit
    {
        hits += 1
    }

    Swag.require(hits >= 2)
}

// An ordinary document stops reporting active work when enough content is resident, even though
// its lazy source remains available for later wheel navigation.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("gui_markdown_wheel_%.md", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    var source: String
    for index in 256
    {
        source += Format.toString("## README section %\n\nA paragraph remains available for progressive wheel navigation.\n\n", index)
    }

    Swag.require(source.length > 8 * 1024)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(720, 360)
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(720, 360)
    view.applyLayout()
    host.fireTimer(view.loadTimer)

    for _ in 64 where view.isLoading()
    {
        host.fireTimers()
    }

    Swag.require(not view.isLoading() and view.hasUnloadedSource())

    for _ in 16
    {
        host.mouseWheel({360, 180}, -1)
    }

    host.finishAnimations()
    Swag.require(view.isLoading())

    var steps = 0_u32
    while view.isLoading() and steps < 4_000
    {
        host.fireTimers()
        steps += 1
    }

    Swag.require(not view.isLoading())
    Swag.require(view.hasUnloadedSource())
    Swag.require(view.scroll.scrollPosition().y > 0)
}

// HTML fragments loaded by successive Page Down keys must not steal focus and reveal themselves
// at the top of the document before Markdown has placed them in its layout.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("gui_markdown_html_navigation_%.md", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    var source: String
    for _ in 16
    {
        for _ in 16
        {
            source += "A paragraph keeps later HTML fragments on disk until navigation requests them.\n\n"
        }

        source += "<div>\n\n<p>A streamed HTML fragment.</p>\n\n</div>\n\n"
    }

    Swag.require(source.length > 8 * 1024)
    discard expect File.writeAllBytes(fileName, cast([..] const u8, source.toString()))

    var host: Testing.HeadlessHost
    host.setup(720, 360)
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(720, 360)
    view.applyLayout()
    view.setFocus()
    for _ in 64 where view.isLoading()
    {
        host.fireTimers()
    }

    Swag.require(view.hasUnloadedSource())
    let initialBytes = view.bytesRead
    var seenHtml: HashSet!{u64}
    for block in view.blocks where block.html != null
    {
        seenHtml.add(block.sourceOffset)
    }

    for _ in 200
    {
        let before = view.scroll.scrollPosition().y
        host.keyPress(Input.Key.PageDown)
        for _ in 64 where view.isLoading()
        {
            host.fireTimers()
        }

        for block in view.blocks where block.html != null
        {
            seenHtml.add(block.sourceOffset)
        }

        Swag.require(view.hasFocus())
        let after = view.scroll.scrollPosition().y
        Swag.require(after >= before)
        if after == before and not view.hasUnloadedSource()
        {
            break
        }
    }

    Swag.require(not view.hasUnloadedSource() and view.bytesRead > initialBytes)
    Swag.require(seenHtml.count == 16)
}

// Each manually fired streaming timer consumes the same block budget in a headless host.
#test
{
    let fileName = Testing.tempFilePath("markdown-work-budget-", ".md")
    defer discard catch File.delete(fileName)
    var source: String
    for _ in 64
    {
        source += "One paragraph per block.\n\n"
    }

    discard expect File.writeAllBytes(fileName, cast([..] const u8, source.toString()))

    var host: Testing.HeadlessHost
    host.setup(720, 1000)
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(720, 1000)
    view.applyLayout()
    Swag.require(view.blocks.isEmpty())
    host.fireTimer(view.loadTimer)
    Swag.require(view.blocks.count == 8)
    host.fireTimer(view.loadTimer)
    Swag.require(view.blocks.count == 16)
}

// Streaming publishes one extent per batch and keeps existing prose and HTML at their laid-out
// sizes. Only a real width change reflows the document; height changes preserve the reading order.
#test
{
    let fileName = Testing.tempFilePath("markdown-append-layout-", ".md")
    defer discard catch File.delete(fileName)
    var source = String.from("A paragraph before the embedded content.\n\n<div><p>Embedded prose stays at its measured height.</p></div>\n\n")
    for _ in 64
    {
        source += "Another paragraph stays in reading order.\n\n"
    }

    discard expect File.writeAllBytes(fileName, cast([..] const u8, source.toString()))

    var host: Testing.HeadlessHost
    host.setup(720, 1000)
    let view = Markdown.View.createFile(ref host.root, fileName)
    view.resize(720, 1000)
    view.applyLayout()
    host.fireTimer(view.loadTimer)

    // Give the requested glide a fully loaded viewport; otherwise the loading boundary
    // legitimately pauses it and the next batch resumes its pending target.
    for _ in 64 where view.loadedDocumentHeight() < 1120 and view.isLoading()
    {
        host.fireTimer(view.loadTimer)
    }

    let first         = view.blocks[0].wnd
    let html          = view.blocks[1].wnd
    let firstPosition = first.position
    let htmlPosition  = html.position
    var resizes, extents: u64
    first.hookOnEvent = func|count = ref resizes|(_, evt)
    {
        if evt is ResizeEvent
        {
            deref count += 1
        }

        return false
    }

    html.hookOnEvent = func|count = ref resizes|(_, evt)
    {
        if evt is ResizeEvent
        {
            deref count += 1
        }

        return false
    }

    view.scroll.sigScrollSizeChanged += func|count = ref extents|(_, _, _)
    {
        deref count += 1
    }

    host.app.setMotionPreference(.Full)
    view.scroll.smoothScrollTo({0, 120})
    host.advanceAnimations(1.0 / 60.0)
    let target = view.scroll.scrollTarget()
    let count  = view.blocks.count
    host.fireTimer(view.loadTimer)
    Swag.require(view.blocks.count > count)
    Swag.require(resizes == 0 and extents <= 1)
    Swag.require(first.position == firstPosition and html.position == htmlPosition)
    Swag.require(view.scroll.scrollTarget() == target)

    view.resize(720, 900)
    view.applyLayout()
    Swag.require(resizes == 0)
    view.resize(560, 900)
    view.applyLayout()
    Swag.require(resizes > 0 and first.position.width < firstPosition.width)
    Swag.require(html.position.width == first.position.width)
}

// Parsed and queued alerts resolve their title in the live language without reopening the file.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 1000)
    defer discard catch applyLanguage(ref host.app.resources, ReferenceLanguage)

    let text = Markdown.View.createText(ref host.root, "> [!WARNING]\n> Retain this body.")
    text.resize(720, 1000)
    let textInline = unwrap text.blocks[0].inline
    Swag.require(Utf8.contains(textInline.text().toString(), strings().markdown_AlertWarning))

    let fileName = Testing.tempFilePath("markdown-language-", ".md")
    defer discard catch File.delete(fileName)
    var source: String
    for _ in 32
    {
        source += "> [!WARNING]\n> Retain this body.\n\n"
    }

    discard expect File.writeAllBytes(fileName, cast([..] const u8, source.toString()))
    let file = Markdown.View.createFile(ref host.root, fileName)
    file.resize(720, 1000)
    file.applyLayout()
    host.fireTimer(file.loadTimer)
    Swag.require(file.blocks.count == 8)
    let firstInline  = unwrap file.blocks[0].inline
    let englishTitle = String.from(strings().markdown_AlertWarning)

    expect applyLanguage(ref host.app.resources, "fr")
    host.notify(.LanguageChanged)
    Swag.require(strings().markdown_AlertWarning != englishTitle.toString())
    Swag.require(text.blocks[0].inline == textInline)
    Swag.require(file.blocks[0].inline == firstInline)
    Swag.require(Utf8.contains(textInline.text().toString(), strings().markdown_AlertWarning))
    Swag.require(Utf8.contains(firstInline.text().toString(), strings().markdown_AlertWarning))

    // These blocks were already parsed in English, but had not been materialized yet.
    file.streamStep()
    Swag.require(file.blocks.count == 16)
    for ref block in file.blocks
    {
        let displayed = block.inline!.text()
        Swag.require(Utf8.contains(displayed.toString(), strings().markdown_AlertWarning))
        Swag.require(Utf8.contains(displayed.toString(), "Retain this body."))
    }

    expect applyLanguage(ref host.app.resources, ReferenceLanguage)
    host.notify(.LanguageChanged)
    Swag.require(Utf8.contains(firstInline.text().toString(), englishTitle.toString()))
}

// A file-open failure stays inspectable even when no observer was connected during construction.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("missing_gui_markdown_%.md", Guid64.random()).toString())
    let view = Markdown.View.createFile(ref host.root, path)
    Swag.require(not view.failureReason.isEmpty())
    for _ in 64 where view.hasUnloadedSource()
    {
        host.fireTimers()
    }

    Swag.require(not view.hasUnloadedSource())
}

// A decoder failure found by the progressive reader is signaled after construction.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("invalid_gui_markdown_%.md", Guid64.random()).toString())
    defer discard catch File.delete(path)
    let bytes: [3] u8 = ['a', 0, 'b']
    discard expect File.writeAllBytes(path, bytes)

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    var reported: String
    let view = Markdown.View.createFile(ref host.root, path)
    view.sigLoadFailed += func|ref reported|(_, reason)
    {
        reported = reason
    }

    for _ in 64 where reported.isEmpty()
    {
        host.fireTimers()
    }

    Swag.require(not reported.isEmpty())
    Swag.require(reported == view.failureReason)
}

// A fenced lexer receives the bare info word and decoded text. Its colors cannot change copy,
// search or the position and size of the atoms used for selection and wrapping.
#test
{
    const Source = "```Js example\nconst name = \"é <b>\"; const second = name;\n```\n\n```unknown\na < b\n```"
    var calls: u32
    let highlight = func|calls = ref calls|(language, source: string)->Array!{Markdown.FenceHighlight}
    {
        deref calls += 1
        if language != "Js"
        {
            return {}
        }

        Swag.require(source == "const name = \"é <b>\"; const second = name;\n")
        var result: #returntype
        result.add({0, 5, Pixel.Color.fromArgb(0xFF569CD6)})
        let literal = Utf8.indexOf(source, "\"é <b>\"")
        result.add({literal, literal + "\"é <b>\"".count, Pixel.Color.fromArgb(0xFFCE9178)})
        return result
    }

    var host: Testing.HeadlessHost
    host.setup(160, 320)
    let styled = Markdown.View.createText(ref host.root, Source, fenceHighlighter: highlight)
    let plain  = Markdown.View.createText(ref host.root, Source)
    styled.resize(160, 320)
    plain.resize(160, 320)
    styled.applyLayout()
    plain.applyLayout()
    Swag.require(calls == 2)
    let colored = unwrap styled.blocks[0].inline
    let control = unwrap plain.blocks[0].inline
    Swag.require(colored.syntax.count == 2 and styled.blocks[1].inline!.syntax.isEmpty())
    Swag.require(colored.text() == control.text() and colored.lines.count == control.lines.count)
    Swag.require(colored.atoms.count == control.atoms.count)
    for atom, index in colored.atoms
    {
        Swag.require(atom.position == control.atoms[index].position)
    }

    let first = Utf8.indexOf(colored.text(), "é <b>")
    Swag.require(colored.textSlice(first, first + "é <b>".count) == "é <b>")
    Swag.require(styled.findText("é <b>"))
}

struct FenceLexerWithExtraStyle {}

impl IRichEditLexer for FenceLexerWithExtraStyle
{
    mtd impl setup(_: *RichEditCtrl) {}
    mtd impl setupTheme(_: *RichEditCtrl) {}
    mtd impl insertRune(_: *RichEditCtrl, _: rune)->bool => false

    mtd impl compute(_: maybe *RichEditLine, line: *RichEditLine, _: maybe *RichEditLine)
    {
        line.setStyleAt(0, 1)
        line.styles.add(1)
    }
}

// A standalone adapter consumes styles only when they address actual source bytes.
#test
{
    var lexer: FenceLexerWithExtraStyle
    let colors = [Pixel.Color{}, Pixel.Color.fromArgb(0xFF569CD6)]
    let spans  = Markdown.highlightWithLexer("é", ref lexer, colors)
    Swag.require(spans.count == 1 and spans[0].start == 0 and spans[0].end == 2)
    Swag.require(spans[0].color == colors[1])
}
