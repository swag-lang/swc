#global private

using Swag, Core

var TabHeadlessSelChangedCount: u32

// A long name keeps the same width when its tab becomes active.
#test
{
    var host: Testing.HeadlessHost
    host.setup(760, 120)
    let tab = Tab.create(ref host.root, {0, 0, 760, 120})
    tab.addItem("Short")
    const LongName = "The complete title of a very long document remains available even after its label is shortened"
    tab.addItem(LongName)
    host.pump()
    let item  = unwrap tab.items[1]
    let width = item.width
    Swag.require(width == tab.themeMetrics().tabItem_MaxLabelWidth + tab.itemPadding)
    tab.setSelectedIndex(1)
    host.pump()
    Swag.require(item.width == width and item.name.text == LongName)
}

// Renaming a content-sized tab invalidates the parent layout that measures its tab name.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 80)

    let row = StackLayoutCtrl.create(ref host.root, .Left, {0, 0, 600, 40})
    let tab = Tab.create(row)
    tab.addItem("A tab label wide enough to expand its content policy")
    host.pump()
    let originalWidth = tab.measure({}).preferred.x

    tab.setItemName(0, "A")
    host.pump()
    let renamedWidth = tab.measure({}).preferred.x
    Swag.require(originalWidth != renamedWidth, "Tab rename should change its measured content width")
    Swag.require(tab.position.width == renamedWidth,
                 Format.toString("Renamed tab width: measured %, committed %", renamedWidth, tab.position.width).toString())
}

// Flat tabs keep one contrasted Arc underline while it travels, over the hairline the bar stands
// on. The tab under the pointer changes its words, never the rule.
#test
{
    for palette in [ThemeColors.encrePalette(), ThemeColors.papierPalette()]
    {
        var host: Testing.HeadlessHost
        host.setup(320, 120)
        host.theme.colors.apply(palette)
        host.setReducedMotion(false)

        let tab = Tab.create(ref host.root, {0, 0, 320, 120})
        tab.setForms(.Flat, .Flat, .None)
        for name in ["Create", "Open", "Mounted", "Options"]
        {
            tab.addItem(name)
        }

        host.settleAnimations()

        let colors = tab.themeColors()
        Swag.require(colors.tabItem_FlatSelected == colors.arc)
        Swag.require(colors.tabItem_FlatSelected.contrastRatio(colors.dlg_Bk) >= 3.5)
        Swag.require(colors.tabItem_FlatHot.a == 0)

        tab.setSelectedIndex(3)
        host.advanceAnimations(tab.themeMetrics().motion_QuickSeconds * 0.5)
        let halfway = host.render()
        let rail    = tab.selectionRail
        let y       = cast(u32, rail.y + rail.height / 2)
        Swag.require(rail.height == tab.themeMetrics().tabItem_RailSize)
        Swag.require(rail.x > 8 and rail.x < 248)
        Swag.require(halfway.pixelColor(cast(u32, rail.x + rail.width / 2), y) == colors.tabItem_FlatSelected)
        Swag.require(halfway.pixelColor(4, y) == colors.tabBar_FlatLine)
        Swag.require(halfway.pixelColor(316, y) == colors.tabBar_FlatLine)

        host.finishAnimations()
        host.moveMouse(Math.Point{40, tab.barHeight / 2})
        let hovered = host.renderSettled()
        Swag.require(hovered.pixelColor(40, y) == colors.tabBar_FlatLine)
        let chosen = unwrap tab.items[3]
        Swag.require(hovered.pixelColor(cast(u32, chosen.pos + chosen.width / 2), y) == colors.tabItem_FlatSelected)
    }
}

// Adding tabs and selecting one updates the index and fires sigSelectionChanged.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    TabHeadlessSelChangedCount = 0

    let tab = Tab.create(ref host.root, {10, 10, 300, 180})
    tab.sigSelectionChanged += func(_) { TabHeadlessSelChangedCount += 1 }

    tab.addItem("A")
    tab.addItem("B")
    tab.addItem("C")
    Swag.require(tab.items.count == 3)
    Swag.require(tab.selectedIndex == 0)

    tab.setSelectedIndex(2)
    Swag.require(tab.selectedIndex == 2)
    Swag.require(TabHeadlessSelChangedCount == 1)
    Swag.require(tab.selectedItem()!.name.text == "C")

    // Selecting the current tab is a no-op.
    tab.setSelectedIndex(2)
    Swag.require(TabHeadlessSelChangedCount == 1)

    host.focus(tab)
    host.keyPress(Input.Key.Left)
    Swag.require(tab.selectedIndex == 1 and TabHeadlessSelChangedCount == 2)
    host.keyPress(Input.Key.Home)
    Swag.require(tab.selectedIndex == 0 and TabHeadlessSelChangedCount == 3)
}

