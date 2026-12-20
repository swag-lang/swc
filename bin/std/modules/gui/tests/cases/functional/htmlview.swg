#global private

using Core, Pixel

#test
{
    let text = HtmlView.extractText("<p>One &amp; <b>two</b></p><script>hidden()</script><style>.x { color: red }</style>")
    Swag.require(text == "One & two")
}

// The virtual HTML window is refreshed in advance in both directions. A delayed timer still
// cannot leave the viewport outside the materialized layout on the next paint.
#test
{
    let fileName = Testing.tempFilePath("html-continuous-scroll-", ".html")
    defer discard catch File.delete(fileName)
    var source: String = "<html><body><pre><code>"
    for 40_000
    {
        source += "A source line keeps a continuous scroll covered while the next window is prepared.\n"
    }

    source += "</code></pre></body></html>"
    discard expect File.writeAllBytes(fileName, cast([..] const u8, source.toString()))
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(640, 480)
    view.applyLayout()
    Swag.require(view.virtualSource)
    Swag.require(view.revealFileOffset(source.length / 2, ""))
    let viewport = view.scroll.paddedClientRect()
    for forward in [true, false]
    {
        let start = view.virtualOrigin
        let end   = start + view.layout.documentHeight
        view.scroll.setScrollPos(0, forward ? end - viewport.height * 9 : start + viewport.height * 8)
        view.virtualPendingSeek = false
        let previousStart = view.virtualWindowStart
        for 20 where not view.virtualPendingSeek
        {
            view.scroll.setScrollPos(0, view.scroll.scrollPosition().y + viewport.height * (forward ? 0.25 : -0.25))
        }

        Swag.require(view.virtualPendingSeek)
        Swag.require(view.scroll.scrollPosition().y > start + viewport.height * 3)
        Swag.require(view.scroll.scrollPosition().y + viewport.height < end - viewport.height * 3)
        for 32
        {
            view.scroll.setScrollPos(0, view.scroll.scrollPosition().y + viewport.height * (forward ? 0.25 : -0.25))
            Swag.require(view.scroll.scrollPosition().y >= view.virtualOrigin - 1)
            Swag.require(view.scroll.scrollPosition().y + viewport.height <= view.virtualOrigin + view.layout.documentHeight + 1)
        }

        Swag.require(view.virtualWindowStart != previousStart)
        Swag.require(view.virtualWindowEnd - view.virtualWindowStart < 256 * 1024)
    }

    // A prefetch replaces content, not the running gesture. Its position, destination and
    // velocity must survive the timer, including when the reader immediately reverses.
    host.setReducedMotion(false)
    for forward in [true, false]
    {
        let revealed = view.revealFileOffset(source.length / 2, "")
        Swag.require(revealed)
        let direction = forward ? 1.0_f32 : -1.0_f32
        let start     = view.virtualOrigin
        let end       = start + view.layout.documentHeight
        view.scroll.setScrollPos(0, forward ? end - viewport.height * 8 : start + viewport.height * 7)
        view.virtualPendingSeek = false
        view.scroll.smoothScrollTo(Math.Point{0, view.scroll.scrollPosition().y + direction * viewport.height * 3})
        host.advanceAnimations(view.themeMetrics().motion_PanelSeconds * 0.25)
        Swag.require(view.virtualPendingSeek and view.loadTimer != null)
        Swag.require(host.app.animator.isActive(view.scroll.scrollAnimation))
        let position = view.scroll.scrollPosition()
        let target   = view.scroll.scrollTarget()
        let velocity = view.scroll.scrollVelocity
        host.fireTimer(view.loadTimer)
        Swag.require(view.scroll.scrollPosition() == position)
        Swag.require(view.scroll.scrollTarget() == target)
        Swag.require(view.scroll.scrollVelocity == velocity)
        Swag.require(host.app.animator.isActive(view.scroll.scrollAnimation))
        host.advanceAnimations(view.themeMetrics().motion_PanelSeconds * 0.25)
        Swag.require((view.scroll.scrollPosition().y - position.y) * direction > 0)
        let reversal = view.scroll.scrollPosition()
        view.scroll.smoothScrollTo(Math.Point{0, reversal.y - direction * viewport.height})
        host.advanceAnimations(view.themeMetrics().motion_PanelSeconds * 0.25)
        Swag.require((view.scroll.scrollPosition().y - reversal.y) * direction < 0)
        host.finishAnimations()
    }

    // An explicit navigation still replaces a gesture even when its first frame has not
    // moved yet and the requested destination equals the current position.
    let atStart = view.revealFileOffset(view.virtualContentStart, "")
    Swag.require(atStart and view.scroll.scrollPosition().y == 0)
    view.scroll.smoothScrollTo(Math.Point{0, viewport.height * 2})
    Swag.require(host.app.animator.isActive(view.scroll.scrollAnimation))
    let returned = view.revealFileOffset(view.virtualContentStart, "")
    Swag.require(returned and not host.app.animator.isActive(view.scroll.scrollAnimation))
    host.finishAnimations()
    Swag.require(view.scroll.scrollPosition().y == 0 and view.scroll.scrollTarget().y == 0)
}

// SVG image dimensions come from the root attributes; CSS dimensions can override them.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("html_svg_size_%.svg", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    let source = "<svg width='120' height='60' viewBox='0 0 480 240'><rect width='480' height='240' fill='#285078'/></svg>"
    discard expect File.writeAllBytes(fileName, cast([..] const u8, source))
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let html = Format.toString("<style>body { margin: 0 }</style><img id='natural' src='%'><img id='sized' src='%' width='240'>", fileName, fileName)
    let view = HtmlView.createText(ref host.root, html.toString())
    view.resize(640, 480)
    view.applyLayout()
    view.rebuild()
    let natural = view.layout.constBox(view.boxOfNode(view.elementById("natural"))).content
    let sized   = view.layout.constBox(view.boxOfNode(view.elementById("sized"))).content
    Swag.require(natural.width == 120 and natural.height == 60)
    Swag.require(sized.width == 240 and sized.height == 120)
    Swag.require(view.images.entries.count == 1 and not view.images.entries[0].image.isValid())
    var image = host.render(view)
    Swag.require(image.isValid() and view.images.entries[0].image.width == 240)

    // Both draws must survive: growing the texture during the second draw would retire the
    // smaller texture while the first draw still refers to it in the unsubmitted paint batch.
    Swag.require(image.pixelColor(cast(s32, natural.center().x), cast(s32, natural.center().y)).argb == 0xFF285078)
    Swag.require(image.pixelColor(cast(s32, sized.center().x), cast(s32, sized.center().y)).argb == 0xFF285078)
    let highDpi = view.images.texture(host.app.renderer, fileName.toString(), 480, 240)
    Swag.require(highDpi != null and view.images.entries[0].image.width == 480)
    let pixels  = cast(u64, view.images.entries[0].image.pixels.buffer)
    let smaller = view.images.texture(host.app.renderer, fileName.toString(), 120, 60)
    Swag.require(smaller != null and cast(u64, view.images.entries[0].image.pixels.buffer) == pixels)

    // A full-screen figure can use the physical width of a 4K display without upscaling.
    let fullScreen = view.images.texture(host.app.renderer, fileName.toString(), 3840, 1920)
    Swag.require(fullScreen != null and
                 view.images.entries[0].image.width == 3840 and
                 view.images.entries[0].image.height == 1920)
    let fullScreenPixels = cast(u64, view.images.entries[0].image.pixels.buffer)
    let windowed         = view.images.texture(host.app.renderer, fileName.toString(), 480, 240)
    Swag.require(windowed != null and cast(u64, view.images.entries[0].image.pixels.buffer) == fullScreenPixels)
    let oversized = view.images.texture(host.app.renderer, fileName.toString(), 16384, 8192)
    Swag.require(oversized != null and view.images.entries[0].image.width <= 4096)
    Swag.require(cast(u64, view.images.entries[0].image.width) * cast(u64, view.images.entries[0].image.height) <= 8 * 1024 * 1024)
}

// Scrolling a tall SVG paints more tiles without allocating a bitmap of the whole figure.
#test
{
    let fileName = Testing.tempFilePath("html-svg-tiles-", ".svg")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "<svg width='260' height='2080'><rect width='260' height='2080' fill='#285078'/></svg>")
    var host: Testing.HeadlessHost
    host.setup(320, 180)
    let html = Format.toString("<style>body { margin: 0 }</style><img src='%'>", fileName)
    let view = HtmlView.createText(ref host.root, html)
    view.resize(320, 180)
    view.applyLayout()
    view.rebuild()

    let first = host.render(view)
    let entry = ref view.images.entries[0]
    Swag.require(first.pixelColor(120, 80).argb == 0xFF285078)
    Swag.require(entry.tiles.count() == 1 and not entry.image.isValid())
    let bounds  = Math.Rectangle{0, 0, 260, 512}
    let texture = (unwrap entry.tiles.find(bounds)).texture.handle

    view.scroll.setScrollPos(0, 480)
    let next = host.render(view)
    Swag.require(next.pixelColor(120, 24).argb == 0xFF285078 and next.pixelColor(120, 80).argb == 0xFF285078)
    Swag.require(entry.tiles.count() == 2 and not entry.image.isValid())
    Swag.require((unwrap entry.tiles.find(bounds)).texture.handle == texture)
}

// Large square figures obey the area budget as well as the longest-side limit.
#test
{
    let fileName = Testing.tempFilePath("html-svg-budget-", ".svg")
    discard expect File.writeAllText(fileName, "<svg width='100' height='100'><rect width='100' height='100' fill='#285078'/></svg>")
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    var cache: HtmlImageCache
    let texture = cache.texture(host.app.renderer, fileName.toString(), 16384, 16384)
    Swag.require(texture != null)
    let image = ref cache.entries[0].image
    Swag.require(image.width > 2048 and image.width == image.height)
    Swag.require(cast(u64, image.width) * cast(u64, image.height) <= 8 * 1024 * 1024)
    Swag.require(image.pixelColor(image.width / 2, image.height / 2).argb == 0xFF285078)
}

