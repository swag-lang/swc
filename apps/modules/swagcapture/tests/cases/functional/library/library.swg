#global private

using Swag, Core, Core.Threading, Gui, Pixel, File

struct LibraryRejectAllocator {}

impl IAllocator for LibraryRejectAllocator
{
    mtd impl alloc(request: *AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *AllocatorRequest) { request.address = null }
    mtd impl free(_: *AllocatorRequest) {}
}

// The library's real thumbnail grid publishes its overflow, and the reserved bar can be
// dragged from the widened target without stealing the window's resize edge.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.gui.surfaceWnd.view = f.main

    f.main.libWnd = LibraryWnd.create(f.main)
    let lib = f.main.libWnd
    lib.setPosition({0, 0, 900, 600})
    lib.applyLayout()
    for index in 30
    {
        discard testAddLibraryItem(lib.view, Format.toString("capture-%", index), 10, 1)
    }

    let wasDirty = g_DirtyList.load()
    defer g_DirtyList.store(wasDirty)
    g_DirtyList.store(0)
    f.gui.paint(lib)

    let scroll = lib.captureHost
    Swag.require(scroll.scrollSize.y > scroll.position.height)
    var contentBottom = 0_f32
    for item in lib.view.items
    {
        contentBottom = Math.max(contentBottom, item.rect.bottom())
    }

    Swag.require(scroll.scrollSize.y == contentBottom + LibraryCellRing)
    let metrics = scroll.themeMetrics()
    var grip    = scroll.localToSurface(Math.Point{scroll.clientRect().right() - metrics.scrollBar_EdgeInset - metrics.scrollBar_HitSize + 2,
                                                   scroll.clientRect().height * 0.65})
    scroll.surface!.surfaceToScreen(ref grip)
    f.gui.moveMouse(grip)
    f.gui.mouseDown(grip)
    Swag.require(f.gui.app.mouseCapture() == scroll and scroll.scrollPosition().y > 0)
    f.gui.mouseUp(grip)

    var edge = scroll.localToSurface(Math.Point{scroll.clientRect().right() - 1, scroll.clientRect().height * 0.65})
    scroll.surface.surfaceToScreen(ref edge)
    f.gui.moveMouse(edge)
    f.gui.mouseDown(edge)
    Swag.require(f.gui.app.mouseCapture() != scroll)
    f.gui.mouseUp(edge)
}

// The loader knows the initial viewport before it prioritizes previews.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.gui.surfaceWnd.view = f.main
    f.main.libWnd         = LibraryWnd.create(f.main)
    let lib = f.main.libWnd
    lib.setPosition({0, 0, 520, 420})
    lib.applyLayout()
    let view = lib.view

    for index in 100
    {
        let item = testAddLibraryItem(view, Format.toString("missing-%.png", index), 1, 1)
        Memory.delete(item.capture)
        item.capture = null
        item.kind    = .Image
        item.loaded  = false
        item.visible = false
    }

    // The first tile on screen is last in the index.
    view.items.swap(0, 99)
    expect view.startLoading()
    defer view.stopLoading()
    Swag.require(not view.priorityItems.isEmpty())
    Swag.require(view.priorityItems[0] == view.allItems[99])
    var visible: u64
    for item in view.items where item.visible
    {
        visible += 1
    }

    Swag.require(visible > 0 and visible < view.items.count)
    view.thread.wait()

    for item in view.items
    {
        item.visible = false
    }

    view.position.height = 0
    expect view.startLoading()
    visible = 0
    for item in view.items where item.visible
    {
        visible += 1
    }

    Swag.require(visible == LibraryInitialVisibleItems)
}

// Destroying a view joins its loader even when no close command was sent first.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let view = f.setupLibraryWnd().view

    func loadUntilStopped(thread: *const Thread)
    {
        while not thread.requestEnd.isRaised()
        {
            Thread.yield()
        }
    }

    expect view.thread.init(ref loadUntilStopped)
    expect view.thread.start()
    defer view.stopLoading()
    Swag.require(view.thread.isValid())

    view.destroyNow()
    Swag.require(not view.thread.isValid())
}

// Library actions can be exercised against an empty headless library window:
// sorting/filtering and command states do not require scanning the user's files.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    discard f.setupLibraryWnd()
    let libWnd = cast(*Wnd, f.main.libWnd)

    var sizeEvt = Gui.Testing.commandState(ActionRecentSize.LibBig)
    Swag.require(Gui.Testing.actionUpdate!{ActionRecentSize}(f.main, ActionRecentSize.LibBig, ref sizeEvt))
    Swag.require(not sizeEvt.checked)
    f.main.sendCommandEvent(ActionRecentSize.LibBig)
    Swag.require(f.main.libWnd.previewSize == .Big)
    var actionExecuted = Gui.Testing.actionExecute!{ActionRecentSize}(f.main, ActionRecentSize.LibMedium)
    Swag.require(actionExecuted)
    Swag.require(f.main.libWnd.previewSize == .Medium)
    actionExecuted = Gui.Testing.actionExecute!{ActionRecentSize}(f.main, ActionRecentSize.LibSmall)
    Swag.require(actionExecuted)
    Swag.require(f.main.libWnd.previewSize == .Small)

    var overlayEvt = Gui.Testing.commandState(ActionLibView.Ratings)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibView}(libWnd, ActionLibView.Ratings, ref overlayEvt))
    Swag.require(overlayEvt.checked)
    actionExecuted = Gui.Testing.actionExecute!{ActionLibView}(libWnd, ActionLibView.Ratings)
    Swag.require(actionExecuted)
    Swag.require(not f.main.libWnd.showRatingOverlay)
    actionExecuted = Gui.Testing.actionExecute!{ActionLibView}(libWnd, ActionLibView.LinkMarkers)
    Swag.require(actionExecuted)
    Swag.require(not f.main.libWnd.showLinkOverlay)

    Swag.require(ratingLabel(0) == appStrings().act_NoRating)
    Swag.require(ratingLabel(3) == appStrings().act_Rating3)
    Swag.require(ratingLabel(5) == appStrings().act_Rating5)

    with f.main.recentBar = Wnd.create!{Wnd}(f.main, {0, 0, 0, 128})
    {
        .dockStyle = .Bottom
    }

    actionExecuted = Gui.Testing.actionExecute!{ActionRecentSize}(f.main, ActionRecentSize.RecentSmall)
    Swag.require(actionExecuted)
    Swag.require(f.main.bottomSize == .Small)
    actionExecuted = Gui.Testing.actionExecute!{ActionRecentSize}(f.main, ActionRecentSize.RecentMedium)
    Swag.require(actionExecuted)
    Swag.require(f.main.bottomSize == .Medium)
    actionExecuted = Gui.Testing.actionExecute!{ActionRecentSize}(f.main, ActionRecentSize.RecentBig)
    Swag.require(actionExecuted)
    Swag.require(f.main.bottomSize == .Big)

    var evt = Gui.Testing.commandState(ActionLibSort.Recent)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibSort}(libWnd, ActionLibSort.Recent, ref evt))
    Swag.require(evt.checked)

    libWnd.sendCommandEvent(ActionLibSort.FileSize)
    Swag.require(f.main.libWnd.sortMethod == .FileSize)

    evt = Gui.Testing.commandState(ActionLibSort.Invert)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibSort}(libWnd, ActionLibSort.Invert, ref evt))
    Swag.require(not evt.name.isEmpty())
    Swag.require(not evt.disabled)

    libWnd.sendCommandEvent(ActionLibSort.Invert)
    Swag.require(f.main.libWnd.invertSort)

    libWnd.sendCommandEvent(ActionLibSort.Similar)
    evt = Gui.Testing.commandState(ActionLibSort.Invert)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibSort}(libWnd, ActionLibSort.Invert, ref evt))
    Swag.require(evt.disabled)

    evt = Gui.Testing.commandState(ActionLibFilter.LinkedImage)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibFilter}(libWnd, ActionLibFilter.LinkedImage, ref evt))
    Swag.require(evt.checked)
    libWnd.sendCommandEvent(ActionLibFilter.LinkedImage)
    Swag.require(not f.main.libWnd.showLinkedImage)

    f.main.libWnd.contentFilter     = .Images
    f.main.libWnd.favoritesOnly     = true
    f.main.libWnd.minimumRating     = 4
    f.main.libWnd.applicationFilter = "chrome"
    f.main.libWnd.tagFilter         = "docs"
    libWnd.sendCommandEvent(ActionLibFilter.Reset)
    Swag.require(f.main.libWnd.contentFilter == .All)
    Swag.require(not f.main.libWnd.favoritesOnly)
    Swag.require(f.main.libWnd.minimumRating == 0)
    Swag.require(f.main.libWnd.applicationFilter.isEmpty())
    Swag.require(f.main.libWnd.tagFilter.isEmpty())
    Swag.require(f.main.libWnd.showLinkedImage)

    evt = Gui.Testing.commandState(ActionLibSel.Right)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibSel}(libWnd, ActionLibSel.Right, ref evt))
    Swag.require(evt.disabled)

    // With a capture in the grid, the arrows are ready before one is chosen.
    discard testAddLibraryItem(f.main.libWnd.view, "capture", 10, 1)
    evt = Gui.Testing.commandState(ActionLibSel.Right)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibSel}(libWnd, ActionLibSel.Right, ref evt))
    Swag.require(not evt.disabled)
}