// Tab views are shown/hidden according to the selection.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let tab   = Tab.create(ref host.root, {10, 10, 300, 180})
    let viewA = Wnd.create!{Wnd}(tab, null, {0, 0, 100, 100})
    let viewB = Wnd.create!{Wnd}(tab, null, {0, 0, 100, 100})

    tab.addItem("A", {}, viewA)
    tab.addItem("B", {}, viewB)

    Swag.require(not viewA.wndFlags.has(.Hidden))
    Swag.require(viewB.wndFlags.has(.Hidden))

    tab.setSelectedIndex(1)
    Swag.require(viewA.wndFlags.has(.Hidden))
    Swag.require(not viewB.wndFlags.has(.Hidden))
}

// Opt-in page transitions keep the outgoing page painted under the incoming fade while preserving
// final visibility and logical geometry.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    host.setReducedMotion(false)
    let tab   = Tab.create(ref host.root, {10, 10, 300, 180})
    let viewA = Wnd.create!{Wnd}(tab)
    let viewB = Wnd.create!{Wnd}(tab)
    tab.setForms(.Transparent, .Transparent, .None)
    viewA.backgroundStyle = .View
    viewB.backgroundStyle = .Window

    // The charter grounds a view and a window alike, so the incoming page gets a ground of its own.
    viewB.style.addStyleSheetColors("wnd_Bk $raised")
    tab.setPageTransitions(true)
    tab.addItem("A", view: viewA)
    tab.addItem("B", view: viewB)

    let before      = host.render()
    let beforeColor = before.pixelColor(160, 120)
    let emptyColor  = host.theme.colors.dlg_Bk
    Swag.require(beforeColor.argb != emptyColor.argb)

    tab.setSelectedIndex(1)
    Swag.require(viewA.wndFlags.has(.Hidden) and not viewB.wndFlags.has(.Hidden))
    Swag.require(viewA.paintsWhenHidden)
    Swag.require(viewA.presentationOpacity == 1)
    Swag.require(viewB.presentationOpacity == 0)
    Swag.require(viewB.presentationOffset.x == tab.themeMetrics().motion_PageOffset)
    let start = host.render()
    Swag.require(start.pixelColor(160, 120).argb == beforeColor.argb)
    let logicalPosition = viewB.position

    host.advanceAnimations(tab.themeMetrics().motion_PageSeconds * 0.5)
    Swag.require(viewA.presentationOpacity > 0 and viewA.presentationOpacity < 1)
    Swag.require(viewB.presentationOpacity > 0 and viewB.presentationOpacity < 1)
    Swag.require(viewB.position == logicalPosition)
    let halfway = host.render()
    Swag.require(halfway.pixelColor(160, 120).argb != emptyColor.argb)
    host.finishAnimations()
    Swag.require(not viewA.paintsWhenHidden)
    Swag.require(viewA.presentationOpacity == 1)
    Swag.require(viewB.presentationOpacity == 1 and viewB.presentationOffset == Math.Point{})
    let finished = host.render()
    Swag.require(finished.pixelColor(160, 120).argb != beforeColor.argb)
}

// Removing tabs destroys owned pages, preserves the selected item identity, and clears safely.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    TabHeadlessSelChangedCount = 0

    let tab   = Tab.create(ref host.root, {10, 10, 300, 180})
    let viewA = Wnd.create!{Wnd}(tab)
    let viewB = Wnd.create!{Wnd}(tab)
    let viewC = Wnd.create!{Wnd}(tab)
    tab.addItem("A", view: viewA)
    tab.addItem("B", view: viewB)
    tab.addItem("C", view: viewC)
    tab.sigSelectionChanged += func(_) { TabHeadlessSelChangedCount += 1 }

    tab.setSelectedIndex(2)
    tab.removeItemAt(0)
    Swag.require(tab.selectedIndex == 1 and tab.selectedItem()!.name.text == "C")
    Swag.require(TabHeadlessSelChangedCount == 1)

    tab.removeItemAt(1)
    Swag.require(tab.selectedIndex == 0 and tab.selectedItem()!.name.text == "B")
    Swag.require(TabHeadlessSelChangedCount == 2)

    tab.clear()
    Swag.require(tab.items.isEmpty() and tab.selectedItem() == null and tab.selectedIndex == Swag.U32.Max)
    Swag.require(viewA.isPendingDestroy and viewB.isPendingDestroy and viewC.isPendingDestroy)
    host.pump()
}

// Measuring through Wnd must include the bar even when the tab has no explicit height.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let tab = Tab.create(ref host.root)
    tab.addItem("First")
    tab.addItem("Second")
    tab.padding = {3, 5, 7, 9}
    let wnd: *Wnd = tab
    for form in [TabForm.Flat, TabForm.Round, TabForm.Button]
    {
        tab.setForm(form)
        let hint = wnd.measure({300, 0})
        Swag.require(hint.preferred.y == tab.barHeight + 14)
        Swag.require(hint.preferred.x >= tab.minimumItemWidth * 2 + 10)
    }
}

