#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui

// Cancel a quick copy, then select an area and quit without opening an editor or entering the tray.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: CaptureJourney
    journey.setup()
    let main = journey.main
    let app  = journey.app
    main.captureOptions.pictureDestination = .Editor
    expect Clipboard.resetFake()
    Clipboard.addString("previous clipboard")
    main.showHub()
    var cancel = true
    var selected: bool
    defer app.sigFrame.clear()
    app.sigFrame += func|journey = ref journey, ref cancel, ref selected|(application)
    {
        Swag.require(journey.watch.elapsedMilliseconds() < 15_000, "quick capture did not finish")
        for surface in application.surfaces
        {
            Swag.require(not (surface.view() is InPlaceEditWnd))
            if surface.view() is CaptureRectWnd as overlay
            {
                if cancel
                {
                    var key = KeyEvent{kind: .Pressed, key: .Escape}
                    overlay.sendEvent(ref key)
                }
                else if not selected
                {
                    selected = true
                    journey.selectScreenArea(overlay)
                }

                return
            }
        }
    }

    let hub = unwrap main.residentPanel
    Swag.require(testPanelOffers(hub, ActionCapture.CopyAreaAndQuit))
    hub.choose(ActionCapture.CopyAreaAndQuit)
    app.runFrame()
    Swag.require(main.workspace == .Hub and main.residentPanel != null)
    Swag.require(Clipboard.getString() == "previous clipboard")

    cancel = false
    main.residentPanel.choose(ActionCapture.CopyAreaAndQuit)
    Swag.require(app.run() == 0)
    let area   = getGrabRect()
    let copied = Clipboard.getImage()
    Swag.require(selected and copied.width == cast(s32, area.width) and copied.height == cast(s32, area.height))
    Swag.require(main.captureOptions.pictureDestination == .Editor and main.residentPanel == null)
    Swag.require(main.getCapture() == null and journey.surface.isHidden and not journey.surface.hasTrayIcon())
}
