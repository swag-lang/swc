#global internal

using Core, Gui

// One drive or share of the places of the home, and what it answered.
//
// A drive that is away fails every path under it, and each of them can wait as long as the drive
// itself, about twenty seconds for a share whose machine is off. The drive is therefore asked once,
// on a thread of its own, and its folders are only asked when it answers.
struct ViewerHomeVolume
{
    using operation: Viewer.BackgroundOperation
    executor:        Swag.Executor
    root:            String
    folders:         Array!{String}     // Folders to check, owned by the worker while it runs.
    present:         Array!{bool}       // What the worker found for each of them.
    available:       bool = true
    answered:        bool     // Whether the drive answered once.
    stale:           bool     // Whether the places changed while the worker ran.
}

impl ViewerHomeVolume
{
    mtd opDrop()
    {
        .stop(ref .executor)
        .executor.close()
    }

    // Reports whether the first answer is still awaited.
    mtd const isAwaited()->bool => .started and not .answered

    private mtd check(exists: func(string)->bool)
    {
        .available = .root.isEmpty() or exists(.root)
        for folder in .folders where .available
        {
            if Swag.isCancelled()
            {
                return
            }

            .present.add(Path.equals(folder.toString(), .root) or exists(deref folder))
        }
    }

    internal mtd start(owner: *Wnd, exists: func(string)->bool)
        where .owner keeps owner
        where .task keeps owner
    {
        if not .executor.isStarted()
        {
            .executor.start(.Background)
        }

        .stale = false
        .present.clear()
        let volume = me
        .submit(func|volume, exists|() { volume.check(exists) }, owner, executor: ref .executor)
    }
}

impl ViewerHomeFolders
{
    // Reports whether an answer is still to come, from the discovery or from a drive.
    mtd const isBusy()->bool
    {
        if .started
        {
            return true
        }

        for volume in .volumes where volume.started
        {
            return true
        }

        return false
    }

    // Reports whether nothing the machine itself can answer is missing. A share can take long.
    mtd const isSettled()->bool
    {
        if .started
        {
            return false
        }

        for volume in .volumes where volume.isAwaited() and not Directory.isRemote(volume.root)
        {
            return false
        }

        return true
    }

    mtd volumeOf(path: string)->maybe *ViewerHomeVolume
    {
        let root = .volumeRoot(path)
        for volume in .volumes where Path.equals(volume.root, root)
        {
            return volume
        }

        return null
    }

    // Reports whether the drive of `path` was asked and is away.
    mtd isAway(path: string)->bool
    {
        let volume = .volumeOf(path)
        return volume and volume.answered and not volume.available
    }

    // Asks every drive the places and `files` stand on, all at once.
    mtd checkVolumes(home: *ViewerHome)
    {
        for ref place in .found
        {
            discard .ensureVolume(place.folder)
        }

        for ref row in home.rows
        {
            discard .ensureVolume(row.file)
        }

        for volume in .volumes
        {
            if volume.started
            {
                volume.stale = true
            }
            else
            {
                .checkVolume(volume, home)
            }
        }
    }

    // Takes the answer of `volume`, for its places listed now.
    mtd finishVolume(volume: *ViewerHomeVolume, home: *ViewerHome)
    {
        volume.wait()
        volume.answered = true
        for ref place in .found where .volumeOf(place.folder) == volume
        {
            if not volume.available
            {
                place.available = false
                place.checked   = true
                continue
            }

            for folder, index in volume.folders where index < volume.present.count and Path.equals(folder.toString(), place.folder)
            {
                place.available = volume.present[index]
                place.checked   = true
                break
            }
        }

        if volume.stale and volume.available
        {
            .checkVolume(volume, home)
        }
    }

    // Stops every worker without waiting for a drive that does not answer.
    mtd close()
    {
        .stop(ref .executor)
        .executor.close()
        for volume in .volumes
        {
            Memory.delete(volume)
        }

        .volumes.clear()
    }

    private mtd checkVolume(volume: *ViewerHomeVolume, home: *ViewerHome)
    {
        volume.folders.clear()
        for ref place in .found where .volumeOf(place.folder) == volume
        {
            volume.folders.add(place.folder)
        }

        volume.start(home, .exists)
    }

    private mtd ensureVolume(path: string)->*ViewerHomeVolume
    {
        if let known = .volumeOf(path)
        {
            return known
        }

        let volume = Memory.new!{ViewerHomeVolume}()
        volume.root = .volumeRoot(path)
        .volumes.add(volume)
        return volume
    }

    // The longest drive that holds `path`, since a drive can be mounted in a folder, or its root.
    private mtd const volumeRoot(path: string)->String
    {
        var result = ""
        for drive in .drives
        {
            let root = drive.toString()
            if root.count > result.count and
               root.count <= path.count and
               Path.equals(path[until root.count], root) and
               (root.count == path.count or Path.isDirectorySeparator(root[root.count - 1]) or Path.isDirectorySeparator(path[root.count]))
            {
                result = root
            }
        }

        return result.count ? result : path[until Path.rootLength(path)]
    }
}