// Library view filtering, sorting and keyboard-style movement operate entirely
// on in-memory items; no filesystem scan or preview loading is required.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let lib  = f.setupLibraryWnd()
    let view = lib.view
    let wnd  = cast(*Wnd, lib)

    let old   = testAddLibraryItem(view, "old.scc", 10, 1)
    let big   = testAddLibraryItem(view, "big-linked.scc", 30, 3, "big.png")
    let dirty = testAddLibraryItem(view, "dirty-linked.scc", 20, 2, "dirty.png", linkedUpToDate: false)

    view.filterDay = 2
    view.filter()
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == dirty)
    view.filterDay = 0
    view.filter()

    lib.sortMethod = .FileSize
    lib.invertSort = false
    view.sort()
    Swag.require(view.items[0] == big)
    Swag.require(view.items[1] == dirty)
    Swag.require(view.items[2] == old)

    lib.invertSort = true
    view.sort()
    Swag.require(view.items[0] == old)
    Swag.require(view.items[1] == dirty)
    Swag.require(view.items[2] == big)

    lib.sortMethod = .Recent
    lib.invertSort = false
    view.sort()
    Swag.require(view.items[0] == big)
    Swag.require(view.items[1] == dirty)
    Swag.require(view.items[2] == old)

    old.capture!.capturedAt = testDate(4)
    let wasUpdating = g_UpdatingLib.load()
    defer g_UpdatingLib.store(wasUpdating)
    g_UpdatingLib.store(1)
    view.sort()
    Swag.require(view.items[0] == big)
    g_UpdatingLib.store(0)
    view.sort()
    Swag.require(view.items[0] == old)

    lib.showUnSavedLinkedImage = false
    view.filter()
    Swag.require(view.items.count == 2)
    Swag.require(view.items.contains(old))
    Swag.require(view.items.contains(big))
    Swag.require(not view.items.contains(dirty))

    lib.showUnSavedLinkedImage = true
    lib.showLinkedImage        = false
    view.filter()
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == old)

    lib.showLinkedImage = true
    view.filter()
    view.sort()

    wnd.sendCommandEvent(ActionLibFilter.UpToDateLinkedImage)
    Swag.require(not lib.showUpToDateLinkedImage)
    Swag.require(view.items.count == 2)
    Swag.require(view.items.contains(old))
    Swag.require(not view.items.contains(big))
    Swag.require(view.items.contains(dirty))

    wnd.sendCommandEvent(ActionLibFilter.UpToDateLinkedImage)
    wnd.sendCommandEvent(ActionLibFilter.UnSavedLinkedImage)
    Swag.require(not lib.showUnSavedLinkedImage)
    Swag.require(view.items.count == 2)
    Swag.require(view.items.contains(old))
    Swag.require(view.items.contains(big))
    Swag.require(not view.items.contains(dirty))

    wnd.sendCommandEvent(ActionLibFilter.UnSavedLinkedImage)
    wnd.sendCommandEvent(ActionLibFilter.UnLinkedImage)
    Swag.require(not lib.showUnLinkedImage)
    Swag.require(view.items.count == 2)
    Swag.require(not view.items.contains(old))
    Swag.require(view.items.contains(big))
    Swag.require(view.items.contains(dirty))

    wnd.sendCommandEvent(ActionLibFilter.UnLinkedImage)
    view.filter()
    view.sort()
    view.focusItem = 1
    wnd.sendCommandEvent(ActionLibSel.Home)
    Swag.require(view.focusItem == 0)
    Swag.require(view.selModel.isSelected(0))

    wnd.sendCommandEvent(ActionLibSel.Right)
    Swag.require(view.focusItem == 1)
    Swag.require(view.selModel.isSelected(1))
    Swag.require(not view.selModel.isSelected(0))

    wnd.sendCommandEvent(ActionLibSel.End)
    Swag.require(view.focusItem == 2)
    Swag.require(view.selModel.isSelected(2))

    wnd.sendCommandEvent(ActionLibSel.Left)
    Swag.require(view.focusItem == 1)

    lib.previewSize = .Medium
    view.setPosition({0, 0, 360, 420})
    view.focusItem = 0
    wnd.sendCommandEvent(ActionLibSel.Down)
    Swag.require(view.focusItem == 1)
    Swag.require(view.selModel.isSelected(1))

    wnd.sendCommandEvent(ActionLibSel.Up)
    Swag.require(view.focusItem == 0)
    Swag.require(view.selModel.isSelected(0))
}

