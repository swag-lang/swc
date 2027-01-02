#global private

using Core, Gui, Pixel

func finishComparison(host: *Testing.HeadlessHost, comparison: *SceneComparison)
{
    for _ in 8 where comparison.operation.started
    {
        comparison.operation.task.wait()
        host.pump()
    }

    Swag.require(not comparison.operation.started)
    Swag.require(comparison.error.isEmpty(), comparison.error)
}

#test
{
    let first  = Testing.tempFilePath("scope-diff-left-", ".txt")
    let second = Testing.tempFilePath("scope-diff-right-", ".txt")
    defer catch File.delete(first)
    defer catch File.delete(second)
    discard expect File.writeAllText(first, " ALPHA \r\nkeep\r\nold\r\n")
    discard expect File.writeAllText(second, "alpha\nkeep\nnew\n")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second], .SideBySide)
    openViews(ref host, workspace)
    host.keyPress(.D, .Control)
    let comparison = unwrap workspace.comparison
    finishComparison(ref host, comparison)
    for command in [ComparisonCommands.Whitespace, ComparisonCommands.Case, ComparisonCommands.Endings]
    {
        Swag.require(workspace.activeDocument().runCommand(command))
        finishComparison(ref host, comparison)
    }

    Swag.require(comparison.text.changes.count == 1 and comparison.text.changes[0] == 2)
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.Unified))
    Swag.require(comparison.options.unified)
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.Swap))
    finishComparison(ref host, comparison)
    Swag.require(comparison.paths[0] == second and comparison.paths[1] == first)
    host.keyPress(.D, .Control)
    Swag.require(not workspace.comparisonVisible() and workspace.scene()!.layout == .SideBySide)

    Swag.require(workspace.activeDocument().runCommand(SceneCommands.Compare))
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.Case))
    comparison.operation.task.wait()
    workspace.openDocument(scopeTestFixturePath("srt/sample.srt"))
    workspace.selectScene(0)
    openViews(ref host, workspace)
    finishComparison(ref host, comparison)
    Swag.require(workspace.comparisonVisible() and comparison.text.changes.count == 2)
    let survivor = comparison.paths[0]
    let body     = comparison.clientRect()
    let inset    = comparison.themeMetrics().floating_Inset
    for button, side in comparison.closeButtons
    {
        Swag.require(button.isVisible() and button.position.y >= body.bottom() - SceneComparison.FooterHeight)
        Swag.require(button.position.right() == comparison.captionArea(side).right() - inset)
    }

    host.clickWnd(comparison.closeButtons[1])
    Swag.require(workspace.documentCount() == 1 and workspace.activeDocument().currentFile == survivor)
    Swag.require(not workspace.comparisonVisible())
}

#test
{
    let first  = Testing.tempFilePath("scope-diff-search-left-", ".txt")
    let second = Testing.tempFilePath("scope-diff-search-right-", ".txt")
    defer catch File.delete(first)
    defer catch File.delete(second)
    discard expect File.writeAllText(first, "heading\nleft only\nend\n")
    discard expect File.writeAllText(second, "heading\nneedle first\nneedle second\nend\n")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second], .SideBySide, compare: true)
    openViews(ref host, workspace)
    let comparison = unwrap workspace.comparison
    finishComparison(ref host, comparison)
    workspace.selectView(1)
    let document = workspace.activeDocument()

    host.keyPress(.F, .Control)
    Swag.require(document.searchShown and
                 document.searchBar.parent == comparison and
                 document.searchBox.hasFocus())
    document.searchBox.setText("needle")
    Swag.require(document.searchMatches.count == 2 and document.searchIndex == 0)
    Swag.require(comparison.firstRow == document.searchMatches[0].major)
    host.keyPress(.F3)
    Swag.require(document.searchIndex == 1 and comparison.firstRow == document.searchMatches[1].major)
    host.keyPress(.F3, .Shift)
    Swag.require(document.searchIndex == 0)

    document.sendCommandEvent(ViewerCommands.RegularExpression)
    document.sendCommandEvent(ViewerCommands.WholeWord)
    document.searchBox.setText("needl")
    Swag.require(document.searchMatches.isEmpty() and document.searchError.isEmpty())
    document.searchBox.setText(#raw "^needle [a-z]+$")
    Swag.require(document.searchMatches.count == 2 and document.searchMatches[1].minor == 1)
    host.keyPress(.F3)
    Swag.require(document.searchIndex == 1 and comparison.firstRow == document.searchMatches[1].major)

    document.searchBox.setText("(")
    Swag.require(not document.searchBox.isValid() and document.searchMatches.isEmpty())
    Swag.require(document.searchError == appStrings().ui_SearchInvalidRegularExpression)

    host.keyPress(.G, .Control)
    Swag.require(document.lens.isOpen())
    document.lens.setQuery(":4")
    host.finishAnimations()
    let line = unwrap document.lens.chosenEntry()
    Swag.require(line.commandId() == ViewerCommands.GoToLine)
    document.lens.runChosen()
    host.pumpPostedEvents()
    Swag.require(comparison.text.rows[comparison.firstRow].right == 3)
    document.hideSearch()
    Swag.require(document.searchBar.parent == document)

    workspace.selectView(0)
    let left = workspace.activeDocument()
    Swag.require(left.runCommand(ComparisonCommands.Unified))
    host.keyPress(.G, .Control)
    Swag.require(left.lens.isOpen())
    left.lens.setQuery(":3")
    host.finishAnimations()
    host.keyPress(.Return)
    let row = comparison.text.rows[comparison.firstRow]
    Swag.require(not left.lens.isOpen() and row.left == 2 and row.right == 3)
}

