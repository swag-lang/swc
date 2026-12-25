#global private

using Core, Pixel

// The parser's implied document root has the same rem basis as an explicit html element.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 160)
    let view = HtmlView.createText(ref host.root, """

        <style>
        html { font-size: 62.5% }
        body { margin: 0; font-size: 1.6rem }
        #clip { background: #00c000; width: calc(4rem + 20px); height: 6rem;
        clip-path: polygon(0 0, 3rem 0, 3rem 3rem, 0 3rem) }
        #copy::before { content: "Marker"; font-size: 1.2rem }
        </style>
        <div id="clip"></div><p id="copy">Text</p>

        """)
    view.resize(240, 160)
    view.applyLayout()
    view.rebuild()

    let copy   = view.elementById("copy")
    let marker = unwrap view.resolver.pseudoStyle(copy, .Before)
    let clip   = view.layout.constBox(view.boxOfNode(view.elementById("clip")))
    Swag.require(view.layout.rootFontSize == 10 and view.layout.styleOfNode(copy).fontSize == 16)
    Swag.require(marker.fontSize == 12)
    Swag.require(clip.content.width == 60 and clip.content.height == 60)

    let image = host.render(view)
    Swag.require(image.pixelColor(24, 24).argb == 0xFF00C000)
    Swag.require(image.pixelColor(40, 24).argb != 0xFF00C000)
}

// The root font-size alone uses the initial rem. Shorthands and longhands enter the same size
// cascade, while other root properties and inherited text use the result.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 160)
    let view = HtmlView.createText(ref host.root, """

        <html id="root"><head><style>
        html { font-size: 20px; font: 1.25rem/2rem sans-serif;
        font-size: calc(0.75rem + 12.5%); padding-top: 1rem }
        </style></head><body><p id="child">Root size</p></body></html>

        """)
    view.resize(240, 160)
    view.applyLayout()
    view.rebuild()

    let root  = view.layout.styleOfNode(view.elementById("root"))
    let child = view.layout.styleOfNode(view.elementById("child"))
    Swag.require(root.fontSize == 14 and child.fontSize == 14)
    Swag.require(root.padding.top.value == 14 and root.lineHeight.value == 28)
}

// Media rem stays relative to the initial size. A change to the host default and a visual zoom
// have different effects on the document's logical CSS lengths.
#test
{
    var host: Testing.HeadlessHost
    host.setup(500, 300)
    let view = HtmlView.createText(ref host.root, """

        <style>
        html { font-size: 62.5% }
        #measure { width: 4rem }
        @media (min-width: 20rem) { #measure { width: 6rem } }
        </style>
        <div id="measure">Measure</div>

        """)
    view.resize(500, 300)
    view.applyLayout()
    view.rebuild()
    let measure = view.elementById("measure")
    let started = view.setFixedViewport(319, 220)
    Swag.require(started and view.layout.constBox(view.boxOfNode(measure)).content.width == 40)
    let widened = view.setFixedViewport(320, 220)
    Swag.require(widened and view.layout.constBox(view.boxOfNode(measure)).content.width == 60)

    var documentStyle = HtmlStyle.theme()
    documentStyle.bodyFontSize = 20
    view.setDocumentStyle(documentStyle)
    Swag.require(view.layout.rootFontSize == 12.5 and view.layout.constBox(view.boxOfNode(measure)).content.width == 50)
    let crossed = view.setFixedViewport(400, 220)
    Swag.require(crossed and view.layout.constBox(view.boxOfNode(measure)).content.width == 75)

    let initialScale = view.fixedViewportTransform().axisScale().x
    let zoomed       = view.setFixedViewportZoom(150)
    Swag.require(zoomed and view.fixedViewportTransform().axisScale().x > initialScale)
    Swag.require(view.layout.rootFontSize == 12.5 and view.layout.constBox(view.boxOfNode(measure)).content.width == 75)
}
