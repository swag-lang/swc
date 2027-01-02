#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

func setDesktopTestEnvironment(name: string, value: maybe string)
{
    let nativeName = String.from(name)
    var status: s32
    if value
    {
        let nativeValue = String.from(value)
        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            status = Linux.setenv(nativeName.storage(), nativeValue.storage(), 1)
        }
    }
    else
    {
        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            status = Linux.unsetenv(nativeName.storage())
        }
    }

    Swag.require(status == 0)
}

func waitForDesktopCapture(path: string, argument: string)
{
    Threading.waitUntil("the launcher records its arguments", func|path|()->bool => File.exists(path))
    let recorded = expect File.readAllText(path)
    Swag.require(recorded == Format.toString("1\n%", argument))
    expect File.delete(path)
}

func writeDesktopRevealLauncher(path: string, ending: string)
{
    let script = Format.toString("#!/bin/sh\nprintf '%%s\\n' \"$#\" \"$@\" > \"$SWAG_DESKTOP_CAPTURE.tmp\"\n/bin/mv \"$SWAG_DESKTOP_CAPTURE.tmp\" \"$SWAG_DESKTOP_CAPTURE\"\n%\n", ending)
    discard expect File.writeAllText(path, script)
    let chmod = expect Env.runProcess("/bin/chmod", ["700", path])
    Swag.require(chmod.exitCode() == 0)
}

// Run in an isolated process: PATH is temporarily replaced to exercise the launch boundary.
// The helper records arguments and never starts an actual desktop application.
#[Swag.TestTag("integration.desktop.actions")]
#test
{
    var temporary = Path.combine(Env.getSpecialDirectory(.Temp), "swag-desktop-action-XXXXXX")
    var created: maybe [*] u8
    #[Swag.Trusted("The template ends with a zero byte and has the room that mkdtemp writes")]
    {
        created = Linux.mkdtemp(temporary.storage())
    }

    Swag.require(created == temporary.buffer)
    let root = temporary.toString()
    defer expect Directory.delete(root, recurse: true)
    let launcher = Path.combine(root, "xdg-open")
    let capture  = Path.combine(root, "captured")
    let helper   = "#!/bin/sh\nprintf '%s\\n%s' \"$#\" \"$1\" > \"$SWAG_DESKTOP_CAPTURE.tmp\"\n/bin/mv \"$SWAG_DESKTOP_CAPTURE.tmp\" \"$SWAG_DESKTOP_CAPTURE\"\n"
    discard expect File.writeAllText(launcher, helper)
    let chmod = expect Env.runProcess("/bin/chmod", ["700", launcher.toString()])
    Swag.require(chmod.exitCode() == 0)

    let original = Env.currentEnvironment()
    defer
    {
        setDesktopTestEnvironment("PATH", original.value("PATH"))
        setDesktopTestEnvironment("SWAG_DESKTOP_CAPTURE", original.value("SWAG_DESKTOP_CAPTURE"))
    }

    setDesktopTestEnvironment("PATH", root)
    setDesktopTestEnvironment("SWAG_DESKTOP_CAPTURE", capture.toString())

    for url in ["https://example.test/é?a='quote'&b=$(id);c=\\", "mailto:someone@example.test"]
    {
        let accepted = Env.openUrl(url)
        Swag.require(accepted)
        waitForDesktopCapture(capture.toString(), url)
    }

    let relative = "-desktop: é 'quote' $(id); \\ name"
    let absolute = expect Path.absolute(relative)
    let opened   = Env.openFile(relative)
    Swag.require(opened)
    waitForDesktopCapture(capture.toString(), absolute.toString())
    let openedAbsolute = Env.openFile(absolute.toString())
    Swag.require(openedAbsolute)
    waitForDesktopCapture(capture.toString(), absolute.toString())

    // A launcher that reports a failure after it started is seen without waiting for it.
    for ending in ["exit 0", "exit 3"]
    {
        writeDesktopRevealLauncher(launcher.toString(), ending)
        var launch = Env.launchFile(relative)
        Threading.waitUntil("the launcher ends", func|ref launch|()->bool => launch.poll() != .Pending)
        let expectedState = ending == "exit 0" ? Env.DesktopLaunchState.Succeeded : Env.DesktopLaunchState.Failed
        Swag.require(launch.state == expectedState)
        expect File.delete(capture)
    }

    writeDesktopRevealLauncher(launcher.toString(), "exec /bin/sleep 3")
    var running = Env.launchFile(relative)
    let stillRunning = running.poll() == .Pending
    Swag.require(stillRunning)
    let recording = capture.toString()
    Threading.waitUntil("the launcher records its arguments", func|recording|()->bool => File.exists(recording))
    expect File.delete(capture)

    // Executable lookup failure must be reported synchronously by both entry points.
    expect File.delete(launcher)
    let missingUrl    = Env.openUrl("https://example.test/")
    let missingFile   = Env.openFile(relative)
    let missingReveal = Env.showInFileExplorer(relative)
    let missingLaunch = Env.launchFile(relative).state == .Failed
    Swag.require(missingLaunch)
    Swag.require(not missingUrl and not missingFile and not missingReveal and not File.exists(capture))

    let revealLauncher = Path.combine(root, "gdbus")
    let revealPath     = "/some folder/é'[]#?%\\file"
    writeDesktopRevealLauncher(revealLauncher.toString(), "exit 0")
    let selected = Env.showInFileExplorer(revealPath)
    Swag.require(selected)
    let request  = expect File.readAllText(capture)
    let expected = "12\ncall\n--session\n--dest\norg.freedesktop.FileManager1\n--object-path\n/org/freedesktop/FileManager1\n--method\norg.freedesktop.FileManager1.ShowItems\n--timeout\n2\n['file:///some%20folder/%C3%A9%27%5B%5D%23%3F%25%5Cfile']\n\n"
    Swag.require(request == expected)
    expect File.delete(capture)

    writeDesktopRevealLauncher(revealLauncher.toString(), "exit 37")
    let rejected = Env.showInFileExplorer(revealPath)
    Swag.require(not rejected)
    expect File.delete(capture)

    // The launcher outlives any wait, so only the product timeout can end the call.
    writeDesktopRevealLauncher(revealLauncher.toString(), "exec /bin/sleep 600")
    var clock: Time.Stopwatch
    clock.start()
    let timedOut = Env.showInFileExplorer(revealPath)
    let elapsed  = clock.elapsedMilliseconds()
    Swag.require(not timedOut and elapsed >= 1500)
}
