#global internal

using Core, Gui

// Delivers folder results, including a replacement requested while an older snapshot ran.
func completeHomeFolders(host: *Testing.HeadlessHost, home: *ViewerHome)
{
    Threading.waitUntil("the home folder results", func|host, home|()->bool
    {
        if home.folders.started
        {
            home.folders.task.wait()
            host.pump()
        }

        return not home.folders.started
    })
}
