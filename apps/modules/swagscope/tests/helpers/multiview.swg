#global internal

using Gui, Pixel, Swagscope.Viewers

func testWorkspace(host: *Testing.HeadlessHost, light = false, width = 1080, height = 640, dpiScale = 1.0_f32)->*ViewerWorkspace
{
    host.setup(width, height, dpiScale)
    shipFrame(host)
    host.app.setAppIcon(expect Image.decode(".png", AppIcon))
    let workspace = ViewerWorkspace.create(ref host.surfaceWnd, createViewerPluginRegistry())
    workspace.primary.applyTheme(cast(u32, light ? AppearanceTheme.Light : AppearanceTheme.Dark))
    return workspace
}

// Completes the loading of every view of the scene, with what their reading lines say of the file.
func openViews(host: *Testing.HeadlessHost, workspace: *ViewerWorkspace)
{
    let scene = unwrap workspace.scene()
    for ref view in scene.views
    {
        let document = unwrap view.document
        completeQueuedViewerFile(host, document)
        if document.currentView is PlainText.Panel as text
        {
            completeTextStatistics(host, text)
        }
    }
}

// Check actual hit targets in reading order, independent of the approved pixels.
func checkPaneBar(bar: *PaneBar)
{
    let area     = bar.surfaceRect()
    let selector = bar.form.surfaceRect()
    let button   = bar.form.button
    let rect     = button.surfaceRect()
    let home     = bar.form.home
    let entrance = home.surfaceRect()
    Swag.require(area.contains(selector) and selector.contains(rect) and rect.width == PaneSelector.MenuWidth)
    Swag.require(home.isLocallyVisible() and entrance.x == selector.x and entrance.right() == rect.x)
    Swag.require(button.isLocallyVisible() and button.isChecked and button.text().count == 0 and button.toolTip.count != 0)
    Swag.require(button.checkIndicator == .Ink and button.arrowPosition == .RightDownward)
    let next = bar.back.isLocallyVisible() ? bar.back.surfaceRect() : bar.address.surfaceRect()
    Swag.require(next.x == selector.right())
    var edge = selector.right()
    Swag.require(bar.choices.text().count == 0)
    for control in [ref bar.back.wnd, ref bar.address.wnd, ref bar.choices.wnd, ref bar.more.wnd, ref bar.close.wnd] where control.isLocallyVisible()
    {
        let rect = control.surfaceRect()
        Swag.require(area.contains(rect) and rect.x >= edge and rect.width > 0)
        edge = rect.right()
    }
}
