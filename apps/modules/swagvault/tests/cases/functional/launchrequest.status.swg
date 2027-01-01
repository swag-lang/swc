#global #[Swag.StrictSafety]

#global private

using Core, Gui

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
