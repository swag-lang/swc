#global #[Swag.StrictSafety]
#global private

using Core, Gui
using Viewers.Model

// The standard views and the projection run the Prism camera commands, from the options as from the lens.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), false)
    defer host.shutdown()
    let view = assume cast(*ModelView, window.currentView)
    discard showModelFrame(ref host, window, view)

    view.sendCommand!{Prism.PresetArguments}(ModelCommands.SetPreset, {view: Prism.CameraPreset.Left})
    host.pump()
    Swag.require(Math.abs(view.camera.yaw.toDegrees() + 90) < 1e-3)

    view.sendCommand!{Prism.ProjectionArguments}(ModelCommands.SetProjection, {orthographic: true})
    host.pump()
    Swag.require(view.camera.isOrthographic())

    discard expect window.lens.runMcpCommand(#raw """{"name":"prism.view.camera.preset","arguments":{"view":"Top"}}""")
    host.pump()
    Swag.require(view.camera.pitch.toDegrees() > 80 and view.camera.isOrthographic())
}
