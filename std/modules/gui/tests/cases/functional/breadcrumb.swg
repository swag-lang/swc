#global private

using Swag, Core

var BreadcrumbPressedIndex: u64 = Swag.U64.Max
var BreadcrumbPressedCount: u32

// A long level has a bounded label in both measured and laid-out paths, with its identity intact.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 80)
    let path = BreadcrumbCtrl.create(ref host.root, {0, 0, 900, 34})
    const LongName = "A very long folder name with several words that would otherwise span most of the window's navigation bar"
    path.addItem("Root")
    let index = path.addItem(LongName, hasArrow: false, tag: "/root/long-folder")
    path.layout()
    let item = path.itemAt(index)
    Swag.require(item.name == LongName and item.tag == "/root/long-folder")
    Swag.require(item.bodyRect.width == path.themeMetrics().breadcrumb_MaxLabelWidth + 2 * path.padX)
    Swag.require(path.itf.measureContent({}).x == item.bodyRect.right())
}

// Only ancestors have to leave the requested trailing space. The leaf can use it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 80)
    let path = BreadcrumbCtrl.create(ref host.root, {0, 0, 900, 34})
    path.fitToWidth = true
    path.addItem("Projects")
    path.addItem("Archive")
    path.addItem("Quarterly report.pdf", hasArrow: false)
    path.layout()
    let full = path.items.back().bodyRect.right()
    let leaf = path.items.back().bodyRect.width
    let tail = full - path.items[1].bodyRect.x + path.themeMetrics().control_DialogHeight
    path.resize(full, 34)
    path.layout()
    Swag.require(not path.items[0].bodyRect.isEmpty())
    path.ancestorReserve = 36
    path.resize(full + 36, 34)
    path.layout()
    Swag.require(not path.items[0].bodyRect.isEmpty())
    path.resize(tail + 36, 34)
    path.layout()
    Swag.require(path.items[0].bodyRect.isEmpty() and not path.items[1].bodyRect.isEmpty())
    path.resize(tail + 35, 34)
    path.layout()
    Swag.require(path.items[1].bodyRect.isEmpty())
    path.resize(leaf + path.themeMetrics().control_DialogHeight, 34)
    path.layout()
    Swag.require(path.items.back().bodyRect.width == leaf)
}

// Measured breadcrumb mutations reflow their parent layout.
#test
{
    var host: Testing.HeadlessHost
    host.setup(700, 80)

    let row  = StackLayoutCtrl.create(ref host.root, .Left, {0, 0, 700, 40})
    let path = BreadcrumbCtrl.create(row, {0, 0, 0, 32})
    path.addItem("Root")
    host.pump()
    let originalWidth = path.measure({}).preferred.x

    path.addItem("A longer breadcrumb level")
    host.pump()
    let addedWidth = path.measure({}).preferred.x
    Swag.require(addedWidth != originalWidth, "Adding a breadcrumb level should change its measured width")
    Swag.require(path.position.width == addedWidth,
                 Format.toString("Breadcrumb width after add: measured %, committed %", addedWidth, path.position.width).toString())

    path.setLayoutMetrics(16, 8, 7)
    host.pump()
    let metricsWidth = path.measure({}).preferred.x
    Swag.require(metricsWidth != addedWidth, "Breadcrumb layout metrics should change its measured width")
    Swag.require(path.position.width == metricsWidth,
                 Format.toString("Breadcrumb width after metrics: measured %, committed %", metricsWidth, path.position.width).toString())

    path.removeItemsFrom(1)
    host.pump()
    let removedWidth = path.measure({}).preferred.x
    Swag.require(removedWidth != metricsWidth, "Removing breadcrumb levels should change its measured width")
    Swag.require(path.position.width == removedWidth,
                 Format.toString("Breadcrumb width after remove: measured %, committed %", removedWidth, path.position.width).toString())
}

// The measured width is every level laid out whole, whatever room the control has, so a host can
// share a line between the path and its neighbours.
#test
{
    var host: Testing.HeadlessHost
    host.setup(700, 160)
    let path = BreadcrumbCtrl.create(ref host.root, {0, 0, 700, 34})
    path.fitToWidth = true
    path.addItem("Root")
    path.addItem("A long ancestor folder")
    path.addItem("Current", hasArrow: false)
    path.layout()
    let whole = path.items.back().bodyRect.right()
    Swag.require(Math.abs(path.itf.measureContent({}).x - whole) < 0.5)

    path.resize(110, 34)
    path.layout()
    Swag.require(path.firstVisible > 0)
    Swag.require(Math.abs(path.itf.measureContent({}).x - whole) < 0.5)
}

