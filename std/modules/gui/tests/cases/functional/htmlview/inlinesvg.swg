#global private

using Core

// Inline icon paths occupy authored dimensions and inherit their surrounding HTML color.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 180)
    let view = HtmlView.createText(ref host.root, """

        <style>
        body{margin:0;background:white}a{color:#008000}
        #icon{display:inline;width:40px}
        @media (max-width:320px){#icon{color:#c00000}}
        #hidden{display:none}
        </style>
        <a href=#target><svg id=icon width="16" height="8" viewBox="0 0 16 8" fill="currentColor" aria-hidden="true"><path d="M0 0H16V8H0Z"/></svg></a><svg id=other style="color:#0000c0" width="16" height="8" viewBox="0 0 16 8"><title>Vector label</title><path fill="currentColor" d="M0 0H16V8H0Z"/></svg>
        <svg id=hidden width="16" height="8"><rect width="16" height="8"/></svg><div id=target>After the icons</div>

        """)
    view.resize(360, 180)
    view.applyLayout()
    view.rebuild()

    let mark = view.layout.constBox(view.boxOfNode(view.elementById("icon"))).content
    let next = view.layout.constBox(view.boxOfNode(view.elementById("other"))).content
    Swag.require(mark.width == 40 and mark.height == 20)
    Swag.require(next.width == 16 and next.height == 8 and next.x == mark.right())
    Swag.require(not view.layout.nodeBox.tryFind(view.elementById("hidden")))
    let text = view.document.textContent(0)
    Swag.require(text.contains("After the icons") and not text.contains("Vector label"))

    let point = mark.center()
    let rest  = host.render(view)
    Swag.require(rest.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb == 0xFF008000)
    Swag.require(rest.pixelColor(cast(s32, next.horzCenter()), cast(s32, next.vertCenter())).argb == 0xFF0000C0)
    Swag.require(view.linkAt(view.painter().nodeAt(point)) == "#target")

    view.resize(300, 180)
    view.applyLayout()
    view.rebuild()
    let narrow = host.render(view)
    Swag.require(narrow.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb == 0xFFC00000)
}

// Only the completed SVG slice reaches the vector loader. A raster reference or a foreign
// stylesheet stays within the SVG and cannot affect adjacent HTML paint.
#test
{
    var document = HtmlDocument.create()
    var parser: HtmlParser
    parser.start(ref document)
    parser.feed("<div><svg id='fragment' viewBox='0 0 8 4'><path d='M0 0H8V4H0Z'/></sv")
    let pending = document.nodes.count - 2
    Swag.require(document.id(cast(u32, pending)) == "fragment")
    Swag.require(not document.inlineSvg(cast(u32, pending)).count)
    parser.feed("g><svg width='5' height='5'>")
    var paths: String
    for _ in HtmlMaxElementDepth
    {
        paths += "<path d='M0 0H5'/>"
    }

    parser.feed(paths.toString())
    parser.feed("</svg><svg id='empty' width='5' height='5'/><p>Next</p></div>")
    parser.finish()
    Swag.require(not parser.depthCapped)

    var fragment = HtmlNoNode
    var empty    = HtmlNoNode
    for ref node, index in document.nodes where node.tag == .Svg
    {
        let element = cast(u32, index)
        if document.id(element) == "fragment"
        {
            fragment = element
        }
        else
        {
            empty = element
        }
    }

    Swag.require(fragment != HtmlNoNode and empty != HtmlNoNode)
    Swag.require(document.inlineSvg(fragment) == "<svg id='fragment' viewBox='0 0 8 4'><path d='M0 0H8V4H0Z'/></svg>")
    Swag.require(document.inlineSvg(empty) == "<svg id='empty' width='5' height='5'/>")

    var host: Testing.HeadlessHost
    host.setup(360, 180)
    let view = HtmlView.createText(ref host.root, """

        <body style="margin:0;background:#fff"><svg id="unsupported" width="28" height="14" aria-hidden="true">
        <image href="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAwAAAAGCAYAAAD37n+BAAAAG0lEQVR4nGP8z8DwnwEJMKLwMAWYGEgEw0EDAGQBBArCgDwrAAAAAElFTkSuQmCC" width="28" height="14"/>
        <style>#after{background:red}</style></svg><div id="after">After the image</div>

        """)
    view.resize(360, 180)
    view.applyLayout()
    view.rebuild()

    let svg = view.elementById("unsupported")
    Swag.require(view.images.fetchReplaced(ref view.document, svg, Pixel.Color.fromArgb(Pixel.Argb.Black)) == null)
    let svgBox = view.layout.constBox(view.boxOfNode(svg)).content
    let after  = view.layout.constBox(view.boxOfNode(view.elementById("after"))).content
    let image  = host.render(view)
    Swag.require(svgBox.width == 28 and svgBox.height == 14)
    Swag.require(image.pixelColor(cast(s32, svgBox.x), cast(s32, svgBox.y)).argb == 0xFFFFFFFF)
    Swag.require(image.pixelColor(cast(s32, after.right() - 2), cast(s32, after.y + 2)).argb == 0xFFFFFFFF)
}