// Deleting a multi-selection removes every selected capture, even though the
// onDeleteFile handler removes items from view.items as each file goes away
// (regression: iterating the list while it was mutated used to skip entries).
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    expect Library.init()
    g_Library.files.clear()
    g_Library.loaded = true
    g_Library.onDeleteFile.clear()

    f.main.libWnd = LibraryWnd.create(f.main)
    let lib  = f.main.libWnd
    let view = lib.view
    lib.fill()

    // The page keeps its cells until the whole batch left the library, and is rebuilt once.
    var shownMeanwhile: Array!{u64}
    g_Library.onDeleteFile += func|ref shownMeanwhile, view|(_) { shownMeanwhile.add(view.items.count) }

    // Three real capture files, registered in the library and the view.
    var paths: Array!{String}
    for idx in 3
    {
        let capture = Memory.new!{Capture}()
        capture.width, capture.widthOrg   = 8
        capture.height, capture.heightOrg = 6
        capture.backImg = Gui.Testing.indexedImage(8, 6)
        let path = testTempCapturePath()
        capture.file    = path
        capture.changed = true
        expect capture.save()
        Swag.require(File.exists(path))
        Memory.delete(capture)

        g_Library.addFile(path)
        discard testAddLibraryItem(view, path, size: 8, day: cast(u16, idx + 1))
        paths.add(path)
    }

    defer
    {
        for p in paths
        {
            discard catch File.delete(deref p)
            discard catch File.delete(Path.combine(Library.getTrashFolder(), Path.fileName(deref p)))
        }

        g_Library.files.clear()
        g_Library.onDeleteFile.clear()
    }

    Swag.require(view.items.count == 3)
    Swag.require(g_Library.files.count == 3)

    for idx in view.items.count
    {
        view.selModel.select(cast(u32, idx))
    }

    lib.removeSelected()
    Swag.require(shownMeanwhile.count == 3)
    for shown in shownMeanwhile
    {
        Swag.require(shown == 3)
    }

    // Every selection is gone from the view, the library, and its original location,
    // but soft-delete keeps a recoverable copy in the recycle bin.
    Swag.require(view.items.count == 0)
    Swag.require(g_Library.files.count == 0)
    for p in paths
    {
        Swag.require(not File.exists(deref p))
        Swag.require(File.exists(Path.combine(Library.getTrashFolder(), Path.fileName(deref p))))
    }
}

// A capture leaving the library takes its cell with it, and the selection and the focus stay on
// the captures they were on, although every cell after it moves back by one. The focus of the
// removed cell passes to the cell taking its place.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let view = f.setupLibraryWnd().view

    for name in ["a.scc", "b.scc", "c.scc", "d.scc"]
    {
        discard testAddLibraryItem(view, name, 10, 1)
    }

    view.selModel.select(2)
    view.focusItem = 2

    view.removeFiles([String.from("a.scc")])
    Swag.require(view.items.count == 3 and view.allItems.count == 3)
    Swag.require(view.items[1].fi.fullName == "c.scc")
    Swag.require(view.selModel.isSelected(1) and not view.selModel.isSelected(2))
    Swag.require(view.focusItem == 1)

    view.removeFiles([String.from("c.scc")])
    Swag.require(view.items.count == 2)
    Swag.require(view.selModel.isEmpty())
    Swag.require(view.items[view.focusItem].fi.fullName == "d.scc")
}

// Captures leaving together leave the keys where one of them alone would: on a selected capture
// that stays, else on the cell taking the place of the last one removed, else on the last cell.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let view = f.setupLibraryWnd().view

    for name in ["a.scc", "b.scc", "c.scc", "d.scc", "e.scc", "f.scc"]
    {
        discard testAddLibraryItem(view, name, 10, 1)
    }

    view.selModel.select(0)
    view.selModel.select(3)
    view.focusItem = 0
    view.removeFiles([String.from("a.scc"), String.from("absent.scc")])
    Swag.require(view.items.count == 5 and view.allItems.count == 5)
    Swag.require(view.selModel.isSelected(2) and view.selModel.selectedCount() == 1)
    Swag.require(view.items[view.focusItem].fi.fullName == "d.scc")

    // The order the files are given in changes nothing.
    view.removeFiles([String.from("d.scc"), String.from("b.scc")])
    Swag.require(view.items.count == 3)
    Swag.require(view.selModel.isEmpty())
    Swag.require(view.items[view.focusItem].fi.fullName == "e.scc")

    view.focusItem = 2
    view.removeFiles([String.from("f.scc"), String.from("e.scc")])
    Swag.require(view.items.count == 1 and view.focusItem == 0)

    view.removeFiles([String.from("c.scc")])
    Swag.require(view.items.isEmpty() and view.allItems.isEmpty() and view.focusItem == Swag.U32.Max)
}

// Whatever narrows or widens the page keeps the order the library is sorted by, and the cells it
// keeps selected.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.main.libWnd = LibraryWnd.create(f.main)
    let lib  = f.main.libWnd
    let view = lib.view

    func requireBySize(view: *LibraryView, count: u64)
    {
        Swag.require(view.items.count == count)
        for i in 1 until count
        {
            Swag.require(view.items[i - 1].fi.size > view.items[i].fi.size)
        }
    }

    // Neither the index nor the dates follow the sizes.
    discard testAddLibraryItem(view, "one.scc", 20, 4, title: "Login")
    let favorite = testAddLibraryItem(view, "two.scc", 40, 1, title: "Login")
    discard testAddLibraryItem(view, "three.scc", 10, 3)
    discard testAddLibraryItem(view, "four.scc", 30, 2, title: "Login")
    favorite.capture!.favorite = true
    lib.setSortMethod(.FileSize)
    requireBySize(view, 4)
    view.selModel.select(1)
    view.focusItem = 1

    lib.setSearch("login")
    requireBySize(view, 3)
    lib.setSearch("")
    requireBySize(view, 4)
    Swag.require(view.selModel.isSelected(1) and view.selModel.selectedCount() == 1 and view.focusItem == 1)
    Swag.require(view.items[1].fi.fullName == "four.scc")

    lib.favoritesOnly = true
    view.filter()
    requireBySize(view, 1)
    lib.favoritesOnly = false
    view.filter()
    requireBySize(view, 4)

    lib.applyDateFilter({year: testDate(3).year, month: testDate(3).month, day: 3})
    Swag.require(view.items.count == 1 and view.items[0].fi.size == 10)
    lib.applyDateFilter({})
    requireBySize(view, 4)

    lib.onLibraryFileDeleted("two.scc")
    requireBySize(view, 3)
}

// The search reads the name of a file, not the folder it stands in: every capture of the library
// shares that folder, and typing a word of its path would show them all.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let lib  = f.setupLibraryWnd()
    let view = lib.view

    discard testAddLibraryItem(view, Path.combine(Library.getFolder(), "alpha.scc"), 10, 1)
    discard testAddLibraryItem(view, Path.combine(Library.getFolder(), "swag logo.scc"), 10, 2)
    lib.setSearch("swag")
    Swag.require(view.items.count == 1 and view.items[0].name() == "swag logo")
    lib.setSearch("alpha")
    Swag.require(view.items.count == 1 and view.items[0].name() == "alpha")
}

// The library search box matches captures by title, linked image path or file name,
// case-insensitively; unrelated captures are filtered out of the visible set. Clearing
// the search restores the full list.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.main.libWnd = LibraryWnd.create(f.main)
    let lib  = f.main.libWnd
    let view = lib.view

    discard testAddLibraryItem(view, "alpha.scc", 10, 1, title: "Login screen")
    discard testAddLibraryItem(view, "beta.scc", 10, 2, "report.png", title: "Sales chart")
    discard testAddLibraryItem(view, "gamma.scc", 10, 3, title: "Login error")

    lib.setSearch("login")
    Swag.require(view.items.count == 2)

    lib.setSearch("REPORT")
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0].fi.fullName == "beta.scc")

    lib.setSearch("gamma")
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0].fi.fullName == "gamma.scc")

    lib.setSearch("nomatch")
    Swag.require(view.items.count == 0)

    lib.setSearch("")
    Swag.require(view.items.count == 3)
}

