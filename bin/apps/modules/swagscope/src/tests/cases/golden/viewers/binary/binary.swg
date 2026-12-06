#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Viewers

func completeBinaryViewerWindow(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    completeViewerWindowClassification(host, window)

    var steps = 0_u32
    while window.activeChoiceIndex < window.instances.count and steps < 10_000
    {
        let instance = ref window.instances[window.activeChoiceIndex]
        if not instance.view or not instance.isLoading or not instance.isLoading()
        {
            break
        }

        Threading.Thread.sleep(1_ms)
        host.fireTimers()
        steps += 1
    }
}

// The tree the view builds is the report, and the search the host runs lands in it.
#[Swag.TestTag("golden")]
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_view", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(1100, 640)

    let view = binaryTestViewer(ref host, fileName, 1100, 600)
    Swag.require(view.rowLines.count == view.doc.report.rows.count)
    Swag.require(not view.list.iconMarginFirstCol)
    Swag.require(Utf8.contains(view.details.toSlice(), "PE32+"))

    // The groups the report opened are visible; the ones it did not are folded away.
    let opened = view.list.lineCount()
    Swag.require(opened > 4 and opened < cast(u32, view.doc.report.rows.count))

    let expandState = view.sendComputeCommandStateEvent(Binary.Action.ExpandAll)
    Swag.require(expandState.name == Binary.texts().ui_MenuExpand)
    Swag.require(expandState.shortcut == "Ctrl E")
    Swag.require(not expandState.updatedFields.has(.Checked))
    let collapseState = view.sendComputeCommandStateEvent(Binary.Action.CollapseAll)
    Swag.require(collapseState.shortcut == "Ctrl Shift E")
    Swag.require(not collapseState.updatedFields.has(.Checked))

    view.sendCommandEvent(Binary.Action.ExpandAll)
    Swag.require(view.list.lineCount() == cast(u32, view.doc.report.rows.count))
    view.sendCommandEvent(Binary.Action.CollapseAll)
    Swag.require(view.list.lineCount() < opened)

    // An offset inside the code section reveals the section that owns those bytes, opening whatever
    // was folded over it.
    var revealed = view.revealOffset(FixtureTextAt + 0x40)
    Swag.require(revealed)
    let selected = view.list.selectedLine()
    Swag.require(selected != null)
    Swag.require(binaryCellText(selected, .Field) == ".text")

    revealed = view.revealOffset(FixtureSize + 64)
    Swag.require(not revealed)
    var image = host.render(view)
    assertScopeImageGolden(ref image, "viewer.binary.document")
    Testing.assertContentFits(view)
}

// A searchable binary leaves the global action bar to the host and exposes only its compact
// history and structure commands in the centered viewer bar.
#[Swag.TestTag("golden")]
#test
{
    let bytes    = buildPeFixture()
    let fileName = writeFixture("pe_window", bytes.toSlice())
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    shipFrame(ref host)

    var index = createViewerPluginRegistry()

    with let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    {
        .resize(960, 680)
        .openFile(fileName)
    }

    completeBinaryViewerWindow(ref host, window)

    // The bars are photographed over the structure tree: the report page would show the name of
    // the temporary fixture through their corners.
    let view = assume cast(*Binary.Panel, window.currentView)
    view.showPage(false)

    // Nothing floats over the report until it is asked for: the find bar by its key, the
    // viewer's commands by the pointer.
    Swag.require(window.currentActions == null)
    Swag.require(not window.searchBar.isLocallyVisible() and not window.viewerBar.isLocallyVisible())
    view.list.selectLine(0)
    view.list.selectLine(1)
    Swag.require(view.backButton.isEnabled())
    window.showSearch()
    window.revealViewerBar()
    Swag.require(window.searchBar.isLocallyVisible() and window.searchBox.hasFocus())
    Swag.require(window.currentCommands != null and window.viewerBar.isLocallyVisible())
    Swag.require(window.viewerBar.position.height == ViewerWindow.BarHeight)

    host.settleAnimations(window.searchBar, 4)
    var image = host.render(window)
    image.crop(window.searchBar.surfaceRect())
    assertScopeImageGolden(ref image, "viewer.binary.find-bar")

    image = host.render(window)
    image.crop(window.viewerBar.surfaceRect())
    assertScopeImageGolden(ref image, "viewer.binary.viewer-bar")

    window.searchFilterMode = true
    window.updateSearchAvailability()
    window.searchBox.setText("header")
    while assume cast(*Binary.Panel, window.currentView).filterTimer
    {
        host.pump()
    }

    host.settleAnimations(window.searchBar, 4)
    image = host.render(window)
    image.crop(window.searchBar.surfaceRect())
    assertScopeImageGolden(ref image, "viewer.binary.filter-bar")
}
