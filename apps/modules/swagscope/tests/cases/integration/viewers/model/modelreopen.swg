#global private

using Core, Gui

// The same window can reopen a closed model from the home or from a new file drop.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 640, height: 480)
    defer host.shutdown()
    let document = workspace.primary
    let path     = expect Path.absolute(scopeTestFixturePath("glb/cube.glb"))

    for opening in 3
    {
        discard host.render(workspace)
        if opening == 1
        {
            host.clickWnd(document.home.resumeButton)
        }
        else
        {
            var point = document.home.surfaceRect().center()
            host.surface.surfaceToScreen(ref point)
            Swag.require(host.dropFiles(point, [path.toString()]) == .Copy)
        }

        Threading.waitUntil("the reopened model to present a frame", func|host = ref host, document|()->bool
        {
            host.app.runFrame()
            if not (document.currentView is Viewers.Model.ModelView)
            {
                return false
            }

            let view = assume cast(*Viewers.Model.ModelView, document.currentView)
            return not view.isLoading() and view.framesShown > 0
        })

        let view = assume cast(*Viewers.Model.ModelView, document.currentView)
        Swag.require(Path.equals(document.currentFile, path), document.currentFile.toString())
        discard host.render(workspace)
        Swag.require(view.paintedFrames > 0)

        Swag.require(document.runCommand(TabCommands.Close))
        Swag.require(workspace.scenes.isEmpty() and document.home.isVisible())
        host.app.runFrame()
    }
}