// Filling the date sidebar from a fresh (empty) list must open the year/month/day
// group lines correctly: the group trackers start null and the FIRST file already
// flushes/opens groups, so an uninitialized tracker would be read before any
// assignment (this crashed in release when showing the library view).
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.main.libWnd = LibraryWnd.create(f.main)
    let libWnd = f.main.libWnd

    let oldLibraryLoaded = g_Library.loaded
    var paths: Array!{String}
    var loadingStarted: bool
    defer
    {
        if loadingStarted
        {
            libWnd.view.thread.safeForceEnd()
            libWnd.view.thread.wait()
        }

        for path in paths
        {
            discard catch File.delete(deref path)
        }

        g_Library.files.clear()
        g_Library.loaded = oldLibraryLoaded
    }

    g_Library.loaded = true
    g_Library.files.clear()
    for index in 3
    {
        let capture = Memory.new!{Capture}()
        capture.width, capture.widthOrg   = 8
        capture.height, capture.heightOrg = 6
        capture.backImg = Gui.Testing.indexedImage(8, 6)
        let path = testTempCapturePath()
        capture.file    = path
        capture.changed = true
        expect capture.save()
        Memory.delete(capture)

        var fi: File.FileInfo
        fi.fullName = path
        if index == 0
        {
            fi.lastWriteTime.year  = 2024
            fi.lastWriteTime.month = 5
            fi.lastWriteTime.day   = 11
        }
        else if index == 1
        {
            fi.lastWriteTime.year  = 2024
            fi.lastWriteTime.month = 5
            fi.lastWriteTime.day   = 10
        }
        else
        {
            fi.lastWriteTime.year  = 2023
            fi.lastWriteTime.month = 1
            fi.lastWriteTime.day   = 2
        }

        g_Library.files.add(fi)
        paths.add(path)
    }

    Swag.require(libWnd.dateFilters.isEmpty())
    libWnd.fill()
    loadingStarted = true

    // The dates the lens offers: each year, then its months, then their days, newest first,
    // each with the captures it holds.
    Swag.require(libWnd.dateFilters.count == 7)
    Swag.require(libWnd.dateFilters[0].year == 2024 and
                 libWnd.dateFilters[0].month == 0 and
                 libWnd.dateFilters[0].count == 2)
    Swag.require(libWnd.dateFilters[1].month == 5 and
                 libWnd.dateFilters[1].day == 0 and
                 libWnd.dateFilters[1].count == 2)
    Swag.require(libWnd.dateFilters[2].day == 11 and libWnd.dateFilters[2].count == 1)
    Swag.require(libWnd.dateFilters[3].day == 10)
    Swag.require(libWnd.dateFilters[4].year == 2023 and libWnd.dateFilters[4].count == 1)
    Swag.require(libWnd.dateFilters[5].month == 1 and libWnd.dateFilters[6].day == 2)
    Swag.require(libWnd.view.items.count == 3)

    // The library tab counts the captures the first fill listed, not the empty page before it.
    Swag.require(libWnd.folderTabs.items[0]!.count == "3")

    // Narrowing to a date keeps its captures only.
    libWnd.applyDateFilter(libWnd.dateFilters[3])
    Swag.require(libWnd.view.items.count == 1)
    libWnd.applyDateFilter({})
    Swag.require(libWnd.view.items.count == 3)

    // A second fill of the same revision keeps the dates as they are.
    libWnd.fill()
    Swag.require(libWnd.dateFilters.count == 7)
}

// Source metadata, tags, favorites and ratings are first-class filters, and the sort
// families use the same metadata rather than falling back to file-system accidents.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let lib  = f.setupLibraryWnd()
    let view = lib.view

    let chrome = testAddLibraryItem(view, "chrome.scc", 30, 2, title: "Documentation")
    chrome.capture!.sourceKind       = .Screen
    chrome.capture.sourceApplication = "chrome"
    chrome.capture.sourceWindowTitle = "Swag language reference"
    chrome.capture.tags.add("docs")
    chrome.capture.favorite = true
    chrome.capture.rating   = 5
    chrome.width            = 1920
    chrome.height           = 1080

    let slack = testAddLibraryItem(view, "slack.scc", 20, 3, title: "Team")
    slack.capture!.sourceKind       = .Screen
    slack.capture.sourceApplication = "slack"
    slack.capture.sourceWindowTitle = "Engineering"
    slack.capture.tags.add("work")
    slack.capture.rating = 2
    slack.width          = 800
    slack.height         = 600

    let imported = testAddLibraryItem(view, "imported.scc", 10, 1, "photo.png", title: "Photo")
    imported.capture!.sourceKind = .ImageFile
    imported.width  = 400
    imported.height = 300

    with let image = view.allItems.addNew()
    {
        .fi.fullName = "wallpaper.png"
        .kind        = .Image
        .loaded      = true
        .width       = 2560
        .height      = 1440
    }

    view.items.add(image)

    lib.contentFilter = .ScreenCaptures
    view.filter()
    Swag.require(view.items.count == 2)
    Swag.require(view.items.contains(chrome))
    Swag.require(view.items.contains(slack))

    lib.contentFilter = .Images
    view.filter()
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == image)

    // An animation is a capture with a length.
    slack.capture.media = .Animation
    slack.capture.timeline.duration = 12_000_000
    lib.contentFilter   = .Animations
    view.filter()
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == slack)
    slack.capture.media = .Picture

    lib.contentFilter     = .All
    lib.applicationFilter = "CHROME"
    view.filter()
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == chrome)

    lib.applicationFilter.clear()
    lib.tagFilter = "DOCS"
    view.filter()
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == chrome)

    lib.tagFilter.clear()
    lib.favoritesOnly = true
    view.filter()
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == chrome)

    lib.favoritesOnly = false
    lib.minimumRating = 3
    view.filter()
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == chrome)

    lib.minimumRating = 0
    lib.setSearch("language reference")
    Swag.require(view.items.count == 1)
    Swag.require(view.items[0] == chrome)
    lib.setSearch("")

    lib.sortMethod = .Application
    view.sort()
    Swag.require(view.items.back() == slack)

    lib.sortMethod = .Dimensions
    view.sort()
    Swag.require(view.items[0] == image)

    lib.sortMethod = .Name
    view.sort()
    Swag.require(view.items[0] == chrome)

    for item, i in view.items where item == slack
    {
        view.setFocusItem(cast(u32, i))
    }

    lib.sortMethod = .Dimensions
    view.sort()
    Swag.require(view.focusItem < view.items.count)
    Swag.require(view.items[view.focusItem] == slack)
    Swag.require(view.selModel.isSelected(view.focusItem))
}

// A regular image file is decoded into its own preview item. It never masquerades as a
// Capture until the user opens it in the editor.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let lib  = f.setupLibraryWnd()
    let view = lib.view

    let path = Gui.Testing.tempFilePath("capture-library-image-", ".png")
    defer discard catch File.delete(path)
    var source = Gui.Testing.indexedImage(48, 32)
    expect source.save(path)

    with let item = view.allItems.addNew()
    {
        .fi.fullName = path
        .kind        = .Image
    }

    view.items.add(item)
    view.loadOne(item)

    Swag.require(item.loaded)
    Swag.require(not item.capture)
    Swag.require(item.image.isValid())
    Swag.require(item.width == 48)
    Swag.require(item.height == 32)
    Swag.require(item.haar.size != 0)

    f.main.libraryMode = true
    view.focusItem     = 0
    var deleteState = Gui.Testing.commandState(ActionFile.DeleteCapture)
    Swag.require(Gui.Testing.actionUpdate!{ActionFile}(f.main, ActionFile.DeleteCapture, ref deleteState))
    Swag.require(deleteState.disabled)
}

