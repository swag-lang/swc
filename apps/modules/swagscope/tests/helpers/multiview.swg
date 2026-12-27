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
    let area = bar.surfaceRect()
    var edge = area.x
    var count = 0
    var checked = 0
    for button in bar.form.buttons where button.isLocallyVisible()
    {
        let rect = button.surfaceRect()
        Swag.require(area.contains(rect) and rect.x >= edge and rect.width >= Explorer.ControlSize)
        Swag.require(button.text().count == 0 and button.toolTip.count != 0)
        Swag.require(button.checkIndicator == (bar.form.folded ? .Ink : .Frame))
        Swag.require(button.arrowPosition == (bar.form.folded ? .RightDownward : .None))
        edge = rect.right()
        count += 1
        if button.isChecked
        {
            checked += 1
        }
    }

    Swag.require(checked == 1 and count == (bar.form.folded ? 1 : 3))
    Swag.require(bar.address.surfaceRect().x >= edge + PaneSelector.DividerSpace)
    Swag.require(bar.choices.text().count == 0)
    for control in [ref bar.back.wnd, ref bar.address.wnd, ref bar.choices.wnd, ref bar.more.wnd, ref bar.close.wnd] where control.isLocallyVisible()
    {
        let rect = control.surfaceRect()
        Swag.require(area.contains(rect) and rect.x >= edge and rect.width > 0)
        edge = rect.right()
    }
}
