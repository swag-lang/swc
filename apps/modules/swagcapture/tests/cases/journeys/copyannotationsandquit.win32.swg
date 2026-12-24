#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui, Pixel

// Annotate a zone opened from the hub, copy the rendered image, then let the application quit.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: CaptureJourney
    journey.setup()
    let main = journey.main
    let app  = journey.app
    main.captureOptions.pictureDestination = .InPlace
    main.showHub()
    expect Clipboard.resetFake()
    var annotated: bool
    defer app.sigFrame.clear()
    app.sigFrame += func|journey = ref journey, ref annotated|(application)
    {
        Swag.require(journey.watch.elapsedMilliseconds() < 15_000, "annotated copy did not finish")
        for surface in application.surfaces
        {
            if surface.view() is CaptureRectWnd as overlay
            {
                journey.selectScreenArea(overlay)
                return
            }

            if surface.view() is InPlaceEditWnd as editor where not annotated
            {
                let capture   = unwrap editor.capture
                with let mark = testAddShape(capture, 8, 8, 36, 30)
                {
                    .kind      = .Rectangle
                    .backColor = Argb.Magenta
                }

                Swag.require(editor.canCopyAndQuit())
                let state = editor.sendComputeCommandStateEvent(ActionInPlace.CopyAndQuit)
                Swag.require(not state.hidden and
                             not state.disabled and
                             state.name == appStrings().act_InpCopyAndQuit)
                let lens    = unwrap editor.lens
                let listing = expect lens.listMcpCommands("{}")
                Swag.require(Utf8.contains(listing, ActionInPlace.CopyAndQuit), listing.toString())
                let response = expect lens.runMcpCommand(#raw """{"name":"capture.inPlace.copyAndQuit"}""")
                Swag.require(Utf8.contains(response, "queued"))
                annotated = true
                return
            }
        }
    }

    main.residentPanel!.choose(ActionCapture.Area)
    Swag.require(app.run() == 0)
    let copied = Clipboard.getImage()
    Swag.require(annotated and copied.isValid())
    Swag.require(copied.pixelColor(20, 20) == Argb.Magenta)
    Swag.require(main.residentPanel == null and journey.surface.isHidden and not journey.surface.hasTrayIcon())

    main.lastInPlaceOutput.clear()
    expect app.loadState()
    Swag.require(main.inPlaceOutputCommand() == ActionInPlace.CopyAndQuit)
}