// Every offline resource path rejects non-local URL forms before filesystem access.
#test
{
    Swag.require(Path.equals(htmlLocalResourcePath("pages", "images/title.png").toString(), "pages/images/title.png"))
    Swag.require(htmlLocalResourcePath("pages", "https://example.invalid/image.png").isEmpty())
    Swag.require(htmlLocalResourcePath("pages", "//server/share/image.png").isEmpty())
    Swag.require(htmlLocalResourcePath("pages", "data:image/png;base64,AA==").isEmpty())
    Swag.require(htmlLocalResourcePath("pages", "file:picture.png").isEmpty())
    Swag.require(htmlLocalResourcePath("pages", "bad\x00.png").isEmpty())
    Swag.require(htmlLocalResourcePath("//server/share", "image.png").isEmpty())
    let root      = "swagscope-epub-private"
    let base      = Path.combine(root, "OPS/Text")
    let contained = htmlLocalResourcePath(base, "../Images/title.png", root)
    Swag.require(Path.equals(contained.toString(), Path.combine(root, "OPS/Images/title.png")))
    Swag.require(htmlLocalResourcePath(root, "page.xhtml", root).count > 0)
    Swag.require(Path.equals(htmlLocalResourcePath(base, "/OPS/Images/title.png", root).toString(),
                             Path.combine(root, "OPS/Images/title.png")))
    Swag.require(htmlLocalResourcePath(base, "../../../outside.png", root).isEmpty())
    Swag.require(htmlLocalResourcePath(base, "/../../outside.png", root).isEmpty())
    if WINDOWS
    {
        Swag.require(htmlLocalResourcePath(base, #raw "\\server\share\image.png", root).isEmpty())
        Swag.require(htmlLocalResourcePath(base, #raw "\\?\UNC\server\share\image.png", root).isEmpty())
        Swag.require(htmlLocalResourcePath(base, #raw "\\.\pipe\image.png", root).isEmpty())
        Swag.require(htmlLocalResourcePath("pages", #raw "\\server\share\image.png").isEmpty())
        Swag.require(htmlLocalResourcePath("pages", #raw "/\server\share\image.png").isEmpty())
        Swag.require(htmlLocalResourcePath("pages", #raw "\\?\UNC\server\share\image.png").isEmpty())
        Swag.require(htmlLocalResourcePath("pages", #raw "\\.\pipe\image.png").isEmpty())
        Swag.require(htmlLocalResourcePath("pages", "C:/images/title.png") == "C:/images/title.png")
    }
}

// The image cache keeps packaged assets loadable while refusing a real file outside the package.
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let root          = Path.combine(tempDirectory, Format.toString("scope-epub-resource-root-%", Guid64.random()))
    let base          = Path.combine(root, "OPS/Text")
    let inside        = Path.combine(root, "OPS/Images/local.svg")
    let outside       = Path.combine(tempDirectory, Format.toString("scope-epub-resource-outside-%.svg", Guid64.random()))
    defer discard catch Directory.delete(root, recurse: true)
    defer discard catch File.delete(outside)
    expect Directory.create(base, recurse: true)
    expect Directory.create(Path.directoryName(inside) orelse "", recurse: true)
    expect File.writeAllText(inside, "<svg width='4' height='3'><rect width='4' height='3' fill='#285078'/></svg>")
    expect File.writeAllText(outside, "<svg width='9' height='7'><rect width='9' height='7' fill='#285078'/></svg>")

    var cache: HtmlImageCache
    cache.basePath     = base
    cache.resourceRoot = root
    let packaged = cache.fetch("../Images/local.svg")
    Swag.require(packaged != null and packaged.naturalSize.x == 4 and packaged.naturalSize.y == 3)
    let escaped = Format.toString("../../../%", Path.fileName(outside) orelse "")
    Swag.require(cache.fetch(escaped) == null)
}

// Returns the first element of a document carrying a tag, so a test can name what it inspects.
func findTag(document: *const HtmlDocument, tag: HtmlTag)->u32
{
    for index in document.nodes.count where document.constNode(cast(u32, index)).tag == tag
    {
        return cast(u32, index)
    }

    return HtmlNoNode
}

// Returns the first element carrying a class used to name fixture structure.
func findClass(document: *const HtmlDocument, name: string)->u32
{
    for index in document.nodes.count where document.hasClass(cast(u32, index), name)
    {
        return cast(u32, index)
    }

    return HtmlNoNode
}

// Returns the position of the first laid-out text item matching `text` inside a box.
func findItemPos(view: *HtmlView, box: u32, text: string)->{ x: f32, y: f32, found: bool }
{
    var result: #returntype
    for item in view.layout.constBox(box).items
    {
        if item.kind != .Text or view.layout.inlineText(item) != text
        {
            continue
        }

        result.x     = item.x
        result.y     = item.y
        result.found = true
        return result
    }

    return result
}

// Returns the nth element carrying a tag, so a test can address repeated fixture structure.
func findNthTag(document: *const HtmlDocument, tag: HtmlTag, wanted: u32)->u32
{
    var seen = 0_u32
    for index in document.nodes.count where document.constNode(cast(u32, index)).tag == tag
    {
        seen += 1
        if seen == wanted
        {
            return cast(u32, index)
        }
    }

    return HtmlNoNode
}

// What a document loaded from bytes read as: its text, and how the view decided to decode it.
struct LoadedDocument
{
    text:     String
    encoding: Text.Encoding
    source:   HtmlEncodingSource
}

// Writes `bytes` to a temporary file, loads it whole through a view, and returns what it read.
func loadTemporaryDocument(host: *Testing.HeadlessHost, bytes: [..] const u8, tag: string)->LoadedDocument
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("gui_html_charset_%_%.html", tag, Guid64.random()).toString())
    discard expect File.writeAllBytes(fileName, bytes)
    defer discard catch File.delete(fileName)

    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(640, 480)
    view.applyLayout()

    var steps = 0_u32
    while view.isLoading() and steps < 100
    {
        view.streamStep()
        steps += 1
    }

    Swag.require(not view.isLoading())
    return {view.document.textContent(0), view.encoding, view.encodingSource}
}

struct HtmlLinkHit
{
    point: Math.Point
    found: bool
}

// Finds a visible point inside a link after sticky and independently scrolled offsets apply.
func findVisibleLink(view: *HtmlView, url: string)->HtmlLinkHit
{
    let viewport = view.scroll.paddedClientRect()
    let painter  = view.painter()
    var result: #returntype
    var y        = 2.0_f32
    while y < viewport.height
    {
        var x = 2.0_f32
        while x < viewport.width
        {
            let point = Math.Point{x, y}
            if view.linkAt(painter.nodeAt(point)) == url
            {
                result.point = point
                result.found = true
                return result
            }

            x += 4
        }

        y += 4
    }

    return result
}

// The tree builder closes what a document leaves open and never lets a hidden element reach the
// visible tree.
#test
{
    let document = parseDocument("<html><body><p>First<p>Second<ul><li>a<li>b</ul><div class=\"x y\" id=\"z\">t</div></body></html>")

    let body = findTag(ref document, .Body)
    Swag.require(body != HtmlNoNode)

    var paragraphs = 0_u32
    var items      = 0_u32
    for index in document.nodes.count
    {
        let node = document.constNode(cast(u32, index))
        if node.tag == .P
        {
            paragraphs += 1
        }

        if node.tag == .Li
        {
            items += 1
        }
    }

    // An unclosed paragraph ends where the next one begins instead of nesting inside it.
    Swag.require(paragraphs == 2 and items == 2)
    let first = findTag(ref document, .P)
    Swag.require(document.constNode(first).parent == body)

    let division = findTag(ref document, .Div)
    Swag.require(document.hasClass(division, "x") and document.hasClass(division, "y"))
    Swag.require(not document.hasClass(division, "z"))
    Swag.require(document.id(division) == "z")
    Swag.require(document.attribute(division, "class") == "x y")
}

// HTML ignores a self-closing slash on a non-void element.
#test
{
    let document = parseDocument("<div id='x'/>inside</div>")
    let division = findTag(ref document, .Div)
    Swag.require(document.textContent(division).toString() == "inside")
}

// Character references decode to their code points, including the numeric forms.
#test
{
    Swag.require(htmlDecodeText("a&amp;b").toString() == "a&b")
    Swag.require(htmlDecodeText("&lt;tag&gt;").toString() == "<tag>")
    Swag.require(htmlDecodeText("&#65;&#x42;").toString() == "AB")
    Swag.require(htmlDecodeText("caf&eacute;").toString() == "café")
    Swag.require(htmlDecodeText("&nosuchentity;").toString() == "&nosuchentity;")
    Swag.require(htmlDecodeText("a & b").toString() == "a & b")
}

// A raw-text element never contributes markup, whatever it contains.
#test
{
    let document = parseDocument("<style>p { color: red }</style><script>if (a<b) {}</script><p>after</p>")
    Swag.require(findTag(ref document, .P) != HtmlNoNode)

    let style = findTag(ref document, .Style)
    Swag.require(style != HtmlNoNode)
    Swag.require(Utf8.contains(document.textOf(document.childAt(style, 0)), "color: red"))

    // A script body is text, so its `<` never opened an element.
    Swag.require(findTag(ref document, .B) == HtmlNoNode)
}

// A raw-text end tag must match the complete element name, not a prefix of it.
#test
{
    let document = parseDocument("<textarea>visible</textareax>still-visible</textarea>")
    let textarea = findTag(ref document, .TextArea)
    Swag.require(document.textContent(textarea).toString() == "visible</textareax>still-visible")
}

// Reading a document in chunks produces the tree the whole source produces.
#test
{
    let source = expect File.readAllText(htmlFixturePath())
    let whole  = parseDocument(source.toString())

    var streamed = HtmlDocument.create()
    var parser: HtmlParser
    parser.start(ref streamed)

    var offset = 0_u64
    while offset < source.length
    {
        let end = Math.min(offset + 7, source.length)
        parser.feed(source.toString()[offset until end])
        offset = end
    }

    parser.finish()
    Swag.require(streamed.nodes.count == whole.nodes.count)
    Swag.require(streamed.textContent(0) == whole.textContent(0))
}

// The cascade orders declarations by importance, then specificity, then source order, and
// resolves the custom properties a document defines.
#test
{
    var source: String = "<style>"
    source += ":root { --ink: #102030; --size: 20px }"
    source += "p { color: #ff0000; font-size: 10px }"
    source += ".note { color: var(--ink); font-size: var(--size) }"
    source += "#one { color: #00ff00 }"
    source += "p { color: #0000ff !important }"
    source += "div em { font-style: normal }"
    source += "</style>"
    source += "<p class=\"note\" id=\"one\">text</p><div><em>inner</em></div>"

    var host: Testing.HeadlessHost
    host.setup(800, 600)

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(800, 600)
    view.applyLayout()
    view.rebuild()

    let paragraph = findTag(ref view.document, .P)
    let style     = view.layout.styleOfNode(paragraph)

    // The important declaration wins over the identifier, and the custom property is expanded.
    Swag.require(style.color == Color.fromArgb(0xFF0000FF))
    Swag.require(style.fontSize == 20)

    let emphasis = findTag(ref view.document, .Em)
    Swag.require(not view.layout.styleOfNode(emphasis).italic)
}

// Unsupported complex functional selectors cannot silently become their first compound.
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 220)
    var source: String = "<style>* {color:#123456; font-size:16px}"
    source += ":is(nav a) {color:#ff0000} :not(nav a) {font-size:37px}"
    source += "section > :is(nav a) {color:#00ff00}"
    source += ":is(.accepted, .also) {font-size:23px}</style>"
    source += "<section><nav id='nav'><a id='link'>link</a></nav></section>"
    source += "<p id='accepted' class='accepted'>accepted</p>"
    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 200)
    view.rebuild()

    let nav  = view.layout.styleOfNode(view.elementById("nav"))
    let link = view.layout.styleOfNode(view.elementById("link"))
    Swag.require(nav.color == Color.fromArgb(0xFF123456) and nav.fontSize == 16)
    Swag.require(link.color == Color.fromArgb(0xFF123456) and link.fontSize == 16)
    Swag.require(view.layout.styleOfNode(view.elementById("accepted")).fontSize == 23)
}

// Lengths read every unit a document uses, and math expressions keep what layout must resolve.
#test
{
    var pool: HtmlValuePool
    let context = HtmlLengthContext{fontSize: 20, rootFontSize: 16, viewportWidth: 1000, viewportHeight: 500, basis: 400, hasBasis: true}

    Swag.require(htmlParseLength(ref pool, "12px", context).length.resolve(ref pool, context) == 12)
    Swag.require(htmlParseLength(ref pool, "2em", context).length.resolve(ref pool, context) == 40)
    Swag.require(htmlParseLength(ref pool, "2rem", context).length.resolve(ref pool, context) == 32)
    Swag.require(htmlParseLength(ref pool, "50%", context).length.resolve(ref pool, context) == 200)
    Swag.require(htmlParseLength(ref pool, "10vw", context).length.resolve(ref pool, context) == 100)
    Swag.require(htmlParseLength(ref pool, "calc(100% - 44px)", context).length.resolve(ref pool, context) == 356)
    Swag.require(htmlParseLength(ref pool, "min(1560px, calc(100% - 44px))", context).length.resolve(ref pool, context) == 356)
    Swag.require(htmlParseLength(ref pool, "clamp(10px, 50%, 80px)", context).length.resolve(ref pool, context) == 80)
    Swag.require(htmlParseLength(ref pool, "auto", context).length.isAuto())
}

// Polygonal clip paths remain paintable decorations rather than being treated as unsupported
// masks, which is what gives documentation overview cards their cut corners and visible fill.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 80)

    let view = HtmlView.createText(ref host.root, "<style>.cut{width:80px;height:50px;background:#f00;clip-path:polygon(0 0,calc(100% - 12px) 0,100% 12px,100% 100%,12px 100%,0 calc(100% - 12px))}</style><div class='cut'></div>")
    view.resize(120, 80)
    view.applyLayout()
    view.rebuild()

    let node  = findClass(ref view.document, "cut")
    let style = view.layout.constStyle(view.layout.constBox(view.boxOfNode(node)).style)
    Swag.require(style.clipPath != HtmlNoNode)
    Swag.require(not style.masked)

    var image = host.render(view)
    Swag.require(image.isValid())
}

// Every color notation a document uses reads back as the same paint.
#test
{
    Swag.require(htmlParseColor("#f00").color == Color.fromArgb(0xFFFF0000))
    Swag.require(htmlParseColor("#00ff00").color == Color.fromArgb(0xFF00FF00))
    Swag.require(htmlParseColor("#0000ff80").color == Color.fromArgb(0x800000FF))
    Swag.require(htmlParseColor("rgb(255, 0, 0)").color == Color.fromArgb(0xFFFF0000))
    Swag.require(htmlParseColor("rgba(255 0 0 / 50%)").color.a == 128)
    Swag.require(htmlParseColor("hsl(0, 100%, 50%)").color == Color.fromArgb(0xFFFF0000))
    let translucent = htmlParseColor("color-mix(in srgb, #ff0000 25%, transparent)")
    Swag.require(translucent.matched and
                 translucent.color.a == 64 and
                 translucent.color.r == 255 and
                 not translucent.color.g and
                 not translucent.color.b)
    Swag.require(htmlParseColor("color-mix(in srgb, #0000ff 20%, #ffffff)").color == Color.fromArgb(0xFFCCCCFF))
    Swag.require(htmlParseColor("rebeccapurple").color == Color.fromArgb(0xFF663399))
    Swag.require(htmlParseColor("transparent").matched and not htmlParseColor("transparent").color.a)
    Swag.require(not htmlParseColor("inherit").matched)
}

// Blocks stack with collapsed margins, and a grid places its children over its declared tracks.
#test
{
    var source: String = "<style>"
    source += "body { margin: 0 }"
    source += ".stack > div { margin: 20px 0; height: 30px }"
    source += ".grid { display: grid; grid-template-columns: 100px minmax(0, 1fr); gap: 10px }"
    source += ".cell { height: 40px }"
    source += "</style>"
    source += "<div class=\"stack\"><div id=\"a\"></div><div id=\"b\"></div></div>"
    source += "<div class=\"grid\"><div class=\"cell\" id=\"c\"></div><div class=\"cell\" id=\"d\"></div></div>"

    var host: Testing.HeadlessHost
    host.setup(610, 600)

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(610, 600)
    view.applyLayout()
    view.rebuild()

    let first  = view.layout.constBox(view.boxOfNode(view.elementById("a")))
    let second = view.layout.constBox(view.boxOfNode(view.elementById("b")))

    // Adjacent margins of 20px collapse into one gap of 20px, not two.
    Swag.require(second.rect.y - first.rect.bottom() == 20)

    let left  = view.layout.constBox(view.boxOfNode(view.elementById("c")))
    let right = view.layout.constBox(view.boxOfNode(view.elementById("d")))
    Swag.require(left.rect.width == 100)
    Swag.require(right.rect.x - left.rect.right() == 10)
    Swag.require(right.rect.width == view.scroll.paddedClientRect().width - 110)
}

// A flex row shares what is left over between the items that grow.
#test
{
    var source: String = "<style>body { margin: 0 }"
    source += ".row { display: flex; gap: 20px }"
    source += ".fixed { flex: none; width: 100px; height: 10px }"
    source += ".grow { flex: 1; height: 10px }"
    source += "</style>"
    source += "<div class=\"row\"><div class=\"fixed\" id=\"a\"></div><div class=\"grow\" id=\"b\"></div></div>"

    var host: Testing.HeadlessHost
    host.setup(520, 400)

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(520, 400)
    view.applyLayout()
    view.rebuild()

    let fixed = view.layout.constBox(view.boxOfNode(view.elementById("a")))
    let grow  = view.layout.constBox(view.boxOfNode(view.elementById("b")))
    let width = view.scroll.paddedClientRect().width
    Swag.require(fixed.rect.width == 100)
    Swag.require(grow.rect.x == 120)
    Swag.require(Math.abs(grow.rect.width - (width - 120)) <= 0.5)
}

// Text wraps into as many lines as the measure allows, and a forced break starts a new one.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 400)

    var source: String = "<style>body { margin: 0; font-size: 16px }</style><p id=\"p\">"
    for 400
    {
        source += "word "
    }

    source += "</p><p id=\"q\">one<br>two</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 400)
    view.applyLayout()
    view.rebuild()

    let wrapped = view.layout.constBox(view.boxOfNode(view.elementById("p")))
    Swag.require(wrapped.lines.count > 20)
    for line in wrapped.lines where line.width > wrapped.content.width + 1
    {
        Swag.require(false)
    }

    // Painting and hit testing use the line index instead of scanning every run in the block.
    let lineIndex = 12_u64
    let range     = htmlLineItemRange(wrapped, wrapped.lines[lineIndex].top, wrapped.lines[lineIndex].top + 1)
    Swag.require(range.first == wrapped.lines[lineIndex - 1].first)
    Swag.require(range.last == wrapped.lines[lineIndex + 1].last)
    Swag.require(range.last - range.first < wrapped.items.count / 4)

    let broken = view.layout.constBox(view.boxOfNode(view.elementById("q")))
    Swag.require(broken.lines.count == 2)
}

// A terminal preserved newline ends the last line without creating another blank line.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 160)

    let view = HtmlView.createText(ref host.root, "<style>body{margin:0}#code{white-space:pre}</style><div id='code'><span>first\nsecond\n</span></div>")
    view.resize(400, 160)
    view.applyLayout()
    view.rebuild()

    let code = view.layout.constBox(view.boxOfNode(view.elementById("code")))
    Swag.require(code.lines.count == 2)
}

// A block stays inside the measure its ancestors set, however deep it sits.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 400)

    var source: String = "<style>body { max-width: 840px } pre { background: #101010 }</style>"
    source += "<body><main><article><pre id=\"code\">one line of preformatted text</pre></article></main></body>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(960, 400)
    view.applyLayout()
    view.rebuild()

    let block = view.layout.constBox(view.boxOfNode(view.elementById("code")))
    Swag.require(block.rect.x == 8)
    Swag.require(block.rect.width == 840)
}

// The host reading measure is a fallback: a page with its own stylesheet keeps the width it asks for.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1200, 400)

    var style = HtmlStyle.theme()
    style.maxContentWidth = 680
    style.pageOwnsWidth   = true

    var authored: String = "<style>body { margin: 0 } #wide { width: min(1000px, calc(100% - 40px)); margin: 0 auto }</style>"
    authored += "<div id=\"wide\">authored layout</div>"
    let styled = HtmlView.createText(ref host.root, authored.toString())
    styled.setDocumentStyle(style)
    styled.resize(1200, 400)
    styled.applyLayout()
    styled.rebuild()

    let wide = styled.layout.constBox(styled.boxOfNode(styled.elementById("wide")))
    Swag.require(wide.rect.width == 1000)
    Swag.require(wide.rect.x == 100)

    let plain = HtmlView.createText(ref host.root, "<div id=\"text\">no stylesheet at all</div>")
    plain.setDocumentStyle(style)
    plain.resize(1200, 400)
    plain.applyLayout()
    plain.rebuild()

    let text = plain.layout.constBox(plain.boxOfNode(plain.elementById("text")))
    Swag.require(text.rect.width == 680)
}

// Punctuation touching an inline element never wraps alone onto the next line.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 } p { width: 60px; margin: 0; font: 16px monospace }</style>"
    source += "<p id=\"glued\"><code>wwwwwwwwwwww</code>.</p>"
    source += "<p id=\"moved\">aa <code>wwwwwwww</code>.</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    // Nothing earlier on the line can take the break, so the period overflows beside its element.
    let glued = view.layout.constBox(view.boxOfNode(view.elementById("glued")))
    Swag.require(glued.lines.count == 1)

    // The break falls on the space before the element, carrying the period with it.
    let moved = view.layout.constBox(view.boxOfNode(view.elementById("moved")))
    Swag.require(moved.lines.count == 2)
}

// A shrink-to-fit box keeps its content on one line however many margins it carries.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 300)

    var source: String = "<style>body { margin: 0 } .b { margin: 10px 6px; padding: 9px 17px 9px 16px; border: 1px solid #888 }"
    source += ".in { display: inline-block } .fl { float: left } .abs { position: absolute; left: 0; top: 120px }</style>"
    source += "<div id=\"inline\" class=\"b in\"><a>Get Started now</a></div>"
    source += "<div id=\"floated\" class=\"b fl\"><a>Get Started now</a></div>"
    source += "<div id=\"abs\" class=\"b abs\"><a>Get Started now</a></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(800, 300)
    view.applyLayout()
    view.rebuild()

    for name in ["inline", "floated", "abs"]
    {
        let box = view.layout.constBox(view.boxOfNode(view.elementById(name)))
        Swag.require(box.lines.count == 1, name)
    }
}

// `currentColor`, and a border naming no color, follow the final text color whatever order the rules came in.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    var source: String = "<style>.b { border: 1px solid currentcolor } .n { border: 1px solid } .c { border-color: currentcolor; border-style: solid }"
    source += ".x { border: 1px solid #102030 } .t { color: #f7f900 }</style>"
    source += "<div id=\"a\" class=\"b t\">a</div><div id=\"n\" class=\"n t\">n</div><div id=\"c\" class=\"c t\">c</div>"
    source += "<div id=\"x\" class=\"x t\">x</div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 200)
    view.applyLayout()
    view.rebuild()

    let yellow = Color.fromArgb(255, 0xF7, 0xF9, 0x00)
    for name in ["a", "n", "c"]
    {
        let style = view.layout.constStyle(view.layout.constBox(view.boxOfNode(view.elementById(name))).style)
        Swag.require(style.borderTop.color == yellow and style.borderLeft.color == yellow, name)
    }

    let own = view.layout.constStyle(view.layout.constBox(view.boxOfNode(view.elementById("x"))).style)
    Swag.require(own.borderTop.color == Color.fromArgb(255, 0x10, 0x20, 0x30))
}