// The root is configurable, indexes captures and ordinary images together, and remains
// the destination used for newly created capture files.
#test
{
    testUseScratchLibrary()
    let root = Gui.Testing.tempFilePath("capture-library-root-", "")
    expect Directory.create(root)

    let capturePath = Path.combine(root, "sample.scc")
    let imagePath   = Path.combine(root, "sample.png")
    defer
    {
        discard catch File.delete(capturePath)
        discard catch File.delete(imagePath)
        discard catch Directory.delete(Path.combine(root, ".trash"))
        discard catch Directory.delete(root)
        discard catch g_Library.setFolder("")
    }

    let capture = Memory.new!{Capture}()
    capture.width, capture.widthOrg   = 8
    capture.height, capture.heightOrg = 6
    capture.backImg                   = Gui.Testing.indexedImage(8, 6)
    capture.file                      = capturePath
    capture.changed                   = true
    expect capture.save()
    Swag.require(Capture.isFile(capturePath))

    // A listing classifies by name, so a folder of several hundred captures is not opened
    // once per row before the window can show anything.
    Swag.require(Capture.isFileName(capturePath))
    Swag.require(not Capture.isFileName(imagePath))
    Memory.delete(capture)

    var image = Gui.Testing.indexedImage(10, 7)
    expect image.save(imagePath)

    let previousRoot = Library.getFolder()
    var invalidRootErrorOutcome: Swag.Error
    discard catch g_Library.setFolder(capturePath) into invalidRootErrorOutcome
    let invalidRootError = invalidRootErrorOutcome.value()
    Swag.require(invalidRootError != null)
    Swag.require(Library.getFolder() == previousRoot)

    expect g_Library.setFolder(root)
    g_Library.fill()
    Swag.require(Library.getFolder() == root)
    Swag.require(g_Library.files.count == 2)
    let generatedFile      = Library.newFileName()
    let generatedDirectory = Path.directoryName(generatedFile)
    Swag.require(generatedDirectory != null)
    Swag.require(Path.equals(generatedDirectory, root))
    Swag.require(Path.lowercaseExtension(generatedFile) == CaptureFileExtension)
}

// The library page keeps its header on every folder: the quiet menus and the search stand on the
// row of the title, the captures start under the tabs, and nothing boxes either.
#test
{
    var f: HeadlessFixture
    f.setup(width: 1100, height: 700)
    defer f.shutdown()

    g_Library.loaded = true
    g_Library.files.clear()
    f.main.libWnd = LibraryWnd.create(f.main)
    with let lib = f.main.libWnd
    {
        .setPosition({0, 0, 1100, 700})
        .applyLayout()
        .commandBar.computeLayout()
    }

    Swag.require((lib.folderBtn.text()).count != 0)
    Swag.require(lib.commandBar.children.count == 3)
    Swag.require(lib.filterBtn.position.x - lib.viewBtn.position.right() == LibButtonGap)
    Swag.require(lib.folderBtn.position.x - lib.filterBtn.position.right() == LibButtonGap)
    Swag.require(lib.searchEdit.surfaceRect().right() == lib.surfaceRect().right() - LibraryPageMargin)
    Swag.require(lib.captureHost.position.y >= lib.header.position.bottom())
    Swag.require(lib.captureHost.backgroundStyle == .Transparent)

    // The loading mark sits between the tabs and the grid. Menu anchors and search keep their
    // screen rectangles throughout a refresh.
    let controls: [4] *Wnd = [lib.viewBtn, lib.filterBtn, lib.folderBtn, lib.searchEdit]
    var bounds:   [4] Math.Rectangle
    for control, i in controls
    {
        bounds[i] = control.surfaceRect()
    }

    let spinner = lib.view.imgSpin
    Swag.require(not spinner.isLocallyVisible())
    spinner.show()
    lib.applyLayout()
    Swag.require(spinner.surfaceRect().y >= lib.folderTabs.surfaceRect().bottom())
    Swag.require(spinner.surfaceRect().bottom() <= lib.captureHost.surfaceRect().y)
    for control, i in controls
    {
        Swag.require(control.surfaceRect() == bounds[i])
    }

    spinner.hide()
    lib.applyLayout()
    for control, i in controls
    {
        Swag.require(control.surfaceRect() == bounds[i])
    }

    lib.setTrashMode(true)
    Swag.require(lib.header.isLocallyVisible() and lib.titleLabel.name == appStrings().act_RecycleBin)
    lib.setTrashMode(false)
    Swag.require(lib.titleLabel.name == appStrings().act_Library)

    let chrome = testAddLibraryItem(lib.view, "chrome.scc", 10, 1)
    chrome.capture!.sourceApplication = "Chrome"
    chrome.capture.sourceExecutable   = Env.executablePath()
    chrome.capture.tags.add("docs")
    let slack = testAddLibraryItem(lib.view, "slack.scc", 10, 2)
    slack.capture!.sourceApplication = "Slack"
    slack.capture.tags.add("work")
    lib.refreshAutomaticFilters()

    Swag.require(lib.sidebarApplications.count == 2)
    Swag.require(lib.sidebarApplications[0].name == "Chrome")
    Swag.require(lib.sidebarApplications[0].executable == Env.executablePath())
    Swag.require(lib.sidebarApplications[0].count == 1)
    Swag.require(lib.sidebarTags.count == 2)

    // Comparing unchanged filters only borrows their elements. A copied array would try to
    // allocate through its retained allocator and turn this no-op refresh into a panic.
    let applicationsAllocator = lib.sidebarApplications.allocator
    let tagsAllocator         = lib.sidebarTags.allocator
    var rejectAllocator: LibraryRejectAllocator
    let reject: IAllocator    = ref rejectAllocator
    lib.sidebarApplications.allocator = reject
    lib.sidebarTags.allocator         = reject
    defer
    {
        lib.sidebarApplications.allocator = applicationsAllocator
        lib.sidebarTags.allocator         = tagsAllocator
    }

    lib.refreshAutomaticFilters()

    // The applications are lens entries; choosing one narrows the library to it.
    var results: Lens.Results
    lib.describeLens(ref results)
    var chromeEntry: maybe *Lens.Entry
    for section in results.sections where section!.label == appStrings().act_Application
    {
        for ref entry in section.entries where entry.title == "Chrome"
        {
            chromeEntry = entry
        }
    }

    let command = unwrap chromeEntry
    Swag.require(command.id == ActionLibFilter.Application and command.target == lib)
    lib.sendCommandEvent(command.id, command.arguments[0])
    Swag.require(lib.applicationFilter == "Chrome")
    Swag.require(lib.view.items.count == 1)
    Swag.require(lib.view.items[0] == chrome)

    // The tags are chips: choosing one narrows the library to it and leaves the application.
    lib.sendCommandEvent(ActionLibFilter.Application)
    var workChip: maybe *IconButton
    for child in lib.tagChips.children
    {
        let chip = assume cast(*IconButton, child)
        if chip.text() == "work"
        {
            workChip = chip
        }
    }

    f.gui.clickWnd(unwrap workChip)
    Swag.require(lib.applicationFilter.isEmpty())
    Swag.require(lib.tagFilter == "work")
    Swag.require(lib.view.items.count == 1)
    Swag.require(lib.view.items[0] == slack)
}

