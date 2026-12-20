#global private

using Swag, Core

const GuiHeadlessSmoke_CloseWindow = "GuiHeadlessSmoke.CloseWindow"
const GuiHeadlessSmoke_ModalExit   = "GuiHeadlessSmoke.ModalExit"

// A surface larger than its monitor keeps the selected top and left edges reachable.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    defer host.shutdown()

    let bounds = Env.monitorForPoint({0, 0}).physicalBounds
    if bounds.width <= 0 or bounds.height <= 0
    {
        let position = Math.Rectangle{10, 20, 100, 80}
        host.surface.setPosition(position)
        host.surface.constrainPositionToScreen(margin: 10)
        Swag.require(host.surface.position == position)
        return
    }

    let large = Math.Rectangle{bounds.x, bounds.y, bounds.width + 100, bounds.height + 100}
    host.surface.setPosition(large)
    host.surface.constrainPositionToScreen(margin: 10)
    Swag.require(host.surface.position == {bounds.x + 10, bounds.y + 10, large.width, large.height})

    host.surface.setPosition(large)
    host.surface.constrainPositionToScreen(topLeft: false, margin: 10)
    Swag.require(host.surface.position.right() == bounds.right() - 10)
    Swag.require(host.surface.position.bottom() == bounds.bottom() - 10)
}

// A hidden or collapsing control can invalidate an empty extent between two frames. It must
// neither schedule a negative native scissor nor extend an already pending repaint region.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.surface.isDirty = false
    for rect in [Math.Rectangle{29, 113, 636, -108}, Math.Rectangle{10, 10, -4, 8}, Math.Rectangle{10, 10, 0, 8}]
    {
        host.surface.invalidateRect(rect)
        Swag.require(not host.surface.isDirty)
    }

    host.surface.invalidateRect({20, 20, 40, 30})
    host.surface.invalidateRect({29, 113, 636, -108})
    Swag.require(host.surface.isDirty and host.surface.dirtyRect == {20, 20, 40, 30})
}

// A click routes the button's command to the root, and the command that closes the host hides the
// root and schedules its destruction.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.closeOnCommand(GuiHeadlessSmoke_CloseWindow)

    let button = PushButton.create(ref host.root, "Close", {20, 20, 90, 30}, GuiHeadlessSmoke_CloseWindow)

    Swag.require(not host.closed)
    Swag.require(host.wndAt({40, 30}) == button)

    host.click({40, 30})

    Swag.require(host.closed)
    Swag.require(host.commandCount == 1)
    Swag.require(host.lastCommand == GuiHeadlessSmoke_CloseWindow)
    Swag.require(host.root.isPendingDestroy)
    Swag.require(host.root.wndFlags.has(.Hidden))
    Swag.require(host.app.mouseCaptureWnd == null)
}

// A window leaving its surface cannot keep application input state or native capture behind.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    let child = Wnd.create!{Wnd}(ref host.root, {20, 20, 100, 40})

    child.captureMouse()
    Swag.require(host.app.mouseCaptureWnd == child)
    child.hide()
    Swag.require(host.app.mouseCaptureWnd == null)

    child.show()
    child.captureMouse()
    child.disable()
    Swag.require(host.app.mouseCaptureWnd == null)

    child.enable()
    child.captureMouse()
    Swag.require(host.root.detachChild(child))
    Swag.require(host.app.mouseCaptureWnd == null and child.surface == null)
    child.setParent(ref host.root)
}

// A standard window rounds its corners, unless it has no shadow or is maximized.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.theme.metrics.surfaceWnd_CornerRadius = 18
    host.surface.flags = .StandardWindow

    Swag.require(host.surface.cornerRadius() == 18)

    host.surface.flags.add(.NoShadow)
    Swag.require(host.surface.cornerRadius() == 0)

    host.surface.flags.remove(.NoShadow)
    host.surface.isMaximized = true
    Swag.require(host.surface.cornerRadius() == 0)
}

// A native placement can keep the same backing render-target allocation. Resizing still dirties
// the complete new client area, so maximize and borderless full screen never wait for WM_PAINT or
// a later mouse click before publishing their first correctly sized frame.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)

    host.surface.isDirty = false
    host.surface.setPosition({10, 20, 320, 180})

    Swag.require(host.surface.position == {10, 20, 320, 180})
    Swag.require(host.surface.isDirty)
    Swag.require(host.surface.dirtyRect == {0, 0, 320, 180})
}