// CSS-wide keywords reset a property to the parent's value, over the link color of the browser.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    var source: String = "<style>.p { color: #f7f900 } .p a { color: inherit } .q { color: #102030 } .q span { color: #ff0000 }"
    source += ".q b { color: unset } .q i { color: inherit; font-weight: initial }</style>"
    source += "<div id=\"p\" class=\"p\"><a href=\"x.html\">link</a></div>"
    source += "<div id=\"q\" class=\"q\"><span><b>unset</b><i>both</i></span></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 200)
    view.applyLayout()
    view.rebuild()

    func firstTextColor(view: *HtmlView, name: string)->Color
    {
        let box = view.layout.constBox(view.boxOfNode(view.elementById(name)))
        for item in box.items where item.kind == .Text
        {
            return view.layout.constStyle(item.style).color
        }

        return {}
    }

    Swag.require(firstTextColor(view, "p") == Color.fromArgb(255, 0xF7, 0xF9, 0x00))
    Swag.require(firstTextColor(view, "q") == Color.fromArgb(255, 0xFF, 0x00, 0x00))
}

// A `nowrap` run starts on a new line when it does not fit, and never splits inside.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 } p { width: 140px; margin: 0; font: 16px monospace } code { white-space: nowrap }</style>"
    source += "<p id=\"a\">one two <code>alpha beta gamma</code></p>"
    source += "<p id=\"b\"><code>alpha beta gamma delta epsilon</code></p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    // The whole run moves to the second line.
    let moved = view.boxOfNode(view.elementById("a"))
    Swag.require(view.layout.constBox(moved).lines.count == 2)
    let first = findItemPos(view, moved, "alpha")
    let last  = findItemPos(view, moved, "gamma")
    Swag.require(first.found and last.found and first.y == last.y and first.y > 0)

    // Nothing offers a break inside it, so it stays on one line and overflows.
    Swag.require(view.layout.constBox(view.boxOfNode(view.elementById("b"))).lines.count == 1)
}

// The `ch` unit is the measured advance of a zero in the element's face, not half the font size.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 200)

    var source: String = "<style>body { margin: 0 } p { margin: 0; font-size: 16px } #s { width: 10ch } #m { width: 10ch; font-family: monospace }</style>"
    source += "<p id=\"s\">a</p><p id=\"m\">a</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(800, 200)
    view.applyLayout()
    view.rebuild()

    let sans = view.layout.constBox(view.boxOfNode(view.elementById("s")))
    let mono = view.layout.constBox(view.boxOfNode(view.elementById("m")))
    Swag.require(sans.rect.width > 85 and sans.rect.width < 110)
    Swag.require(mono.rect.width > 85 and mono.rect.width < 110)
}

// A mask picture shapes the background color: the opaque part is painted, the rest stays clear.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 80)

    var source: String = "<style>body { margin: 0; background: #ffffff } #m { width: 40px; height: 40px; background: #ff0000;"
    source += "-webkit-mask: url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 10 10'%3E%3Crect x='0' y='0' width='5' height='10' fill='%23fff'/%3E%3C/svg%3E\") center/contain no-repeat }</style>"
    source += "<div id=\"m\"></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(120, 80)
    view.applyLayout()
    view.rebuild()

    let image = host.renderSettled(view)
    Swag.require(image.pixelColor(10, 20).argb == 0xFFFF0000)
    Swag.require(image.pixelColor(30, 20).argb == 0xFFFFFFFF)
}

// The margins of an inline-block count in the line: beside it and above and below it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    var source: String = "<style>body { margin: 0 } p { margin: 0; font-size: 16px } .b { display: inline-block; width: 50px; height: 20px; margin: 10px 8px }</style>"
    source += "<p id=\"row\"><span id=\"a\" class=\"b\"></span><span id=\"b\" class=\"b\"></span></p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 200)
    view.applyLayout()
    view.rebuild()

    let first  = view.layout.constBox(view.boxOfNode(view.elementById("a")))
    let second = view.layout.constBox(view.boxOfNode(view.elementById("b")))
    Swag.require(second.rect.x - first.rect.right() == 16)
    Swag.require(first.rect.x == 8)

    let line = view.layout.constBox(view.boxOfNode(view.elementById("row"))).lines[0]
    Swag.require(line.height >= 40)
    Swag.require(first.rect.y >= line.top + 10)
}

// An inline-block aligned to the middle or the bottom stays inside the line that holds it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    var source: String = "<style>body { margin: 0 } p { margin: 0; font-size: 16px } .b { display: inline-block; width: 50px; height: 60px }</style>"
    source += "<p id=\"mid\">x<span id=\"a\" class=\"b\" style=\"vertical-align: middle\"></span>y</p>"
    source += "<p id=\"bot\">x<span id=\"b\" class=\"b\" style=\"vertical-align: bottom\"></span>y</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 200)
    view.applyLayout()
    view.rebuild()

    for pair in [["mid", "a"], ["bot", "b"]]
    {
        let line = view.layout.constBox(view.boxOfNode(view.elementById(pair[0]))).lines[0]
        let item = view.layout.constBox(view.boxOfNode(view.elementById(pair[1])))
        Swag.require(item.rect.y >= line.top - 0.5 and item.rect.bottom() <= line.top + line.height + 0.5)
    }
}

// A table sizes its columns from what their cells need.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 400)

    var source: String = "<style>body { margin: 0 } td { padding: 4px }</style>"
    source += "<table><tr><td id=\"a\">short</td><td id=\"b\">a considerably longer cell of text</td></tr>"
    source += "<tr><td>x</td><td>y</td></tr></table>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 400)
    view.applyLayout()
    view.rebuild()

    let narrow = view.layout.constBox(view.boxOfNode(view.elementById("a")))
    let wide   = view.layout.constBox(view.boxOfNode(view.elementById("b")))
    Swag.require(wide.rect.width > narrow.rect.width)
    Swag.require(wide.rect.x == narrow.rect.right())
}

// A colspan cell covers the combined widths of its table columns.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 300)

    var source: String = "<style>body { margin: 0 } td { padding: 4px }</style>"
    source += "<table><tr><td id=\"span\" colspan=\"2\">A wide heading across two columns</td><td>last</td></tr>"
    source += "<tr><td id=\"first\">short</td><td id=\"second\">a considerably longer cell</td><td id=\"third\">last</td></tr></table>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 300)
    view.applyLayout()
    view.rebuild()

    let spanning = view.layout.constBox(view.boxOfNode(view.elementById("span")))
    let first    = view.layout.constBox(view.boxOfNode(view.elementById("first")))
    let second   = view.layout.constBox(view.boxOfNode(view.elementById("second")))
    let third    = view.layout.constBox(view.boxOfNode(view.elementById("third")))
    Swag.require(spanning.rect.x == first.rect.x)
    Swag.require(spanning.rect.width >= first.rect.width + second.rect.width - 8)
    Swag.require(third.rect.x == second.rect.right())
}

// A rowspan cell covers the combined heights of its table rows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 300)

    var source: String = "<style>body { margin: 0 } td { padding: 4px }</style>"
    source += "<table><tr id=\"topRow\"><td id=\"span\" rowspan=\"2\">A tall merged cell</td><td id=\"top\">Top</td></tr>"
    source += "<tr id=\"bottomRow\"><td id=\"bottom\"><div style=\"height:80px\"></div>Bottom</td></tr></table>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(360, 300)
    view.applyLayout()
    view.rebuild()

    let spanning  = view.layout.constBox(view.boxOfNode(view.elementById("span")))
    let topRow    = view.layout.constBox(view.boxOfNode(view.elementById("topRow")))
    let bottomRow = view.layout.constBox(view.boxOfNode(view.elementById("bottomRow")))
    let bottom    = view.layout.constBox(view.boxOfNode(view.elementById("bottom")))
    Swag.require(spanning.rect.y == topRow.rect.y)
    Swag.require(bottomRow.rect.y == topRow.rect.bottom())
    Swag.require(bottom.rect.y == bottomRow.rect.y)
    Swag.require(spanning.rect.bottom() == bottomRow.rect.bottom())
    Swag.require(spanning.rect.height > topRow.rect.height)
}

// Cells beyond the logical column cap continue after the last column without overlapping it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 200)

    var source: String = "<style>body { margin: 0 } td { padding: 1px }</style><table><tr>"
    for index in 257
    {
        source += Format.toString("<td id=\"cell%\">x</td>", index)
    }

    source += "</tr></table>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 200)
    view.applyLayout()
    view.rebuild()

    let lastColumn = view.layout.constBox(view.boxOfNode(view.elementById("cell255")))
    let overflow   = view.layout.constBox(view.boxOfNode(view.elementById("cell256")))
    Swag.require(lastColumn.rect.width > 0 and overflow.rect.width > 0)
    Swag.require(overflow.rect.x >= lastColumn.rect.right())
}

// A table cell aligns its contents inside the row height established by a taller sibling.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 140)

    var source: String = "<style>body { margin: 0 } td { padding: 4px } #bottom { vertical-align: bottom }</style>"
    source += "<table><tr><td><div style=\"height:80px\"></div></td><td id=\"bottom\">Bottom</td></tr></table>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(300, 140)
    view.applyLayout()
    view.rebuild()

    let cell = view.layout.constBox(view.boxOfNode(view.elementById("bottom")))
    Swag.require(not cell.children.isEmpty())
    let content = view.layout.constBox(cell.children[0])
    Swag.require(not content.items.isEmpty())
    Swag.require(content.items[0].y + content.items[0].ascent + content.items[0].descent >= cell.content.bottom() - 1)
}