// A tab can carry a count after its label, in the fixed-width face; the tab widens around it and
// takes it back when the count is removed.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 120)
    let tab = Tab.create(ref host.root, {0, 0, 320, 120})
    tab.setForms(.Flat, .Flat, .None)
    tab.addItem("Captures")
    tab.addItem("Trash")
    host.pump()

    let bare = tab.items[0]!.width
    tab.setItemCount(0, "248")
    host.pump()
    Swag.require(tab.items[0]!.count == "248" and tab.items[0]!.width > bare)

    tab.setItemCount(0, null)
    host.pump()
    Swag.require(tab.items[0]!.count.isEmpty() and tab.items[0]!.width == bare)
}

// Hidden tabs keep their identity and order but leave the bar, selection, and keyboard traversal.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 180)
    TabHeadlessSelChangedCount = 0
    let tab = Tab.create(ref host.root, {0, 0, 320, 150})
    tab.sigSelectionChanged += func(_) { TabHeadlessSelChangedCount += 1 }
    let first  = Wnd.create!{Wnd}(tab)
    let second = Wnd.create!{Wnd}(tab)
    let third  = Wnd.create!{Wnd}(tab)
    tab.addItem("First", view: first)
    tab.addItem("Second", view: second)
    tab.addItem("Third", view: third)
    tab.setSelectedIndex(2)
    Swag.require(TabHeadlessSelChangedCount == 1)
    tab.setItemVisible(2, false)

    Swag.require(tab.selectedIndex == 1 and tab.selectedItem()!.name.text == "Second")
    Swag.require(TabHeadlessSelChangedCount == 2)
    Swag.require(not third.isLocallyVisible() and second.isLocallyVisible())
    Swag.require(not tab.items[2]!.visible and tab.items[2]!.width == 0)

    tab.setItemVisible(1, false)
    Swag.require(tab.selectedIndex == 0 and first.isLocallyVisible())
    Swag.require(TabHeadlessSelChangedCount == 3)
    tab.setItemVisible(0, false)
    Swag.require(tab.selectedIndex == Swag.U32.Max and tab.selectedItem() == null)
    Swag.require(TabHeadlessSelChangedCount == 4, "clearing selection must emit sigSelectionChanged")
    Swag.require(not first.isLocallyVisible() and not second.isLocallyVisible())

    tab.setItemVisible(2, true)
    Swag.require(tab.selectedIndex == 2 and third.isLocallyVisible())
    Swag.require(TabHeadlessSelChangedCount == 5)
    tab.setItemVisible(1, true)
    Swag.require(TabHeadlessSelChangedCount == 5, "showing a nonselected tab must not emit a selection change")
    host.focus(tab)
    host.keyPress(Input.Key.Left)
    Swag.require(tab.selectedIndex == 1 and TabHeadlessSelChangedCount == 6)
    host.keyPress(Input.Key.Left)
    Swag.require(tab.selectedIndex == 1 and TabHeadlessSelChangedCount == 6,
                 "keyboard navigation must skip hidden items")
    Swag.require(tab.items[0]!.name.text == "First" and not tab.items[0]!.visible)
}

// Eight tabs in a bar that shows two of them beside the button that lists the others.
func overflowingTab(host: *Testing.HeadlessHost)->*Tab
{
    host.setup(320, 120)
    let tab = Tab.create(ref host.root, {0, 0, 300, 100})
    tab.setLayout(.Fixed, fixedItemWidth: 100)
    for i in 8
    {
        tab.addItem(Format.toString("Tab %", i))
    }

    return tab
}

// The selected tab of an overflowing bar is always on screen, the last ones included.
#test
{
    var host: Testing.HeadlessHost
    let tab = overflowingTab(ref host)
    for i in [1_u32, 3, 7, 6, 5, 0, 7]
    {
        tab.setSelectedIndex(i)
        let item = unwrap tab.items[i]
        Swag.require(tab.buttonPopup != null)
        Swag.require(item.pos >= 0 and item.pos + item.width < tab.buttonPopup.position.x)
    }

    // Once every tab fits, the bar starts with the first one again.
    while tab.items.count > 2
    {
        tab.removeItemAt(0)
    }

    Swag.require(tab.buttonPopup == null and tab.firstVisibleIndex == 0 and tab.items[0]!.pos == 0)
}

// A selection made in the list of the hidden tabs can remove tabs.
#test
{
    var host: Testing.HeadlessHost
    let tab = overflowingTab(ref host)
    tab.sigSelectionChanged += func|tab|(_)
    {
        if tab.items.count == 8
        {
            tab.removeItemAt(7)
        }
    }

    host.pump()
    host.clickWnd(unwrap tab.buttonPopup)
    let popup = unwrap tab.popup
    popup.highlightLast()
    popup.moveHighlight(-1)
    popup.commitHighlighted()
    Swag.require(tab.items.count == 7 and tab.selectedIndex == 6 and tab.popup == null)
}
