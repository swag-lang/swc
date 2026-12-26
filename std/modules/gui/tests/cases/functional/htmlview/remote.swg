#global private

using Core, Pixel

// Stands in for the URL resolution of a host, for the references these cases write. Only web
// addresses come out of it: anything else is refused.
func resolveWebReference(base: string, reference: string)->String
{
    if Utf8.startsWith(reference, "http://")
    {
        return String.from(reference)
    }

    if Utf8.contains(reference, ':'_u8)
    {
        return {}
    }

    let authority = Utf8.indexOf(base, "://") + 3
    let slash     = Utf8.indexOf(base, '/', authority)
    var result    = String.from(base[until reference[0] == '/' ? slash : Utf8.lastIndexOf(base, '/') + 1])
    result += reference
    return result
}

// What the view asked its host for, in order.
struct RequestLog
{
    urls:  Array!{String}
    kinds: Array!{HtmlResourceKind}
}

func openRemotePage(host: *Testing.HeadlessHost, log: *RequestLog, source: string, progressive = false)->*HtmlView
{
    host.setup(200, 200)
    let view = HtmlView.createText(ref host.root, "", progressive: progressive)
    view.resize(200, 200)
    view.applyLayout()
    view.sigResourceRequested += func|log|(_, url, kind)
    {
        log.urls.add(String.from(url))
        log.kinds.add(kind)
    }

    Swag.require(view.setRemoteText(source, "http://site.test/dir/page.html", ref resolveWebReference))
    return view
}

func elementRect(view: *HtmlView, id: string)->Math.Rectangle => view.layout.constBox(view.boxOfNode(view.elementById(id))).rect

func blankPng(width, height: s32)->Array!{u8}
{
    let image = Image.create(width, height, .RGBA8)
    return expect Png.encodeToBytes(image)
}

func supplyText(view: *HtmlView, url: string, text: string)
{
    view.provideResource(url, cast([..] const u8, text))
}