// A bounded overflow region moves its own contents and never paints them outside its viewport.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 180)

    var source: String = "<style>"
    source += "body { margin: 0; background: #ffffff }"
    source += "#rail { width: 100px; height: 80px; overflow-y: auto; background: #00ff00 }"
    source += ".page { height: 80px } #first { background: #ff0000 } #second { background: #0000ff }"
    source += "</style>"
    source += "<div style=\"height: 40px\"></div>"
    source += "<aside id=\"rail\"><div class=\"page\" id=\"first\"></div><div class=\"page\" id=\"second\"></div></aside>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(240, 180)
    view.applyLayout()
    view.rebuild()
    discard host.render(view)

    let rail = view.boxOfNode(view.elementById("rail"))
    Swag.require(rail != HtmlNoNode and view.layout.constBox(rail).scrollable)
    Swag.require(view.layout.constBox(rail).rect.y == 40)
    Swag.require(view.painter().scrollableAt({20, 60}) == rail)
    Swag.require(view.scrollRegion(rail, 80))
    Swag.require(view.layout.constBox(rail).scrollTop == 80)

    var image = host.render(view)
    Swag.require(image.pixelColor(20, 60).argb == 0xFF0000FF)
    Swag.require(image.pixelColor(20, 60).argb == 0xFF0000FF)
    Swag.require(image.pixelColor(97, 90).argb != 0xFF0000FF)
    Swag.require(image.pixelColor(20, 30).argb != 0xFFFF0000 and image.pixelColor(20, 30).argb != 0xFF0000FF)
    Swag.require(image.pixelColor(20, 130).argb != 0xFFFF0000 and image.pixelColor(20, 130).argb != 0xFF0000FF)

    host.moveMouse({97, 90})
    image = host.renderSettled(view)
    Swag.require(image.pixelColor(97, 90).argb == host.theme.colors.scrollBar_HotBox.argb)
    host.moveMouse({20, 60})
    image = host.renderSettled(view)
    Swag.require(image.pixelColor(97, 90).argb != host.theme.colors.scrollBar_HotBox.argb)
    Swag.require(image.pixelColor(97, 90).argb != 0xFF0000FF)
}

// A tall inline image remains paintable after its typographic origin has left the viewport.
#test
{
    var host: Testing.HeadlessHost
    host.setup(120, 80)

    let source = "<style>body{margin:0;background:#fff}p{margin:0}img{width:80px;height:160px;background:#f00}</style><p id='short'><img id='picture' src='missing.png'></p>"
    let view   = HtmlView.createText(ref host.root, source)
    view.resize(120, 80)
    view.applyLayout()
    view.rebuild()
    view.scroll.setScrollPos(0, 40)

    let parent  = view.layout.constBox(view.boxOfNode(view.elementById("short")))
    let picture = view.layout.constBox(view.boxOfNode(view.elementById("picture")))
    Swag.require(picture.rect.y < view.scroll.scrollPosition().y)
    Swag.require(parent.paintBounds.bottom() == picture.rect.bottom())
    Swag.require(view.layout.documentHeight == picture.rect.bottom())
    var image = host.render(view)
    Swag.require(image.pixelColor(20, 20).argb == 0xFFFF0000)
}

// A CSS region scrollbar pages through its track and drags its thumb like a native vertical bar.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 180)

    let source = "<style>body{margin:0}#rail{width:100px;height:100px;overflow-y:auto}.page{height:100px}</style><aside id='rail'><div class='page'></div><div class='page'></div><div class='page'></div></aside>"
    let view   = HtmlView.createText(ref host.root, source)
    view.resize(240, 180)
    view.applyLayout()
    view.rebuild()
    discard host.render(view)

    let rail = view.boxOfNode(view.elementById("rail"))
    Swag.require(rail != HtmlNoNode)
    let bar = view.painter().scrollBarAt({96, 75})
    Swag.require(bar.box == rail and bar.track.contains(Math.Point{96, 75}))

    host.moveMouse({40, 75})
    host.finishAnimations()
    Swag.require(view.painter().scrollBarExpansion == 0)
    host.click({96, 75})
    Swag.require(view.layout.constBox(rail).scrollTop == 100)
    host.finishAnimations()
    Swag.require(view.painter().scrollBarExpansion == 1)

    let moved = view.painter().scrollBarAt({96, 50})
    Swag.require(moved.box == rail and moved.thumb.y <= 50 and moved.thumb.bottom() >= 50)
    host.mouseDown({96, 50})
    host.moveMouse({96, 95})
    host.mouseUp({40, 95})
    Swag.require(view.layout.constBox(rail).scrollTop > 190)
    host.finishAnimations()
    Swag.require(view.painter().scrollBarExpansion == 0)
}

// A viewport-relative rail has a definite height even though its document parent grows with its
// content. This is the two-pane shape used by generated module pages: the outer view owns the
// page scrollbar while the rail consumes the wheel independently.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 180)

    var source: String = "<style>"
    source += ":root { --header-height: 40px } body { margin: 0 }"
    source += "aside { height: calc(100vh - var(--header-height)); overflow-y: auto }"
    source += ".page { height: 140px }"
    source += "</style><div style=\"height:40px\"></div><aside id=\"rail\"><div class=\"page\"></div><div class=\"page\"></div></aside>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(240, 180)
    view.applyLayout()
    view.rebuild()
    discard host.render(view)

    let rail = view.boxOfNode(view.elementById("rail"))
    Swag.require(rail != HtmlNoNode)
    Swag.require(Math.abs(view.layout.constBox(rail).content.height - (view.layout.viewport.y - 40)) <= 1)
    Swag.require(view.layout.constBox(rail).scrollable)
    Swag.require(view.painter().scrollableAt({20, 80}) == rail)
    Swag.require(view.scrollRegion(rail, 70))
    Swag.require(view.layout.constBox(rail).scrollTop == 70)
}

// A positive z-index keeps a sticky header above siblings that occur later in the document.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 180)

    var source: String = "<style>"
    source += "body { margin: 0 }"
    source += "header { position: sticky; z-index: 20; top: 0; height: 40px; background: #ff0000 }"
    source += "main { height: 400px; background: #0000ff }"
    source += "</style><header></header><main></main>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(240, 180)
    view.applyLayout()
    view.rebuild()
    view.scroll.setScrollPos(0, 80)

    var image = host.render(view)
    Swag.require(image.pixelColor(120, 20).argb == 0xFFFF0000)
    Swag.require(image.pixelColor(120, 80).argb == 0xFF0000FF)
    Swag.require(view.document.constNode(view.painter().nodeAt({120, 20})).tag == .Header)
}

// Inline runs share one build arena, so retaining a paragraph costs storage proportional to its
// bytes rather than one allocator block per word.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)

    var source: String = "<p id='words'>"
    for 2_000
    {
        source += "repeat "
    }

    source += "</p>"

    let allocator = Swag.defaultAllocator()
    let before    = allocator.stats()
    let view      = HtmlView.createText(ref host.root, source.toString())
    view.resize(640, 360)
    view.applyLayout()
    view.rebuild()

    let box   = view.layout.constBox(view.boxOfNode(view.elementById("words")))
    var words = 0_u64
    for item in box.items where item.kind == .Text
    {
        words += 1
    }

    Swag.require(words == 2_000)
    Swag.require(view.layout.textPool.length >= 2_000 * ("repeat").count)

    let after = allocator.stats()
    Swag.require(after.countAlloc < before.countAlloc + 256)
}

// Painting a search hit survives every split of the match across inline items: an item that
// begins inside the hit has an empty prefix, which must never reach String.opSlice.
#test
{
    var host: Testing.HeadlessHost
    host.setup(220, 240)

    let view = HtmlView.createText(ref host.root, "<p>alpha beta gamma delta epsilon zeta</p>")
    view.resize(220, 240)
    view.applyLayout()
    view.rebuild()

    // One hit covering a whole item, then one the narrow viewport can split across a wrap.
    Swag.require(view.findText("alpha"))
    discard host.render(view)
    Swag.require(view.findText("gamma delta"))
    discard host.render(view)
}

// Search counts and selects rendered text, not CSS text hidden by the cascade.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 180)

    let view = HtmlView.createText(ref host.root, "<style>p { color: red }</style><p>red</p>")
    view.resize(320, 180)
    view.applyLayout()
    view.rebuild()

    Swag.require(view.searchMatchCount("red") == 1)
    Swag.require(view.findTextOccurrence("red", 0))
    var bounds: Math.Rectangle
    Swag.require(view.searchMatchRect(ref bounds) and bounds.width > 0)
}

// A source-backed reveal marks the requested occurrence, not the first equal word in its node.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 180)

    const Source = "<p>same same same</p>"
    let second = Utf8.indexOf(Source, "same", Utf8.indexOf(Source, "same") + 1)
    let view   = HtmlView.createText(ref host.root, Source)
    view.resize(320, 180)
    view.applyLayout()
    view.rebuild()

    let revealed = view.revealFileOffset(second, "same")
    Swag.require(revealed)
    Swag.require(view.searchNode != HtmlNoNode and view.searchStart == 5 and view.searchEnd == 9)
    var bounds: Math.Rectangle
    Swag.require(view.searchMatchRect(ref bounds) and not bounds.isEmpty())
    view.clearSearch()
    Swag.require(not view.searchMatchRect(ref bounds))
}

// What a scroll position shows does not depend on how the reader got there.
//
// This is the contract the previous viewer could not keep: its scroll-to-byte estimate changed as
// it moved the resident source window, so travelling with the scrollbar rewrote the text and
// sometimes emptied the page. A virtual window must map a position deterministically.
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let fileName      = Path.combine(tempDirectory.toString(), Format.toString("gui_html_scroll_%.html", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    var source: String = "<html><body><style>p { margin: 6px 0 } h2 { color: #2266cc }</style>"
    for index in 4_000
    {
        source += Format.toString("<h2>Section %</h2><p>Paragraph % carries enough words to occupy more than one line of the viewport.</p>", index, index)
    }

    source += "</body></html>"
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(720, 480)

    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(720, 480)
    view.applyLayout()

    var steps = 0_u32
    while view.isLoading() and steps < 4_000
    {
        view.streamStep()
        steps += 1
    }

    Swag.require(not view.isLoading())

    // Three positions, visited downwards and then upwards; every one must draw the same pixels
    // both times, and none of them may be blank.
    let stops = [400.0_f32, 5_000.0_f32, 20_000.0_f32]
    var downward: [3] u32
    for index in stops.count
    {
        view.scroll.setScrollPos(0, stops[index])
        var image = host.render(view)
        downward[index] = Hash.hashBytes32(image.pixels.toSlice())
    }

    for index in stops.count
    {
        let reverse = stops.count - index - 1
        view.scroll.setScrollPos(0, stops[reverse])
        var image = host.render(view)
        Swag.require(Hash.hashBytes32(image.pixels.toSlice()) == downward[reverse])
    }

    Swag.require(downward[0] != downward[1] and downward[1] != downward[2])
}

// The focused document answers the whole keyboard scrolling contract.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 240)

    var source: String = "<main>"
    for 60
    {
        source += "<p>A paragraph with enough content to occupy another line.</p>"
    }

    source += "</main>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(640, 240)
    view.applyLayout()
    view.rebuild()
    discard host.render(view)

    Swag.require(view.focusPolicy == .Tab)
    Swag.require(view.scroll.scrollableClientRect().height > view.scroll.paddedClientRect().height)

    var end = KeyEvent{kind: .Pressed, key: .End}
    Swag.require(scrollDocumentWithKey(view.scroll, ref end))
    let bottom = view.scroll.scrollPosition().y
    Swag.require(bottom > 0)

    var pageUp = KeyEvent{kind: .Pressed, key: .PageUp}
    Swag.require(scrollDocumentWithKey(view.scroll, ref pageUp))
    Swag.require(view.scroll.scrollPosition().y < bottom)

    var home = KeyEvent{kind: .Pressed, key: .Home}
    Swag.require(scrollDocumentWithKey(view.scroll, ref home))
    Swag.require(view.scroll.scrollPosition().y == 0)

    // A pointer gesture on prose restores the document after another control temporarily owned
    // the keyboard, so later navigation keys cannot disappear into stale focus.
    host.focus(ref host.root)
    Swag.require(not view.hasFocus())
    host.click({20, 20})
    Swag.require(view.hasFocus())
}

// Reports whether a vertical run of one column holds the exact color.
func columnHasColor(image: *Pixel.Image, x: s32, y0, y1: s32, argb: u32)->bool
{
    for y in y0 until y1 where image.pixelColor(x, y).argb == argb
    {
        return true
    }

    return false
}

// Reports whether a horizontal run of one row holds the exact color.
func rowHasColor(image: *Pixel.Image, y: s32, x0, x1: s32, argb: u32)->bool
{
    for x in x0 until x1 where image.pixelColor(x, y).argb == argb
    {
        return true
    }

    return false
}

// HTML boxes paint individual corner radii, differently colored sides, and a uniform rounded border.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)

    func renderBox(host: *Testing.HeadlessHost, style: string)->Image
    {
        let source = Format.toString("<style>body { margin: 0; background: #ffffff } div { width: 100px; height: 60px; % }</style><div></div>", style)
        let view   = HtmlView.createText(ref host.root, source.toString())
        defer view.destroyNow()
        view.resize(200, 120)
        view.applyLayout()
        view.rebuild()
        return host.render(view)
    }

    // Only the top-right corner is cut away.
    let corner = renderBox(ref host, "background: #ff0000; border-radius: 0 24px 0 0")
    Swag.require(corner.pixelColor(2, 2).argb == 0xFFFF0000)
    Swag.require(corner.pixelColor(97, 2).argb == 0xFFFFFFFF)
    Swag.require(corner.pixelColor(2, 57).argb == 0xFFFF0000)
    Swag.require(corner.pixelColor(97, 57).argb == 0xFFFF0000)

    // Different border colors remain visible on their respective sides.
    let sides = renderBox(ref host, """background: #ffffff; border-radius: 10px;
                                    border-top: 6px solid #ff0000; border-right: 6px solid #00ff00;
                                    border-bottom: 6px solid #0000ff; border-left: 6px solid #ffff00""")
    Swag.require(sides.pixelColor(50, 2).argb == 0xFFFF0000)
    Swag.require(sides.pixelColor(2, 30).argb == 0xFFFFFF00)
    Swag.require(sides.pixelColor(109, 30).argb == 0xFF00FF00)
    Swag.require(sides.pixelColor(50, 69).argb == 0xFF0000FF)

    // Every side is painted inside its own band; antialiasing decides the exact edge, so the
    // band is scanned rather than one pixel of it pinned.
    var image = renderBox(ref host, "background: #ffffff; border: 6px solid #0000ff; border-radius: 12px")
    Swag.require(columnHasColor(ref image, 56, 0, 6, 0xFF0000FF))
    Swag.require(rowHasColor(ref image, 36, 0, 6, 0xFF0000FF))
    Swag.require(rowHasColor(ref image, 36, 106, 112, 0xFF0000FF))
    Swag.require(columnHasColor(ref image, 56, 66, 72, 0xFF0000FF))

    // A border is drawn inside the box it frames: nothing of it reaches the row or the column
    // just outside the element, and the rounded corner stays cut away.
    Swag.require(not rowHasColor(ref image, 36, 112, 130, 0xFF0000FF))
    Swag.require(not columnHasColor(ref image, 56, 72, 90, 0xFF0000FF))
    Swag.require(image.pixelColor(1, 1).argb == 0xFFFFFFFF)
}

