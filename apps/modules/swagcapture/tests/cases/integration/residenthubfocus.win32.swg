#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui, Pixel, Win32

// Another application can take focus while the capture work window stays visible.
#[Swag.TestTag("integration.capture.hub.focus")]
#test
{
    var journey: CaptureJourney
    journey.setup()

    // A dedicated child owns the small window; the test never takes over a user's application.
    const title = "Swag Capture Cross Process Focus Fixture"
    let script = "Add-Type -AssemblyName System.Windows.Forms; $f=New-Object Windows.Forms.Form; $f.Text='Swag Capture Cross Process Focus Fixture'; $f.StartPosition='Manual'; $f.SetBounds(20,20,110,85); $f.TopMost=$true; $f.ShowInTaskbar=$false; [Windows.Forms.Application]::Run($f)"
    var peer   = expect Env.startProcess("powershell.exe",
                                         ["-NoProfile", "-Sta", "-WindowStyle", "Hidden", "-Command", script])
    defer { discard catch peer.kill()
        discard catch peer.waitForExit() }

    var peerWindow: Win32.HWND
    Threading.waitUntil("the owned external window", func|journey = ref journey, ref peer, ref peerWindow|()->bool
    {
        journey.app.runFrame()
        peerWindow = Win32.FindWindowA(null, title.buffer)
        Swag.require(peerWindow != null or peer.isRunning(), "the external window process ended")
        return peerWindow != null
    })
    var peerProcessId: Win32.DWORD
    discard Win32.GetWindowThreadProcessId(peerWindow, ref peerProcessId)
    Swag.require(peerProcessId == peer.processId, "the external window belongs to another process")

    journey.main.showHub()
    let panel      = unwrap journey.main.residentPanel
    let hubSurface = unwrap panel.surface
    for _ in 8
    {
        journey.app.runFrame()
    }

    Swag.require(journey.main.residentPanel == panel, "the capture window closed before the focus change")

    // Activate the owned fixture without clicking through whatever the user's desktop shows.
    Threading.waitUntil("the other application to take desktop focus", func|journey = ref journey, peerWindow|()->bool
    {
        discard Win32.SetForegroundWindow(peerWindow)
        journey.app.runFrame()
        return Win32.GetForegroundWindow() == peerWindow
    })

    for _ in 12
    {
        journey.app.runFrame()
    }

    Swag.require(journey.main.residentPanel == panel and not hubSurface.isHidden)
    Swag.require(journey.main.workspace == .Hub and not journey.surface.hasTrayIcon())
}