// Sheets and pictures are asked for by absolute URL, and laid out when they arrive.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let view = openRemotePage(ref host, ref log, """

        <body style='margin: 0'><link rel=stylesheet href=style.css>
        <div id=box></div><img id=picture src='/art/red.png'>

        """)

    view.pumpResources()
    Swag.require(log.urls.count == 2 and view.pendingResourceCount() == 2)
    Swag.require(log.urls[0] == "http://site.test/dir/style.css" and log.kinds[0] == .StyleSheet)
    Swag.require(log.urls[1] == "http://site.test/art/red.png" and log.kinds[1] == .Image)

    // A sheet's own references start from the sheet, and are asked for once.
    supplyText(view, log.urls[0].toString(), "@import 'css/more.css'; #box { width: 50px; height: 20px }")
    view.pumpResources()
    Swag.require(log.urls.count == 3 and log.urls[2] == "http://site.test/dir/css/more.css")
    supplyText(view, log.urls[2].toString(), "#box { background: url(bg.png) }")
    view.pumpResources()
    Swag.require(elementRect(view, "box").width == 50 and elementRect(view, "box").height == 20)

    let picture = blankPng(30, 10)
    view.provideResource(log.urls[1].toString(), picture.toSlice())
    view.pumpResources()
    Swag.require(elementRect(view, "picture").width == 30 and elementRect(view, "picture").height == 10)

    // Painting asks for the background the sheet named.
    discard host.render(view)
    Swag.require(view.resourceTimer != null)
    host.tickTimer(view.resourceTimer)
    Swag.require(log.urls[log.urls.count - 1] == "http://site.test/dir/css/bg.png")
    Swag.require(view.pendingResourceCount() == 1)
    view.refuseResource(log.urls[log.urls.count - 1].toString())
    Swag.require(view.pendingResourceCount() == 0)
}

// The references of a redirected sheet start from where it was found.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let view = openRemotePage(ref host, ref log, "<link rel=stylesheet href=style.css>")
    view.pumpResources()
    let sheet = "@import 'more.css';"
    view.provideResource(log.urls[0].toString(), cast([..] const u8, sheet), "http://cdn.test/v2/style.css")
    view.pumpResources()
    Swag.require(log.urls.count == 2 and log.urls[1] == "http://cdn.test/v2/more.css")
}

// A received page is read with the label of its transport, then with what it declares.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)
    let view = HtmlView.createText(ref host.root, "")

    func text(view: *HtmlView, bytes: [..] const u8, charset: string)->String
    {
        Swag.require(view.setRemotePage(bytes, "http://site.test/", ref resolveWebReference, charset))
        return view.document.attribute(view.elementById("p"), "title")
    }

    var latin: Array!{u8}
    latin.add(cast([..] const u8, "<p id=p title="))
    latin.add(0xE9_u8)
    latin.add('>')
    Swag.require(text(view, latin.toSlice(), "") == "é" and view.encoding == .Windows1252)
    Swag.require(text(view, latin.toSlice(), "ISO-8859-1") == "é")
    let utf = "<meta charset=windows-1252><p id=p title=é>"
    Swag.require(text(view, cast([..] const u8, utf), "") == "Ã©")
    Swag.require(text(view, cast([..] const u8, utf), "utf-8") == "é")
    Swag.require(not view.setRemotePage(latin.toSlice(), "page.html", ref resolveWebReference))
}

// A sheet is read with the label of its transport, or with its own `@charset` rule.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let view = openRemotePage(ref host, ref log, "<link rel=stylesheet href=a.css><link rel=stylesheet href=b.css>")
    view.pumpResources()
    let first  = "@charset \"utf-8\"; a { x: 1 }"
    let second = "@charset \"windows-1252\"; a { x: 1 }"
    Swag.require(htmlSheetCharset(cast([..] const u8, first)) == "utf-8")
    let decided = htmlResourceEncoding(cast([..] const u8, second), "", htmlSheetCharset(cast([..] const u8, second)))
    Swag.require(decided.encoding == .Windows1252 and decided.source == .Declaration)
    let transport = htmlResourceEncoding(cast([..] const u8, second), "utf-8", "windows-1252")
    Swag.require(transport.encoding == .Utf8)
}

// A remote page reads nothing from disk, whatever it writes.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let file = #curlocation.fileName
    let view = openRemotePage(ref host, ref log, Format.toString("""

        <link rel=stylesheet href='file://%'><img src='file://%'><a id=go href='javascript:alert(1)'>go</a>

        """, file, file).toString())

    view.pumpResources()
    Swag.require(log.urls.isEmpty())
    Swag.require(view.localLinkFile("/etc/hosts").isEmpty())
    Swag.require(not view.followLink("/etc/hosts"))
    Swag.require(not view.setRemoteText("<p>x</p>", "/etc/", ref resolveWebReference))
}

// The first base address of a page moves what its references start from.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let view = openRemotePage(ref host, ref log, "<head><base href='http://cdn.test/assets/'></head><img src=a.png>")
    view.pumpResources()
    Swag.require(log.urls.count == 1 and log.urls[0] == "http://cdn.test/assets/a.png")
}

// A link reaches the host as an absolute URL; a fragment of the page stays in the view.
#test
{
    var host:      Testing.HeadlessHost
    var log:       RequestLog
    let view = openRemotePage(ref host, ref log, "<a href='other.html'>x</a><h1 id=end>end</h1>")
    var activated: String
    view.sigLinkActivated += func|activated = ref activated|(_, url)
    {
        deref activated = String.from(url)
    }

    view.followActivation("other.html")
    Swag.require(activated == "http://site.test/dir/other.html")
    activated.clear()
    view.followActivation("page.html#end")
    Swag.require(activated.isEmpty())
    view.followActivation("#end")
    Swag.require(activated.isEmpty())
}

// A timer announces the requests, and an answer for a page that was replaced is ignored.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let view = openRemotePage(ref host, ref log, "<img id=picture src=a.png>")
    Swag.require(view.resourceTimer != null and log.urls.isEmpty())
    host.tickTimer(view.resourceTimer)
    Swag.require(log.urls.count == 1)

    view.setText("<img src=a.png>")
    let picture = blankPng(4, 4)
    view.provideResource(log.urls[0].toString(), picture.toSlice())
    Swag.require(view.pendingResourceCount() == 0 and view.resourceTimer == null)
    view.pumpResources()
    Swag.require(log.urls.count == 1)
}

// A host can answer inside the signal, and a large page is laid out on a worker with its resources.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    var source = String.from("<body style='margin: 0'><link rel=stylesheet href=style.css><div id=box></div>")
    for 20_000
    {
        source += "<p>filler text</p>"
    }

    host.setup(200, 200)
    let view = HtmlView.createText(ref host.root, "", progressive: true)
    view.resize(200, 200)
    view.applyLayout()
    view.sigResourceRequested += func(wnd, url, _)
    {
        supplyText(cast(*HtmlView, wnd), url, "#box { width: 77px; height: 5px }")
    }

    Swag.require(view.setRemoteText(source.toString(), "http://site.test/dir/page.html", ref resolveWebReference))
    completeHtmlDocument(ref host, view)
    view.pumpResources()
    completeHtmlDocument(ref host, view)
    view.pumpResources()
    completeHtmlDocument(ref host, view)
    Swag.require(elementRect(view, "box").width == 77)
    Swag.require(view.pendingResourceCount() == 0)
}

// A supplied vector picture is drawn like any other.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let view = openRemotePage(ref host, ref log, "<body style='margin: 0'><img id=picture src=a.svg>")
    view.pumpResources()
    supplyText(view, log.urls[0].toString(), "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='12'><rect width='24' height='12' fill='#ff0000'/></svg>")
    view.pumpResources()
    Swag.require(elementRect(view, "picture").width == 24 and elementRect(view, "picture").height == 12)
    let image = host.render(view)
    Swag.require(image.pixelColor(12, 6).r > 200 and image.pixelColor(12, 6).g < 60)
}

// Past the budgets a resource is refused rather than kept.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let view = openRemotePage(ref host, ref log, "<img src=big.png>")
    view.pumpResources()
    var big: Array!{u8}
    big.resize(HtmlResourceSizeLimit + 1)
    view.provideResource(log.urls[0].toString(), big.toSlice())
    Swag.require(view.pendingResourceCount() == 0 and not view.resources.arrived)
}

// A face a sheet declares is asked for once a style names it, and measures the text once supplied.
#test
{
    var host: Testing.HeadlessHost
    var log:  RequestLog
    let view = openRemotePage(ref host, ref log, """

        <style>@font-face { font-family: Blocks; src: url(blocks.ttf) }
        @font-face { font-family: Unused; src: url(unused.ttf) }
        p { font: 10px Blocks }</style><p id=text>ABCD</p>

        """)

    view.pumpResources()
    Swag.require(log.urls.count == 1 and log.kinds[0] == .Font)
    Swag.require(log.urls[0] == "http://site.test/dir/blocks.ttf")

    let bytes = expect File.readAllBytes(guiTestFixturePath("html-blocks.ttf"))
    view.provideResource(log.urls[0].toString(), bytes.toSlice())
    view.pumpResources()

    var width: f32
    for item in view.layout.constBox(view.boxOfNode(view.elementById("text"))).items where item.kind == .Text
    {
        width += item.width
    }

    Swag.require(width == 40)
}
