#global private

using Core

// A base parsed after a streaming rebuild refreshes sheets, images and file links together.
#test
{
    let root  = Testing.tempFilePath("html-base-", "")
    let pages = Path.combine(root, "chapters/one")
    let css   = Path.combine(root, "styles")
    expect Directory.create(pages, recurse: true)
    expect Directory.create(css, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)

    let file   = Path.combine(pages, "chapter.html")
    var source = String.from("<head><link rel=stylesheet href=styles/page.css><!--")
    for _ in 64 * 1024
    {
        source += " "
    }

    source += """

        -->
        <base target="_blank">
        <base href="../../?edition=2#toc">
        <base href="unused/">
        </head>
        <body><div id="card">Heading</div><img id="picture" src="mark.svg"><a id="continue" style="display:block" href="next.html#target">Continue</a></body>

        """
    expect File.writeAllText(file, source.toString())
    expect File.writeAllText(Path.combine(css, "page.css"), "@import 'card.css';")
    expect File.writeAllText(Path.combine(css, "card.css"), "#card { width: 91px }")
    expect File.writeAllText(Path.combine(root, "mark.svg"), "<svg width='18' height='12'><rect width='18' height='12' fill='blue'/></svg>")
    let next = Path.combine(root, "next.html")
    expect File.writeAllText(next, "<div id='target'>Next chapter</div>")

    var host: Testing.HeadlessHost
    host.setup(520, 270)
    let view = HtmlView.createFile(ref host.root, file, localResourceRoot: root)
    Swag.require(view.isLoading() and view.styles.parsedStyleNodes.count == 1)
    Swag.require(Path.equals(view.images.basePath.toString(), pages))
    while view.isLoading()
    {
        view.streamStep()
    }

    view.resize(520, 270)
    view.applyLayout()
    view.rebuild()
    discard host.render(view)

    Swag.require(Path.equals(view.images.basePath.toString(), root))
    let card = view.layout.constBox(view.boxOfNode(view.elementById("card")))
    Swag.require(card.content.width == 91)
    let picture = view.layout.constBox(view.boxOfNode(view.elementById("picture")))
    Swag.require(picture.rect.width == 18 and picture.rect.height == 12)
    let parseCount = view.styles.sheet.parseCount
    view.rebuild()
    Swag.require(view.styles.sheet.parseCount == parseCount)

    let link = view.layout.constBox(view.boxOfNode(view.elementById("continue")))
    let at   = Math.Point{link.rect.x + 8, link.rect.y + 8}
    Swag.require(view.linkAt(view.painter().nodeAt(at)) == "next.html#target")
    host.click(view.canvas.localToSurface(at))
    Swag.require(view.elementById("target") != HtmlNoNode and Path.equals(view.fileName.toString(), next))
}

// Rejected and empty first base values keep the document directory and existing resource root.
#test
{
    let scratch   = Testing.tempFilePath("html-base-root-", "")
    let root      = Path.combine(scratch, "publication")
    let base      = Path.combine(root, "chapters")
    let alternate = Path.combine(root, "other")
    expect Directory.create(base, recurse: true)
    expect Directory.create(alternate, recurse: true)
    defer discard catch Directory.delete(scratch, recurse: true)

    expect File.writeAllText(Path.combine(base, "style.css"), "#marker { width: 78px }")
    expect File.writeAllText(Path.combine(alternate, "style.css"), "#marker { width: 91px }")
    expect File.writeAllText(Path.combine(scratch, "style.css"), "#marker { width: 195px }")
    let cases = ["../../", "https://example.invalid/", "//example.invalid/", ""]
    for href, index in cases
    {
        let file = Path.combine(base, Format.toString("chapter-%.html", index).toString())
        let text = Format.toString("""

            <head><base href="%"><base href="../other/"><link rel="stylesheet" href="style.css"></head>
            <div id="marker">Marker</div>

            """, href)
        expect File.writeAllText(file, text.toString())
        var host: Testing.HeadlessHost
        host.setup(400, 220)
        let view = HtmlView.createFile(ref host.root, file, localResourceRoot: root)
        view.resize(400, 220)
        view.applyLayout()
        view.rebuild()
        let box = view.layout.constBox(view.boxOfNode(view.elementById("marker")))
        Swag.require(box.content.width == 78)
    }
}

#test
{
    let root      = Path.combine(Env.getSpecialDirectory(.Temp), "publication")
    let from      = Path.combine(root, "text")
    let expected  = Path.combine(root, "assets")
    let directory = htmlLocalBaseDirectory(from, "../assets/", root)
    let file      = htmlLocalBaseDirectory(from, "../assets/catalog.html?edition=2#note", root)
    Swag.require(Path.equals(directory.toString(), expected) and Path.equals(file.toString(), expected))
    let parent = htmlLocalBaseDirectory(from, "..", root)
    Swag.require(Path.equals(parent.toString(), root))
}
