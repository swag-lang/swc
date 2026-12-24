#global internal

using Core, Gui, Viewers

// Completes the binary document load and its delayed activity indicator.
func finishBinaryViewer(host: *Testing.HeadlessHost, view: *Binary.Panel)
{
    Threading.waitUntil("the binary document to load", func|host, view|()->bool
    {
        if not view.isLoading()
        {
            return true
        }

        if view.loadTask.isPending()
        {
            view.loadTask.wait()
        }

        host.pump()
        if view.loadTimer
        {
            host.fireTimer(view.loadTimer)
        }

        return not view.isLoading()
    })
}

// Builds the binary viewer test surface after its background load completes.
func binaryTestViewer(host: *Testing.HeadlessHost, fileName: string, width, height: f32)->*Binary.Panel
{
    var session = openTestViewer(Binary.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*Binary.Panel, session.view)
    finishBinaryViewer(host, view)
    view.dockStyle = .Center
    view.resize(width, height)
    view.applyLayout()
    view.layoutColumns()
    return view
}