// A loaded preview only refreshes what the captures hold: a new tag becomes a chip, while the
// dates and the folder tabs, which follow the files and list the folders from disk, wait for a
// forced refresh.
#test
{
    var f: HeadlessFixture
    f.setup(width: 1100, height: 700)
    defer f.shutdown()

    g_Library.loaded = true
    g_Library.files.clear()
    defer g_Library.files.clear()
    f.main.libWnd = LibraryWnd.create(f.main)
    let lib = f.main.libWnd

    let item = testAddLibraryItem(lib.view, "tagged.scc", 10, 1)
    item.capture!.tags.add("docs")
    g_Library.files.add(item.fi)

    lib.refreshAutomaticFilters()
    Swag.require(lib.sidebarTags.count == 1)
    Swag.require(lib.tagChips.children.count == 1)
    Swag.require(lib.dateFilters.isEmpty())

    lib.refreshAutomaticFilters(force: true)
    Swag.require(lib.dateFilters.count == 3)
}

// The applications and the tags are counted in one pass. A lens row keeps its own copy of the
// name it narrows to, so it still names its application after a load replaced the lists.
#test
{
    var f: HeadlessFixture
    f.setup(width: 1100, height: 700)
    defer f.shutdown()

    g_Library.loaded = true
    g_Library.files.clear()
    f.main.libWnd = LibraryWnd.create(f.main)
    let lib = f.main.libWnd

    let chrome = testAddLibraryItem(lib.view, "chrome.scc", 10, 1)
    chrome.capture!.sourceApplication = "Chrome"
    chrome.capture.tags.add("docs")
    let other = testAddLibraryItem(lib.view, "other.scc", 10, 2)
    other.capture!.sourceApplication = "chrome"
    other.capture.tags.add("Docs")
    other.capture.tags.add("work")
    for index in 64
    {
        let name = Format.toString("bulk%.scc", index)
        let item = testAddLibraryItem(lib.view, name, 10, cast(u16, index + 3))
        item.capture!.tags.add(Format.toString("tag%", index))
    }

    let duplicate = testAddLibraryItem(lib.view, "duplicate.scc", 10, 68)
    duplicate.capture!.tags.add("DOCS")

    let filters = lib.collectNamedFilters()
    Swag.require(filters.applications.count == 1 and filters.applications[0].count == 2)
    Swag.require(filters.tags.count == 66 and filters.tags[0].name == "docs" and filters.tags[0].count == 3)

    lib.refreshAutomaticFilters()
    var results: Lens.Results
    lib.describeLens(ref results)
    var chromeCommand: Lens.Entry
    for section in results.sections where section!.label == appStrings().act_Application
    {
        for ref entry in section.entries where entry.title == "Chrome"
        {
            chromeCommand = deref entry
        }
    }

    let slack = testAddLibraryItem(lib.view, "slack.scc", 10, 3)
    slack.capture!.sourceApplication = "Slack"
    lib.refreshAutomaticFilters()
    Swag.require(lib.sidebarApplications.count == 2)
    Swag.require(lib.currentFilterNames(applications: true).count == 2)

    Swag.require(chromeCommand.id == ActionLibFilter.Application and
                 chromeCommand.arguments.count == 1 and
                 chromeCommand.arguments[0] == "name: Chrome")
    registerLibraryActions(f.main)
    f.main.libraryMode = true
    let arguments = CommandLine.argumentViews(chromeCommand.arguments.toSlice())
    f.main.sendCommandEvent(chromeCommand.id, arguments.toSlice())
    Swag.require(lib.applicationFilter == "Chrome")
    Swag.require(f.main.sendComputeCommandStateEvent(ActionLibFilter.Menu).accepted)
    f.main.sendCommandEvent(ActionLibFilter.Tag, ["name:", "docs"])
    Swag.require(lib.tagFilter == "docs")
    f.main.sendCommandEvent(ActionLibFilter.Tag, ["name: "])
    Swag.require(lib.tagFilter.isEmpty())
}

// At rest the lens offers what can be done with the chosen captures — open, export, tags,
// favourite, move, delete — and their rating as one row of segments, then what the page shows;
// with none chosen, what the page shows only.
#test
{
    var f: HeadlessFixture
    f.setup(width: 1100, height: 700)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    g_Library.loaded = true
    g_Library.files.clear()
    f.main.libWnd = LibraryWnd.create(f.main)
    let lib = f.main.libWnd
    lib.setPosition({0, 0, 1100, 700})
    lib.applyLayout()
    f.main.libraryMode = true

    // The first capture is a real file, so rating it writes the file and reads it back.
    let path = testTempCapturePath()
    defer discard catch File.delete(path)
    let saved = Memory.new!{Capture}()
    saved.width, saved.widthOrg   = 8
    saved.height, saved.heightOrg = 6
    saved.backImg                 = Gui.Testing.indexedImage(8, 6)
    saved.file                    = path
    saved.rating                  = 3
    saved.changed                 = true
    expect saved.save()
    Memory.delete(saved)

    let first = testAddLibraryItem(lib.view, path, 10, 1)
    first.capture!.rating = 3
    discard testAddLibraryItem(lib.view, "second.scc", 10, 2)

    var none: Lens.Results
    lib.describeLensRest(ref none)
    Swag.require(none.sections.count == 1)
    let filter = unwrap none.sections[0]
    Swag.require(filter.label == appStrings().ui_BarFilter and filter.inline)
    Swag.require(filter.entries.count == ContentFilterIds.count)

    lib.view.selModel.select(0)
    lib.view.focusItem = 0
    var chosen: Lens.Results
    lib.describeLensRest(ref chosen)
    Swag.require(chosen.sections.count == 3)

    let texts   = appStrings()
    let actions = unwrap chosen.sections[0]
    Swag.require(actions.label == texts.lens_Selection)
    let titles = [texts.act_OpenSelected, texts.act_ExportSelected, texts.act_EditTags, texts.act_FavoriteCapture, texts.act_MoveSelected, texts.act_Delete]
    Swag.require(actions.entries.count == 6)
    for title, i in titles
    {
        Swag.require(actions.entries[i].title == title)
    }

    Swag.require(actions.entries[0].glyph.isValid() and actions.entries[0].shortcut == Input.formatKeyShortcut(.None, .Return))
    Swag.require(actions.entries[5].glyph.isValid() and actions.entries[5].shortcut == Input.formatKeyShortcut(.None, .Delete))

    let rating = unwrap chosen.sections[1]
    Swag.require(rating.label == texts.act_Rating and rating.inline and rating.entries.count == 6)
    for entry, i in rating.entries
    {
        Swag.require(entry.checked == (i == 3))
    }

    Swag.require(rating.entries[0].paint == null and rating.entries[0].shortcut == "0")
    Swag.require(rating.entries[1].paint != null and rating.entries[1].paintWidth == RatingStarSize)
    Swag.require(rating.entries[5].paint != null and rating.entries[5].paintWidth == 5 * RatingStarSize + 4 * RatingStarGap)
    Swag.require(chosen.sections[2]!.label == texts.ui_BarFilter)

    // Choosing a segment rates the chosen captures.
    let rate = rating.entries[5]
    Swag.require(rate.id == RatingCommandIds[5] and rate.target == lib)
    lib.sendCommandEvent(rate.id)
    Swag.require(first.capture.rating == 5)
}

