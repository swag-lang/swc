#global private

using Core, Gui

func clickTab(journey: *ScopeJourney, input: *Testing.DesktopInput, tabs: *SceneTabs, scene: u64, close = false)
{
    let index = tabs.itemOf(scene)
    Swag.require(index < tabs.items.count)
    let rect  = tabs.items[index].rect
    var point = tabs.localToSurface(close ? tabs.closeRect(rect).center() : rect.center())
    input.moveTo(tabs, point)
    journey.surface.surfaceToScreen(ref point)
    input.clickDesktopPoint(point)
}

// Select and close tabs via native clicks while they are moving, then repeat with reduced motion.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    const FrameSeconds = 1.0_f32 / 60
    journey.app.setFrameDeltaRange(FrameSeconds, FrameSeconds)
    journey.app.setMotionPreference(.Full)
    let workspace = unwrap journey.window.workspace
    let tabs      = workspace.tabs
    let strip     = tabs.presentation
    let first     = journey.copyData("txt/sample.txt", "Notes.txt")
    let second    = journey.copyData("txt/comprehensive.txt", "Reference.txt")

    workspace.openDocument(first)
    journey.waitForFile(first, workspace.activeDocument())
    let original = workspace.scene()
    workspace.openDocument(second)
    journey.waitForFile(second, workspace.activeDocument())
    let middle = workspace.scene()
    journey.waitFor("the first two tabs have settled", func|strip|()->bool => strip.progress == 1)

    var input     = Testing.DesktopInput.create(ref journey.app, journey.surface)
    var pressedAt = 1.0_f32
    tabs.hookOnEvent = func|strip, ref pressedAt|(_, evt)
    {
        if evt is MouseEvent as mouse where mouse.kind == .Pressed
        {
            pressedAt = strip.progress
        }

        return false
    }

    defer tabs.hookOnEvent = null

    input.click(workspace.newTabButton)
    let newest = workspace.scene()
    Swag.require(workspace.scenes.count == 3 and newest != middle and strip.progress < 1)
    clickTab(ref journey, ref input, tabs, 1)
    Swag.require(pressedAt > 0 and pressedAt < 1,
                 Format.toString("tab press reached the strip at progress %", pressedAt))
    Swag.require(workspace.scene() == middle)

    clickTab(ref journey, ref input, tabs, 1, close: true)
    Swag.require(workspace.scenes.count == 2 and workspace.scene() == newest and strip.progress < 1)
    pressedAt = 1
    clickTab(ref journey, ref input, tabs, 0)
    Swag.require(pressedAt > 0 and
                 pressedAt < 1 and
                 workspace.scene() == original and
                 workspace.scenes[1] == newest)
    journey.waitForFile(first, workspace.activeDocument())

    clickTab(ref journey, ref input, tabs, 1, close: true)
    Swag.require(workspace.scenes.count == 1 and tabs.items.count == 1 and strip.progress < 1)
    journey.app.setMotionPreference(.Reduced)
    Swag.require(strip.progress == 1 and not journey.app.animator.isActive(strip.animation))
    journey.waitFor("one tab remains in the strip", func|workspace, tabs, strip|()->bool =>
                    workspace.scenes.count == 1 and
                    tabs.isLocallyVisible() and
                    tabs.items.count == 1 and
                    strip.progress == 1)

    input.click(workspace.newTabButton)
    Swag.require(workspace.scenes.count == 2 and strip.progress == 1)
    clickTab(ref journey, ref input, tabs, 1, close: true)
    Swag.require(pressedAt == 1 and
                 workspace.scenes.count == 1 and
                 strip.progress == 1 and
                 workspace.scene() == original)
    journey.waitForFile(first, workspace.activeDocument())
}
