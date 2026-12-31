#global internal

using Core, Gui

// Windows gives a writer no access while another handle is open, and a scanner of the system holds
// a file for a moment after it changes. A holder that stays still fails the last write.
func writeReloadFile(fileName, text: string)
{
    for _ in 1000
    {
        catch File.writeAllBytes(fileName, text)
        {
            Threading.Thread.sleep(1_ms)
            continue
        }

        return
    }

    expect File.writeAllBytes(fileName, text)
}

func pollFileWatch(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    host.fireTimer(window.fileWatchTimer)
    if window.fileWatch.load.started
    {
        window.fileWatch.load.task.wait()
    }

    host.fireTimer(window.fileWatchTimer)
}