// A capture moved to a folder leaves the library for it, and comes back when moved to the library.
#test
{
    testUseScratchLibrary()
    let root = Gui.Testing.tempFilePath("capture-library-move-", "")
    expect Directory.create(root)
    let elsewhere = Gui.Testing.tempFilePath("capture-library-elsewhere-", "")
    expect Directory.create(elsewhere)
    defer
    {
        discard catch Directory.delete(Path.combine(root, ".trash"))
        discard catch Directory.delete(root)
        discard catch Directory.delete(elsewhere)
        discard catch g_Library.setFolder("")
    }

    let path    = Path.combine(root, "moved.scc")
    let capture = Memory.new!{Capture}()
    capture.width, capture.widthOrg   = 8
    capture.height, capture.heightOrg = 6
    capture.backImg                   = Gui.Testing.indexedImage(8, 6)
    capture.file                      = path
    capture.changed                   = true
    expect capture.save()
    Memory.delete(capture)

    expect g_Library.setFolder(root)
    g_Library.fill()
    Swag.require(g_Library.files.count == 1)

    let away = g_Library.moveTo(path, elsewhere)
    Swag.require(not away.isEmpty() and File.exists(away) and not File.exists(path))
    Swag.require(g_Library.files.isEmpty())

    let back = g_Library.moveTo(away, Library.getFolder())
    Swag.require(not back.isEmpty() and File.exists(back) and not File.exists(away))
    Swag.require(g_Library.files.count == 1)
    discard catch File.delete(back)
}

// The library page binds its keys: Enter opens the chosen capture, Delete deletes it, 0 to 5 rate it
// and / reaches the field filtering the grid.
#test
{
    var f: HeadlessFixture
    f.setup(width: 1100, height: 700)
    defer f.shutdown()

    g_Library.loaded = true
    g_Library.files.clear()
    f.main.libWnd = LibraryWnd.create(f.main)
    let lib = f.main.libWnd
    lib.setPosition({0, 0, 1100, 700})
    lib.applyLayout()

    Swag.require(lib.keyShortcut(.None, .Return) == ActionLibSel.Open)
    Swag.require(lib.keyShortcut(.None, .Delete) == ActionLibSel.Delete)
    Swag.require(lib.keyShortcut(.None, .D3) == ActionLibSel.Rate3)
    Swag.require(lib.keyShortcut(.None, .Oem2) == ActionLibSel.Search)

    // / reaches the filter field, where the next keys are typed.
    discard testAddLibraryItem(lib.view, "first.scc", 10, 1)
    lib.view.setFocus()
    f.gui.keyPress(.Oem2)
    Swag.require(lib.searchEdit.hasFocus())
}

// A library folder whose parents are missing, as the documents folder of a new account can be,
// is created with them rather than stopping the application before its first window.
#test
{
    testUseScratchLibrary()
    defer discard catch g_Library.setFolder("")

    let folder = Path.combine(Env.sandboxRoot(), "newaccount", "Documents", "Swag Capture")
    expect g_Library.setFolder(folder)
    Swag.require(Directory.exists(folder))
    Swag.require(Directory.exists(Path.combine(folder, ".trash")))
}

// Ordering by similarity waits for the loader: while previews still stream in, a refresh of the
// list keeps the order it has, and the refresh after the last preview places each capture
// after the one it looks most like.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer
    {
        g_UpdatingLib.store(0)
        f.shutdown()
    }

    let lib  = f.setupLibraryWnd()
    let view = lib.view

    func features(topLeft, topRight, bottomLeft, bottomRight: Color)->ImageStatistics.HaarFeatures
    {
        var image = Image.create(32, 32, .BGRA8)
        image.fillGradient(topLeft, topRight, bottomLeft, bottomRight)
        return ImageStatistics.quickExtractHaarFeatures(image, 32)
    }

    // Two left-to-right ramps, nearly equal, and one top-to-bottom ramp.
    let across = testAddLibraryItem(view, "across.scc", 10, 1)
    let down   = testAddLibraryItem(view, "down.scc", 10, 1)
    let nearly = testAddLibraryItem(view, "nearly.scc", 10, 1)
    let gray   = Color.fromRgb(24, 24, 24)
    across.haar    = features(Argb.Black, Argb.White, Argb.Black, Argb.White)
    down.haar      = features(Argb.Black, Argb.Black, Argb.White, Argb.White)
    nearly.haar    = features(gray, Argb.White, gray, Argb.White)
    lib.sortMethod = .Similar

    g_UpdatingLib.store(1)
    view.sort()
    Swag.require(view.items[0] == across and view.items[1] == down and view.items[2] == nearly)

    g_UpdatingLib.store(0)
    view.sort()
    Swag.require(view.items[0] == across and view.items[1] == nearly and view.items[2] == down)

    // A search keeps that order, and clearing it brings every capture back to its place.
    nearly.capture!.title = "Kept"
    down.capture!.title   = "Kept"
    lib.setSearch("kept")
    Swag.require(view.items.count == 2 and view.items[0] == nearly and view.items[1] == down)
    lib.setSearch("")
    Swag.require(view.items[0] == across and view.items[1] == nearly and view.items[2] == down)

    // A capture ranked since then takes its place among the others.
    let twin = testAddLibraryItem(view, "twin.scc", 10, 1)
    twin.haar = down.haar
    view.sort()
    Swag.require(view.items[0] == across and view.items[1] == nearly)
    Swag.require(view.items[2] == down and view.items[3] == twin)
}

// A long page title takes room from the search before it is cut: the search narrows down to its
// minimum, and the title never runs under the menus beside it.
#test
{
    var f: HeadlessFixture
    f.setup(1024, 600)
    defer f.shutdown()
    f.main.libWnd = LibraryWnd.create(f.main)
    let libWnd = f.main.libWnd
    libWnd.setPosition({0, 0, 1024, 600})
    libWnd.applyLayout()
    Swag.require(libWnd.searchEdit.position.width == LibrarySearchWidth)

    libWnd.titleLabel.setText("Bibliothèque de captures")
    libWnd.fitTitleRow()
    libWnd.applyLayout()
    let label = libWnd.titleLabel
    let title = Painter.measureString(label.text(), unwrap label.font().regular).width
    Swag.require(libWnd.searchEdit.position.width < LibrarySearchWidth)
    Swag.require(title <= label.position.width + 1 or libWnd.searchEdit.position.width == LibrarySearchMin)
    Swag.require(label.position.right() <= libWnd.commandBar.position.x + 0.5)
}

