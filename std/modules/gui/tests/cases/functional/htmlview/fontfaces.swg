#global private

using Core, Pixel

// Every letter of the regular fixture is one em wide and every letter of the bold one half an em,
// so the width of a run tells which file drew it.
private func fontFaceWidth(view: *HtmlView, id: string)->f32
{
    let node = view.elementById(id)
    let box  = view.layout.constBox(view.boxOfNode(node))
    var width: f32
    for item in box.items where item.kind == .Text
    {
        width += item.width
    }

    return width
}

private func openFontPage(host: *Testing.HeadlessHost, file, root: string)->*HtmlView
{
    host.setup(640, 400)
    let view = HtmlView.createFile(ref host.root, file, localResourceRoot: root)
    view.resize(640, 400)
    view.applyLayout()
    view.rebuild()
    return view
}

// A linked sheet names its fonts and pictures from its own folder. Weight picks the file, a family
// without the wanted style is slanted, and a run outside the family keeps the document's face.
#test
{
    let root   = Testing.tempFilePath("html font faces-", "")
    let pages  = Path.combine(root, "pages")
    let styles = Path.combine(root, "styles")
    let fonts  = Path.combine(styles, "my fonts")
    expect Directory.create(pages, recurse: true)
    expect Directory.create(fonts, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)

    expect File.writeAllBytes(Path.combine(fonts, "regular.ttf"), (expect File.readAllBytes(guiTestFixturePath("html-blocks.ttf"))).toSlice())
    expect File.writeAllBytes(Path.combine(fonts, "bold.woff"), (expect File.readAllBytes(guiTestFixturePath("html-blocks-bold.woff"))).toSlice())
    expect File.writeAllText(Path.combine(fonts, "damaged.ttf"), "not a font")
    expect File.writeAllText(Path.combine(styles, "tile.svg"), "<svg xmlns='http://www.w3.org/2000/svg' width='8' height='8'><rect width='8' height='8' fill='#00c000'/></svg>")
    expect File.writeAllText(Path.combine(styles, "main.css"), """

        @font-face { font-family: "Blocks"; src: url(missing.eot); src: url("my%20fonts/regular.woff2") format("woff2"),
        url('my%20fonts/damaged.ttf'), url('my%20fonts/regular.ttf?v=2#iefix') format('truetype') }
        @font-face { font-family: Blocks; font-weight: bold; src: url("my fonts/bold.woff") format("woff") }
        @font-face { font-family: Broken; src: url("my%20fonts/damaged.ttf") }
        @font-face { font-family: Outside; src: url("../../outside.ttf") }
        @media print { @font-face { font-family: Paper; src: url("my%20fonts/regular.ttf") } }
        body  { font: 20px blocks, serif }
        #bold { font-weight: 600 }
        #slanted { font-style: italic }
        #code { font-family: monospace }
        #broken { font-family: Broken, Blocks }
        #paper, #outside { font-family: Paper, Outside, monospace }
        #picture { width: 40px; height: 40px; background-image: url(tile.svg) }

        """)
    let page = Path.combine(pages, "page.html")
    expect File.writeAllText(page, """

        <link rel="stylesheet" href="../styles/main.css">
        <p id="regular">ABCD</p><p id="bold">ABCD</p><p id="slanted">ABCD</p><p id="code">ABCD</p>
        <p id="broken">ABCD</p><p id="paper">ABCD</p><p id="outside">ABCD</p><div id="picture"></div>

        """)

    let resourceRoots: [2] string = ["", root]
    for resourceRoot in resourceRoots
    {
        var host: Testing.HeadlessHost
        let view = openFontPage(ref host, page, resourceRoot)
        Swag.require(fontFaceWidth(view, "regular") == 80 and fontFaceWidth(view, "bold") == 40)
        Swag.require(fontFaceWidth(view, "slanted") == 80 and fontFaceWidth(view, "broken") == 80)
        let slanted = view.layout.styleOfNode(view.elementById("slanted")).authorFace
        Swag.require(slanted.italic and not slanted.bold)

        let mono = fontFaceWidth(view, "code")
        Swag.require(mono != 80 and
                     mono == fontFaceWidth(view, "paper") and
                     mono == fontFaceWidth(view, "outside"))

        let image   = host.render(view)
        let picture = view.layout.constBox(view.boxOfNode(view.elementById("picture"))).rect
        Swag.require(image.pixelColor(cast(s32, picture.x) + 20, cast(s32, picture.y) + 20).argb == 0xFF00C000)
    }
}

