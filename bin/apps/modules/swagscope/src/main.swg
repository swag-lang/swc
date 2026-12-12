#global using Core, Pixel, Gui

const AppIcon = #include("../datas/appicon.png")

var g_App: Application

const ProductName   = "Swag Scope"
const ApplicationId = "swagscope"
const SurfaceId     = "swag.scope"

private const ViewerCommandHelp = """
Swag Scope
  swagscope [FILE_OR_FOLDER ...]
  swagscope --orbit-preview [--window-rect=X,Y,WIDTH,HEIGHT] SCENE

  --grid                     Open the given files side by side in a grid.
  --window-rect=RECT         Set the outer window rectangle in physical pixels.
  --orbit-preview            Repeat a camera path through the scene.
  --drag-preview             Orbit around a fixed pivot during the camera preview.
  --background-preview       Keep the foreground window active on Windows.
  --profile-preview          Print frame and GPU pass timings during the camera preview.
  --freeze-model-animation   Pause the model while the preview camera moves.
  --model-debug=VIEW         Inspect the preview in one of these views
    probes, probe-state, probe-light, probe-depth, bvh, diffuse, ao,
    reflections, motion, direct, unshadowed.
  --help                     Show this help.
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

// Reads an outer window rectangle in physical pixels, including negative monitor coordinates.
func viewerWindowRectangle(arguments: [..] const string)->Math.Rectangle fail
{
    const Flag = "--window-rect="
    for argument in arguments where Utf8.startsWith(argument, Flag)
    {
        let fields = Tokenize.split(argument[Flag.count to], ','_u8, removeEmpty: false)
        if fields.count != 4
        {
            fail Errors.BadParameterError{"--window-rect needs X,Y,WIDTH,HEIGHT in physical pixels"}
        }

        var values: [4] s32
        for field, index in fields
        {
            let component = try StrConv.parseS32(field)
            if component.ovf or component.eat != field.count
            {
                fail Errors.BadParameterError{"--window-rect needs four whole numbers"}
            }

            values[index] = component.value
        }

        if values[2] <= 0 or values[3] <= 0 or values[2] > 65535 or values[3] > 65535
        {
            fail Errors.BadParameterError{"--window-rect accepts a width and height from 1 to 65535"}
        }

        return Math.Rectangle{values[0], values[1], values[2], values[3]}
    }

    return {}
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

#main
{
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

    // Installers opt into registry work once. Normal viewing never pays for dozens of file-type
    // registrations, which keeps both cold and warm launches on the shortest path.
    if Env.hasArgument("--register-file-types")
    {
        registerViewerFileTypes(ref index)
        return
    }

    // Large image, audio, and video viewers fan their independent work through the runtime's
    // shared worker pool. Starting it here keeps that cost out of the first opened file.

    g_App.setAppIcon(expect Image.decode(".png", AppIcon))
    g_App.setStatePath(Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "settings.scc"))
    registerAppStrings(ref g_App.resources)

    let bounds = catch viewerWindowRectangle(Env.arguments()) as error
    {
        Console.println(Errors.message(error))
        Env.exit(1)
        return
    }
    let initial = bounds.isEmpty() ? Math.Rectangle{80, 50, ViewerWindow.MinWidth, 680} : bounds
    var windowFlags = SurfaceFlags.StandardWindow | .DirectPresentation
    if Env.hasArgument("--background-preview")
    {
        windowFlags |= .NoActivate
    }

    let surface = try g_App.createSurface(cast(s32, initial.x), cast(s32, initial.y), cast(s32, initial.width), cast(s32, initial.height),
                                          windowFlags, surfaceId: SurfaceId)
    g_App.theme.setDark()
    g_App.notifyThemeChanged()
    surface.setTitle(ProductName)

    let workspace = ViewerWorkspace.create(surface.wnd, #move index)
    workspace.orbitPreview = Env.hasArgument("--orbit-preview")
    workspace.startupWindow = bounds
    let window    = workspace.primary
    window.home.useSystemPlaces = true
    window.home.refresh()

    // The file is queued before the window shows, so the first frame is the surface that
    // file is about to fill rather than the hint to drop one.
    let smokeDirectory = viewerSmokeDirectory(Env.arguments())
    if not smokeDirectory.isEmpty()
    {
        // The review owns termination after the last fixture. A compiler smoke frame bound would
        // otherwise be allowed to report success before a progressive viewer had finished.
        g_App.maxRunFrame = Swag.U32.Max
        window.reviewSmokeFixtures(smokeDirectory)
    }
    else
    {
        workspace.startupFiles = viewerStartupFiles(Env.arguments())
        let count = workspace.startupFiles.count
        workspace.startupLayout = Env.hasArgument("--grid") ? sceneGrid(count) :
                                  (count == 2 ? SceneLayout.SideBySide : SceneLayout.Auto)
    }

    surface.show()

    let exitCode = g_App.run()
    if exitCode
    {
        Env.exit(exitCode)
    }
}
