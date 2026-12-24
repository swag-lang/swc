#global private

using Swag, Core, Gui, Pixel

// The compact startup hub in Encre, with the default picture destination.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        host.shutdown()
        g_Main = null
    }

    host.theme.setDark()
    host.notify(.ThemeChanged)
    let panel  = testOpenResidentPanel(ref host, main, .Centered)
    var image  = host.renderSurface(unwrap panel.surface)
    let golden = ClipboardSurvivesExit ? "resident.hub.encre" : "resident.hub.encre.linux"
    Pixel.Testing.assertImageGolden(ref image, golden)
}

// The keyboard selects the active-window capture beside the latest copied image in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        host.shutdown()
        g_Main = null
    }

    host.theme.setLight()
    host.notify(.ThemeChanged)
    main.clipboardPreview = testFramePicture(80, 8)
    let panel = testOpenResidentPanel(ref host, main, .Centered)
    var home  = KeyEvent{kind: .Pressed, key: .Home}
    var down  = KeyEvent{kind: .Pressed, key: .Down}
    panel.sendEvent(ref home)
    panel.sendEvent(ref down)
    panel.sendEvent(ref down)
    Swag.require(down.accepted)
    var image  = host.renderSurface(unwrap panel.surface)
    let golden = ClipboardSurvivesExit ? "resident.hub.keyboard.papier" : "resident.hub.keyboard.papier.linux"
    Pixel.Testing.assertImageGolden(ref image, golden)
}

// The tray notice displays the bounded clipboard image without another line of instructions.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        host.shutdown()
        g_Main = null
    }

    host.theme.setDark()

    // Keep the single-line card at its reference width on headless hosts without a monitor.
    host.theme.metrics.trayNotice_MinWidth = 245
    host.notify(.ThemeChanged)
    main.clipboardPreview = testFramePicture(80, 8).fittedInside(120, 56)
    main.showResidentNotice(appStrings().msg_Copied, "", preview: main.clipboardPreview)
    var image = host.renderSurface(unwrap main.residentNotice!.surface)
    Pixel.Testing.assertImageGolden(ref image, "resident.notice.copied.encre")
}

// The French title wraps on a narrow card while leaving room for the preview and close button.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        host.shutdown()
        g_Main = null
    }

    host.theme.setLight()
    host.theme.metrics.trayNotice_Width = host.theme.metrics.trayNotice_MinWidth
    defer discard catch host.app.setLanguage(Gui.ReferenceLanguage)
    expect host.app.setLanguage("fr")
    host.notify(.ThemeChanged)

    main.clipboardPreview = testFramePicture(135, 8).fittedInside(44, 56)
    main.showResidentNotice(appStrings().msg_Copied, "", preview: main.clipboardPreview)
    var image = host.renderSurface(unwrap main.residentNotice!.surface)
    Pixel.Testing.assertImageGolden(ref image, "resident.notice.narrow.fr.papier")
}

// The same home opened from the notification-area icon, in French and Papier on two monitors.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        host.shutdown()
        g_Main = null
    }

    host.theme.setLight()
    host.notify(.ThemeChanged)
    defer discard catch host.app.setLanguage(Gui.ReferenceLanguage)
    expect host.app.setLanguage("fr")
    testAddMonitorAt(main, {1440, 0, 1440, 900})
    main.captureOptions.delay         = 5
    main.captureOptions.captureCursor = true
    main.clipboardPreview             = testFramePicture(135, 30)

    let panel = testOpenResidentPanel(ref host, main, .AtPointer)
    var image = host.renderSurface(unwrap panel.surface)
    Pixel.Testing.assertImageGolden(ref image, "resident.menu.papier")
}

// The second page groups the extra targets, and distinguishes individual displays from video.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        host.shutdown()
        g_Main = null
    }

    host.theme.setDark()
    host.notify(.ThemeChanged)
    testAddMonitorAt(main, {1440, 0, 1440, 900})
    main.captureOptions.pictureDestination = .Clipboard

    let panel = testOpenResidentPanel(ref host, main, .Centered)
    panel.choose(ResidentPanel.MoreCaptures)
    var image = host.renderSurface(unwrap panel.surface)
    Pixel.Testing.assertImageGolden(ref image, "resident.othercaptures.encre")
}