// The search budget is shared across the active side. Hitting it discards a partial set of
// matches and leaves the comparison ready to reveal the same line with a cheaper expression.
#test
{
    let first  = Testing.tempFilePath("scope-diff-regex-left-", ".txt")
    let second = Testing.tempFilePath("scope-diff-regex-right-", ".txt")
    defer catch File.delete(first)
    defer catch File.delete(second)
    discard expect File.writeAllText(first, "end\n")

    var prefix: String
    for _ in 32
    {
        prefix += "quiet-"
    }

    var right: String = "needle found\n"
    for index in 1_024
    {
        right += Format.toString("%-%\n", prefix, index)
    }

    discard expect File.writeAllText(second, right)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second], .SideBySide, compare: true)
    openViews(ref host, workspace)
    let comparison = unwrap workspace.comparison
    finishComparison(ref host, comparison)
    workspace.selectView(1)
    let document = workspace.activeDocument()

    host.keyPress(.F, .Control)
    document.sendCommandEvent(ViewerCommands.RegularExpression)
    document.searchBox.setText("needle")
    Swag.require(document.searchBox.isValid() and document.searchMatches.isEmpty())
    Swag.require(document.searchCountLabel.text() == "!" and document.searchError == appStrings().ui_SearchRegexWorkLimit)

    var oversized: String
    for _ in 513
    {
        oversized += "a"
    }

    document.searchBox.setText(oversized)
    Swag.require(document.searchBox.isValid() and document.searchMatches.isEmpty())
    Swag.require(document.searchError == appStrings().ui_SearchRegexPatternLimit)

    document.searchBox.setText(#raw "^needle found$")
    Swag.require(document.searchMatches.count == 1 and document.searchError.isEmpty())
    let match = document.searchMatches[0]
    Swag.require(match.minor == 1 and match.offset == 0 and match.length == 12)
    Swag.require(comparison.text.rows[comparison.firstRow].right == 0)
}

