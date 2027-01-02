using Core, Gui

// Resolves saved paths away from the GUI and the document-loading worker pool.
struct ViewerPrivacyScan
{
    using operation: Viewer.BackgroundOperation
    executor:        Swag.Executor
    sources:         Array!{ViewerPrivacySource}
    silent:          Array!{String}     // Roots of the shares that do not answer, asked once for all their paths.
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
        .silent.clear()
        .submit(func|scan|()
        {
            for ref source in scan.sources
            {
                if Swag.isCancelled()
                {
                    return
                }

                if scan.isSilent(source.path)
                {
                    continue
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

    // Asks each share once. Every path of a share that is away would wait as long as the share itself.
    private mtd isSilent(path: string)->bool
    {
        if not Directory.isRemote(path)
        {
            return false
        }

        let root = path[until Path.rootLength(path)]
        for known in .silent where Path.equals(known.toString(), root)
        {
            return true
        }

        if root.count == 0 or Directory.exists(root)
        {
            return false
        }

        .silent.add(root)
        return true
    }

    mtd opDrop()
    {
        .stop(ref .executor)
        .executor.close()
    }
}