// A percentage height resolves against a parent that has one, down a whole chain of them, and
// still falls back to content height where nothing definite stands above it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>html, body { margin: 0; height: 100% }"
    source += ".app { height: 100% }"
    source += ".half { height: 50% }"
    source += ".loose { padding: 4px }"
    source += ".inside { height: 100% }"
    source += ".line { height: 12px }"
    source += "</style>"
    source += "<div class=\"app\" id=\"app\"><div class=\"half\" id=\"half\"></div></div>"
    source += "<div class=\"loose\" id=\"loose\"><div class=\"inside\" id=\"inside\"><div class=\"line\"></div></div></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let height = view.scroll.paddedClientRect().height
    let app    = view.layout.constBox(view.boxOfNode(view.elementById("app")))
    let half   = view.layout.constBox(view.boxOfNode(view.elementById("half")))
    Swag.require(Math.abs(app.rect.height - height) <= 0.5)
    Swag.require(Math.abs(half.rect.height - height * 0.5) <= 0.5)

    // Nothing definite stands above `.loose`, so `height: 100%` inside it keeps meaning content.
    let inside = view.layout.constBox(view.boxOfNode(view.elementById("inside")))
    Swag.require(inside.rect.height == 12)
}

// A positioned box answers to the nearest positioned ancestor, not to whatever box happens to
// hold it. The badge of a card is the shape this is written for: `position: relative` on the card,
// `position: absolute` on the badge two levels down.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 }"
    source += ".card { position: relative; margin: 30px; padding: 10px; border: 2px solid #000000; height: 100px }"
    source += ".inner { padding: 7px }"
    source += ".badge { position: absolute; top: 0; right: 0; width: 20px; height: 8px }"
    source += ".filler { position: absolute; left: 0; bottom: 0; width: 6px; height: 50% }"
    source += "</style>"
    source += "<div class=\"card\" id=\"card\"><div class=\"inner\"><span>text</span>"
    source += "<div class=\"badge\" id=\"badge\"></div><div class=\"filler\" id=\"filler\"></div></div></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let card   = view.layout.constBox(view.boxOfNode(view.elementById("card")))
    let badge  = view.layout.constBox(view.boxOfNode(view.elementById("badge")))
    let filler = view.layout.constBox(view.boxOfNode(view.elementById("filler")))

    // The frame is the card's padding box: its border box less its own two-pixel border.
    let frameLeft   = card.rect.x + 2
    let frameTop    = card.rect.y + 2
    let frameRight  = card.rect.right() - 2
    let frameBottom = card.rect.bottom() - 2

    Swag.require(badge.rect.y == frameTop)
    Swag.require(badge.rect.right() == frameRight)

    // A percentage height needs the frame's real height, which the flow only knows once the card
    // has closed over its content.
    Swag.require(filler.rect.x == frameLeft)
    Swag.require(filler.rect.bottom() == frameBottom)
    Swag.require(Math.abs(filler.rect.height - (frameBottom - frameTop) * 0.5) <= 0.5)
}

// Two automatic insets keep a positioned box where the flow would have put it, rather than
// collapsing it onto the edge of its containing block.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 }"
    source += ".page { position: relative; padding: 24px }"
    source += ".line { height: 30px }"
    source += ".note { position: absolute; width: 40px; height: 10px }"
    source += "</style>"
    source += "<div class=\"page\" id=\"page\"><div class=\"line\"></div><div class=\"note\" id=\"note\"></div></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let page = view.layout.constBox(view.boxOfNode(view.elementById("page")))
    let note = view.layout.constBox(view.boxOfNode(view.elementById("note")))
    Swag.require(note.rect.x == page.content.x)
    Swag.require(note.rect.y == page.content.y + 30)
}

// A positioned child of a flex or grid container is laid out like any other positioned box. It
// takes no part in the container's own line, but it is placed and sized.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 }"
    source += ".bar { position: relative; display: flex; gap: 10px; padding: 5px }"
    source += ".item { flex: none; width: 60px; height: 20px }"
    source += ".grid { position: relative; display: grid; grid-template-columns: 1fr 1fr; padding: 5px }"
    source += ".cell { height: 20px }"
    source += ".pin { position: absolute; top: 4px; right: 4px; width: 12px; height: 6px }"
    source += "</style>"
    source += "<div class=\"bar\" id=\"bar\"><div class=\"item\" id=\"first\"></div><div class=\"item\"></div>"
    source += "<div class=\"pin\" id=\"barpin\"></div></div>"
    source += "<div class=\"grid\" id=\"grid\"><div class=\"cell\"></div><div class=\"cell\"></div>"
    source += "<div class=\"pin\" id=\"gridpin\"></div></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let bar     = view.layout.constBox(view.boxOfNode(view.elementById("bar")))
    let first   = view.layout.constBox(view.boxOfNode(view.elementById("first")))
    let barPin  = view.layout.constBox(view.boxOfNode(view.elementById("barpin")))
    let grid    = view.layout.constBox(view.boxOfNode(view.elementById("grid")))
    let gridPin = view.layout.constBox(view.boxOfNode(view.elementById("gridpin")))

    // The positioned child leaves the flex line alone: the first item still starts the row.
    Swag.require(first.rect.x == bar.content.x)
    Swag.require(barPin.rect.width == 12 and barPin.rect.height == 6)
    Swag.require(barPin.rect.y == bar.rect.y + 4)
    Swag.require(barPin.rect.right() == bar.rect.right() - 4)

    Swag.require(gridPin.rect.width == 12 and gridPin.rect.height == 6)
    Swag.require(gridPin.rect.y == grid.rect.y + 4)
    Swag.require(gridPin.rect.right() == grid.rect.right() - 4)
}

// A positioned span written in the middle of a paragraph splits that paragraph's text into
// anonymous blocks. The box still answers to the card, not to the paragraph it was written in.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 }"
    source += ".card { position: relative; margin: 12px; padding: 6px }"
    source += "p { margin: 0; padding: 8px }"
    source += ".tag { position: absolute; top: 3px; right: 5px; width: 16px; height: 7px }"
    source += "</style>"
    source += "<div class=\"card\" id=\"card\"><p id=\"para\">Some words around "
    source += "<span class=\"tag\" id=\"tag\"></span> a positioned span.</p></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let card = view.layout.constBox(view.boxOfNode(view.elementById("card")))
    let para = view.layout.constBox(view.boxOfNode(view.elementById("para")))
    let tag  = view.layout.constBox(view.boxOfNode(view.elementById("tag")))
    Swag.require(para.children.count >= 2)
    Swag.require(tag.rect.width == 16 and tag.rect.height == 7)
    Swag.require(tag.rect.y == card.rect.y + 3)
    Swag.require(tag.rect.right() == card.rect.right() - 5)
}

// A positioned box with no positioned ancestor resolves against the initial containing block:
// the top of the document, and the viewport's width.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 }"
    source += ".spacer { height: 40px }"
    source += ".wrap { margin: 10px; padding: 20px }"
    source += ".corner { position: absolute; top: 0; left: 0; width: 50%; height: 9px }"
    source += "</style>"
    source += "<div class=\"spacer\"></div><div class=\"wrap\" id=\"wrap\"><div class=\"corner\" id=\"corner\"></div></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    // The wrapper is static, so it contains nothing: the box answers to the document's own origin
    // and to the viewport's width, not to the padding box it happens to sit in.
    let wrap   = view.layout.constBox(view.boxOfNode(view.elementById("wrap")))
    let corner = view.layout.constBox(view.boxOfNode(view.elementById("corner")))
    let width  = view.scroll.paddedClientRect().width
    Swag.require(wrap.rect.x > 0 and wrap.rect.y > 0)
    Swag.require(corner.rect.x == 0 and corner.rect.y == 0)
    Swag.require(Math.abs(corner.rect.width - width * 0.5) <= 0.5)
}

// An absolutely positioned generated rule is a box of its own, and a functional color paints it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 80)

    var source: String = "<style>body { margin: 0; background: #ffffff }"
    source += "h2 { position: relative; margin: 0; padding-top: 14px }"
    source += "h2::before { content: ''; position: absolute; top: 0; left: 0; width: 32px; height: 4px; background: color-mix(in srgb, #ff0000 50%, #ffffff) }"
    source += "</style><h2 id='section'>Section</h2>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(160, 80)
    view.applyLayout()
    view.rebuild()

    let heading = view.layout.constBox(view.boxOfNode(view.elementById("section")))
    var bar     = HtmlNoNode
    for child in heading.children where view.layout.constStyle(view.layout.constBox(child).style).background.a
    {
        bar = child
    }

    Swag.require(bar != HtmlNoNode)
    let decoration = view.layout.constBox(bar)
    Swag.require(decoration.rect.width == 32 and decoration.rect.height == 4)
    Swag.require(decoration.rect.x == heading.rect.x and decoration.rect.y == heading.rect.y)
    Swag.require(heading.content.y == decoration.rect.y + 14)
    var textBox = HtmlNoNode
    for child in heading.children where view.layout.constBox(child).items.count
    {
        textBox = child
    }

    Swag.require(textBox != HtmlNoNode and view.layout.constBox(textBox).lines.front().top == heading.content.y)
    var image = host.render(view)
    Swag.require(image.pixelColor(cast(u32, decoration.rect.horzCenter()), cast(u32, decoration.rect.vertCenter())).argb == 0xFFFF8080)
}

// Every checked-in HTML fixture is a complete document that the streaming parser accepts.
#test
{
    const Names = ["html.comprehensive.html",
                   "html.flex-column.html",
                   "html.flex-grid.html",
                   "html.frames.html",
                   "html.local-target.html",
                   "html.streaming-fragments.html",
                   "html.tables.html"]

    for name in Names
    {
        let source   = expect File.readAllText(guiTestFixturePath(name))
        let document = parseDocument(source.toString())
        Swag.require(document.nodes.count > 4)
        Swag.require(findTag(ref document, .Body) != HtmlNoNode)
    }
}

// A growing body in a minimum-height column keeps its content width and pushes the note area down.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 360)

    let view = HtmlView.createFile(ref host.root, guiTestFixturePath("html.flex-column.html"))
    view.resize(480, 360)
    view.applyLayout()
    view.rebuild()

    let page = view.layout.constBox(view.boxOfNode(view.elementById("page")))
    let body = view.layout.constBox(view.boxOfNode(view.elementById("body")))
    let note = view.layout.constBox(view.boxOfNode(view.elementById("note")))
    Swag.require(body.rect.width == page.content.width)
    Swag.require(note.rect.y >= body.rect.bottom())
    Swag.require(Math.abs(note.rect.bottom() - page.content.bottom()) <= 1)
}

// A flexible documentation header keeps all navigation links on its single browser-sized row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 540)

    let view = HtmlView.createFile(ref host.root, guiTestFixturePath("html.flex-grid.html"))
    view.resize(960, 540)
    view.applyLayout()
    view.rebuild()

    let header = view.layout.constBox(view.boxOfNode(view.elementById("flex-header")))
    let brand  = view.layout.constBox(view.boxOfNode(findClass(ref view.document, "brand")))
    let links  = view.layout.constBox(view.boxOfNode(view.elementById("header-links")))
    let github = view.layout.constBox(view.boxOfNode(view.elementById("github-link")))
    Swag.require(header.rect.height == 66)
    Swag.require(Math.abs(brand.rect.vertCenter() - header.rect.vertCenter()) <= 1)
    Swag.require(not links.children.isEmpty())
    Swag.require(Math.abs(github.rect.y - view.layout.constBox(links.children[0]).rect.y) <= 1)
}

// The left frame owns wheel input under the pointer at every page position, including when its
// own scrollbar is already at an edge. The document owns wheel input only over the right frame.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 360)

    let view = HtmlView.createFile(ref host.root, guiTestFixturePath("html.frames.html"))
    view.resize(720, 360)
    view.applyLayout()
    view.rebuild()
    discard host.render(view)

    var rail = view.boxOfNode(view.elementById("frame-rail"))
    Swag.require(rail != HtmlNoNode and view.layout.constBox(rail).scrollable)
    view.scroll.setScrollPos(0, 520)
    let pageStart = view.scroll.scrollPosition().y

    host.mouseWheel({60, 100}, -1)
    Swag.require(view.layout.constBox(rail).scrollTop > 0)
    Swag.require(view.scroll.scrollPosition().y == pageStart)

    discard view.scrollRegion(rail, 100_000)
    let railEnd = view.layout.constBox(rail).scrollTop
    host.mouseWheel({60, 100}, -1)
    Swag.require(view.layout.constBox(rail).scrollTop == railEnd)
    Swag.require(view.scroll.scrollPosition().y == pageStart)

    host.mouseWheel({420, 180}, -1)
    Swag.require(view.scroll.scrollPosition().y > pageStart)
    Swag.require(view.layout.constBox(rail).scrollTop == railEnd)
}

// Clicking a fragment in the independently scrolled rail positions its target after the CSS
// scroll margin instead of hiding it under the sticky header.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 360)

    let view = HtmlView.createFile(ref host.root, guiTestFixturePath("html.frames.html"))
    view.resize(720, 360)
    view.applyLayout()
    view.rebuild()
    view.scroll.setScrollPos(0, 500)
    discard host.render(view)

    let hit = findVisibleLink(view, "#frame-target-two")
    Swag.require(hit.found)
    host.click(hit.point)

    let target = view.layout.constBox(view.boxOfNode(view.elementById("frame-target-two")))
    Swag.require(Math.abs(target.rect.y - view.scroll.scrollPosition().y - 60) <= 1)
}

