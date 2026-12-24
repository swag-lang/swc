#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui, Pixel

// The explicit tray command keeps the session resident across captures from the tray and a shortcut.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: CaptureJourney
    journey.setup()
    let main    = journey.main
    let surface = journey.surface
    main.rememberInPlaceOutput(ActionInPlace.CopyAndQuit)
    main.showHub()
    let hub = unwrap main.residentPanel
    Swag.require(main.workspace == .Hub and not surface.hasTrayIcon())
    hub.choose(ActionGlobal.Minimize)
    journey.waitFor("explicit resident mode", func|main|()->bool => main.workspace == .Resident)
    Swag.require(surface.isHidden and surface.hasTrayIcon() and main.residentPanel == null)
    Swag.require(main.lastInPlaceOutput == ActionInPlace.Copy)

    main.captureOptions.pictureDestination = .InPlace
    journey.finishInPlacePicture(unwrap ResidentPanel.open(main, .AtPointer))
    Swag.require(main.workspace == .Resident and surface.hasTrayIcon() and main.residentPanel == null)
    let notice = unwrap main.residentNotice
    let image  = unwrap notice.childById("gui.trayNotice.preview")
    Swag.require(image is ImageRect)
    let preview = assume cast(*ImageRect, image)
    Swag.require(preview.movie.isValid() and
                 preview.position.width == main.clipboardPreview.width and
                 preview.position.height == main.clipboardPreview.height)
    var dismissal: Time.Stopwatch
    dismissal.start()
    journey.waitFor("copied preview dismissed", func|main, ref dismissal|()->bool
    {
        Swag.require(dismissal.elapsedMilliseconds() < 5_000, "copy notice stayed too long")
        return main.residentNotice == null
    })

    journey.finishInPlacePicture(null)
    Swag.require(main.workspace == .Resident and surface.hasTrayIcon() and main.residentPanel == null)

    journey.finishInPlacePicture(unwrap ResidentPanel.open(main, .AtPointer), cancel: true)
    Swag.require(main.workspace == .Resident and surface.hasTrayIcon() and main.residentPanel == null)
}
