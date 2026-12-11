#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// Waits for the render thread of `view` and shows its first frame.
func showFirstFrame(host: *Testing.HeadlessHost, window: *ViewerWindow, view: *Viewers.Model.ModelView)->Image
{
    discard host.render(window)
    for 500
    {
        if view.texture.isValid()
        {
            break
        }

        Threading.Thread.sleep(10_ms)
        host.tickTimer(view.poll)
    }

    Swag.require(view.texture.isValid())
    return host.render(window)
}

// A glTF scene opens in the model viewer, which reports its structure and shows the rendered
// models over the view ground.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestDataPath("viewer.glb"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "model")

    let view = assume cast(*Viewers.Model.ModelView, window.currentView)
    Swag.require(view.nodeCount == 2 and view.meshCount == 2 and view.triangleCount == 20)

    let image   = showFirstFrame(ref host, window, view)
    let rect    = view.surfaceRect()
    let ground  = image.pixelColor(cast(s32, rect.x + 4), cast(s32, rect.y + 4))
    var covered = 0
    for x in 0 until 40
    {
        let probe = image.pixelColor(cast(s32, rect.x + rect.width * (0.2 + x * 0.015)), cast(s32, rect.y + rect.height * 0.5))
        if probe.argb != ground.argb
        {
            covered += 1
        }
    }

    Swag.require(covered > 20)
}