// A relative local link replaces the displayed file and follows its fragment in the new page.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 360)

    let view = HtmlView.createFile(ref host.root, guiTestFixturePath("html.frames.html"))
    view.resize(720, 360)
    view.applyLayout()
    view.rebuild()

    let rail = view.boxOfNode(view.elementById("frame-rail"))
    discard view.scrollRegion(rail, 100_000)
    discard host.render(view)
    let hit = findVisibleLink(view, "html.local-target.html#local-target")
    Swag.require(hit.found)
    host.click(hit.point)

    Swag.require(Path.fileName(view.sourceFileName()) == "html.local-target.html")
    let target = view.layout.constBox(view.boxOfNode(view.elementById("local-target")))
    Swag.require(Math.abs(target.rect.y - view.scroll.scrollPosition().y - 68) <= 1)
}

// The generated Pixel API page stays progressive, preserves its independently scrolled rail
// across partial rebuilds, resolves a fragment from the next chunk, and keeps the browser's
// one-line header. The test deliberately stops after that third 48 KiB chunk: exercising a
// progressive frame must not turn every GUI configuration into a full megabyte-layout benchmark.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 540)

    let path = guiTestFixturePath("std.pixel.html")
    Swag.require((expect File.info(path)).size > 1024 * 1024)
    let view = HtmlView.createFile(ref host.root, path)
    view.resize(960, 540)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.isLoading())

    let railNode = findClass(ref view.document, "left")
    Swag.require(railNode != HtmlNoNode)
    var rail = view.boxOfNode(railNode)
    Swag.require(rail != HtmlNoNode and view.layout.constBox(rail).scrollable)
    Swag.require(view.elementById("api-reference") == HtmlNoNode)
    let navigated = view.navigateToFragment("#api-reference")
    Swag.require(navigated)
    Swag.require(view.scrollRegion(rail, 180))

    view.streamStep()
    Swag.require(view.isLoading())
    rail = view.boxOfNode(findClass(ref view.document, "left"))
    Swag.require(rail != HtmlNoNode and view.layout.constBox(rail).scrollTop == 180)
    Swag.require(view.elementById("api-reference") == HtmlNoNode)

    view.streamStep()
    Swag.require(view.isLoading())
    rail = view.boxOfNode(findClass(ref view.document, "left"))
    Swag.require(rail != HtmlNoNode and view.layout.constBox(rail).scrollTop == 180)
    Swag.require(view.elementById("api-reference") != HtmlNoNode)

    let target = view.layout.constBox(view.boxOfNode(view.elementById("api-reference")))
    Swag.require(Math.abs(target.rect.y - view.scroll.scrollPosition().y - 82) <= 1)

    let headerNode = findClass(ref view.document, "site-header")
    let linksNode  = findClass(ref view.document, "site-links")
    let header     = view.layout.constBox(view.boxOfNode(headerNode))
    let links      = view.layout.constBox(view.boxOfNode(linksNode))
    Swag.require(header.rect.height <= 68)
    Swag.require(not links.children.isEmpty())
    let firstY = view.layout.constBox(links.children[0]).rect.y
    for child in links.children
    {
        Swag.require(Math.abs(view.layout.constBox(child).rect.y - firstY) <= 1)
    }

    view.stopLoading()
}

// A file-open failure stays inspectable even when no observer was connected during construction.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("missing_gui_html_%.html", Guid64.random()).toString())
    let view = HtmlView.createFile(ref host.root, path)
    Swag.require(not view.failureReason.isEmpty())
    Swag.require(not view.isLoading())
}

// A `>` inside a quoted attribute value belongs to the value, not to the tag.
#test
{
    let document = parseDocument("<p><a href=\"#x\" title=\"a > b\" data-note='1 > 0'>link</a> tail</p><p>second</p>")
    let anchor   = findTag(ref document, .A)
    Swag.require(anchor != HtmlNoNode)
    Swag.require(document.attribute(anchor, "title") == "a > b")
    Swag.require(document.attribute(anchor, "data-note") == "1 > 0")
    Swag.require(document.textContent(anchor).toString() == "link")

    var paragraphs = 0_u32
    for index in document.nodes.count where document.constNode(cast(u32, index)).tag == .P
    {
        paragraphs += 1
    }

    Swag.require(paragraphs == 2)

    // A stray quote outside any value still lets the tag end at its `>`.
    let strays = parseDocument("<p foo\"bar>text</p>")
    let para   = findTag(ref strays, .P)
    Swag.require(para != HtmlNoNode)
    Swag.require(strays.textContent(para).toString() == "text")
}

// The newline that immediately follows a `<pre>` or `<textarea>` start tag is not content, and
// only that one is dropped.
#test
{
    let document = parseDocument("<pre>\nkeep</pre><pre>\n\ntwo</pre><textarea>\nvalue</textarea>")
    Swag.require(document.textContent(findNthTag(ref document, .Pre, 1)).toString() == "keep")
    Swag.require(document.textContent(findNthTag(ref document, .Pre, 2)).toString() == "\ntwo")
    Swag.require(document.textContent(findTag(ref document, .TextArea)).toString() == "value")

    // A tag between the two keeps the newline: the rule only ever applies to the very next token.
    let nested = parseDocument("<pre><code>\nkept</code></pre>")
    Swag.require(nested.textContent(findTag(ref nested, .Code)).toString() == "\nkept")
}

// Both fixes hold when the source arrives in chunks that cut a quoted value and a dropped
// newline at every awkward position.
#test
{
    let source = "<p><a href=\"#x\" title=\"a > b\">link</a> tail</p><pre>\n    indented</pre>"

    var streamed = HtmlDocument.create()
    var parser: HtmlParser
    parser.start(ref streamed)

    var offset = 0_u64
    while offset < source.count
    {
        let end = Math.min(offset + 3, source.count)
        parser.feed(source[offset until end])
        offset = end
    }

    parser.finish()

    let anchor = findTag(ref streamed, .A)
    Swag.require(streamed.attribute(anchor, "title") == "a > b")
    Swag.require(streamed.textContent(findTag(ref streamed, .Pre)).toString() == "    indented")
}

// Preserved white space keeps the indentation a code line starts with; collapsed white space
// still drops it. This is the shape of every `.code-block` the generated documentation draws.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 } div { font-family: monospace }"
    source += ".keep { white-space: pre }"
    source += ".fold { white-space: pre-line }"
    source += "</style>"
    source += "<div class=\"keep\" id=\"k\">zero\n    four</div>"
    source += "<div class=\"fold\" id=\"f\">zero\n    four</div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let kept     = view.boxOfNode(view.elementById("k"))
    let keptZero = findItemPos(view, kept, "zero")
    let keptFour = findItemPos(view, kept, "four")
    Swag.require(keptZero.found and keptFour.found)
    Swag.require(keptFour.y > keptZero.y)

    // The second line starts four monospace spaces in, not at the margin.
    Swag.require(keptFour.x > keptZero.x + 1)

    let folded     = view.boxOfNode(view.elementById("f"))
    let foldedZero = findItemPos(view, folded, "zero")
    let foldedFour = findItemPos(view, folded, "four")
    Swag.require(foldedZero.found and foldedFour.found)
    Swag.require(foldedFour.y > foldedZero.y)
    Swag.require(Math.abs(foldedFour.x - foldedZero.x) < 0.5)
}

// `repeat()` expands to its full track list, alone and mixed with plain tracks.
#test
{
    var source: String = "<style>body { margin: 0 }"
    source += ".grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px }"
    source += ".mix { display: grid; grid-template-columns: repeat(2, 100px 1fr) }"
    source += ".cell { height: 20px }"
    source += "</style>"
    source += "<div class=\"grid\"><div class=\"cell\" id=\"a\"></div><div class=\"cell\" id=\"b\"></div><div class=\"cell\" id=\"c\"></div><div class=\"cell\" id=\"d\"></div></div>"
    source += "<div class=\"mix\"><div class=\"cell\" id=\"m1\"></div><div class=\"cell\" id=\"m2\"></div><div class=\"cell\" id=\"m3\"></div><div class=\"cell\" id=\"m4\"></div></div>"

    var host: Testing.HeadlessHost
    host.setup(620, 400)

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(620, 400)
    view.applyLayout()
    view.rebuild()

    let width = view.scroll.paddedClientRect().width
    let track = (width - 20) / 3
    let a     = view.layout.constBox(view.boxOfNode(view.elementById("a")))
    let b     = view.layout.constBox(view.boxOfNode(view.elementById("b")))
    let c     = view.layout.constBox(view.boxOfNode(view.elementById("c")))
    let d     = view.layout.constBox(view.boxOfNode(view.elementById("d")))

    // Three columns share the row; the fourth item wraps to the next one.
    Swag.require(a.rect.y == b.rect.y and b.rect.y == c.rect.y)
    Swag.require(d.rect.y > a.rect.y)
    Swag.require(Math.abs(a.rect.width - track) <= 0.75)
    Swag.require(Math.abs(b.rect.x - a.rect.right() - 10) <= 0.75)
    Swag.require(Math.abs(c.rect.right() - width) <= 0.75)

    let flexible = (width - 200) / 2
    let m1       = view.layout.constBox(view.boxOfNode(view.elementById("m1")))
    let m2       = view.layout.constBox(view.boxOfNode(view.elementById("m2")))
    let m3       = view.layout.constBox(view.boxOfNode(view.elementById("m3")))
    let m4       = view.layout.constBox(view.boxOfNode(view.elementById("m4")))
    Swag.require(m1.rect.y == m4.rect.y)
    Swag.require(Math.abs(m1.rect.width - 100) <= 0.75)
    Swag.require(Math.abs(m2.rect.width - flexible) <= 0.75)
    Swag.require(Math.abs(m3.rect.width - 100) <= 0.75)
    Swag.require(Math.abs(m3.rect.x - m2.rect.right()) <= 0.75)
}

// An image embedded in the document as a `data:` URI decodes like a file image, so a
// self-contained export shows its figures. The payload is the pixel module's own fixture.
#test
{
    const Embedded = "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgAQAAAABbAUdZAAAABGdBTUEAAYagMeiWXwAAAFtJREFUeJwtzLEJAzAMBdHr0gSySiALejRvkBU8gsGNCmFFB1Hx4IovqurSpIRszqklUwbnUzRXEuIRsiG/SyY9G0JzJSVei9qynm9qyjBpLp0pYW7pbzBl8L8fEIdJL9AvFMkAAAAASUVORK5CYII="

    var host: Testing.HeadlessHost
    host.setup(200, 150)

    var source: String = "<style>body { margin: 0 }</style><img id=\"i\" src=\"data:image/png;base64,"
    source += Embedded
    source += "\">"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(200, 150)
    view.applyLayout()
    view.rebuild()

    // The embedded picture provides its natural size, so the box is no broken-image placeholder.
    let box = view.layout.constBox(view.boxOfNode(view.elementById("i")))
    Swag.require(box.content.width == 32 and box.content.height == 32)
    Swag.require(view.images.entries.count == 1 and view.images.entries[0].loaded)
    discard host.render(view)
}

// A document's bytes decide its decoding: a `charset=` declaration, a byte-order mark, or the
// content itself. Assuming UTF-8 used to refuse every legacy page outright.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)

    // Windows-1252 declared by its meta tag, with the first accent far beyond the probe: only
    // the declaration can answer, because everything the heuristic sees is plain ASCII.
    var declared: String = "<html><head><meta charset=\"windows-1252\"></head><body>"
    for 200
    {
        declared += "<p>ascii filler paragraph</p>"
    }

    declared += "<p>caf"
    declared.append(0xE9_u8)
    declared += "</p></body></html>"
    let declaredPage = loadTemporaryDocument(ref host, declared.bytes(), "declared")
    Swag.require(Utf8.contains(declaredPage.text, "café"))
    Swag.require(declaredPage.encoding == .Windows1252 and declaredPage.source == .Declaration)

    // No declaration: the byte pattern itself says code page 1252.
    var plain: String = "<html><body><p>tr"
    plain.append(0xE8_u8)
    plain += "s vite</p></body></html>"
    let plainPage = loadTemporaryDocument(ref host, plain.bytes(), "plain")
    Swag.require(Utf8.contains(plainPage.text, "très vite"))
    Swag.require(plainPage.encoding == .Windows1252 and plainPage.source == .Content)

    // UTF-16 LE behind its byte-order mark, which is content in no encoding.
    var wide: Array!{u8}
    wide.add(0xFF)
    wide.add(0xFE)
    for value in "<html><body><p>wide text</p></body></html>"
    {
        wide.add(value)
        wide.add(0)
    }

    let widePage = loadTemporaryDocument(ref host, wide.toSlice(), "wide")
    Swag.require(Utf8.contains(widePage.text, "wide text"))
    Swag.require(not Utf8.contains(widePage.text, "ÿþ"))
    Swag.require(widePage.encoding == .Utf16Le and widePage.source == .ByteOrderMark)
}

// Misnested formatting keeps its formatting: the close that pops an inline ancestor reopens the
// formatting elements it swallowed, the way every browser recovers `<b>one <i>two</b> three</i>`.
#test
{
    let document = parseDocument("<p><b>one <i class=\"x\">two</b> three</i> four</p>")
    let bold     = findTag(ref document, .B)
    Swag.require(bold != HtmlNoNode)
    Swag.require(document.textContent(bold).toString() == "one two")

    // Two italic elements exist: the original inside the bold, the reopened one after it, and
    // the clone carries the original's attributes.
    let first  = findNthTag(ref document, .I, 1)
    let second = findNthTag(ref document, .I, 2)
    Swag.require(first != HtmlNoNode and second != HtmlNoNode)
    Swag.require(document.constNode(first).parent == bold)
    Swag.require(document.constNode(second).parent == document.constNode(bold).parent)
    Swag.require(document.textContent(second).toString() == " three")
    Swag.require(document.hasClass(second, "x"))

    let para = findTag(ref document, .P)
    Swag.require(document.textContent(para).toString() == "one two three four")
}