// Fitting keeps whole trailing levels and makes every hidden parent reachable.
#test
{
    var host: Testing.HeadlessHost
    host.setup(700, 160)
    let path = BreadcrumbCtrl.create(ref host.root, {0, 0, 260, 34})
    path.fitToWidth = true
    path.addItem("Root")
    path.addItem("A long ancestor folder")
    path.addItem("Documents")
    path.addItem("Current")
    path.layout()
    Swag.require(path.firstVisible > 0)
    Swag.require(path.items[path.firstVisible].bodyRect.x == path.overflowRect.right())
    Swag.require(path.items.back().arrowRect.right() <= path.clientRect().right())

    path.resize(700, 34)
    path.layout()
    Swag.require(path.firstVisible == 0 and path.overflowRect.isEmpty())
    path.resize(110, 34)
    path.layout()
    Swag.require(path.firstVisible == 3)
    Swag.require(path.items.back().bodyRect.width > 0)
    Swag.require(path.items.back().arrowRect.right() <= 110)

    BreadcrumbPressedIndex = Swag.U64.Max
    path.sigItemPressed    += ref breadcrumbPressed
    var opened: bool
    host.app.sigFrame += func|host = ref host, ref opened|(_)
    {
        if opened
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        Swag.require(menu.items.count == 3)
        opened = true
        menu.setEndModal(menu.items[1]!.id)
    }

    host.click(path.localToSurface(path.overflowRect.center()))
    Swag.require(opened and BreadcrumbPressedIndex == 1)

    // The host can put the same menu on its own button and use the whole path for levels.
    host.app.sigFrame.clear()
    let home = IconButton.createQuiet(ref host.root, menu: false)
    home.setPosition({10, 0, 28, 34})
    path.move(38, 0)
    path.bindOverflowButton(home)
    path.layout()
    Swag.require(path.overflowRect.isEmpty() and path.items.back().bodyRect.x == path.clientRect().x)

    opened = false
    host.app.sigFrame += func|host = ref host, ref opened|(_)
    {
        if let menu = host.capturedPopupMenu() where not opened
        {
            opened = true
            Swag.require(menu.items[0]!.name.text == "Root")
            menu.setEndModal(menu.items[0]!.id)
        }
    }

    host.clickWnd(home)
    Swag.require(opened and BreadcrumbPressedIndex == 0)
}

func breadcrumbPressed(_: *BreadcrumbCtrl, idx: u64)
{
    BreadcrumbPressedIndex = idx
    BreadcrumbPressedCount += 1
}

// Host actions added to the overflow are dispatched as commands without navigating a level.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 160)
    let path = BreadcrumbCtrl.create(ref host.root, {0, 0, 400, 34})
    path.fitToWidth      = true
    path.maxVisibleItems = 1
    path.addItem("Parent")
    path.addItem("Current", hasArrow: false)
    path.sigFillOverflowMenu += func(_, menu)
    {
        menu.addItem("Host action", "host.action")
    }

    BreadcrumbPressedCount = 0
    path.sigItemPressed    += ref breadcrumbPressed
    path.layout()
    host.recordCommands()
    host.clickPopupMenuItemWhenShown("host.action")
    host.click(path.localToSurface(path.overflowRect.center()))
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and host.commandCount == 1 and host.lastCommand == "host.action")
    Swag.require(BreadcrumbPressedCount == 0)

    // Reopening at the same spot can make the next press arrive as a double click.
    let overflow = path.localToSurface(path.overflowRect.center())
    host.clickPopupMenuItemWhenShown("host.action")
    host.doubleClick(overflow)
    host.mouseUp(overflow)
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and host.commandCount == 2 and BreadcrumbPressedCount == 0)
}

// A horizontally scrolled path hit-tests the visible level in content coordinates.
#test
{
    var host: Testing.HeadlessHost
    host.setup(180, 60)
    let scroll     = Wnd.create!{ScrollWnd}(ref host.root, {0, 0, 180, 40})
    let breadcrumb = BreadcrumbCtrl.create(scroll)
    scroll.setView(breadcrumb)
    breadcrumb.addItem("A long ancestor folder")
    breadcrumb.addItem("Documents")
    breadcrumb.addItem("Current")
    breadcrumb.sigItemPressed += ref breadcrumbPressed
    breadcrumb.layout()
    scroll.setScrollSize(breadcrumb.items.back().arrowRect.right(), 0)
    scroll.setScrollPos(scroll.scrollSize.x, 0)
    breadcrumb.layout()
    BreadcrumbPressedIndex = Swag.U64.Max
    let body = breadcrumb.items.back().bodyRect
    host.click(breadcrumb.localToSurface(Math.Point{body.horzCenter(), body.vertCenter()} - breadcrumb.scrollPos))
    Swag.require(BreadcrumbPressedIndex == 2)
}

