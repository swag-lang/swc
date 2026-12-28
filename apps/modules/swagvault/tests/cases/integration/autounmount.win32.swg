#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui, Win32

// The hidden window delivers a session lock and a suspend while the sender waits, ignores the other
// notifications of the same messages, and disappears with its monitor.
#[Swag.TestTag("integration.host.windows")]
#test
{
    var app: Application
    registerAppStrings(ref g_App.resources)
    registerAppStrings(ref app.resources)
    let surface   = expect app.createSurface(40, 40, 900, 720, surfaceId: "vault-autounmount-test")
    let window    = MainWindow.create(surface.wnd)
    let className = Utf16.toZeroTerminated("SwagVault.AutoUnmount")
    window.autoUnmount.onSessionLock = true
    window.autoUnmount.onSuspend     = true

    // Starting again after a stop reuses the registered class.
    for _ in 2
    {
        var monitor: AutoUnmountMonitor
        monitor.start(window)
        let hwnd = monitor.hwnd
        Swag.require(hwnd != null and FindWindowW(className.buffer, null) == hwnd)
        Swag.require(IsWindowVisible(hwnd) == 0)

        // A window with an owner would miss the suspend broadcast.
        Swag.require(GetWindow(hwnd, GW_OWNER) == null)

        let epoch = window.securityEpoch
        discard SendMessageW(hwnd, WM_WTSSESSION_CHANGE, WTS_SESSION_LOCK, 0)
        Swag.require(window.securityEpoch == epoch + 1)
        discard SendMessageW(hwnd, WM_POWERBROADCAST, PBT_APMSUSPEND, 0)
        Swag.require(window.securityEpoch == epoch + 2)
        discard SendMessageW(hwnd, WM_WTSSESSION_CHANGE, WTS_SESSION_LOCK + 1, 0)
        discard SendMessageW(hwnd, WM_POWERBROADCAST, PBT_APMSUSPEND + 1, 0)
        Swag.require(window.securityEpoch == epoch + 2)

        monitor.stop()
        Swag.require(monitor.hwnd == null and FindWindowW(className.buffer, null) == null)
    }
}
