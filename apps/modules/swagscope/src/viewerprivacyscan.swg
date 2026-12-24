using Core, Gui

// Resolves saved paths away from the GUI and the document-loading worker pool.
struct ViewerPrivacyScan
{
    using operation: Viewer.BackgroundOperation
    executor:        Swag.Executor
    sources:         Array!{ViewerPrivacySource}
}

impl ViewerPrivacyScan
{
    mtd addPath(path: string, checkFolder = false)
        where ends .sources
    {
        if not path.count
        {
            return
        }

        for ref source in .sources where Path.equals(source.path, path)
        {
            source.checkFolder = source.checkFolder or checkFolder
            return
        }

        .sources.add({path: path, checkFolder: checkFolder})
    }

    mtd const isDirectory(path: string)->bool
    {
        for ref source in .sources where Path.equals(source.path, path)
        {
            return source.directory
        }

        return false
    }

    mtd start(owner: *Wnd)
        where .owner keeps owner
        where .task keeps owner
    {
        if .sources.isEmpty()
        {
            return
        }

        if not .executor.isStarted()
        {
            .executor.start(.Background)
        }

        let scan = me
        .submit(func|scan|()
        {
            for ref source in scan.sources
            {
                if Swag.isCancelled()
                {
                    return
                }

                source.policy = File.MountPrivacy.query(source.path)
                if source.checkFolder
                {
                    let info = catch File.info(source.path) orelse {}
                    source.directory = info.isDirectory()
                }
            }
        },
                owner,
                executor: ref .executor)
    }

    mtd opDrop()
    {
        .task.cancel()
        .wait()
        .executor.close()
    }
}
