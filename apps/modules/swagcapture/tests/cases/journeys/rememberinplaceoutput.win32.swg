#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui

func finishPicture(journey: *CaptureJourney, command: WndId = "", primaryLabel: string = "", clickPrimary = false)
{
    let main = journey.main
    let app  = journey.app
    var acted: bool
    defer app.sigFrame.clear()
    app.sigFrame += func|journey, command, primaryLabel, clickPrimary, ref acted|(application)
    {
        Swag.require(journey.watch.elapsedMilliseconds() < 15_000, "in-place output did not finish")
        for surface in application.surfaces
        {
            if surface.view() is CaptureRectWnd as overlay
            {
                journey.selectScreenArea(overlay)
                return
            }

            if surface.view() is InPlaceEditWnd as editor where not acted
            {
                acted = true
                if command.count
                {
                    editor.sendCommandEvent(command)
                    return
                }

                let button = assume cast(*PushButton, editor.bar.childById("capture.inPlace.outputButton"))
                Swag.require(button.text() == primaryLabel)
                if clickPrimary
                {
                    var pointer = MouseEvent{kind: .Pressed, button: .Left, surfacePos: button.surfaceRect().center()}
                    button.sendEvent(ref pointer)
                    pointer.kind = .Released
                    button.sendEvent(ref pointer)
                    return
                }

                var enter = KeyEvent{kind: .Pressed, key: .Return}
                editor.sendEvent(ref enter)
                Swag.require(enter.accepted)
                return
            }
        }
    }

    main.showHub()
    main.residentPanel!.choose(ActionCapture.Area)
    app.runFrame()
    Swag.require(acted)
}

// Keep a successful destination across application sessions and run it using Enter.
#[Swag.TestTag("integration.application.journey")]
#test
{
    let settings = Testing.tempFilePath("capture-in-place-output-", ".scc")
    defer discard catch File.delete(settings)

    scope
    {
        var journey: CaptureJourney
        journey.setup()
        journey.app.setStatePath(settings)
        let main = journey.main
        main.captureOptions.pictureDestination = .InPlace
        Swag.require(main.inPlaceOutputCommand() == ActionInPlace.Copy)

        finishPicture(ref journey, ActionInPlace.Pin)
        Swag.require(main.inPlaceOutputCommand() == ActionInPlace.Pin and File.exists(settings))
    }

    var journey: CaptureJourney
    journey.setup()
    journey.app.setStatePath(settings)
    expect journey.app.loadState()
    let main = journey.main
    Swag.require(main.inPlaceOutputCommand() == ActionInPlace.Pin)

    finishPicture(ref journey, primaryLabel: appStrings().act_Pin)
    var pinned: bool
    for surface in journey.app.surfaces where surface.view() is PinnedCapture
    {
        pinned = not surface.isHidden
    }

    Swag.require(pinned)
    finishPicture(ref journey, ActionInPlace.Editor)
    Swag.require(main.workspace == .Editor and main.editWnd.getCapture() != null)
    Swag.require(main.inPlaceOutputCommand() == ActionInPlace.Editor)

    finishPicture(ref journey, ActionInPlace.Cancel)
    Swag.require(main.inPlaceOutputCommand() == ActionInPlace.Editor)

    let previous = main.editWnd.getCapture()
    finishPicture(ref journey, primaryLabel: appStrings().act_InpEditor, clickPrimary: true)
    Swag.require(main.workspace == .Editor and main.editWnd.getCapture() != previous)

    expect Clipboard.resetFake()
    finishPicture(ref journey, ActionInPlace.Copy)
    Swag.require(Clipboard.hasImage() and main.inPlaceOutputCommand() == ActionInPlace.Copy)
}