// Levels lay out left-to-right without overlap; a leaf level has no chevron.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 60)
    let bc = BreadcrumbCtrl.create(ref host.root, {0, 0, 400, 32})
    bc.addItem("Home", bc.theme().icon(.OpenFile, 28), 1)
    bc.addItem("Docs", {}, 2)
    bc.addItem("Workspace", {}, 3, hasArrow: false)
    bc.setLayoutMetrics(8, 4, 5)
    bc.layout()

    Swag.require(bc.items.count == 3)
    Swag.require(bc.iconSize == 16)
    Swag.require(bc.itemAt(1).name == "Docs")
    Swag.require(bc.items[0].bodyRect.x == 0)
    let standardIconWidth = bc.items[0].bodyRect.width
    bc.iconSize = 0
    bc.layout()
    Swag.require(bc.items[0].bodyRect.width == standardIconWidth + 12)
    Swag.require(bc.items[0].arrowRect.width > 0)
    Swag.require(bc.items[1].bodyRect.x >= bc.items[0].arrowRect.right())
    Swag.require(bc.items[2].bodyRect.x >= bc.items[1].arrowRect.right())
    Swag.require(bc.items[2].arrowRect.width == 0)

    bc.removeItemsFrom(2)
    Swag.require(bc.items.count == 2)
}

// Clicking a level body navigates to that level; clicking a chevron with no menu content
// does not navigate.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 60)
    BreadcrumbPressedCount = 0
    BreadcrumbPressedIndex = Swag.U64.Max

    let bc = BreadcrumbCtrl.create(ref host.root, {0, 0, 400, 32})
    bc.addItem("Home", {}, 1)
    bc.addItem("Docs", {}, 2)
    bc.sigItemPressed += ref breadcrumbPressed
    bc.layout()

    let r = bc.items[1].bodyRect
    host.click(Math.Point{r.horzCenter(), r.vertCenter()})
    Swag.require(BreadcrumbPressedCount == 1)
    Swag.require(BreadcrumbPressedIndex == 1)

    // A chevron with no sigFillMenu produces an empty (destroyed) popup, so no navigation.
    let a = bc.items[0].arrowRect
    host.click(Math.Point{a.horzCenter(), a.vertCenter()})
    Swag.require(BreadcrumbPressedCount == 1)
}

// A click past the last level reports the empty space, and never a level.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 60)
    BreadcrumbPressedCount = 0

    let bc = BreadcrumbCtrl.create(ref host.root, {0, 0, 400, 32})
    bc.addItem("Home")
    bc.addItem("Docs")
    bc.sigItemPressed += ref breadcrumbPressed
    var emptyPresses: u32
    bc.sigEmptyPressed += func|ref emptyPresses|(_) { emptyPresses += 1 }
    bc.layout()

    host.click(Math.Point{bc.items.back().arrowRect.right() + 40, 16})
    Swag.require(emptyPresses == 1 and BreadcrumbPressedCount == 0)

    let r = bc.items[0].bodyRect
    host.click(Math.Point{r.horzCenter(), r.vertCenter()})
    Swag.require(emptyPresses == 1 and BreadcrumbPressedCount == 1)
}

// A compact caption keeps its recent levels even when the complete path would fit.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 160)
    let path = BreadcrumbCtrl.create(ref host.root, {20, 20, 760, 32})
    path.fitToWidth      = true
    path.maxVisibleItems = 3
    for name in ["C:/", "work", "project", "src", "tests", "datas"]
    {
        path.addItem(name, tag: name)
    }

    path.layout()
    Swag.require(path.items.count == 6 and path.firstVisible == 3)
    Swag.require(path.overflowRect.width > 0 and path.items.back().bodyRect.width > 0)
    path.maxVisibleItems = 0
    path.layout()
    Swag.require(path.firstVisible == 0 and path.overflowRect.width == 0)
}

// A slash root lives in the menu even when the whole path would fit.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 160)
    let path = BreadcrumbCtrl.create(ref host.root, {20, 20, 760, 32})
    path.fitToWidth = true
    path.overflowCommand = "test.location"
    path.overflowIcon = .PathRoot
    path.addItem("/", menuOnly: true)
    path.layout()
    Swag.require(path.firstVisible == 1 and path.items[0].bodyRect.isEmpty())
    let side = path.overflowRect.width
    Swag.require(side > 0)
    path.addItem("work", hasArrow: false)
    path.layout()
    Swag.require(path.firstVisible == 1 and path.items[1].bodyRect.x == side)
    Swag.require(path.itf.measureContent({}).x == path.items[1].bodyRect.right())
    path.overflowAlways = false
    path.layout()
    Swag.require(path.firstVisible == 0 and path.overflowRect.isEmpty())
}

// Filling a child menu can shorten the path: a level that is gone has no menu.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 60)
    let path = BreadcrumbCtrl.create(ref host.root, {0, 0, 400, 32})
    path.addItem("Home")
    path.addItem("Docs")
    path.sigFillMenu += func|path|(_, index, menu)
    {
        menu.addItem("Child", "Test.Child")
        path.removeItemsFrom(index)
    }

    path.openMenu(1)
    Swag.require(path.items.count == 1)
}
