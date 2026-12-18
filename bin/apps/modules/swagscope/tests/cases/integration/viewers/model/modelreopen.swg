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

        // The first opening can prepare native pipelines before presenting a frame.
        let deadline = Time.monotonicMilliseconds() + (opening == 0 ? 60_000 : 8_000)
        while true
        {
            host.app.runFrame()
            if document.currentView is ViewerErrorView as failure
            {
                Swag.require(false, failure.reasonLabel.text())
            }

            if document.currentView is Viewers.Model.ModelView as view where not view.isLoading()
            {
                Swag.require(Path.equals(document.currentFile, path), document.currentFile.toString())
                Swag.require(view.framesShown > 0)
                discard host.render(workspace)
                Swag.require(view.paintedFrames > 0)
                break
            }

            if Time.monotonicMilliseconds() >= deadline
            {
                if document.currentView is Viewers.Model.ModelView as view
                {
                    if let renderer = view.view
                    {
                        let status = renderer.status()
                        let cooks  = renderer.cookStats()
                        Swag.require(false, Format.toString("Opening % requested frame %, completed frame %, pipeline %, error %",
                                                           opening + 1, status.requestedFrame, status.completedFrame, cooks.pipelineName, status.failure))
                    }
                }

                Swag.require(false, Format.toString("Opening % did not present a model frame", opening + 1))
            }
            Threading.Thread.sleep(2_ms)
        }

        Swag.require(document.runCommand(TabCommands.Close))
        Swag.require(workspace.scenes.isEmpty() and document.home.isVisible())
        host.app.runFrame()
    }
}
