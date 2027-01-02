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

private func runCleanRenderLens(host: *Testing.HeadlessHost, view: *ModelView)
{
    let title = texts().cmd_CleanRender
    var results = Testing.lensResults(title)
    var entries = Viewer.LensEntries.create(ref results, "3D model", host.theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == title
    {
        entry.run!()
        return
    }

    Swag.require(false, title)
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
#[Swag.TestTag("integration.renderer.vulkan.clean")]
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
    Swag.require(view.badges.count == 1 and view.badges[0].key == sky and
                 view.badges[0].command == "prism.view.environment.background.toggle")
    view.restore(sky)
    view.collectBadges()
    Swag.require(view.settings.environmentBackground and view.badges.isEmpty())

    view.prism.screenSpace.diffuse.finalGather = .VisibilityError
    view.collectBadges()
    Swag.require(view.badges.count == 1 and view.badges[0].key == RestoreGather)
    view.restore(RestoreGather)
    view.collectBadges()
    Swag.require(view.badges.isEmpty())

    view.setSwitch(.Grid, true)
    view.collectBadges()
    var foundGrid = false
    for badge in view.badges where badge.command == ModelCommands.Grid
    {
        foundGrid = true
        Swag.require(badge.shortcut == Input.formatKeyShortcut(.None, .G),
                     Format.toString("grid shortcut was '%'", badge.shortcut))
    }
    Swag.require(foundGrid)
    view.restore("grid")

    // The exposure does not change a neutral picture.
    view.setSwitch(.Bounds, true)
    view.stepExposure(2)
    view.setRenderView(.None, neutral: true)
    view.collectBadges()
    Swag.require(view.badges.count == 2)
    Swag.require(view.badges[0].key == RestoreLighting and view.badges[1].key == "bounds")
    Swag.require(g_ModelMemory.settings.boundsVisible and g_ModelMemory.settings.mode == .Neutral)

    view.restore(RestoreLighting)
    view.collectBadges()
    Swag.require(view.badges.count == 2 and
                 view.badges[1].key == RestoreExposure and
                 view.badges[1].tone == .Setting)
    view.restore("bounds")
    Swag.require(not view.settings.boundsVisible and view.settings.exposureStops != 0)

    view.setSwitch(.Bounds, true)
    view.stepExposure(2)
    runCleanRenderLens(ref host, view)
    Swag.require(view.settings.mode == .Lit and not view.settings.gridVisible and
                 view.settings.boundsVisible and not view.settings.normalsVisible,
                 "clean changed Scope's render controls")
    Swag.require(not view.prism.hud.visible and view.prism.quality == .High,
                 "clean did not hide the HUD and restore high render quality")

    view.setArrangement(.Single)
    view.setArrangement(.Split)
    view.setQuality(.Low)
    discard expect view.runViewCommand(ModelCommands.CleanRender, ["view: 2"])
    Swag.require(view.prism.quality == .Low and not view.prism.hud.visible)
    discard expect view.runViewCommand(ModelCommands.CleanRender, ["views: 1,2"])
    Swag.require(view.prism.quality == .High and not view.prism.hud.visible)

    var rejected = false
    catch view.runViewCommand(ModelCommands.CleanRender, ["views: 1,3"])
    {
        rejected = true
    }
    Swag.require(rejected, "clean accepted a rendered view that does not exist")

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
    view.setSwitch(.Bounds, true)
    view.stepExposure(2)
    let mark = waitForHudBadge(ref host, window, view, "bounds")
    view.pointHud(mark)
    Swag.require(view.hudHover.kind == .Badge)
    Swag.require(view.clickHud(mark))
    host.runFrames(1)
    Swag.require(not view.settings.boundsVisible and view.settings.exposureStops != 0)

    view.setSwitch(.Normals, true)
    Swag.require(view.clickHud(waitForHudBadge(ref host, window, view, "normals")))
    host.runFrames(1)
    Swag.require(view.settings.exposureStops != 0 and not view.settings.normalsVisible)
}
