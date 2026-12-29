#global private

using Core, Gui
using Viewers.Model

// Waits until the render thread of `view` has presented `frames` images.
private func waitForFrames(host: *Testing.HeadlessHost, window: *ViewerWindow, view: *ModelView, frames: u64)
{
    host.paint(window)
    Threading.waitUntil("the render thread to present the images", func|host, view, frames|()->bool
    {
        host.runFrames(1)
        return view.framesShown >= frames
    })

    host.paint(window)
}

// Returns a point of `view` where the HUD reports a target of `kind` named `key`, or `{-1, -1}`.
private func hudTargetPoint(view: *ModelView, kind: Prism.DebugDraw.HudTargetKind, key: string)->Math.Point
{
    let rect = view.clientRect()
    for row in cast(u32, rect.height / 2)
    {
        for column in cast(u32, rect.width / 2)
        {
            let point  = Math.Point{column * 2_f32, row * 2_f32}
            let target = view.hudTargetAt(point)
            if target.kind == kind and target.key == key
            {
                return point
            }
        }
    }

    return {-1, -1}
}

private func findHudTarget(view: *ModelView, kind: Prism.DebugDraw.HudTargetKind, key = "")->Math.Point
{
    let point = hudTargetPoint(view, kind, key)
    Swag.require(point.x >= 0, Format.toString("no HUD target % '%'", kind, key))
    return point
}

// Runs frames until the HUD shows the badge of `key`, then returns a point of it. Frames already
// in flight still draw the former badges, and their number depends on the render thread.
private func waitForHudBadge(host: *Testing.HeadlessHost, window: *ViewerWindow, view: *ModelView, key: string)->Math.Point
{
    Threading.waitUntil("the HUD to show the badge", func|host, window, view, key|()->bool
    {
        host.runFrames(1)
        host.paint(window)
        return hudTargetPoint(view, .Badge, key).x >= 0
    })

    return findHudTarget(view, .Badge, key)
}

// Each way the picture differs from the factory settings is a badge over the model, which
// names the setting that returns it. The settings the reader leaves are those the next model
// opens with.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    g_ModelMemory = {}
    defer g_ModelMemory = {}
    var result = openTestViewer(viewerPlugin(), ref host.root, scopeTestFixturePath("glb/scene.glb"))
    let view   = assume cast(*ModelView, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.collectBadges()
    Swag.require(view.badges.isEmpty())

    view.setSwitch(.EnvironmentBackground, false)
    view.collectBadges()
    let sky = switchRestoreKey(.EnvironmentBackground)
    Swag.require(view.badges.count == 1 and view.badges[0].key == sky)
    view.restore(sky)
    view.collectBadges()
    Swag.require(view.settings.environmentBackground and view.badges.isEmpty())

    // The exposure does not change a neutral picture.
    view.setSwitch(.Wireframe, true)
    view.stepExposure(2)
    view.setRenderView(.None, neutral: true)
    view.collectBadges()
    Swag.require(view.badges.count == 2)
    Swag.require(view.badges[0].key == RestoreLighting and view.badges[1].key == "wireframe")
    Swag.require(g_ModelMemory.settings.wireframeVisible and g_ModelMemory.settings.neutralLighting)

    view.restore(RestoreLighting)
    view.collectBadges()
    Swag.require(view.badges.count == 2 and
                 view.badges[1].key == RestoreExposure and
                 view.badges[1].tone == .Setting)
    view.restore("wireframe")
    Swag.require(not view.settings.wireframeVisible and view.settings.exposureStops != 0)

    // Alone, the wireframe has its own badge and check in the menu; a view of the surfaces brings them back.
    expect view.setRenderModeCommand(["mode: wireframe-only"])
    view.collectBadges()
    Swag.require(view.showMode() == .WireframeOnly and view.renderModeLabel() == texts().ui_WireframeOnly)
    Swag.require(view.badges[0].key == "wireframe" and view.badges[0].label == HudTexts.ui_WireframeOnly)
    view.setRenderView(.None)
    Swag.require(view.showMode() == .Wireframe)
    expect view.setRenderModeCommand(["mode: wireframe-only"])
    view.restore("wireframe")
    Swag.require(view.showMode() == .Lit and not view.settings.wireframeOnly)

    view.setSwitch(.Normals, true)
    view.restore(RestoreAll)
    view.collectBadges()
    Swag.require(view.badges.isEmpty())
    Swag.require(g_ModelMemory.settings.exposureStops == 0 and not g_ModelMemory.settings.normalsVisible)
}

// The close marks of the badges answer the pointer over the frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("glb/scene.glb"), false)
    defer host.shutdown()
    let view = assume cast(*ModelView, window.currentView)
    waitForFrames(ref host, window, view, 1)
    view.setSwitch(.Wireframe, true)
    view.stepExposure(2)
    let mark = waitForHudBadge(ref host, window, view, "wireframe")
    view.pointHud(mark)
    Swag.require(view.hudHover.kind == .Badge)
    Swag.require(view.clickHud(mark))
    host.runFrames(1)
    Swag.require(not view.settings.wireframeVisible and view.settings.exposureStops != 0)

    view.setSwitch(.Normals, true)
    Swag.require(view.clickHud(waitForHudBadge(ref host, window, view, "normals")))
    host.runFrames(1)
    Swag.require(view.settings.exposureStops != 0 and not view.settings.normalsVisible)
}