// A native update region is expressed in physical client pixels. Rounding both logical edges
// outward preserves every covered device pixel on fractional-scale monitors.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)

    host.surface.setDpiScaleRaw(1.5)
    host.surface.isDirty = false
    host.surface.invalidatePhysicalRect({3, 6, 4, 5})

    Swag.require(host.surface.isDirty)
    Swag.require(host.surface.dirtyRect == {2, 4, 3, 4})
}

// A fired timer reaches its window, and a removed one leaves the application once the timer queues
// are pumped.
#test
{
    var timerCount: u32
    var host:       Testing.HeadlessHost
    host.setup(240, 120)
    host.root.hookOnEvent = func|count = ref timerCount|(_, evt)
    {
        if evt is TimerEvent
        {
            deref count += 1
        }

        return false
    }

    let timer = host.root.addTimer(10_ms)
    host.fireTimer(timer)

    Swag.require(timerCount == 1)
    Swag.require(host.app.timers.count == 1)

    host.app.removeTimer(timer)
    host.pumpTimerQueues()
    Swag.require(host.app.timers.isEmpty())
}

// Scheduling destruction immediately retires timers even though storage is released only after
// the frame. A streaming viewer can therefore be replaced without receiving one last timer on an
// already-discarded document tree.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)

    var timerCount: u32
    let view = Wnd.create!{Wnd}(ref host.root)
    view.hookOnEvent = func|count = ref timerCount|(_, evt)
    {
        if evt is TimerEvent
        {
            deref count += 1
        }

        return false
    }

    let timer = view.addTimer(1_ms)
    view.destroy()

    Swag.require(view.isPendingDestroy)
    Swag.require(timer.isPendingRemoval)
    host.fireTimer(timer)
    Swag.require(timerCount == 0)
    host.pumpTimerQueues()
    Swag.require(host.app.timers.isEmpty())
}

// A timer callback may create another timer and discard its target in the same dispatch. The
// staged timer must never enter the next frame with a target that is already pending destruction.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)

    var stagedWasRetired: bool
    let view = Wnd.create!{Wnd}(ref host.root)
    view.hookOnEvent = func|retired = ref stagedWasRetired|(wnd, evt)
    {
        if evt is TimerEvent
        {
            let staged = wnd.addTimer(1_ms)
            wnd.destroy()
            deref retired = staged.isPendingRemoval
        }

        return false
    }

    let trigger = view.addTimer(1_ms)
    host.fireTimer(trigger)

    Swag.require(stagedWasRetired)
    Swag.require(host.app.timers.isEmpty())
}

// A surface the application creates honors its flags, swaps its view, and runs a modal loop that
// leaves every other surface as it found it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let surface            = expect host.app.createSurface(20, 30, 180, 100, SurfaceFlags.ToolWindow | .TopMost | .NoShadow)
    let background         = expect host.app.createSurface(0, 0, 100, 80, .None)
    let disabledBackground = expect host.app.createSurface(100, 0, 100, 80, .None)
    background.show()
    disabledBackground.show()
    disabledBackground.disable()

    Swag.require(surface.app == ref host.app)
    Swag.require(surface.position.x == 20)
    Swag.require(surface.position.y == 30)
    Swag.require(surface.isTopMost())
    Swag.require(surface.flags.has(.TopMost))
    Swag.require(surface.isHidden)

    surface.setTopMost(false)
    Swag.require(not surface.isTopMost())
    Swag.require(not surface.flags.has(.TopMost))
    surface.setTopMost()
    Swag.require(surface.isTopMost())
    Swag.require(surface.flags.has(.TopMost))

    let replacement  = Wnd.create!{Wnd}()
    let previousView = surface.view()
    surface.setView(replacement)
    Swag.require(surface.view() == replacement)
    Swag.require(replacement.parent == surface.wnd)
    Swag.require(replacement.surface == surface)
    Swag.require(previousView.isPendingDestroy)

    let button = PushButton.create(surface.view(), "OK", {20, 20, 80, 30}, GuiHeadlessSmoke_ModalExit)
    button.sigPressed += func(btn) { btn.app().exitModal(btn.id orelse "") }

    surface.show()
    Swag.require(not surface.isHidden)
    Swag.require(surface.isInitialized)
    Swag.require(host.app.surfaceAt(40, 50) == surface)

    var frameCount: u32
    var didClick:   bool
    let result = host.app.doModalLoop(surface, func|host = ref host, button, frames = ref frameCount, didClick = ref didClick|(_)
    {
        deref frames += 1
        if not deref didClick
        {
            host.clickWnd(button)
            deref didClick = true
        }
    })

    Swag.require(result == GuiHeadlessSmoke_ModalExit)
    Swag.require(frameCount == 1)
    Swag.require(didClick)
    Swag.require(not background.isDisabled)
    Swag.require(disabledBackground.isDisabled)
    host.pump()
    Swag.require(host.openedSurfaceCount() == 2)

    background.destroy()
    disabledBackground.destroy()
    host.pump()
    Swag.require(host.openedSurfaceCount() == 0)
}

