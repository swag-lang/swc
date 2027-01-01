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
