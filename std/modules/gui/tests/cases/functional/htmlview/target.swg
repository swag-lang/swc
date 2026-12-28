#global private

using Core, Pixel

// A fragment changes the cascade before the view scrolls to the selected element.
#test
{
    var host: Testing.HeadlessHost
    host.setup(520, 230)
    let view = HtmlView.createText(ref host.root, """

        <style>
        body { margin: 0 }
        dt { background-color: white; height: 24px; scroll-margin-top: 20px }
        dt:target { background-color: #faf3e8; height: 44px }
        dt:is(:target) span { color: #355d75 }
        </style>
        <div style="height:300px"></div>
        <dl>
        <dt id="response"><span id="label">First response</span></dt>
        <dt id="response"><span id="duplicate">Duplicate identifier</span></dt>
        <dt id="other">Second response</dt>
        </dl>
        <div style="height:300px"></div>

        """)
    view.resize(520, 230)
    view.applyLayout()
    view.rebuild()
    let response  = view.elementById("response")
    let label     = view.elementById("label")
    let duplicate = view.document.constNode(view.elementById("duplicate")).parent
    let other     = view.elementById("other")
    let white     = Color.fromRgb(255, 255, 255)
    let highlight = Color.fromRgb(250, 243, 232)
    Swag.require(view.layout.styleOfNode(response).background == white)

    Swag.require(view.navigateToFragment("#response"))
    Swag.require(view.layout.styleOfNode(response).background == highlight)
    Swag.require(view.layout.styleOfNode(duplicate).background == white)
    Swag.require(view.layout.styleOfNode(label).color == Color.fromRgb(53, 93, 117))
    let box = view.layout.constBox(view.boxOfNode(response))
    Swag.require(box.rect.height == 44 and Math.abs(box.rect.y - view.scroll.scrollPosition().y - 20) < 1)

    Swag.require(view.navigateToFragment("#other"))
    Swag.require(view.layout.styleOfNode(response).background == white)
    Swag.require(view.layout.styleOfNode(other).background == highlight)
    Swag.require(view.navigateToFragment("#unknown"))
    Swag.require(view.layout.styleOfNode(other).background == white)
    Swag.require(view.navigateToFragment("#response") and view.navigateToFragment("#"))
    Swag.require(view.scroll.scrollPosition().y == 0 and view.layout.styleOfNode(response).background == white)
}

// A local link can select an element that has not arrived in the new file's first source batch.
#test
{
    let directory = Testing.tempFilePath("html-fragment-", "")
    expect Directory.create(directory)
    defer discard catch Directory.delete(directory, recurse: true)
    let start       = Path.combine(directory, "start.html")
    let destination = Path.combine(directory, "destination.html")
    expect File.writeAllText(start, "<a href='destination.html#late-target'>Continue</a>")
    var source = String.from("<style>div:target { background-color: #faf3e8; scroll-margin-top: 16px }</style><!--")
    for _ in 64 * 1024
    {
        source += " "
    }

    source += """

        -->
        <div style="height:360px"></div>
        <div id="late-target">Fragment in the next batch</div>
        <div style="height:300px"></div>

        """
    expect File.writeAllText(destination, source.toString())

    var host: Testing.HeadlessHost
    host.setup(500, 210)
    let view = HtmlView.createFile(ref host.root, start)
    view.resize(500, 210)
    view.applyLayout()
    view.rebuild()
    view.setFocus()
    host.keyPress(.Tab)
    host.keyPress(.Return)
    Swag.require(Path.equals(view.sourceFileName(), destination) and view.isLoading())
    Swag.require(view.elementById("late-target") == HtmlNoNode)
    view.streamStep()
    let node = view.elementById("late-target")
    Swag.require(node != HtmlNoNode)
    let highlight = Color.fromRgb(250, 243, 232)
    Swag.require(view.layout.styleOfNode(node).background == highlight)
    let box = view.layout.constBox(view.boxOfNode(node))
    Swag.require(Math.abs(box.rect.y - view.scroll.scrollPosition().y - 16) < 1)
    view.rebuild()
    Swag.require(view.layout.styleOfNode(node).background == highlight)
}