#test
{
    let first  = Testing.tempFilePath("scope-diff-hex-left-", ".bin")
    let second = Testing.tempFilePath("scope-diff-hex-right-", ".bin")
    defer catch File.delete(first)
    defer catch File.delete(second)
    var left, right: [112] u8
    right[17] = 0xFF
    right[81] = 0xAA
    expect File.writeAllBytes(first, left)
    expect File.writeAllBytes(second, right)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second], .SideBySide)
    openViews(ref host, workspace)
    for view in workspace.scene()!.views
    {
        let document = unwrap view.document
        for choice, index in document.choices where choice.key == "hex"
        {
            document.selectViewer(cast(u32, index))
        }
    }

    openViews(ref host, workspace)
    host.keyPress(.D, .Control)
    let comparison = unwrap workspace.comparison
    finishComparison(ref host, comparison)
    Swag.require(comparison.kind == .Binary and comparison.text.changes.count == 2)
    comparison.jump(0)
    host.keyPress(.F7)
    Swag.require(comparison.selectedChange == 1)
    host.keyPress(.F7, .Shift)
    Swag.require(comparison.selectedChange == 0)

    let area      = comparison.clientRect()
    let top       = comparison.stripInset() + ViewerWorkspace.ViewTitleHeight
    let height    = area.height - SceneComparison.FooterHeight - top
    let ratio     = cast(f32, comparison.text.changes[1]) / cast(f32, comparison.text.rows.count)
    var bandPoint = comparison.localToSurface(Math.Point{area.horzCenter(), top + ratio * height})
    host.surface.surfaceToScreen(ref bandPoint)
    host.paint(ref host.surfaceWnd)
    host.click(bandPoint)
    Swag.require(comparison.selectedChange == 1 and comparison.firstRow <= comparison.text.changes[1])
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("svg/sample.svg"), scopeTestFixturePath("png/sample.png")], .SideBySide, compare: true)
    openViews(ref host, workspace)
    let comparison = unwrap workspace.comparison
    host.paint(ref host.surfaceWnd)
    let area  = comparison.clientRect()
    var point = comparison.localToSurface(Math.Point{area.width * 0.27, area.vertCenter()})
    host.surface.surfaceToScreen(ref point)

    host.keyPress(.D1)
    Swag.require(comparison.mode == .Curtain)
    host.click(point)
    Swag.require(Math.abs(comparison.separator - 0.27) < 0.01)
    host.drag(point, point + Math.Point{area.width * 0.35, 0})
    Swag.require(Math.abs(comparison.separator - 0.62) < 0.01)
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.Pixels) and comparison.pixelAligned)
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.Fit) and not comparison.pixelAligned)

    host.keyPress(.D2)
    Swag.require(comparison.mode == .OnionSkin)
    let opacity = comparison.opacity
    host.mouseWheel(point, 120, .Alt)
    Swag.require(Math.abs(comparison.opacity - opacity - 0.05) < 0.001)

    host.keyPress(.D3)
    host.paint(ref host.surfaceWnd)
    Swag.require(comparison.mode == .Difference and comparison.diffTexture.isValid())
    host.keyPress(.D4)
    Swag.require(comparison.mode == .Flip)
    let shownRight = comparison.shownRight
    host.keyPress(.Space)
    Swag.require(comparison.shownRight != shownRight)
    let visible = comparison.shownRight ? 1_u64 : 0_u64
    let scene   = unwrap workspace.scene()
    let button  = comparison.closeButtons[visible]
    Swag.require(scene.active == visible and button.isVisible())
    Swag.require(not comparison.closeButtons[1 - visible].isVisible())
    Swag.require(button.position.right() == comparison.clientRect().right() - comparison.themeMetrics().floating_Inset)
    Swag.require(comparison.modeButton.position.right() <= comparison.zoomButton.position.x)
    Swag.require(comparison.zoomButton.position.right() <= button.position.x)
    Swag.require(workspace.dropRect(scene, visible).width == workspace.clientRect().width)
    Swag.require(workspace.dropRect(scene, 1 - visible).isEmpty())
    Swag.require(comparison.captions[visible].title.isVisible())

    host.keyPress(.I)
    let sheet = unwrap workspace.comparisonSheet
    Swag.require(sheet.panel.isLocallyVisible() and sheet.different > 0)

    workspace.openScene([scopeTestFixturePath("ttf/arabic.ttf"), scopeTestFixturePath("otf/cjk.otf")], .SideBySide, compare: true)
    openViews(ref host, workspace)
    host.keyPress(.I)
    Swag.require(sheet.panel.isLocallyVisible() and sheet.different > 0)
    var typeface: bool
    for ref fact, index in sheet.facts
    {
        Swag.require((fact.left != fact.right) == (index < sheet.different))
        if fact.label == mediaInfoStrings().typeface
        {
            Swag.require(not fact.left.isEmpty() and not fact.right.isEmpty() and fact.left != fact.right)
            typeface = true
        }
    }

    Swag.require(typeface)
}

// The difference view counts opacity and marks what only one picture covers, and says why it shows nothing.
#test
{
    let first  = Testing.tempFilePath("scope-diff-alpha-left-", ".png")
    let second = Testing.tempFilePath("scope-diff-alpha-right-", ".png")
    defer catch File.delete(first)
    defer catch File.delete(second)
    var left  = Image.create(4, 4, .RGBA8)
    var right = Image.create(4, 2, .RGBA8)
    for index in left.pixels.count
    {
        left.pixels[index] = 200
    }

    for index in right.pixels.count
    {
        right.pixels[index] = 200
    }

    right.pixels[3] = 100
    expect left.save(first)
    expect right.save(second)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second], .SideBySide, compare: true)
    openViews(ref host, workspace)
    let comparison = unwrap workspace.comparison
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.Pixels))
    host.keyPress(.D3)
    host.paint(ref host.surfaceWnd)
    Swag.require(comparison.diffTexture.isValid() and comparison.diffError.isEmpty())
    Swag.require(comparison.diffTexture.width == 4 and comparison.diffTexture.height == 4)
    let bytes = comparison.app().renderer.readTexturePixels(comparison.diffTexture, .RGBA8)
    var marked, opacity, same: u64
    for index in 16
    {
        let r = bytes[cast(u64, index) * 4]
        let g = bytes[cast(u64, index) * 4 + 1]
        if r == 96 and g == 0
        {
            marked += 1
        }
        else if r == 255 and g == 255
        {
            opacity += 1
        }
        else if r == 0 and g == 0
        {
            same += 1
        }
    }

    Swag.require(marked == 8 and opacity == 1 and same == 7)

    comparison.diffBudget  = 1
    comparison.diffError.clear()
    comparison.app().renderer.removeTexture(ref comparison.diffTexture)
    host.paint(ref host.surfaceWnd)
    Swag.require(not comparison.diffTexture.isValid())
    Swag.require(comparison.diffError == Format.toString(appStrings().scene_DifferenceTooLarge, 4, 4))
}
