#global internal

using Core, Gui

func writeReloadFile(fileName, text: string)
{
    var file = expect File.openWrite(fileName)
    discard expect file.write(text)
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
