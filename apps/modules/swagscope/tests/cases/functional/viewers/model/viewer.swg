#global private

using Core, Gui, Pixel
using Viewers.Model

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

// A glTF scene opens in the model viewer, which reports its structure and shows the rendered
// models over the view ground.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let memory = g_ModelMemory
    defer g_ModelMemory = memory
    var host: Testing.HeadlessHost
    let path   = scopeTestFixturePath("glb/scene.glb")
    let window = openFramedViewerWindow(ref host, path, false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "model")
    let loadingProgress = unwrap window.instances[window.activeChoiceIndex].readLoadingProgress

    let view = assume cast(*ModelView, window.currentView)
    Swag.require(window.readingLine.isLocallyVisible())
    Swag.require(view.optionsButton.isLocallyVisible() and view.optionsButton.parent == view.info)
    let fit  = unwrap view.info.childById(ModelCommands.Recenter)
    let grid = unwrap view.info.childById(ModelCommands.Grid)
    let gap  = window.themeMetrics().action_Gap
    Swag.require(view.modeButton.isLocallyVisible() and view.modeButton.parent == view.info)
    Swag.require(grid.position.x - fit.position.right() == gap)
    Swag.require(Utf8.contains(fit.sendComputeCommandStateEvent(fit.id).toolTip, "Right drag"))
    Swag.require(view.modeButton.position.x - grid.position.right() == gap)
    Swag.require(view.optionsButton.position.x - view.modeButton.position.right() == gap)
    let middle  = window.readingLine.surfaceRect().vertCenter()
    let caption = window.windowMenuCaptionButton
    for button in view.info.children
    {
        Swag.require(Math.abs(button.surfaceRect().vertCenter() - middle) <= 0.5)
        let state = button.sendComputeCommandStateEvent(button.id)
        Swag.require(state.accepted and state.icon.isValid() and not state.name.isEmpty())
        Swag.require(button.position.width == caption.position.width and state.icon.sizeX == caption.icon.sizeX)
    }

    Swag.require(view.nodeCount == 2 and view.meshCount == 2 and view.triangleCount == 20)
    let openingLight = Viewers.Model.renderSettings(view.prism.render, ref view.settings, view.hasSceneLights, .None)
    Swag.require(not openingLight.solarSky.enabled and
                 openingLight.background == .Environment and
                 openingLight.environmentIntensity > 0)

    // The frame-rate reading is available once the renderer measured its first frame.
    view.view!.setHud({style: {veil: {0.25, 0.07, 0.4, 1}}})
    var image = showModelFrame(ref host, window, view, frames: view.framesShown + 2)
    let inset = Prism.DebugDraw.HudStyle{}.margin

    // The band shows once the renderer has measured a frame, which can trail the first ones.
    for _ in 0 until 16
    {
        let area   = view.surfaceRect()
        let veiled = image.pixelColor(cast(s32, area.x + inset + 2), cast(s32, area.bottom() - inset - 2))
        if veiled.b >= 90 and veiled.g < 35
        {
            break
        }

        image = showModelFrame(ref host, window, view, frames: view.framesShown + 1)
    }

    Swag.require(loadingProgress().phase == .Opening)
    let rect = view.surfaceRect()
    Swag.require(view.view.takePickingFrame(view.displayedFrame).size().width == 0)
    let background = view.pickPresentedFrame(0, 0)
    Swag.require(background.available and background.inBounds and not background.hit)
    Swag.require(background.width == view.frameWidth and background.frameRequest == view.displayedFrame)
    let hud     = image.pixelColor(cast(s32, rect.x + inset + 2), cast(s32, rect.bottom() - inset - 2))
    let outside = image.pixelColor(cast(s32, rect.x + inset + 2), cast(s32, rect.bottom() - inset))
    Swag.require(hud.b >= 90 and hud.g < 35 and (outside.b < 90 or outside.g >= 35),
                 "the frame-rate band does not keep its lower margin")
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

    view.setSolarTime(18 * 60)
    view.useNormalLighting()
    Swag.require(view.settings.solarSky and
                 view.settings.environmentBackground and
                 not view.settings.neutralLighting)
    view.stepExposure(-8)
    view.setQuality(.Low)
    host.clickWnd(grid)
    Swag.require(view.settings.gridVisible and grid.sendComputeCommandStateEvent(grid.id).checked)

    discard showModelFrame(ref host, window, view, frames: view.framesShown + 2)
    let eye      = view.camera.position()
    let startPt  = Math.Point{rect.horzCenter() + 38, rect.vertCenter() + 24}
    let localPt  = view.surfaceToLocal(startPt)
    var screenPt = startPt
    view.surface!.surfaceToScreen(ref screenPt)
    let pixel     = view.pickCoordinates(localPt)
    let sample    = view.pickPresentedFrame(pixel.x, pixel.y)
    let pivot     = view.cursorPivot(localPt, sample.surface)
    let aspect    = rect.width / rect.height
    let projected = view.camera.viewMatrix().multiplied(view.camera.projectionMatrix(aspect)).transformPoint(pivot)
    host.mouseDown(screenPt)
    host.moveMouse(screenPt + {35, 18})
    host.moveMouse(screenPt + {80, 10})
    host.mouseUp(screenPt + {80, 10})
    Swag.require(view.pointerNavigation.count == 3 and view.camera.position() == eye)
    finishModelNavigation(ref host, view)
    Swag.require((view.camera.position() - eye).length() > 0.1)
    Swag.require((view.orbitPivot - pivot).length() < 1e-4)
    let orbited = view.camera.viewMatrix().multiplied(view.camera.projectionMatrix(aspect)).transformPoint(pivot)
    Swag.require(Math.abs(orbited.x - projected.x) < 1e-4 and Math.abs(orbited.y - projected.y) < 1e-4)
    host.clickWnd(fit)
    Swag.require((view.camera.position() - eye).length() < 1e-5)

    // Turning with the keyboard keeps the eye fixed even with an off-center pivot and fly momentum.
    discard showModelFrame(ref host, window, view, frames: view.framesShown + 2)
    host.click(screenPt)
    finishModelNavigation(ref host, view)
    Swag.require((view.orbitPivot - pivot).length() < 1e-4)
    let beforeLook = view.camera
    host.moveMouse(screenPt + {85, 10})
    view.flyVelocity = {0.6, 0, 0}
    host.setModifierKeys(.Shift, true)
    host.setKeyState(.Right, true)
    host.setKeyState(.Up, true)
    view.advanceNavigation(0.08)
    host.setKeyState(.Right, false)
    host.setKeyState(.Up, false)
    host.setModifierKeys(.Shift, false)
    Swag.require((view.camera.position() - beforeLook.position()).length() < 1e-5)
    Swag.require(Math.abs(view.camera.yaw.toDegrees() - beforeLook.yaw.toDegrees() + 6) < 1e-4)
    Swag.require(Math.abs(view.camera.pitch.toDegrees() - beforeLook.pitch.toDegrees() - 6) < 1e-4)
    Swag.require(view.flyVelocity.lengthSquared() == 0)

    view.resetCamera()
    discard showModelFrame(ref host, window, view, frames: view.framesShown + 2)
    let distance = view.camera.distance
    host.mouseWheel(screenPt, 1)
    host.mouseWheel(screenPt, 1)
    Swag.require(view.pointerNavigation.count == 2 and view.camera.position() == eye)
    finishModelNavigation(ref host, view)
    Swag.require(Math.abs(view.camera.distance - distance * ModelView.WheelDolly * ModelView.WheelDolly) < 1e-4)
    let zoomed = view.camera.viewMatrix().multiplied(view.camera.projectionMatrix(aspect)).transformPoint(pivot)
    Swag.require((view.camera.position() - eye).length() > 0.1)
    Swag.require(Math.abs(zoomed.x - projected.x) < 1e-4 and Math.abs(zoomed.y - projected.y) < 1e-4)
    host.clickWnd(fit)
    host.drag(screenPt, screenPt + {80, 10}, .Right)
    Swag.require(view.hasFocus())
    Swag.require((view.camera.position() - eye).length() < 1e-5)
    Swag.require(view.frameCamera().depthRange().nearPlane < view.camera.depthRange().nearPlane)
    let aiming    = view.camera.yaw
    let beforePan = view.orbitPivot
    host.drag(screenPt, screenPt + {35, 18}, .Middle)
    finishModelNavigation(ref host, view)
    let pan = view.camera.position() - eye
    Swag.require(view.camera.yaw.radians == aiming.radians and pan.length() > 0.1)
    Swag.require((view.orbitPivot - beforePan - pan).length() < 1e-4)

    // Keyboard motion is independent of frame cadence.
    let start = view.camera
    var stops: [2] Math.Vector3
    for cadence, index in [30, 120]
    {
        view.stopNavigation()
        view.camera     = start
        view.orbitPivot = start.target
        host.setKeyState(.Z, true)
        for _ in cadence
        {
            view.advanceNavigation(1.0 / cast(f32, cadence))
        }

        host.setKeyState(.Z, false)
        let released = view.camera.position()
        for _ in cadence / 2
        {
            view.advanceNavigation(1.0 / cast(f32, cadence))
        }

        stops[index] = view.camera.position()
        Swag.require((released - start.position()).length() > view.sceneRadius * 0.2)
        Swag.require((stops[index] - released).length() > view.sceneRadius * 0.01)
    }

    Swag.require((stops[0] - stops[1]).length() < 1e-4)
    view.resetCamera()
    view.setFocus()
    host.keyPress(.W)
    Swag.require(not view.settings.boundsVisible)
    let beforeKeyboardLook = view.camera
    host.setModifierKeys(.Shift, true)
    host.setKeyState(.Right, true)
    view.advanceNavigation(0.1)
    host.setKeyState(.Right, false)
    host.setModifierKeys(.Shift, false)
    Swag.require((view.camera.position() - beforeKeyboardLook.position()).length() < 1e-5)
    Swag.require(Math.abs(view.camera.yaw.toDegrees() - beforeKeyboardLook.yaw.toDegrees() + 7.5) < 1e-4)
    Swag.require(view.orbitPivot == view.camera.target)
    host.setKeyState(.W, true)
    view.advanceNavigation(0.1)
    host.setKeyState(.W, false)
    view.optionsButton.setFocus()
    Swag.require(view.flyVelocity.lengthSquared() == 0)

    // An open model resets independently of the defaults the next model will inherit.
    Swag.require(view.settings.solarSky and
                 view.settings.environmentBackground and
                 view.settings.solarMinute == 18 * 60 and
                 view.settings.gridVisible)
    let fresh = openTestViewer(viewerPlugin(), ref host.root, path)
    let other = assume cast(*ModelView, fresh.view)
    Swag.require(other.settings.solarSky and
                 other.settings.environmentBackground and
                 other.settings.solarMinute == 18 * 60)
    Swag.require(other.settings.exposureStops == view.settings.exposureStops and
                 other.prism.quality == .High and
                 other.settings.gridVisible)
    other.prism.globalIllumination.probeSpacing = 1
    other.resetOptions()
    Swag.require(other.prism.hud.frameRate and other.prism.hud.log and not other.prism.hud.memory and other.prism.hud.warnings)
    Swag.require(other.prism.globalIllumination.probeSpacing == 0)
    let initial = ViewerSettings{}
    Swag.require(not other.settings.solarSky and
                 other.settings.solarMinute == initial.solarMinute and
                 not other.settings.gridVisible)
    Swag.require(g_ModelMemory.settings.solarMinute == 18 * 60 and g_ModelMemory.settings.gridVisible)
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

    // The failure is published after the renderer has shut down in the background.
    Swag.drainWork()
    host.pump()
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

    func countColors(image: *const Image, rect: Math.Rectangle)->struct {green, brown: u32}
    {
        let ground = image.pixelColor(cast(s32, rect.x + 4), cast(s32, rect.y + 4))
        var counts: #returntype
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
                    counts.green += 1
                }
                else if probe.r > probe.g and probe.r > probe.b
                {
                    counts.brown += 1
                }
            }
        }

        return counts
    }

    // The first presented image can precede the material pipelines and the streamed texture.
    var testedFrame = Swag.U64.Max
    var counts: struct {green, brown: u32}
    Threading.waitUntil("the avocado to show its textured materials", func|host = ref host, window, view, ref testedFrame, ref counts|()->bool
    {
        if view.framesShown != testedFrame
        {
            testedFrame = view.framesShown
            let image = host.render(window)
            counts = countColors(ref image, view.surfaceRect())
            if counts.green > 20 and counts.brown > 20
            {
                return true
            }
        }

        host.runFrames(1)
        return false
    })

    Swag.require(counts.green > 20 and counts.brown > 20, Format.toString("avocado has % green and % brown samples", counts.green, counts.brown))
}

