#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

private struct ModelFailureCapture
{
    kind:   Viewer.FailureKind
    detail: String
}

private func captureModelFailureDiagnostic(wnd: *Wnd, diagnostic: *const Viewer.FailureDiagnostic)
{
    let captured = cast(*ModelFailureCapture, unwrap wnd.userData)
    captured.kind   = diagnostic.kind
    captured.detail = diagnostic.detail
}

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
        host.runFrames(1)
    }

    Swag.require(view.texture.isValid())
    return host.render(window)
}

// A glTF scene opens in the model viewer, which reports its structure and shows the rendered
// models over the view ground.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let path   = scopeTestFixturePath("glb/scene.glb")
    let window = openFramedViewerWindow(ref host, path, false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "model")

    let view = assume cast(*Viewers.Model.ModelView, window.currentView)
    Swag.require(window.readingLine.isLocallyVisible())
    Swag.require(view.optionsButton.isLocallyVisible() and view.optionsButton.parent == view.info)
    Swag.require(view.fitButton.position.right() <= view.cameraButton.position.x)
    Swag.require(view.cameraButton.position.right() <= view.gridButton.position.x)
    Swag.require(view.gridButton.position.right() <= view.optionsButton.position.x)
    Swag.require(view.nodeCount == 2 and view.meshCount == 2 and view.triangleCount == 20)
    let daylight = Viewers.Model.renderSettings(ref view.settings, view.hasSceneLights, .Raster, .None)
    Swag.require(daylight.solarSky.enabled and daylight.solarSky.hour == 12 and daylight.environmentIntensity == 1)

    let image   = showFirstFrame(ref host, window, view)
    let rect    = view.surfaceRect()
    let inset   = view.themeMetrics().toast_Gap
    let hud     = image.pixelColor(cast(s32, rect.x + inset + 2), cast(s32, rect.bottom() - inset - 2))
    Swag.require(hud.argb == view.themeColors().surface.argb, "the frame-rate box is not anchored in the lower left")
    let ground  = image.pixelColor(cast(s32, rect.x + 4), cast(s32, rect.y + 4))
    var covered = 0
    for y in 0 until 8
    {
        for x in 0 until 40
        {
            let probe = image.pixelColor(cast(s32, rect.x + rect.width * (0.2 + x * 0.015)), cast(s32, rect.y + rect.height * (0.15 + y * 0.1)))
            if probe.argb != ground.argb
            {
                covered += 1
            }
        }
    }

    Swag.require(covered > 20, Format.toString("model viewer covers % sampled pixels", covered))

    for 500
    {
        if view.framesShown > 4 and not view.timing.startsWith("--")
        {
            break
        }

        Threading.Thread.sleep(10_ms)
        host.runFrames(1)
    }

    let timing = view.timing
    Swag.require(timing.contains("FPS | CPU ") and not timing.startsWith("--") and not timing.contains("CPU --"))
    if view.view!.frameStats().gpuTimed
    {
        Swag.require(not timing.contains("GPU --"))
    }

    view.setSolarTime(18 * 60)
    view.restoreSceneLighting()
    view.stepExposure(-8)
    view.setQuality(.Low)
    view.setSwitch(.Grid, true)

    let fresh = openTestViewer(Viewers.Model.viewerPlugin(), ref host.root, path)
    let other = assume cast(*Viewers.Model.ModelView, fresh.view)
    Swag.require(other.settings.solarSky and other.settings.solarMinute == 12 * 60)
    Swag.require(other.settings.exposureStops == 0 and other.settings.quality == .High and not other.settings.gridVisible)
    Swag.require(not view.settings.solarSky and view.settings.solarMinute == 18 * 60 and view.settings.gridVisible)

    let eye = view.camera.position()
    view.turnCamera({80, 10})
    Swag.require((view.camera.position() - eye).length() > 0.1)
    host.clickWnd(view.fitButton)
    Swag.require((view.camera.position() - eye).length() < 1e-5)
    host.clickWnd(view.cameraButton)
    Swag.require(view.cameraMode == .Fly and view.hasFocus())
    view.turnCamera({80, 10})
    Swag.require((view.camera.position() - eye).length() < 1e-5)
    Swag.require(view.frameCamera().depthRange().nearPlane < view.camera.depthRange().nearPlane)

    // Holding a key gives the same displacement and deceleration at different frame cadences.
    let start = view.camera
    var stops: [2] Math.Vector3
    for cadence, index in [30, 120]
    {
        view.stopNavigation()
        view.camera = start
        host.setKeyState(.Z, true)
        for cadence
        {
            view.advanceNavigation(1.0 / cast(f32, cadence))
        }

        host.setKeyState(.Z, false)
        let released = view.camera.position()
        for cadence / 2
        {
            view.advanceNavigation(1.0 / cast(f32, cadence))
        }

        stops[index] = view.camera.position()
        Swag.require((released - eye).length() > view.sceneRadius * 0.2)
        Swag.require((stops[index] - released).length() > view.sceneRadius * 0.01)
    }

    Swag.require((stops[0] - stops[1]).length() < 1e-4)
    host.setKeyState(.W, true)
    view.advanceNavigation(0.1)
    host.setKeyState(.W, false)
    view.optionsButton.setFocus()
    Swag.require(view.flyVelocity.lengthSquared() == 0)
}

// A file that is not a scene fails in the background, and the viewer keeps the reason.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let path = Gui.Testing.tempFilePath("scope-model-broken-", ".glb")
    defer
    {
        discard catch File.delete(path)
    }

    expect File.writeAllBytes(path, [0x67_u8, 0x6C_u8, 0x54_u8, 0x46_u8, 2_u8, 0_u8])

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Viewers.Model.viewerPlugin(), ref host.root, path, services: {reportFailureDiagnostic: ref captureModelFailureDiagnostic})
    let view   = assume cast(*Viewers.Model.ModelView, result.view)
    var failure: ModelFailureCapture
    view.userData = ref failure
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.failure.kind == .InvalidContent and view.triangleCount == 0)
    Swag.require(failure.kind == view.failure.kind)
    Swag.require(failure.detail == view.failure.detail and not failure.detail.isEmpty(), failure.detail)
}

// A textured model from the Khronos glTF samples opens with the counts other viewers report, and
// its base color map reaches the frame: the green skin and the brown pit both show.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/avocado.glb"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "model")

    let view = assume cast(*Viewers.Model.ModelView, window.currentView)
    Swag.require(view.nodeCount == 1 and view.meshCount == 1 and view.triangleCount == 682)

    let image        = showFirstFrame(ref host, window, view)
    let rect         = view.surfaceRect()
    let ground       = image.pixelColor(cast(s32, rect.x + 4), cast(s32, rect.y + 4))
    var green, brown = 0
    for y in 0 until 40
    {
        for x in 0 until 40
        {
            let probe = image.pixelColor(cast(s32, rect.x + rect.width * (0.3 + x * 0.01)), cast(s32, rect.y + rect.height * (0.1 + y * 0.02)))
            if probe.argb == ground.argb
            {
                continue
            }

            if probe.g > probe.r and probe.g > probe.b
            {
                green += 1
            }
            else if probe.r > probe.g and probe.g > probe.b
            {
                brown += 1
            }
        }
    }

    Swag.require(green > 20 and brown > 20)
}