// Retiring a view independently clears the surface's reference before the next view is attached.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let view = Wnd.create!{Wnd}()
    host.surface.setView(view)
    host.pump()
    Swag.require(host.surface.view() == view)

    view.destroy()
    host.pump()
    Swag.require(host.surface.wnd.view == null)

    let replacement = Wnd.create!{Wnd}()
    host.surface.setView(replacement)
    host.pump()
    Swag.require(host.surface.view() == replacement)
}

// The frame limit makes the application quit after that many frames, each of them signalled.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 90)
    var frameCallbacks: u32
    host.app.sigFrame    += func|count = ref frameCallbacks|(_) { deref count += 1 }
    host.app.maxRunFrame = 2

    host.app.runFrame()
    Swag.require(not host.app.mustQuit)
    host.app.runFrame()

    Swag.require(host.app.mustQuit)
    Swag.require(host.app.timing.frameCount == 2)
    Swag.require(frameCallbacks == 2)
}

// The caption hit-tests around its children and its menu bar, and dragging the caption or a border
// moves or sizes the surface.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.wnd_SizingBorderSize    = 8
    host.theme.metrics.wnd_TopSizingBorderSize = 7
    host.surface.flags                         = .StandardWindow
    host.surface.position                      = {10, 20, 240, 120}

    // A control in the strip keeps its clicks; a plain window there is ground the strip drags.
    let captionChild = Wnd.create!{Wnd}(ref host.surfaceWnd, {20, 4, 60, 24})
    Swag.require(host.surfaceWnd.hitTestCaption({30, 15}))
    captionChild.focusPolicy = .Click
    Swag.require(not host.surfaceWnd.hitTestCaption({30, 15}))
    Swag.require(host.surfaceWnd.hitTestCaption({100, 15}))
    captionChild.destroy()
    host.pump()

    let captionMenu = MenuCtrl.createBar(ref host.surfaceWnd, Math.Rectangle{0, 0, 200, host.surfaceWnd.stripHeight()})
    captionMenu.addItem("File", "GuiHeadlessSmoke.File")
    captionMenu.computeLayoutBar()

    let menuIt0   = unwrap captionMenu.items[0]
    let menuItemX = menuIt0.pos + menuIt0.size * 0.5
    Swag.require(not host.surfaceWnd.hitTestCaption(Math.Point{menuItemX, 15}))
    Swag.require(host.surfaceWnd.hitTestCaption({180, 15}))

    captionMenu.destroy()
    host.pump()

    Swag.require(host.surfaceWnd.hitTestBorders({30, 15}) == .None)
    Swag.require(host.surfaceWnd.hitTestBorders({30, 1}) & SizingBorder.Top)

    host.surfaceWnd.itf     = ref host.surfaceWnd
    host.surfaceWnd.surface = ref host.surface
    host.app.mouseEnterWnd  = ref host.surfaceWnd

    var evt = MouseEvent{kind: .Pressed, button: .Left, surfacePos: Math.Point{30, 15}}
    host.surfaceWnd.sendEvent(ref evt)

    evt.kind       = .Move
    evt.surfacePos = {50, 20}
    evt.delta      = {20, 5}
    host.surfaceWnd.sendEvent(ref evt)

    Swag.require(host.surface.position.x == 30)
    Swag.require(host.surface.position.y == 25)
    Swag.require(host.surface.position.width == 240)
    Swag.require(host.surface.position.height == 120)

    evt.kind       = .Released
    evt.surfacePos = {50, 20}
    host.surfaceWnd.sendEvent(ref evt)

    host.surface.position         = {10, 20, 240, 120}
    host.surfaceWnd.movingSurface = false
    host.surfaceWnd.sizingBorder  = .None
    host.app.mouseEnterWnd        = ref host.surfaceWnd

    evt.kind       = .Pressed
    evt.surfacePos = {30, 1}
    evt.delta      = {}
    host.surfaceWnd.sendEvent(ref evt)

    evt.kind       = .Move
    evt.surfacePos = {30, 11}
    evt.delta      = {0, 10}
    host.surfaceWnd.sendEvent(ref evt)

    Swag.require(host.surface.position.x == 10)
    Swag.require(host.surface.position.y == 30)
    Swag.require(host.surface.position.width == 240)
    Swag.require(host.surface.position.height == 110)

    evt.kind = .Released
    host.surfaceWnd.sendEvent(ref evt)
}