// A page alone in memory still draws the fonts it embeds.
#test
{
    let bytes  = expect File.readAllBytes(guiTestFixturePath("html-blocks.ttf"))
    let source = Format.toString("""

        <style>@font-face { font-family: Embedded; font-weight: 100 900; src: url(data:font/ttf;base64,%) }
        p { font: 10px Embedded }</style><p id="light">ABCD</p><p id="heavy" style="font-weight: 800">ABCD</p>
        <p id="sized" style="font-size: 30px">AB</p>

        """, Base64.encode(bytes.toSlice()))
    var host: Testing.HeadlessHost
    let view   = openHeadlessHtmlView(ref host, source.toString(), 400, 200)
    Swag.require(fontFaceWidth(view, "light") == 40 and fontFaceWidth(view, "sized") == 60)
    Swag.require(view.layout.styleOfNode(view.elementById("heavy")).authorFace.bold)
}

// The order CSS gives the weights of a family, and the file a split family spells words with.
#test
{
    var faces: HtmlFontFaces
    let regular = guiTestFixturePath("html-blocks.ttf")
    let bold    = guiTestFixturePath("html-blocks-bold.woff")
    let origin  = HtmlStyleSource{directory: unwrap Path.directoryName(unwrap Path.directoryName(regular))}
    func rule(descriptors, file: string)->String =>
        Format.toString("font-family: F; %; src: url(%/%)", descriptors, String.toLower((Path.extension(file) orelse "")[1 to]), Path.fileName(file))

    faces.add(rule("font-weight: 300; unicode-range: U+0400-04FF, U+1??", bold).toString(), HtmlNoNode, origin)
    faces.add(rule("font-weight: 300; unicode-range: u+0??, U+2000-206F", regular).toString(), HtmlNoNode, origin)
    faces.add(rule("font-weight: 700", bold).toString(), HtmlNoNode, origin)
    Swag.require(faces.faces.count == 3 and faces.familyIndex("f") == 0 and faces.familyIndex("g") == HtmlNoNode)

    let light = faces.faces[1].typeFace orelse faces.choose(0, 300, false).typeFace
    let heavy = faces.choose(0, 700, false)
    Swag.require(light != null and light != heavy.typeFace and not heavy.bold)
    Swag.require(faces.choose(0, 400, false).typeFace == light)
    Swag.require(faces.choose(0, 500, false).typeFace == light)
    Swag.require(faces.choose(0, 600, false).typeFace == heavy.typeFace)
    Swag.require(faces.choose(0, 900, true).italic)
}

// A sheet of endless or malformed rules stays bounded and leaves the text readable.
#test
{
    var source: String = "<style>@font-face { src: url(a.ttf) } @font-face { font-family: X } @font-face { font-family: ; src: } "
    for index in 2000
    {
        source += Format.toString("@font-face { font-family: F%; src: url(data:font/ttf;base64,AAAA), url(x) } ", index)
    }

    source += "p { font: 20px F1, F1999, monospace } @font-face { font-family</style><p id='text'>ABCD</p>"
    var host: Testing.HeadlessHost
    let view = openHeadlessHtmlView(ref host, source.toString(), 400, 200)
    Swag.require(view.styles.sheet.fonts.faces.count == 256 and view.styles.sheet.fonts.attempts <= 128)
    Swag.require(view.layout.styleOfNode(view.elementById("text")).fontFamily == .Mono)
}
