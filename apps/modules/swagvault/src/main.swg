#global using Core, Pixel, Gui

const AppIcon = #include("../datas/appicon.png")

var g_App: Application

const ProductName       = "Swag Vault"
const SurfaceId         = "swag.vault"
const ShowWindowMessage = 1_u32
const ApplicationId     = "swagvault"

#main
{
    if Env.hasArgument("--mcp")
    {
        try runVaultMcp()
        return
    }

    if isMountHostInvocation()
    {
        Env.exit(runMountHost())
    }

    #static if #hastag("vault.integration")
    {
        if Integration.isVisibilityProbeInvocation()
        {
            Env.exit(Integration.runVisibilityProbe())
        }

        if Integration.isAccessBenchmarkInvocation()
        {
            Integration.runAccessBenchmarkAndExit()
        }

        if Integration.isPreviewMountInvocation()
        {
            Integration.runPreviewMountAndExit()
        }

        Integration.runAndExit()
    }

    #static if #hastag("vault.hidden-copy")
    {
        var copyErrorOutcome: Swag.Error
        discard catch runHiddenCopy() as e into copyErrorOutcome { Console.println(caughtMessage(e)) }
        let copyError = copyErrorOutcome.value()
        Env.exit(copyError == null ? 0 : 1)
    }

    let launchFile = vaultLaunchFile(Env.arguments())
    var instance: Env.SessionInstance

    // A sandboxed smoke has its own state and must never wake the user's running window.
    let surfaceId = vaultSurfaceId()
    if not try instance.acquire(ApplicationId)
    {
        // The first instance may still be constructing its surface after acquiring presence.
        if launchFile.isEmpty()
        {
            for _ in 250
            {
                if Surface.sendCustomMessage(surfaceId, ShowWindowMessage, 0)
                {
                    return
                }

                Threading.Thread.sleep(20_ms)
            }
        }
        else if try forwardVaultLaunch(surfaceId, launchFile)
        {
            return
        }

        fail Swag.SystemError{"the running Swag Vault instance did not respond"}
    }

    // Only non-sensitive preferences are persisted: no path is written while privacy mode is on.
    g_App.setAppIcon(expect Png.decode(AppIcon))
    g_App.setStatePath(Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "vault", "settings.scc"))
    registerAppStrings(ref g_App.resources)

    // A standard window: the list of vaults grows downwards and the pages are measured columns,
    // so a taller or wider window only gives them air.
    var opened: maybe *Surface
    catch
    {
        opened = try g_App.createSurface(80, 50, MainWindow.DefaultWidth, MainWindow.DefaultHeight, SurfaceFlags.StandardWindow, surfaceId: surfaceId)
    }
        as error
    {
        Gui.reportStartupError(ProductName, error, nativeDialog: Env.smokeFrames() == 0)
        Env.exit(1)
    }

    let surface = unwrap opened
    g_App.theme.setDark()
    g_App.notifyThemeChanged()

    // English is the language Swag Vault starts in. The window applies the persisted choice
    // once its state is restored, and says everything again in that language.
    let mainWindow = MainWindow.create(surface.wnd)

    mainWindow.initialize()

    // A newer release is offered by the appearance button. It is not installed over a mounted
    // vault, whose host runs this program, and the instance lock is left before it starts again.
    let version = Format.toString("%.%.%", #swcversion, #swcrevision, #swcbuildnum)
    if let notice = mainWindow.appearanceButton.enableUpdates(Net.selfUpdate({
        source: func||()->Net.Release fail => try Net.latestGitHubRelease({owner: "swag-lang", repository: "swc", tagPrefix: "swc-"}),
        application: "swagvault",
        installed: version.toString()}))
    {
        notice.canInstall = func|mainWindow|() fail
        {
            if mainWindow.mountedDrives.drives.count
            {
                fail Swag.SystemError{appStrings().msg_UnmountBeforeUpdate}
            }
        }

        notice.sigInstalled += func|instance = ref instance|(_)
        {
            instance.close()
            g_App.postQuitEvent()
        }
    }

    if not launchFile.isEmpty()
    {
        mainWindow.resident.activate()
        mainWindow.queueAutomaticMount(launchFile)
    }

    mainWindow.resident.start()
    discard g_App.run()
}
