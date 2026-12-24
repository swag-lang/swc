using Core, Gui

const TestFrames = 50

var app:      Application
var g_Button: maybe *PushButton

func centerButton(view: *Wnd)
{
    let button = g_Button
    if not button
    {
        return
    }

    let clientRect = view.clientRect()
    let x = clientRect.horzCenter() - button.position.width * 0.5
    let y = clientRect.vertCenter() - button.position.height * 0.5
    button.setPosition(Math.Rectangle{x, y, button.position.width, button.position.height})
}

func onEvent(view: *Wnd, evt: IEvent)->bool
{
    if evt is ResizeEvent
    {
        centerButton(view)
    }

    return false
}

#main
{
    let surface = try app.createSurface(100, 100, 440, 300, SurfaceFlags.StandardWindow)
    surface.setTitle("GUI1 Button")

    let view = surface.view()
    view.hookOnEvent = ref onEvent
    with g_Button = PushButton.create(view, "Push Button")
    {
        .sigPressed += func(button) { button.setText("Pressed") }
    }

    centerButton(view)

    if Env.isSmokeRun()
    {
        app.maxRunFrame = TestFrames
    }

    surface.show()

    app.run()
}
