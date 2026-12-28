#global private

using Core

// A document whose parts have very different heights for the same number of bytes, so the place of
// a window can only be estimated.
private func unevenDocument()->String
{
    var result: String = "<html><head><style>h2 { margin: 60px 0 } p { margin: 4px }</style></head><body>"
    for index in 14_000
    {
        if (index / 300) & 1
        {
            result += Format.toString("<h2>Short %</h2>\n", index)
        }
        else
        {
            result += Format.toString("<p>Paragraph % <!-- remark %, which takes room in the file and none on screen, which takes room in the file and none on screen, which takes room in the file and none on screen, which takes room in the file and none on screen, which takes room in the file and none on screen --> carries enough words to fill a line of the page.</p>\n", index, index)
        }
    }

    result += "</body></html>"
    return result
}

// Reading a huge page never moves the text on its own: every window that replaces another one while
// the reader scrolls leaves the passage on screen in place, down to the end and back to the start.
#test
{
    let fileName = Testing.tempFilePath("gui_html_windows_", ".html")
    defer discard catch File.delete(fileName)
    let source = unevenDocument()
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(500, 400)
    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(500, 400)
    view.applyLayout()
    Swag.require(view.isWindowed())

    var windows: u64
    for direction in [1.0_f32, -1.0_f32]
    {
        for _ in 20_000
        {
            let before = view.virtualAnchor()
            let start  = view.virtualWindowStart
            let target = view.scroll.scrollPosition().y + direction * 300
            if direction < 0 ? target < 0 : target > view.virtualHeight - 400
            {
                break
            }

            view.scroll.setScrollPos(0, target)
            Swag.drainWork()
            host.pump()
            if view.loadTimer
            {
                host.fireTimer(view.loadTimer)
                Swag.drainWork()
                host.pump()
            }

            Swag.require(not view.leavesVirtualWindow(view.scroll.scrollPosition().y))
            if view.virtualWindowStart != start
            {
                windows += 1
                let line = view.virtualLineAt(before.offset)
                Swag.require(before.found and line != Swag.F32.Inf)
                let shown = view.scroll.scrollPosition().y - view.virtualOrigin - line
                Swag.require(Math.abs(shown - before.lead - direction * 300) <= 1)
            }
        }

        if direction > 0
        {
            view.scroll.setScrollPos(0, view.virtualHeight)
            Swag.require(view.virtualWindowEnd == view.fileSize)
            Swag.require(Math.abs(view.virtualOrigin + view.layout.documentHeight - view.virtualHeight) <= 1)
        }
    }

    Swag.require(windows > 20)
    view.scroll.setScrollPos(0, 0)
    Swag.require(view.virtualWindowStart == view.virtualContentStart and view.virtualOrigin == 0)
}

// A page read by windows gives the scroll range the extent of the file at once. The extent of the
// first window alone would lay that window out again for nothing.
#test
{
    let fileName = Testing.tempFilePath("gui_html_extent_", ".html")
    defer discard catch File.delete(fileName)
    let source = unevenDocument()
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(500, 400)
    let view = HtmlView.createText(ref host.root, "")
    view.resize(500, 400)
    view.applyLayout()

    var smallest = Swag.F32.Inf
    view.scroll.sigScrollSizeChanged += func|seen = ref smallest|(_, _, size) { deref seen = Math.min(deref seen, size.y) }
    view.openFile(fileName)
    Swag.require(view.isWindowed() and view.layout.documentHeight > 400)
    Swag.require(smallest > view.layout.documentHeight * 2, Format.toString("%", smallest))
}

// One wheel step a little taller than the viewport reads on from the text on screen. The first
// window estimates this page several times taller than it is, so a place taken from the size of the
// file alone names a passage already read.
#test
{
    var source: String = "<html><body>"
    for index in 30_000
    {
        source += Format.toString("<p>Paragraph % carries enough words to fill a line of the page and then a bit more.</p>\n", index)
    }

    source += "</body></html>"
    let fileName = Testing.tempFilePath("gui_html_wheel_", ".html")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(500, 400)
    let view = HtmlView.createFile(ref host.root, fileName)
    view.resize(500, 400)
    view.applyLayout()
    Swag.require(view.isWindowed())

    let settle = func|view, host = ref host|()
    {
        for _ in 4000 where view.isLoading() or view.loadTimer
        {
            Swag.drainWork()
            host.pump()
            if view.loadTimer
            {
                host.fireTimer(view.loadTimer)
            }

            discard host.render(view)
        }

        discard host.render(view)
        host.pump()
        host.finishAnimations()
    }

    settle()
    var last = view.virtualAnchor().offset
    for count in 300
    {
        host.mouseWheel({200, 200}, -10)
        settle()
        let anchor = view.virtualAnchor()
        Swag.require(anchor.found and anchor.offset >= last, Format.toString("wheel % reads % after %", count, anchor.offset, last).toString())
        last = anchor.offset
    }
}
