#global #[Swag.StrictSafety]
#global private

using Core, Gui

// The warning offers to clear the cache of the driver, and the request waits for the next start.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let request = Testing.tempFilePath("scope-driver-cache-", ".txt")
    defer discard catch File.delete(request)
    workspace.driverCacheNotice.requestPath = request

    // A normal start says nothing.
    workspace.noticeSlowDriverCache()
    Swag.require(workspace.driverCacheNotice.timer == null and not workspace.canClearDriverCache())

    let name = "7a2eed5effeace50d00ad2f3f06efc3c2b44866b96c922bf60f07816f1ad669f"
    workspace.driverCacheNotice.cache = Gpu.DriverShaderCache{path: Path.combine(Path.directoryName(request) orelse "", name), size: 133_099_500}
    workspace.showDriverCacheNotice()
    let toast = unwrap workspace.driverCacheNotice.toast
    Swag.require(toast.isLocallyVisible() and toast.tone == .Warning)
    Swag.require(toast.message == appStrings().ui_SlowDriverCache and toast.action == appStrings().ui_ClearDriverCache)
    Swag.require(workspace.canClearDriverCache() and not File.exists(request))

    // The command does what the button of the toast does.
    discard expect workspace.primary.lens.runMcpCommand(#raw """{"name":"scope.graphics.clearDriverCache"}""")
    Swag.require(toast.message == appStrings().ui_DriverCacheScheduled and toast.action.isEmpty())
    Swag.require(expect File.readAllText(request) == name)
    Swag.require(not workspace.canClearDriverCache())
}