// The renderer options of a model are commands of its view, found by reflection on its options:
// the lens and MCP turn its lighting effects on and off by name.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/avocado.glb"), false)
    defer host.shutdown()
    let view = assume cast(*ModelView, window.currentView)

    window.lens.open(">prism.view.render.set render.volumetricFog.enabled: true render.globalIllumination.enabled: false")
    window.lens.runChosen()
    Swag.require(view.prism.volumetricFog.enabled and not view.prism.globalIllumination.enabled)
    let frame = renderSettings(view.prism.render, ref view.settings, view.hasSceneLights, .None)
    Swag.require(frame.volumetricFog.enabled and not frame.globalIllumination.enabled)

    window.lens.open(">prism.view.render.set render.screenSpace.diffuse.finalGather: Adaptive")
    window.lens.runChosen()
    Swag.require(view.prism.screenSpace.diffuse.finalGather == .Adaptive)

    // The lens offers the nested settings by their path, with the values they take.
    window.lens.open(">prism.view.render.set render.volumetricFog.")
    Swag.require(Utf8.startsWith(window.lens.chosenEntry()!.title, "render.volumetricFog."))
    window.lens.close()

    let reply = expect window.lens.runMcpCommand(#raw """{"name":"prism.view.render.get"}""")
    Swag.require(Utf8.contains(reply, #raw """"volumetricFog":""") and Utf8.contains(reply, #raw """"quality":"""))
    Swag.require(Utf8.contains(reply, #raw """"finalGather":"""))
    discard expect window.lens.runMcpCommand(#raw """{"name":"prism.view.render.set","arguments":{"render.screenSpace.diffuse.finalGather":"VisibilityError"}}""")
    Swag.require(view.prism.screenSpace.diffuse.finalGather == .VisibilityError)
    let density = view.prism.volumetricFog.density
    var failure: Swag.Error
    discard catch window.lens.runMcpCommand(#raw """{"name":"prism.view.render.set","arguments":{"render.volumetricFog.density":-1}}""") into failure
    Swag.require(failure.value() != null and view.prism.volumetricFog.density == density)

    // A new preset sets the settings it governs.
    window.lens.open(">prism.view.render.set quality: Low")
    window.lens.runChosen()
    Swag.require(view.prism.quality == .Low and view.prism.samples == 1)
}

// The scene, camera and animation commands of Prism drive the model that is open.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/avocado.glb"), false)
    defer host.shutdown()
    let view = assume cast(*ModelView, window.currentView)

    let stats = expect window.lens.runMcpCommand(#raw """{"name":"prism.scene.stats"}""")
    Swag.require(Utf8.contains(stats, #raw """"meshes":"""))
    let nodes = expect window.lens.runMcpCommand(#raw """{"name":"prism.scene.node.list"}""")
    Swag.require(Utf8.contains(nodes, #raw """"nodes":"""))
    discard expect window.lens.runMcpCommand(#raw """{"name":"prism.view.camera.fov.set","arguments":{"degrees":40}}""")
    discard expect window.lens.runMcpCommand(#raw """{"name":"prism.view.camera.fit"}""")

    let animation = expect window.lens.runMcpCommand(#raw """{"name":"prism.animation.get"}""")
    Swag.require(Utf8.contains(animation, #raw """"clips":"""))
    if not view.clipNames.isEmpty()
    {
        discard expect window.lens.runMcpCommand(#raw """{"name":"prism.animation.set","arguments":{"paused":true}}""")
        Swag.require(view.player.paused)
    }

    var failure: Swag.Error
    discard catch window.lens.runMcpCommand(#raw """{"name":"prism.animation.set","arguments":{"player":2,"clip":1}}""") into failure
    Swag.require(failure.value() != null)
}
