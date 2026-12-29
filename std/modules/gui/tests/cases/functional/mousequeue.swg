#global private

using Swag, Core

var MouseQueuePressedCount: u32

func mouseQueuePressed(_: *Button)
{
    MouseQueuePressedCount += 1
}

func queueButton(host: *Testing.HeadlessHost, wnd: *Wnd, pressed: bool, timeMs: u32)
{
    var position = wnd.surfaceRect().center()
    wnd.surface!.surfaceToScreen(ref position)
    host.app.pendingMouseButtons.add({button: .Left, pressed: pressed, position: position, timeMs: timeMs})
}

// A click that starts and ends within one cycle is not lost: its two transitions are delivered.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    let surface = expect host.app.createSurface(0, 0, 160, 60, .ToolWindow)
    let btn     = PushButton.create(surface.wnd, "Button", {10, 10, 120, 30})
    btn.sigPressed += ref mouseQueuePressed
    surface.show()
    host.app.runFrame()

    MouseQueuePressedCount = 0
    queueButton(ref host, btn, true, 1000)
    queueButton(ref host, btn, false, 1001)
    host.app.runFrame()
    Swag.require(MouseQueuePressedCount == 1)

    // Two of them in one cycle stay two clicks.
    queueButton(ref host, btn, true, 5000)
    queueButton(ref host, btn, false, 5001)
    queueButton(ref host, btn, true, 9000)
    queueButton(ref host, btn, false, 9001)
    host.app.runFrame()
    Swag.require(MouseQueuePressedCount == 3)
}

// A release without its press clicks nothing.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    let surface = expect host.app.createSurface(0, 0, 160, 60, .ToolWindow)
    let btn     = PushButton.create(surface.wnd, "Button", {10, 10, 120, 30})
    btn.sigPressed += ref mouseQueuePressed
    surface.show()
    host.app.runFrame()

    MouseQueuePressedCount = 0
    queueButton(ref host, btn, false, 1000)
    host.app.runFrame()
    Swag.require(MouseQueuePressedCount == 0)
}
