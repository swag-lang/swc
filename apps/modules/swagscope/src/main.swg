#global using Core, Pixel, Gui

const AppIcon = #include("../datas/appicon.png")

var g_App: Application

const ProductName   = "Swag Scope"
const ApplicationId = "swagscope"
const SurfaceId     = "swag.scope"

private const ViewerCommandHelp = """

    Swag Scope
    swagscope [FILE_OR_FOLDER ...]
    swagscope --mcp
    swagscope --location-viewer=KEY FOLDER [FOLDER ...]

    --help    Show this help.

    """

// Selects a path without touching its drive; classification happens after the first frame.
func viewerStartupFiles(arguments: [..] const string)->Array!{String}
{
    var result: #returntype
    if arguments.count <= 1
    {
        return result
    }

    for argument in arguments[1 to]
    {
        let runtimeSetting = argument == "swag.sandbox" or argument == "swag.test" or Utf8.startsWith(argument, "swag.") and Utf8.contains(argument, "=")
        if not runtimeSetting and not Utf8.startsWith(argument, "--") and Path.isValidPathName(argument)
        {
            result.add(String.from(argument))
        }
    }

    return result
}

// Selects the first path for callers that review a single file.
func viewerStartupFile(arguments: [..] const string)->String
{
    let files = viewerStartupFiles(arguments)
    return files.isEmpty() ? String{} : files[0]
}

// Runs the viewer review over the fixture directory it names: `--review-viewers=<directory>`.
const ViewerSmokeArgument = "--review-viewers="

// Returns the fixture directory named by the smoke-review argument, or an empty string.
func viewerSmokeDirectory(arguments: [..] const string)->String
{
    if arguments.count <= 1
    {
        return {}
    }

    for argument in arguments[1 to] where Utf8.startsWith(argument, ViewerSmokeArgument)
    {
        return argument[ViewerSmokeArgument.count to]
    }

    return {}
}

private func registerViewerFileTypes(registry: *const ViewerPluginRegistry)
{
    Env.registerApplication(ApplicationId, ProductName)
    for plugin in registry.plugins where plugin.matchNames
    {
        for extension in plugin.selectors where deref extension != "*" and (deref extension).toString()[0] == '.'
        {
            Env.associateFileExtension(deref extension, ApplicationId, Env.executablePath())
        }
    }
}

func createScopeWorkspace(index: #move ViewerPluginRegistry, bounds: Math.Rectangle, automation = false, activate = true)->*ViewerWorkspace fail
{
    if g_App.renderer == null
    {
        Gpu.DriverShaderCache.removeScheduled(driverCacheRequestPath(), 1_s)
        let validation = Env.variable("SWAG_PRISM_VALIDATION") == "1"
        try g_App.useVulkan({validation: validation}, Prism.windowDeviceServices())
    }

    discard Swag.setCurrentThreadName("Scope UI")
    g_App.setAppIcon(expect Image.decode(".png", AppIcon))
    if not automation
    {
        g_App.setStatePath(Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "settings.scc"))
    }

    registerAppStrings(ref g_App.resources)

    let initial = bounds.isEmpty() ? Math.Rectangle{80, 50, ViewerWindow.MinWidth, 680} : bounds
    var flags   = SurfaceFlags.StandardWindow
    if not activate
    {
        flags |= .NoActivate
    }

    let surface = try g_App.createSurface(cast(s32, initial.x),
                                          cast(s32, initial.y),
                                          cast(s32, initial.width),
                                          cast(s32, initial.height),
                                          flags,
                                          surfaceId: automation ? null : SurfaceId)
    g_App.theme.setDark()
    g_App.notifyThemeChanged()
    surface.setTitle(ProductName)

    let workspace = ViewerWorkspace.create(surface.wnd, #move index)
    workspace.automation                   = automation
    workspace.startupWindow                = bounds
    workspace.primary.home.useSystemPlaces = true
    workspace.primary.home.useDrives       = true
    workspace.primary.home.refresh()
    if not automation
    {
        workspace.primary.home.holdUntilWhole()
    }

    return workspace
}

#main
{
    if Env.hasArgument("--mcp")
    {
        try runScopeMcp()
        return
    }

    if Env.hasArgument("--help")
    {
        Console.println(ViewerCommandHelp)
        return
    }

    #static if #os == Swag.TargetOs.Linux
    {
        Viewers.Picture.Worker.dispatchLinuxWorkerArgument()
    }

    var index = createViewerPluginRegistry()
    if Env.hasArgument("--register-file-types")
    {
        registerViewerFileTypes(ref index)
        return
    }

    let restart = indexRestartArgument(Env.arguments())
    if restart.count
    {
        try runIndexRestart(#move index, restart)
        return
    }

    var opened: maybe *ViewerWorkspace
    catch
    {
        opened = try createScopeWorkspace(#move index, {})
    }
        as error
    {
        Gui.reportStartupError(ProductName, error, nativeDialog: Env.smokeFrames() == 0)
        Env.exit(1)
    }

    let workspace = unwrap opened
    let version   = Format.toString("%.%.%", #swcversion, #swcrevision, #swcbuildnum)
    workspace.primary.appearanceButton.enableUpdates(Net.selfUpdate({
        source: func||()->Net.Release fail => try Net.latestGitHubRelease({owner: "swag-lang", repository: "swc", tagPrefix: "swc-"}),
        application: "swagscope",
        installed: version.toString()}))

    // The file is queued before the window shows, so the first frame is the surface that
    // file is about to fill rather than the hint to drop one.
    let smokeDirectory = viewerSmokeDirectory(Env.arguments())
    if not smokeDirectory.isEmpty()
    {
        // The review owns termination after the last fixture. A compiler smoke frame bound would
        // otherwise be allowed to report success before a progressive viewer had finished.
        g_App.maxRunFrame = Swag.U32.Max
        workspace.primary.reviewSmokeFixtures(smokeDirectory)
    }
    else
    {
        let locations = viewerStartupLocation(Env.arguments())
        workspace.startupFiles = viewerStartupFiles(Env.arguments())
        if not locations.isEmpty()
        {
            if not workspace.primary.openLocationViewer(locations, workspace.startupFiles.toSlice())
            {
                fail Swag.SystemError{"The location viewer key or paths are invalid"}
            }

            workspace.startupFiles.clear()
        }
        else
        {
            let count = workspace.startupFiles.count
            workspace.startupLayout = count == 2 ? SceneLayout.SideBySide : SceneLayout.Auto
        }
    }

    workspace.surface!.show()

    let exitCode = g_App.run()
    if exitCode
    {
        Env.exit(exitCode)
    }
}
