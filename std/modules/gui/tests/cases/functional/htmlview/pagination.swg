#global private

using Core, Pixel

func paginationText()->String
{
    var source: String = "<html><body style='margin:0'>"
    for index in 80
    {
        source += Format.toString("<p>Passage %. Text continues across the next page with stable line breaks.</p>", index)
    }

    source += "<p><a href='#destination'>Second page link</a></p><p id='destination'>Destination text.</p></body></html>"
    return source
}

// Page slices stay within the viewport and a captured reading passage restores its logical page.
#test
{
    var host: Testing.HeadlessHost
    host.setup(620, 340)
    let view = HtmlView.createText(ref host.root, paginationText())
    view.resize(620, 340)
    view.applyLayout()
    Swag.require(view.setHorizontalPagination(true) == .Ready)
    Swag.require(view.pageCount() > 2 and view.currentPage() == 0)
    for page in view.layout.pages
    {
        Swag.require(page.bottom > page.top and page.bottom - page.top <= view.viewportSize().y + 0.6)
    }

    let last = view.pageCount() - 1
    Swag.require(view.showPage(last) and view.currentPage() == last)
    let passage = view.readingPosition()
    Swag.require(passage.isValid())
    Swag.require(view.showPage(0) and view.restoreReadingPosition(passage))
    Swag.require(view.currentPage() == last)
    Swag.require(not view.showPage(view.pageCount()))

    view.resize(500, 340)
    view.applyLayout()
    var passageStillVisible = false
    for box in view.layout.boxes
    {
        for item in box.items where item.kind == .Text and
                                    item.node != HtmlNoNode and
                                    item.sourceStart <= passage.textOffset and
                                    item.sourceEnd > passage.textOffset and
                                    view.document.constNode(item.node).sourceOffset == passage.sourceOffset
        {
            passageStillVisible = view.layout.pageAt(item.y) == view.currentPage()
        }
    }

    Swag.require(passageStillVisible)
    Swag.require(view.navigateToFragment("#destination"))
    var destinationPage = Swag.U64.Max
    for box in view.layout.boxes
    {
        for item in box.items where item.kind == .Text and item.node != HtmlNoNode
        {
            let text = view.document.constNode(item.node)
            if text.kind == .Text and view.document.text(text.text) == "Destination text."
            {
                destinationPage = view.layout.pageAt(item.y)
            }
        }
    }

    Swag.require(destinationPage != Swag.U64.Max and view.currentPage() == destinationPage)
}

// A shallow reader has enough pages for a stale scrollbar width to lose a whole page.
#test
{
    var host: Testing.HeadlessHost
    host.setup(620, 340)
    let view = HtmlView.createText(ref host.root, paginationText())
    view.resize(540, 108)
    view.applyLayout()
    Swag.require(view.setHorizontalPagination(true) == .Ready)
    for width in [540, 420, 600]
    {
        view.resize(cast(f32, width), 108)
        view.applyLayout()
        let last = view.pageCount() - 1
        Swag.require(last > 2 and view.showPage(last) and view.currentPage() == last)
        Swag.require(view.scroll.horizontalScrollStep == view.viewportSize().x)
    }
}

// A hit on page two resolves to the same inline link and text location as flow mode.
#test
{
    var host: Testing.HeadlessHost
    host.setup(620, 340)
    let view = HtmlView.createText(ref host.root, paginationText())
    view.resize(620, 340)
    view.applyLayout()
    Swag.require(view.setHorizontalPagination(true) == .Ready)

    var linkItem: HtmlInlineItem
    var found = false
    for box in view.layout.boxes
    {
        for item in box.items where item.kind == .Text and item.node != HtmlNoNode
        {
            let text = view.document.constNode(item.node)
            if text.kind == .Text and view.document.text(text.text) == "Second page link"
            {
                linkItem = item
                found    = true
            }
        }
    }

    Swag.require(found)
    let page = view.layout.pageAt(linkItem.y)
    Swag.require(page > 0 and view.showPage(page))
    let painter  = view.painter()
    let viewport = view.scroll.paddedClientRect()
    var point: Math.Point
    var foundHit = false
    var y        = 2.0_f32
    while y < viewport.height and not foundHit
    {
        var x = 2.0_f32
        while x < viewport.width
        {
            let hit = painter.nodeAt({x, y})
            if view.linkAt(hit) == "#destination"
            {
                point    = {x, y}
                foundHit = true
                break
            }

            x += 2
        }

        y += 2
    }

    Swag.require(foundHit)
    Swag.require(painter.textPositionAt(point).node == linkItem.node)
}

// Complex layout returns a safe unsupported result without enabling pagination.
#test
{
    var host: Testing.HeadlessHost
    host.setup(620, 340)
    let view = HtmlView.createText(ref host.root, "<table><tr><td>Complex content</td></tr></table>")
    view.resize(620, 340)
    view.applyLayout()
    Swag.require(view.setHorizontalPagination(true) == .Unsupported)
    Swag.require(not view.horizontalPagination and view.pageCount() == 0)
}