// The quiet menus of the page take the width of their words again in another language, rather
// than keeping the width of the English ones and cutting the French.
#test
{
    var f: HeadlessFixture
    f.setup(1024, 600)
    defer f.shutdown()
    defer discard catch f.gui.app.setLanguage(Gui.ReferenceLanguage)
    f.main.libWnd = LibraryWnd.create(f.main)
    let libWnd = f.main.libWnd
    libWnd.setPosition({0, 0, 1024, 600})

    expect f.gui.app.setLanguage("fr")
    libWnd.applyLanguage()
    libWnd.applyLayout()
    Swag.require(libWnd.viewBtn.text() == appStrings().ui_BarView)
    for button in [libWnd.viewBtn, libWnd.filterBtn, libWnd.folderBtn]
    {
        Swag.require(button.position.width >= Math.floor(button.itf.measureContent({}).x))
    }
}

// Runs one keyboard command of the library grid as its shortcut does: only when it is enabled.
func testLibraryKey(lib: *Wnd, id: WndId)
{
    var state = Gui.Testing.commandState(id)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibSel}(lib, id, ref state))
    if not state.disabled
    {
        Swag.require(Gui.Testing.actionExecute!{ActionLibSel}(lib, id))
    }
}

// The arrows walk the library grid by cell and by row. With no capture chosen, the first arrow
// starts on the first one; Down over a shorter last row lands on its last capture; Home and End
// need no chosen capture.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    let lib  = f.setupLibraryWnd()
    let wnd  = cast(*Wnd, lib)
    let view = lib.view
    let n    = view.numImagesPerLine()
    Swag.require(n >= 2)
    for index in n * 2 + 1
    {
        discard testAddLibraryItem(view, Format.toString("capture-%", index), 10, 1)
    }

    let last = n * 2

    testLibraryKey(wnd, ActionLibSel.Right)
    Swag.require(view.focusItem == 0 and view.selModel.isSelected(0))
    testLibraryKey(wnd, ActionLibSel.Right)
    Swag.require(view.focusItem == 1 and view.selModel.isSelected(1) and not view.selModel.isSelected(0))
    testLibraryKey(wnd, ActionLibSel.Down)
    Swag.require(view.focusItem == n + 1)
    testLibraryKey(wnd, ActionLibSel.Down)
    Swag.require(view.focusItem == last)
    testLibraryKey(wnd, ActionLibSel.Down)
    Swag.require(view.focusItem == last)
    testLibraryKey(wnd, ActionLibSel.Right)
    Swag.require(view.focusItem == last)
    testLibraryKey(wnd, ActionLibSel.Up)
    Swag.require(view.focusItem == n)
    testLibraryKey(wnd, ActionLibSel.Left)
    Swag.require(view.focusItem == n - 1)
    testLibraryKey(wnd, ActionLibSel.Home)
    Swag.require(view.focusItem == 0)
    testLibraryKey(wnd, ActionLibSel.Up)
    testLibraryKey(wnd, ActionLibSel.Left)
    Swag.require(view.focusItem == 0)

    view.clearSelection()
    testLibraryKey(wnd, ActionLibSel.End)
    Swag.require(view.focusItem == last and view.selModel.isSelected(last))
    view.clearSelection()
    testLibraryKey(wnd, ActionLibSel.Down)
    Swag.require(view.focusItem == 0)

    // An empty grid has nothing to walk, and Open needs a chosen capture.
    var state = Gui.Testing.commandState(ActionLibSel.Open)
    view.clearSelection()
    Swag.require(Gui.Testing.actionUpdate!{ActionLibSel}(wnd, ActionLibSel.Open, ref state))
    Swag.require(state.disabled)
    view.items.clear()
    state = Gui.Testing.commandState(ActionLibSel.Home)
    Swag.require(Gui.Testing.actionUpdate!{ActionLibSel}(wnd, ActionLibSel.Home, ref state))
    Swag.require(state.disabled)
}

// Walking the grid with the keyboard scrolls the least that shows the whole chosen capture: one
// row at a time going down, and back as little going up.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    f.gui.surfaceWnd.view = f.main
    f.main.libWnd         = LibraryWnd.create(f.main)
    let lib = f.main.libWnd
    let wnd = cast(*Wnd, lib)
    lib.setPosition({0, 0, 900, 600})
    lib.applyLayout()
    for index in 30
    {
        discard testAddLibraryItem(lib.view, Format.toString("capture-%", index), 10, 1)
    }

    let wasDirty = g_DirtyList.load()
    defer g_DirtyList.store(wasDirty)
    g_DirtyList.store(0)
    f.gui.paint(lib)

    let view   = lib.view
    let scroll = view.scrollWnd
    let rows   = (30 + view.numImagesPerLine() - 1) / view.numImagesPerLine()
    testLibraryKey(wnd, ActionLibSel.Home)
    Swag.require(scroll.scrollPosition().y == 0)

    func shown(view: *LibraryView)->bool
    {
        let rect = view.items[view.focusItem].rect
        let top  = view.scrollWnd.scrollPosition().y
        return rect.y - LibraryCellRing >= top - 0.5 and rect.bottom() + LibraryCellRing <= top + view.position.height + 0.5
    }

    var previous = 0_f32
    for _ in rows - 1
    {
        testLibraryKey(wnd, ActionLibSel.Down)
        f.gui.paint(lib)
        Swag.require(shown(view))
        let top = scroll.scrollPosition().y
        Swag.require(top - previous <= view.items[view.focusItem].rect.height + LibraryRowGap + 0.5)
        previous = top
    }

    Swag.require(previous > 0)

    for _ in rows - 1
    {
        testLibraryKey(wnd, ActionLibSel.Up)
        f.gui.paint(lib)
        Swag.require(shown(view))
    }

    Swag.require(scroll.scrollPosition().y == 0)
}

// Library keys are live as soon as the page opens. A context click moves the file-specific
// target within a multiple selection, and Ctrl-clicking the last cell clears the selection.
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    g_Library.loaded = true
    main.swapLibraryMode()
    let library = main.libWnd
    host.keyPress(.F, .Control)
    Swag.require(library.searchEdit.hasFocus())
    host.keyPress(.Escape)

    let view = library.view
    Swag.require(view.hasFocus())
    host.keyPress(.F, .Control)
    host.keyPress(.Return)
    Swag.require(view.hasFocus())
    discard testAddLibraryItem(view, "first.scc", 10, 1)
    discard testAddLibraryItem(view, "second.scc", 10, 2)
    main.applyLayout()
    host.paint(main)
    view.setFocusItem(0)
    view.selectAt(1, extend: false, toggle: true)
    Swag.require(view.focusItem == 1 and view.selModel.isSelected(0) and view.selModel.isSelected(1))
    Swag.require(main.sendComputeCommandStateEvent(ActionImage.ResizeImage).disabled)

    var checked: bool
    host.app.sigFrame += func|host = ref host, view, checked = ref checked|(_)
    {
        if deref checked or not host.capturedPopupMenu()
        {
            return
        }

        deref checked = true
        Swag.require(view.focusItem == 0 and view.selModel.isSelected(0) and view.selModel.isSelected(1))
        Swag.require(host.dismissPopupMenu())
    }

    host.click(view.localToSurface(view.items[0].rect.center()), Input.MouseButton.Right)
    host.app.sigFrame.clear()
    Swag.require(checked)

    view.selectAt(0, extend: false, toggle: true)
    view.selectAt(1, extend: false, toggle: true)
    Swag.require(not library.hasSelected() and view.focusItem == Swag.U32.Max)
    main.swapLibraryMode()
    Swag.require(main.sizeReading.isLocallyVisible() and main.zoomReading.isLocallyVisible())
}