// A source that writes no `<html>`, `<head>` or `<body>` is the same document as one that does.
// This is what makes a page's own `body { ... }` rules apply to a fragment.
#test
{
    let document = parseDocument("<style>body { margin: 0 }</style>text<p>content</p>")
    let html     = findTag(ref document, .Html)
    let head     = findTag(ref document, .Head)
    let body     = findTag(ref document, .Body)
    Swag.require(html != HtmlNoNode and head != HtmlNoNode and body != HtmlNoNode)
    Swag.require(document.constNode(html).parent == 0)
    Swag.require(document.constNode(head).parent == html)
    Swag.require(document.constNode(body).parent == html)

    // A `<style>` belongs to the head, and the text that follows it starts the body.
    Swag.require(document.constNode(findTag(ref document, .Style)).parent == head)
    Swag.require(document.constNode(findTag(ref document, .P)).parent == body)
    Swag.require(document.textContent(body).toString() == "textcontent")

    // A written section is the section the document already has, whatever a malformed page repeats.
    let written = parseDocument("<html lang='en'><body class='page'><p>one</p></body><p>two</p><body class='again'>")
    Swag.require(written.constNode(findTag(ref written, .Html)).attributes.count == 1)
    let onlyBody = findTag(ref written, .Body)
    Swag.require(written.attribute(onlyBody, "class") == "page")
    for index in written.nodes.count where index != cast(u64, onlyBody)
    {
        Swag.require(written.constNode(cast(u32, index)).tag != .Body)
    }

    Swag.require(written.textContent(onlyBody).toString() == "onetwo")
}

// Character references resolve against the standard's complete list, including the two-code-point
// ones and the legacy spellings a document writes without their semicolon.
#test
{
    let document = parseDocument("<p>&boxplus; &NotEqualTilde; &copy; &copy 2026 &notit; &unknownref;</p>")
    let text     = document.textContent(findTag(ref document, .P))
    Swag.require(text == "\u229E \u2242\u0338 \u00A9 \u00A9 2026 \u00ACit; &unknownref;")

    // Inside an attribute value a legacy spelling stays literal when a name or an `=` follows it,
    // which is what keeps a query string intact.
    let query = parseDocument("<a href=\"?a=1&copy=2&amp;b=3\" title=\"&copy 2026\">x</a>")
    let link  = findTag(ref query, .A)
    Swag.require(query.attribute(link, "href") == "?a=1&copy=2&b=3")
    Swag.require(query.attribute(link, "title") == "\u00A9 2026")
}

// The background a document asks for covers the canvas, not just the box that carries it: a page
// that sets a white ground is white everywhere, including under and beside its content.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 120)

    let view = HtmlView.createText(ref host.root, "<style>body { background: #ff0000 } p { background: #0000ff; margin: 0 }</style><p>x</p>")
    view.resize(160, 120)
    view.applyLayout()
    view.rebuild()

    var image = host.render(view)
    Swag.require(image.pixelColor(150, 110).argb == 0xFFFF0000)
    Swag.require(image.pixelColor(4, 4).argb == 0xFFFF0000)

    // The body's own box no longer repaints what the canvas already carries, and the paragraph
    // still paints over it.
    Swag.require(image.pixelColor(20, 12).argb == 0xFF0000FF)
}

// A local CSS background image resolves relative to its document and fits inside the styled box.
#test
{
    let htmlPath  = Testing.tempFilePath("html-background-image-", ".html")
    let imageName = Format.toString("html-background-image-%.svg", Guid64.random())
    let imagePath = Path.combine(Path.directoryName(htmlPath) orelse "", imageName.toString())
    defer discard catch File.delete(htmlPath)
    defer discard catch File.delete(imagePath)
    expect File.writeAllText(imagePath, "<svg width='8' height='4'><rect width='8' height='4' fill='#ff0000'/></svg>")
    let source = Format.toString("<style>body{margin:0}div{width:40px;height:40px;background:#0000ff;background-image:url('%')}</style><div></div>", imageName.toString())
    expect File.writeAllText(htmlPath, source.toString())

    var host: Testing.HeadlessHost
    host.setup(60, 60)
    let view = HtmlView.createFile(ref host.root, htmlPath)
    view.resize(60, 60)
    view.applyLayout()
    view.rebuild()

    let image = host.render(view)
    Swag.require(image.pixelColor(20, 20).argb == 0xFFFF0000)
    Swag.require(image.pixelColor(20, 4).argb == 0xFF0000FF)
    view.destroyNow()

    let pageSource = Format.toString("<style>body{margin:0;height:60px;background:#0000ff;background-image:url('%')}</style><html><body></body></html>", imageName.toString())
    expect File.writeAllText(htmlPath, pageSource.toString())
    let page = HtmlView.createFile(ref host.root, htmlPath)
    defer page.destroyNow()
    page.resize(60, 60)
    page.applyLayout()
    page.rebuild()
    let canvas = host.render(page)
    Swag.require(canvas.pixelColor(30, 30).argb == 0xFFFF0000)
    Swag.require(canvas.pixelColor(30, 4).argb == 0xFF0000FF)
}

// Content written inside the table structure but outside any cell renders before the table,
// where browsers foster-parent it, and the grid keeps only its rows.
#test
{
    let document = parseDocument("<div><table>stray <b>bold</b><tr><td>cell</td></tr></table></div>")
    let host     = findTag(ref document, .Div)
    let table    = findTag(ref document, .Table)
    let bold     = findTag(ref document, .B)
    Swag.require(document.constNode(bold).parent == host)

    // Order under the host: the fostered text, the fostered bold run, then the table.
    Swag.require(document.childCount(host) == 3)
    Swag.require(document.constNode(document.childAt(host, 0)).kind == .Text)
    Swag.require(document.textOf(document.childAt(host, 0)) == "stray ")
    Swag.require(document.childAt(host, 1) == bold)
    Swag.require(document.childAt(host, 2) == table)

    let cell = findTag(ref document, .Td)
    Swag.require(document.textContent(cell).toString() == "cell")
    Swag.require(document.textContent(table).toString() == "cell")
}

// A block interrupts a paragraph even through its open inline children: the paragraph closes,
// and the block is its sibling rather than its grandchild.
#test
{
    let document = parseDocument("<p>lead <b>bold<div>block</div>")
    let para     = findTag(ref document, .P)
    let block    = findTag(ref document, .Div)
    Swag.require(document.constNode(block).parent == document.constNode(para).parent)
    Swag.require(document.textContent(para).toString() == "lead bold")
    Swag.require(document.textContent(block).toString() == "block")
}

// The recoveries hold when the source arrives in chunks that cut every token.
#test
{
    let source = "<div><table>stray<tr><td>cell</td></tr></table></div><p><b>one <i>two</b> three</i></p>"

    var streamed = HtmlDocument.create()
    var parser: HtmlParser
    parser.start(ref streamed)

    var offset = 0_u64
    while offset < source.count
    {
        let end = Math.min(offset + 3, source.count)
        parser.feed(source[offset until end])
        offset = end
    }

    parser.finish()

    let host  = findTag(ref streamed, .Div)
    let table = findTag(ref streamed, .Table)
    Swag.require(streamed.childCount(host) == 2)
    Swag.require(streamed.textOf(streamed.childAt(host, 0)) == "stray")
    Swag.require(streamed.childAt(host, 1) == table)
    Swag.require(streamed.textContent(table).toString() == "cell")

    let second = findNthTag(ref streamed, .I, 2)
    Swag.require(second != HtmlNoNode)
    Swag.require(streamed.textContent(second).toString() == " three")
}

// A left float leaves the stack: the lines beside it shorten, the flow returns to the margin
// below it, and `clear` starts below the floats it names.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 } p { margin: 0; font-size: 16px; line-height: 20px }"
    source += ".fig { float: left; width: 120px; height: 40px }"
    source += "</style>"
    source += "<div class=\"fig\" id=\"f\"></div>"
    source += "<p id=\"t\">first alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon phi chi psi omega<br>last</p>"
    source += "<div id=\"c\" style=\"clear: left; height: 10px\"></div>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    // The float sits at the top left, and the paragraph's own box still starts at the same top.
    let fig = view.layout.constBox(view.boxOfNode(view.elementById("f")))
    Swag.require(fig.rect.x == 0 and fig.rect.y == 0)
    Swag.require(fig.rect.width == 120 and fig.rect.height == 40)

    let para = view.boxOfNode(view.elementById("t"))
    Swag.require(view.layout.constBox(para).rect.y == 0)

    // Lines beside the float start at its right edge; the forced last line, well past the
    // float's bottom, returns to the margin.
    let beside = findItemPos(view, para, "first")
    Swag.require(beside.found and beside.x >= 120)
    Swag.require(beside.y < 40)
    let below = findItemPos(view, para, "last")
    Swag.require(below.found and below.x < 1)
    Swag.require(below.y >= 38)

    // The cleared box starts below the float's bottom rather than at the flow position.
    let cleared = view.layout.constBox(view.boxOfNode(view.elementById("c")))
    Swag.require(cleared.rect.y >= 40)
}

// A right float hugs the right edge, and the text keeps the left one.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 } p { margin: 0; font-size: 16px; line-height: 20px }"
    source += ".fig { float: right; width: 120px; height: 40px }"
    source += "</style>"
    source += "<div class=\"fig\" id=\"f\"></div>"
    source += "<p id=\"t\">first words wrap on the narrowed measure beside the floated box</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let fig = view.layout.constBox(view.boxOfNode(view.elementById("f")))
    Swag.require(fig.rect.y == 0)
    Swag.require(Math.abs(fig.rect.right() - 400) <= 0.5)
    Swag.require(fig.rect.width == 120)

    let first = findItemPos(view, view.boxOfNode(view.elementById("t")), "first")
    Swag.require(first.found and first.x < 1 and first.y < 40)
}

// Returns the right edge of the widest visible item of a box, so overflow tests read geometry.
func maxItemRight(view: *HtmlView, box: u32)->f32
{
    var result = 0.0_f32
    for item in view.layout.constBox(box).items where item.visible
    {
        result = Math.max(result, item.x + item.width)
    }

    return result
}

func countTextItems(view: *HtmlView, box: u32)->u64
{
    var result = 0_u64
    for item in view.layout.constBox(box).items where item.kind == .Text
    {
        result += 1
    }

    return result
}

// An unbreakable run wider than its column breaks at a character boundary under
// `overflow-wrap: break-word`, and a later wider layout re-joins the fragments.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)

    var source: String = "<style>body { margin: 0 } p { margin: 0; overflow-wrap: break-word }</style>"
    source += "<p id=\"t\">aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(120, 600)
    view.applyLayout()
    view.rebuild()

    let box = view.boxOfNode(view.elementById("t"))
    Swag.require(view.layout.constBox(box).lines.count >= 2)
    Swag.require(maxItemRight(view, box) <= 120.5)
    Swag.require(countTextItems(view, box) >= 2)

    // The split fragments merge back once the measure is wide enough for the whole run.
    view.resize(800, 600)
    view.applyLayout()
    view.placeDocument()
    Swag.require(view.layout.constBox(box).lines.count == 1)
    Swag.require(countTextItems(view, box) == 1)
}

// CJK text carries no spaces: every character is a break opportunity, and the paragraph stays
// inside its column instead of overflowing it as one run.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 } p { margin: 0; width: 100px }</style>"
    source += "<p id=\"c\">法国是一个位于西欧的国家法国是一个位于西欧的国家</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let box = view.boxOfNode(view.elementById("c"))
    Swag.require(view.layout.constBox(box).lines.count >= 2)
    Swag.require(maxItemRight(view, box) <= 100.5)

    // `word-break: keep-all` restores the unbreakable run.
    let keep = HtmlView.createText(ref host.root, "<style>body { margin: 0 } p { margin: 0; width: 100px; word-break: keep-all }</style><p id=\"c\">法国是一个位于西欧的国家法国是一个位于西欧的国家</p>")
    keep.resize(400, 300)
    keep.applyLayout()
    keep.rebuild()
    Swag.require(countTextItems(keep, keep.boxOfNode(keep.elementById("c"))) == 1)
}

// `word-break: break-all` fills each line to its edge, splitting the run mid-word.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 } p { margin: 0; width: 120px; word-break: break-all }</style>"
    source += "<p id=\"t\">alpha bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb tail</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let box = view.boxOfNode(view.elementById("t"))
    Swag.require(view.layout.constBox(box).lines.count >= 2)
    Swag.require(maxItemRight(view, box) <= 120.5)
}

// `<wbr>` marks a soft break opportunity, and `&shy;` breaks with a visible hyphen only where
// the break was taken.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)

    var source: String = "<style>body { margin: 0 } p { margin: 0; width: 140px; font-size: 16px }</style>"
    source += "<p id=\"w\">aaaaaaaaaa<wbr>bbbbbbbbbb</p>"
    source += "<p id=\"s\">cccccccccc&shy;dddddddddd</p>"
    source += "<p id=\"n\">eeeeeeeeee&shy;ff</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(400, 300)
    view.applyLayout()
    view.rebuild()

    let broken = view.boxOfNode(view.elementById("w"))
    let first  = findItemPos(view, broken, "aaaaaaaaaa")
    let second = findItemPos(view, broken, "bbbbbbbbbb")
    Swag.require(first.found and second.found)
    Swag.require(second.y > first.y)

    // The soft hyphen leaves the run, breaks it, and the head fragment draws its hyphen.
    let hyphenated = view.boxOfNode(view.elementById("s"))
    Swag.require(view.layout.constBox(hyphenated).lines.count == 2)
    var sawHyphen: bool
    for item in view.layout.constBox(hyphenated).items where item.kind == .Text and view.layout.inlineText(item) == "cccccccccc"
    {
        sawHyphen = item.hyphenAtBreak
        break
    }

    Swag.require(sawHyphen)

    // A soft hyphen where no break is needed draws nothing and the line stays whole.
    let whole = view.boxOfNode(view.elementById("n"))
    Swag.require(view.layout.constBox(whole).lines.count == 1)
    for item in view.layout.constBox(whole).items
    {
        Swag.require(not item.hyphenAtBreak)
    }
}

