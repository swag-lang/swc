#global if #os == Swag.TargetOs.Linux
#global public
#global namespace Env
#global #[Swag.StrictSafety]

private func quietStartInfo(tool: string, arguments: [..] const string)->StartInfo
{
    return {fileName: tool, arguments: arguments, standardInput: .Discard, standardOutput: .Discard, standardError: .Discard}
}

// Runs a desktop tool without its output, and returns whether it succeeded within two seconds.
//
// A tool that takes longer is stopped.
internal func runDesktopTool(tool: string, arguments: [..] const string)->bool fail
{
    var process = try startProcess(quietStartInfo(tool, arguments))
    defer
    {
        if process.isRunning()
        {
            discard catch process.kill()
        }
    }

    return try process.tryWaitForExit(Time.Duration.fromMilliseconds(2000)) and process.exitCode() == 0
}

private func launchDesktopAction(argument: string)->DesktopLaunch
{
    // Detach our streams from a launcher that may outlive this call. Process cleanup hands
    // the live child to Core's reaper without waiting for the desktop application to close.
    let arguments = [argument]
    var result: #returntype
    result.process = catch startProcess(quietStartInfo("xdg-open", arguments))
    {
        return DesktopLaunch.settled(.Failed)
    }

    return result
}

// Opens a file or directory like [[Core.Env.openFile]], and lets the caller learn of a later refusal.
//
// The call does not wait. Poll the result to know whether `xdg-open` ended unsuccessfully, as it
// does when no application handles the file. Invalid paths and a missing launcher have already
// failed on return.
func launchFile(path: string)->DesktopLaunch
{
    if not Utf8.isValid(cast([..] const u8, path))
    {
        return DesktopLaunch.settled(.Failed)
    }

    let absolute = catch Path.absolute(path) { return DesktopLaunch.settled(.Failed) }
    return launchDesktopAction(absolute.toString())
}

// Opens a file or directory with its system-default application through `xdg-open`.
//
// Relative paths are made absolute without resolving symlinks, so a leading dash or colon
// cannot be interpreted as a launcher option or URL scheme. Empty, invalid UTF-8 and zero-byte
// paths return `false`. The result reports whether the launcher started, not whether a desktop
// handler later succeeded. Missing launchers return `false`; this call does not wait for a UI.
#[Swag.Discardable]
func openFile(path: string)->bool
{
    return launchFile(path).state != .Failed
}

// Opens a web address with the system-default handler through `xdg-open`.
//
// Only addresses accepted by [[Core.Env.isWebUrl]] are handed over. The complete address is
// passed as one argument, with no shell parsing. The result reports whether the launcher started,
// not whether a desktop handler later succeeded. Missing launchers return `false`.
#[Swag.Discardable]
func openUrl(url: string)->bool
{
    if not isWebUrl(url)
    {
        return false
    }

    return launchDesktopAction(url).state != .Failed
}

// Asks the session's file manager to show and select `path`.
//
// Uses the standard FileManager1 D-Bus service through `gdbus`. Paths become absolute without
// resolving symlinks and are encoded as local file URIs. Returns `true` only when the service
// acknowledges the request; invalid paths, missing tools/services, rejection and timeout return
// `false`. The call waits approximately two seconds at most, subject to scheduling, and stops
// its request process on timeout. Acknowledgement does not prove a window became visible.
#[Swag.Discardable]
func showInFileExplorer(path: string)->bool
{
    if not Utf8.isValid(cast([..] const u8, path))
    {
        return false
    }

    let absolute = catch Path.absolute(path) { return false }
    let uri      = Path.toFileUri(absolute.toString())

    // URI encoding also keeps quotes and variant syntax out of this typed string array.
    let items     = Format.toString("['%']", uri.toString())
    let arguments = ["call", "--session", "--dest", "org.freedesktop.FileManager1",
                     "--object-path", "/org/freedesktop/FileManager1",
                     "--method", "org.freedesktop.FileManager1.ShowItems", "--timeout", "2",
                     items.toString(), ""]
    return catch runDesktopTool("gdbus", arguments) { return false }
}
