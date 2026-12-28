#global using Core, Pixel, Gui, Screen

var g_App: Application

const ProductName   = "Swag Capture"
const ApplicationId = "swagcapture"
const SurfaceId     = "swag.capture"

// The message a second instance sends to the running one: open the image path it left on the
// clipboard.
const OpenImageMessage = 1_u32

#premain
{
    Reflection.registerType(#typeof(FormArrow))
    Reflection.registerType(#typeof(FormDraw))
    Reflection.registerType(#typeof(FormImage))
    Reflection.registerType(#typeof(FormLine))
    Reflection.registerType(#typeof(FormPolygon))
    Reflection.registerType(#typeof(FormShape))
    Reflection.registerType(#typeof(FormStep))
    Reflection.registerType(#typeof(FormText))
    Reflection.registerType(#typeof(FormCallout))
}

#main
{
    if Env.hasArgument("--mcp")
    {
        try runCaptureMcp()
        return
    }

    if Env.hasArgument("--help")
    {
        Console.println("Swag Capture\n  swagcapture [FILE]\n  swagcapture --mcp")
        return
    }

    // The first media file named on the command line opens in the editor, in the running instance
    // when there is one.
    var mediaToOpen: string = ""
    for arg in Env.arguments() where Path.isValidPathName(arg) and canOpenCaptureMedia(arg)
    {
        mediaToOpen = arg
        break
    }

    if mediaToOpen.count and not File.MountPrivacy.query(mediaToOpen).privateMode
    {
        Clipboard.addString(mediaToOpen)
        if Surface.sendCustomMessage(SurfaceId, OpenImageMessage, 0)
        {
            return
        }
    }

    var opened: maybe *MainWnd
    catch
    {
        opened = try createCaptureWorkspace()
    }
        as error
    {
        Gui.reportStartupError(ProductName, error, nativeDialog: Env.smokeFrames() == 0)
        Env.exit(1)
    }

    let mainWnd = unwrap opened
    enableCaptureUpdates(mainWnd)
    Env.registerApplication(ApplicationId, ProductName)
    Env.associateFileExtension(".png", ApplicationId, Env.executablePath())
    Env.associateFileExtension(".jpg", ApplicationId, Env.executablePath())

    if mediaToOpen.count
    {
        mainWnd.showWindow()
        mainWnd.loadExternalMedia(mediaToOpen)
    }
    else
    {
        mainWnd.postCommandEvent(ActionGlobal.ShowHub)
    }

    g_App.run()
}

// A newer release is offered by the appearance button. Quitting goes through the Exit command,
// which saves the work in hand before the installed version starts.
func enableCaptureUpdates(mainWnd: *MainWnd)
{
    let version = Format.toString("%.%.%", #swcversion, #swcrevision, #swcbuildnum)
    if let notice = mainWnd.appearanceButton.enableUpdates(Net.selfUpdate({
        source: func||()->Net.Release fail => try Net.latestGitHubRelease({owner: "swag-lang", repository: "swc", tagPrefix: "swc-"}),
        application: "swagcapture",
        installed: version.toString()}))
    {
        notice.sigInstalled += func|mainWnd|(_) { mainWnd.postCommandEvent(ActionGlobal.Exit) }
    }
}

func createCaptureWorkspace(automation = false)->*MainWnd fail
{
    try Library.init()

    // Settings use a role-based file name so a product rename does not change their identity.
    if not automation
    {
        g_App.setStatePath(Library.getStatePath())
    }

    let appIcon = expect Png.decode(AppIcon)
    g_App.setAppIcon(appIcon)
    registerAppStrings(ref g_App.resources)

    let surface = try g_App.createSurface(0, 0, 10, 10, SurfaceFlags.StandardWindow, surfaceId: automation ? null : SurfaceId)
    g_App.theme.setDark()
    g_App.notifyThemeChanged()
    let mainWnd = MainWnd.create(surface.wnd)

    // An explicit file opens the editor. A normal launch opens the capture workspace.
    mainWnd.restoreState()
    return mainWnd
}
