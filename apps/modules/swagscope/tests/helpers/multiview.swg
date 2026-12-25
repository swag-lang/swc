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
