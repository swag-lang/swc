#global private

using Core, Gui

// Every row of icons a viewer hosts keeps the one gap of the chart: two neighboring cells are
// `action_Gap` apart on the line of readings and in a floating bar, and the cells of the line are
// the same size in every viewer, whatever margins the viewer asked for.

// Checks the icon cells standing one after the other in `row`. A bar may part its two sides by any
// distance, so only the cells that dock to the same side are neighbors there.
func assertIconRowGap(row: *Wnd, tight: bool)
{
    let gap = row.themeMetrics().action_Gap
    var cells: Array!{*Wnd}
    for child in row.children where child.isLocallyVisible() and Viewer.isIconCell(child)
    {
        cells.add(child)
    }

    for a in cells
    {
        for b in cells where b != a and a.dockStyle == b.dockStyle
        {
            let next = a.dockStyle == .Left ? b.position.x > a.position.x : b.position.x < a.position.x
            if not next
            {
                continue
            }

            // Only the cell right after `a` is its neighbor.
            var between = false
            for c in row.children where c != a and c != b and c.isLocallyVisible()
            {
                let lo = Math.min(a.position.x, b.position.x)
                let hi = Math.max(a.position.x, b.position.x)
                between = between or (c.position.x > lo and c.position.x < hi)
            }

            if between
            {
                continue
            }

            let left  = a.position.x < b.position.x ? a : b
            let right = a.position.x < b.position.x ? b : a
            Swag.require(right.position.x - left.position.right() == gap)
        }
    }

    // On the line, a row is as wide as its content: its two sides meet.
    if tight
    {
        var lefts:  Array!{*Wnd}
        var rights: Array!{*Wnd}
        for cell in cells
        {
            (cell.dockStyle == .Left ? ref lefts : ref rights).add(cell)
        }

        if not lefts.isEmpty() and not rights.isEmpty()
        {
            var outerLeft = lefts[0]
            for cell in lefts where cell.position.x > outerLeft.position.x
            {
                outerLeft = cell
            }

            var innerRight = rights[0]
            for cell in rights where cell.position.x < innerRight.position.x
            {
                innerRight = cell
            }

            Swag.require(innerRight.position.x - outerLeft.position.right() == gap)
        }
    }
}

func assertIconRows(window: *ViewerWindow)
{
    let gap  = window.themeMetrics().action_Gap
    let line = window.readingLine
    let rows = line.contributions()
    for row in rows
    {
        assertIconRowGap(row, tight: true)
        for child in row.children where child.isLocallyVisible() and Viewer.isIconCell(child)
        {
            Swag.require(child.position.height == Viewer.ReadingCellSize)
        }
    }

    // Two rows that meet on the line are parted by the same gap as the cells inside a row.
    for a in rows
    {
        for b in rows where b != a and b.position.x > a.position.x
        {
            let neighbor = b.position.x - a.position.right() <= window.themeMetrics().action_Gap + 0.5 or joinsIconRow(a, b)
            if joinsIconRow(a, b) and neighbor
            {
                var between = false
                for c in rows where c != a and c != b
                {
                    between = between or (c.position.x > a.position.x and c.position.x < b.position.x)
                }

                if not between
                {
                    Swag.require(b.position.x - a.position.right() == gap)
                }
            }
        }
    }

    if window.viewerBar.isLocallyVisible()
    {
        for group in window.viewerBar.children where group is ViewerIconGroup
        {
            assertIconRowGap(group, tight: false)
        }
    }
}

func checkIconRows(file: string)
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath(file).toString(), false, 1000, 520)
    host.settleAnimations(window, 8)
    assertIconRows(window)
    host.shutdown()
}

#test
{
    checkIconRows("cpp/sample.cpp")
}

#test
{
    checkIconRows("txt/sample.txt")
}

#test
{
    checkIconRows("md/sample.md")
}

#test
{
    checkIconRows("pdf/sample.pdf")
}

#test
{
    checkIconRows("png/sample.png")
}

#test
{
    checkIconRows("gif/imageset-animation.gif")
}

#test
{
    checkIconRows("epub/sample.epub")
}

#test
{
    checkIconRows("cbz/sample.cbz")
}

#test
{
    checkIconRows("mid/groove.mid")
}

#test
{
    checkIconRows("bin/hex-telemetry.bin")
}

#test
{
    checkIconRows("json/sample.json")
}

#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    checkIconRows("wav/pacman-beginning.wav")
}

#test
{
    checkIconRows("mp4/glint-aac-mjpeg.mp4")
}

// The measure the rows keep is the one of the top strip.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    defer host.shutdown()
    let metrics = host.theme.metrics
    Swag.require(metrics.action_Gap == metrics.wnd_CaptionActionGap)
    Swag.require(Explorer.ControlGap == metrics.action_Gap)
}

// Verify the visible pitch as well as the gap between button frames.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("md/comprehensive.md"), true)
    defer host.shutdown()
    let full    = window.fullScreenCaptionButton
    let theme   = window.appearanceButton
    let metrics = window.themeMetrics()
    let gap     = metrics.action_Gap
    Swag.require(full.position.width == Viewer.ReadingCellSize and theme.position.width == Viewer.ReadingCellSize)
    Swag.require(theme.position.x - full.position.right() == gap)
    Swag.require(full.icon.sizeX == themeRowIconSize(metrics) and theme.icon.sizeX == themeRowIconSize(metrics))

    let options = unwrap Viewer.outerChild(unwrap window.currentActions, trailing: true)
    let button  = assume cast(*IconButton, options)
    Swag.require(button.icon == window.theme().icon(.Options, themeRowIconSize(metrics)))
    let ground = Viewers.Model.switchWording(.Grid).icon
    Swag.require(ground == ThemeIcons.GroundGrid and ground != ThemeIcons.Grid)
    Swag.require(window.theme().icon(ground, themeRowIconSize(metrics)).isValid())
}
