#global internal

using Core, Gui

const ClearDriverCacheCommand = "scope.graphics.clearDriverCache"

// Warns that the shader cache of the graphics driver slowed the start, and offers to clear it.
struct DriverCacheNotice
{
    cache:       Gpu.DriverShaderCache
    timer:       maybe *Timer     // Waits for the panes of the session, which would cover the toast.
    toast:       maybe *Toast
    scheduled:   bool       // The cache goes at the next start.
    requestPath: String     // Replaces the file that keeps the request, for a test.
}

// The driver holds its cache open while Scope runs, so the request waits here for the next start.
func driverCacheRequestPath()->String => Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "driver-cache.txt")

impl ViewerWorkspace
{
    const DriverCacheNoticeDelay: Time.Duration = 800_ms

    // Prepares the warning when the driver spent long on its cache. A tool that drives Scope reads no toast.
    mtd noticeSlowDriverCache()
    {
        if .automation or .primary.smokeRunning
        {
            return
        }

        if let device = .app().vulkanDevice()
        {
            .driverCacheNotice.cache = device.slowDriverCache()
        }

        // The request still waits: another window of Scope holds the cache, and the reader already asked.
        .driverCacheNotice.scheduled = File.exists(.driverCacheRequest())
        if .canClearDriverCache()
        {
            .driverCacheNotice.timer = .addTimer(DriverCacheNoticeDelay)
        }
    }

    mtd showDriverCacheNotice()
    {
        let toast = Toast.create(me, "scope.driverCache.toast")
        .driverCacheNotice.toast = toast
        toast.sigAction += func|workspace = me|(_) { workspace.clearDriverCache() }
        let strings = appStrings()
        toast.show(strings.ui_SlowDriverCache, displaySize(.driverCacheNotice.cache.size), .Warning, strings.ui_ClearDriverCache)
    }

    private mtd driverCacheRequest()->String => .driverCacheNotice.requestPath.isEmpty() ? driverCacheRequestPath() : .driverCacheNotice.requestPath

    mtd canClearDriverCache()->bool => .driverCacheNotice.cache.isValid() and not .driverCacheNotice.scheduled

    // Has the cache removed at the next start, before the driver opens it again.
    mtd clearDriverCache()
    {
        let notice = ref .driverCacheNotice
        if not .canClearDriverCache()
        {
            return
        }

        let request = .driverCacheRequest()
        catch notice.cache.scheduleRemoval(request) as error
        {
            notice.toast?.show(appStrings().ui_DriverCacheFailed, Errors.message(error), .Failure)
            return
        }

        notice.scheduled = true
        notice.toast?.show(appStrings().ui_DriverCacheScheduled)
    }
}

impl ViewerWindow
{
    mtd registerDriverCacheCommand(catalog: *Commands.Catalog) fail
        where ends catalog
    {
        if not .workspace
        {
            return
        }

        let workspace: *ViewerWorkspace = .workspace
        let strings = appStrings()
        let command = Commands.Binding{spec: {name: ClearDriverCacheCommand, title: strings.lens_ClearDriverCache,
                                              description: strings.help_ClearDriverCache},
                                       disabled: not workspace.canClearDriverCache(),
                                       invoke: func|workspace|(_, arguments, _) fail
                                       {
                                           if arguments.count
                                           {
                                               fail Errors.BadParameterError{"clearing the graphics cache takes no arguments"}
                                           }

                                           workspace.clearDriverCache()
                                       }}
        try catalog.join("scope.graphics", "Graphics", [command])
    }
}