// The `font` shorthand expands into its longhands, including the `/line-height` form, and
// `word-spacing` widens each space of the line.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 400)

    var source: String = "<style>#f { font: italic 700 20px/2 monospace } #ws { word-spacing: 10px }</style>"
    source += "<p id=\"f\">styled</p>"
    source += "<p id=\"ws\">a b</p>"
    source += "<p id=\"nb\">a b</p>"

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 400)
    view.applyLayout()
    view.rebuild()

    let styled = view.layout.styleOfNode(view.elementById("f"))
    Swag.require(styled.italic)
    Swag.require(styled.fontWeight == 700)
    Swag.require(styled.fontSize == 20)
    Swag.require(styled.lineHeight.kind == .Percent and styled.lineHeight.value == 2)
    Swag.require(styled.fontFamily == .Mono)

    var spaced, plain: f32
    for item in view.layout.constBox(view.boxOfNode(view.elementById("ws"))).items where item.kind == .Space
    {
        spaced = item.width
    }

    for item in view.layout.constBox(view.boxOfNode(view.elementById("nb"))).items where item.kind == .Space
    {
        plain = item.width
    }

    Swag.require(plain > 0)
    Swag.require(Math.abs(spaced - plain - 10) <= 0.01)
}

// Reports whether a parsed color lands within a small tolerance of an expected paint, which is
// what a conversion through another color space can promise.
func closeColor(value: HtmlColorValue, argb: u32, tolerance = 3_s32)->bool
{
    if not value.matched
    {
        return false
    }

    let expected = Pixel.Color.fromArgb(argb)
    let dr       = Math.abs(cast(s32, value.color.r) - cast(s32, expected.r))
    let dg       = Math.abs(cast(s32, value.color.g) - cast(s32, expected.g))
    let db       = Math.abs(cast(s32, value.color.b) - cast(s32, expected.b))
    let da       = Math.abs(cast(s32, value.color.a) - cast(s32, expected.a))
    return dr <= tolerance and dg <= tolerance and db <= tolerance and da <= tolerance
}

// The modern color notations convert to sRGB: the OK family, the Lab family, `hwb()`, the
// `color()` function, and hue units other than degrees.
#test
{
    Swag.require(closeColor(htmlParseColor("oklch(0.62796 0.25768 29.234)"), 0xFFFF0000))
    Swag.require(closeColor(htmlParseColor("oklab(0.62796 0.22486 0.12585)"), 0xFFFF0000))
    Swag.require(closeColor(htmlParseColor("oklch(100% 0 0)"), 0xFFFFFFFF))
    Swag.require(closeColor(htmlParseColor("lab(54.29 80.805 69.891)"), 0xFFFF0000))
    Swag.require(closeColor(htmlParseColor("lch(54.29 106.84 40.858)"), 0xFFFF0000))
    Swag.require(closeColor(htmlParseColor("hwb(120 0% 0%)"), 0xFF00FF00))
    Swag.require(closeColor(htmlParseColor("hwb(0 100% 0%)"), 0xFFFFFFFF))
    Swag.require(closeColor(htmlParseColor("hwb(0 40% 60%)"), 0xFF666666))
    Swag.require(closeColor(htmlParseColor("color(srgb 1 0 0)"), 0xFFFF0000))
    Swag.require(closeColor(htmlParseColor("color(srgb-linear 1 0 0)"), 0xFFFF0000))
    Swag.require(closeColor(htmlParseColor("color(display-p3 1 0 0)"), 0xFFFF0000, 12))
    Swag.require(closeColor(htmlParseColor("hsl(0.5turn 100% 50%)"), 0xFF00FFFF))
    Swag.require(closeColor(htmlParseColor("hsl(3.14159rad 100% 50%)"), 0xFF00FFFF))

    // Alpha rides behind the slash whatever the notation.
    let translucent = htmlParseColor("oklch(0.62796 0.25768 29.234 / 50%)")
    Swag.require(translucent.matched and Math.abs(cast(s32, translucent.color.a) - 128) <= 1)

    // An out-of-gamut color clamps to the gamut edge instead of wrapping.
    let vivid = htmlParseColor("oklch(0.9 0.37 145)")
    Swag.require(vivid.matched and vivid.color.g == 255)

    // An unknown color space is refused, so the cascade keeps its previous value.
    Swag.require(not htmlParseColor("color(rec2020 1 0 0)").matched)
}

// The full `an+b` grammar matches, and the `-of-type` selectors count within their type.
#test
{
    var source: String = "<style>"
    source += "li { color: #000000 }"
    source += "li:nth-child(3n) { color: #ff0000 }"
    source += "li:nth-child(-n+2) { font-weight: 700 }"
    source += "p:nth-of-type(2) { color: #00ff00 }"
    source += "span:first-of-type { color: #0000ff }"
    source += "</style>"
    source += "<ul><li>1</li><li>2</li><li>3</li><li>4</li><li>5</li><li>6</li></ul>"
    source += "<div><p>one</p><span>s1</span><p>two</p><span>s2</span></div>"

    var host: Testing.HeadlessHost
    host.setup(600, 400)

    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(600, 400)
    view.applyLayout()
    view.rebuild()

    let red   = Pixel.Color.fromArgb(0xFFFF0000)
    let black = Pixel.Color.fromArgb(0xFF000000)
    for wanted in 6_u32
    {
        let item  = findNthTag(ref view.document, .Li, wanted + 1)
        let style = view.layout.styleOfNode(item)
        Swag.require(style.color == ((wanted + 1) % 3 == 0 ? red : black))
        Swag.require(style.fontWeight == (wanted < 2 ? 700 : 400))
    }

    Swag.require(view.layout.styleOfNode(findNthTag(ref view.document, .P, 1)).color != Pixel.Color.fromArgb(0xFF00FF00))
    Swag.require(view.layout.styleOfNode(findNthTag(ref view.document, .P, 2)).color == Pixel.Color.fromArgb(0xFF00FF00))
    Swag.require(view.layout.styleOfNode(findNthTag(ref view.document, .Span, 1)).color == Pixel.Color.fromArgb(0xFF0000FF))
    Swag.require(view.layout.styleOfNode(findNthTag(ref view.document, .Span, 2)).color != Pixel.Color.fromArgb(0xFF0000FF))
}

// Returns the canvas rectangle of the first inline item drawn with `text`.
func findItemRect(view: *HtmlView, text: string)->Math.Rectangle
{
    for boxIndex in view.layout.boxes.count
    {
        let box = view.layout.constBox(cast(u32, boxIndex))
        for itemIndex in box.items.count
        {
            let item = ref box.items[itemIndex]
            if view.layout.inlineText(item) == text
            {
                return Math.Rectangle{item.x, item.y, item.width, item.ascent + item.descent}
            }
        }
    }

    return {}
}

// Select-all covers the whole document, extraction keeps the reading order, and the clipboard
// receives exactly what the reader sees.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)

    let view = HtmlView.createText(ref host.root, "<p>alpha beta</p><p>gamma delta</p>")
    view.resize(640, 480)
    view.applyLayout()
    view.rebuild()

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

// A mouse drag selects what it crosses, and a double click takes the word under the pointer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)

    let view = HtmlView.createText(ref host.root, "<p>alpha beta gamma</p>")
    view.resize(640, 480)
    view.applyLayout()
    view.rebuild()

    let alpha = findItemRect(view, "alpha")
    let gamma = findItemRect(view, "gamma")
    Swag.require(alpha.width > 0 and gamma.width > 0)

    let dragFrom = view.canvas.localToSurface(Math.Point{alpha.x + 1, alpha.vertCenter()})
    let dragTo   = view.canvas.localToSurface(Math.Point{gamma.right() - 1, gamma.vertCenter()})
    host.drag(dragFrom, dragTo)
    Swag.require(view.selectedText() == "alpha beta gamma")

    host.doubleClick(view.canvas.localToSurface(Math.Point{alpha.horzCenter(), alpha.vertCenter()}))
    Swag.require(view.selectedText() == "alpha")
}

// The context menu reaches the same selection commands the keyboard binds.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)

    let view = HtmlView.createText(ref host.root, "<p>menu content</p>")
    view.resize(640, 480)
    view.applyLayout()
    view.rebuild()

    host.clickPopupMenuItemWhenShown(HtmlView.CtxSelectAll)
    view.showContextMenu({50, 50})
    host.pump()
    Swag.require(view.selectedText() == "menu content")

    host.clickPopupMenuItemWhenShown(HtmlView.CtxCopy)
    view.showContextMenu({50, 50})
    host.pump()
    Swag.require(Clipboard.getString() == "menu content")
}

// A host can consume a link before local navigation, or explicitly retain the default behavior.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 200)
    let view = HtmlView.createText(ref host.root,
                                   "<a href=\"#destination\">Continue</a><div style=\"height:600px\"></div><h2 id=\"destination\">Arrival</h2>")
    view.resize(360, 200)
    view.applyLayout()
    view.rebuild()
    discard host.render(view)

    var seen: String
    view.linkHandler = func|seen = ref seen|(_, url)->bool
    {
        deref seen = url
        return true
    }

    let hit = findVisibleLink(view, "#destination")
    Swag.require(hit.found)
    host.click(hit.point)
    Swag.require(seen == "#destination" and view.scroll.scrollPosition().y == 0)

    view.linkHandler = func(_, _)->bool => false
    host.click(hit.point)
    Swag.require(view.scroll.scrollPosition().y > 0)
}

// A page says what it is in its head: its title, its language and its description, as written.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    const Source = """<html lang="fr"><head><title>
  Journal de bord </title><meta name="Description" content=" Notes de voyage "></head>
<body><title>Not the page title</title><p>Text</p></body></html>"""
    let view  = HtmlView.createText(ref host.root, Source)
    let facts = view.documentFacts()
    Swag.require(facts.title == "Journal de bord" and facts.language == "fr", facts.title)
    Swag.require(facts.description == "Notes de voyage", facts.description)

    let bare = HtmlView.createText(ref host.root, "<p>No head</p>").documentFacts()
    Swag.require(bare.title.isEmpty() and bare.language.isEmpty() and bare.description.isEmpty())
}

// A list names its marker with `type` and its first number with `start`; a bulleted list changes
// its bullet with its depth.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    const Source = """<ol type="a" start="5"><li id="a">x<ul><li id="b">y<ol type="I"><li id="c">z</li></ol></li></ul></li><li id="d">w</li></ol>
<ul><li id="e">p<ul><li id="f">q<ul><li id="g">r</li></ul></li></ul></li></ul>"""
    let view = HtmlView.createText(ref host.root, Source)

    func marker(view: *HtmlView, id: string)->String
    {
        return view.layout.constBox(view.boxOfNode(view.elementById(id))).marker
    }

    Swag.require(marker(view, "a") == "e.", marker(view, "a"))
    Swag.require(marker(view, "d") == "f.", marker(view, "d"))
    Swag.require(marker(view, "b") == "◦", marker(view, "b"))
    Swag.require(marker(view, "c") == "I.", marker(view, "c"))
    Swag.require(marker(view, "e") == "•" and marker(view, "f") == "◦" and marker(view, "g") == "▪")
}

// A disclosure triangle stands inside its summary: the text of the first line starts after it,
// and the summary's content edge stays on the page margin.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)
    let view = HtmlView.createText(ref host.root, "<details><summary id=\"s\">Title</summary><p>Body</p></details><p id=\"p\">Plain</p>")
    view.resize(400, 200)
    view.applyLayout()
    view.rebuild()

    let summary = view.layout.constBox(view.boxOfNode(view.elementById("s")))
    let plain   = view.layout.constBox(view.boxOfNode(view.elementById("p")))
    Swag.require(summary.rect.x >= plain.rect.x, "the triangle is not outside the summary")
    Swag.require(summary.items[0].x > plain.items[0].x + 4, "the first line starts after the triangle")
}

// A linear gradient runs from its first color to its last across the box, along the named side.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 100)
    const Source = "<style>body { margin: 0; background: #ffffff } #g { width: 100px; height: 20px; background: linear-gradient(to right, #ff0000, #0000ff) } #v { width: 100px; height: 20px; background: linear-gradient(180deg, #000000 0%, #000000 50%, #ffffff 50%, #ffffff 100%) }</style><div id=\"g\"></div><div id=\"v\"></div>"
    let view = HtmlView.createText(ref host.root, Source)
    view.resize(200, 100)
    view.applyLayout()
    view.rebuild()

    let image = host.renderSettled(view)
    let left  = image.pixelColor(3, 10)
    let right = image.pixelColor(96, 10)
    Swag.require(((left.argb >> 16) & 0xFF) > 200 and (left.argb & 0xFF) < 40, "the left end is red")
    Swag.require(((right.argb >> 16) & 0xFF) < 40 and (right.argb & 0xFF) > 200, "the right end is blue")
    Swag.require(image.pixelColor(50, 24).argb == 0xFF000000, "the first half stops are hard")
    Swag.require(image.pixelColor(50, 36).argb == 0xFFFFFFFF, "the second half stops are hard")
}

// A box's opacity dims its own text once, not twice.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 60)
    const Source = "<style>body { margin: 0; background: #000000; color: #ffffff } p { margin: 0; font-size: 40px; font-weight: 900; opacity: .5 }</style><p>MMMM</p>"
    let view = HtmlView.createText(ref host.root, Source)
    view.resize(200, 60)
    view.applyLayout()
    view.rebuild()

    let image     = host.renderSettled(view)
    var brightest = 0_u32
    for y in 60
    {
        for x in 200
        {
            brightest = Math.max(brightest, image.pixelColor(x, y).argb & 0xFF)
        }
    }

    Swag.require(brightest >= 110 and brightest <= 145, "half opacity gives half the white")
}

// A form control has a face: a text field shows its value, a list shows only its chosen entry,
// a hidden field shows nothing, and a button is a bordered box.
#test
{
    var host: Testing.HeadlessHost
    host.setup(500, 200)
    const Source = "<p><input id=\"t\" type=\"text\" value=\"typed\" size=\"10\"><input type=\"hidden\" value=\"secret\"><select><option>First</option><option selected>Chosen</option><option>Third</option></select><button id=\"b\">Go</button></p>"
    let view = HtmlView.createText(ref host.root, Source)
    view.resize(500, 200)
    view.applyLayout()
    view.rebuild()

    Swag.require(view.searchMatchCount("secret") == 0, "a hidden field shows nothing")
    Swag.require(view.searchMatchCount("Chosen") == 1, "the list shows its chosen entry")
    Swag.require(view.searchMatchCount("First") == 0 and view.searchMatchCount("Third") == 0, "the list hides the others")

    let field  = view.layout.constBox(view.boxOfNode(view.elementById("t")))
    let button = view.layout.constBox(view.boxOfNode(view.elementById("b")))
    Swag.require(field.items.count > 0, "the field shows its value")
    Swag.require(field.rect.width >= 80, "the field is as wide as its size asks")
    Swag.require(button.rect.width > 20 and button.rect.height > 14, "the button is a box around its label")
}
