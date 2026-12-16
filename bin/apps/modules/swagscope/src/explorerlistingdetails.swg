#global internal

using Core

// Reads tile details after the directory entries are available to browse.
struct ExplorerListingDetails
{
    using operation: Viewer.BackgroundOperation
    revision:        u64

    struct Source
    {
        path:      String
        size:      u64
        directory: bool
    }

    struct Result
    {
        index: u64
        entry: ExplorerEntry
    }

    source: Array!{Source}
    found:  Array!{Result}
}

impl ExplorerListingDetails
{
    mtd start(explorer: *Explorer)
    {
        .revision = explorer.listingRevision
        .source.clear()
        .source.reserve(explorer.entries.count)
        for ref entry in explorer.entries
        {
            .source.add({path: entry.path, size: entry.size, directory: entry.directory})
        }

        let details = me
        .submit(func|details|() { details.read() }, explorer, priority: .Background)
    }

    private mtd read()
    {
        var files, folders: u64
        for ref source, index in .source
        {
            if Swag.isCancelled() or (files == 256 and folders == 64)
            {
                break
            }

            var entry: ExplorerEntry = {path: source.path, size: source.size}
            entry.name = Path.fileName(source.path) orelse source.path.toString()
            if source.directory
            {
                if folders == 64
                {
                    continue
                }

                folders += 1
                if not probeFolder(ref entry)
                {
                    continue
                }
            }
            else
            {
                if files == 256 or not probeEntry(ref entry)
                {
                    continue
                }

                files += 1
            }

            .found.add({index: index, entry: #move entry})
        }
    }

    mtd finish(explorer: *Explorer)->bool
    {
        .wait()
        let current = not .task.isCancelled() and .revision == explorer.listingRevision
        let changed = current and not .found.isEmpty()
        if current
        {
            for ref result in .found
            {
                applyListingDetails(ref explorer.entries[result.index], ref result.entry)
            }
        }

        .source.clear()
        .found.clear()
        return changed
    }
}

private func probeFolder(entry: *ExplorerEntry)->bool
{
    let inside = catch Directory.enumerate(entry.path, {}) { return false }
    entry.children   = inside.count
    entry.albumTrack = folderAlbumTrack(inside.toSlice())
    if not entry.albumTrack.isEmpty()
    {
        let tags = SoundTags.read(entry.albumTrack)
        entry.music = localMusicSummary(ref tags)
        if entry.music.title.isEmpty()
        {
            entry.music.title = entry.name
        }
    }

    return true
}

private func applyListingDetails(entry, detail: *ExplorerEntry)
{
    entry.width    = detail.width
    entry.height   = detail.height
    entry.pages    = detail.pages
    entry.lines    = detail.lines
    entry.sections = detail.sections
    entry.members  = detail.members
    entry.face     = #move detail.face
    entry.excerpt  = #move detail.excerpt
    entry.title    = #move detail.title
    entry.byline   = #move detail.byline
    entry.slides   = detail.slides
    entry.cells    = detail.cells
    entry.tracks   = detail.tracks
    entry.notes    = #move detail.notes
    entry.head     = #move detail.head
    if detail.duration and not entry.duration
    {
        entry.duration = detail.duration
    }

    if entry.directory
    {
        entry.children   = detail.children
        entry.albumTrack = #move detail.albumTrack
    }

    if not entry.texture.isValid() and not entry.onlinePending
    {
        entry.music = #move detail.music
    }
}
