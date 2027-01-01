#global private

using Core, Gui

// A saved hidden-volume protection request still needs its access before opening a writable drive.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)
    let path   = Testing.tempFilePath("vault launch hidden-", ".container-data")
    window.privacyMode = false
    window.startupVaults.add(StartupVault{path, "", false, false, true})

    window.openForAutomaticMount(path)
    Swag.require(window.chosenLockedPath() == path.toString())
    Swag.require(window.protectHiddenOnMount and window.operation.kind == .None)
}

// Status queries preserve the outcome of an explicit rejected unmount without changing the mount.
#test
{
    var window: MainWindow
    window.mcpOperation   = {id: "unmount-test", kind: .Unmount, path: "test-volume", status: "queued"}
    window.operation.kind = .Unmount
    window.operation.path = "test-volume"
    window.reportMcpOutcome(volumeError(.Busy))

    Swag.require(Utf8.contains(window.runVaultRequest(.Operation, "unmount-test"), "\"status\":\"busy\""))
    Swag.require(Utf8.contains(window.runVaultRequest(.Operation, "other"), "\"status\":\"unknown\""))
}

// Listing mounts follows the desktop application's privacy setting.
#test
{
    var window: MainWindow
    window.mountedDrives.drives.add(MountedDrive{path: "example-container", mountLabel: "example-destination"})
    let privateMounts = window.runVaultRequest(.ListMounts, "")
    Swag.require(Utf8.contains(privateMounts, "\"privateMode\":true"))
    Swag.require(not Utf8.contains(privateMounts, "example-container"))
    Swag.require(not Utf8.contains(privateMounts, "example-destination"))

    window.privacyMode = false
    let visibleMounts = window.runVaultRequest(.ListMounts, "")
    Swag.require(Utf8.contains(visibleMounts, "example-container"))
    Swag.require(Utf8.contains(visibleMounts, "example-destination"))
}
