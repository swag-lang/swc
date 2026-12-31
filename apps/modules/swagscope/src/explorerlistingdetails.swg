#global internal

using Core, Audio, Video

// Reads tile details after the directory entries are available to browse.
struct ExplorerListingDetails
{
    using operation: Viewer.BackgroundOperation
    revision:        u64

    const MaxFiles   = 256_u64
    const MaxFolders = 64_u64

    struct Source
    {
        index:     u64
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
        where .owner keeps explorer
        where .task keeps explorer
        where ends .source
    {
        .revision = explorer.listingRevision
        .source.clear()
        var files, folders: u64
        for ref entry, index in explorer.entries
        {
            if files == MaxFiles and folders == MaxFolders
            {
                break
            }

            if entry.directory
            {
                if folders == MaxFolders
                {
                    continue
                }

                folders += 1
            }
            else
            {
                let limit = files == MaxFiles ? 0_u64 : entry.readName(ref explorer.window.index).probe
                if not limit or entry.size > limit
                {
                    continue
                }

                files += 1
            }

            .source.add({index: index, path: entry.path, size: entry.size, directory: entry.directory})
        }

        let details = me
        .submit(func|details|() { details.read() }, explorer, priority: .Background)
    }

    private mtd read()
    {
        for ref source in .source
        {
            if Swag.isCancelled()
            {
                break
            }

            var entry: ExplorerEntry = {path: source.path, size: source.size}
            entry.name = Path.fileName(source.path) orelse source.path.toString()
            if source.directory ? probeFolder(ref entry) : probeEntry(ref entry)
            {
                .found.add({index: source.index, entry: #move entry})
            }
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
        let tags  = SoundTags.read(entry.albumTrack)
        var music = localMusicSummary(ref tags)
        if music.title.isEmpty()
        {
            music.title = entry.name
        }

        entry.media.setMusic(music)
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
    entry.slides   = detail.slides
    entry.cells    = detail.cells
    entry.tracks   = detail.tracks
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
        entry.media.setMusic(deref detail.music())
    }
}

// Reads the duration of the media the Details listing shows. No preview is decoded for a line, so
// the column would stay empty. A batch at a time, so that it fills while the rest is being read.
struct ExplorerDurations
{
    using operation: Viewer.BackgroundOperation
    revision:        u64

    const BatchSize = 24_u64

    struct Source
    {
        index:   u64
        path:    String
        video:   bool
        seconds: u64
    }

    source: Array!{Source}
}

impl ExplorerDurations
{
    mtd start(explorer: *Explorer)
        where .owner keeps explorer
        where .task keeps explorer
        where ends .source
    {
        .revision = explorer.listingRevision
        .source.clear()

        // From the line at the top of the page, then around to the ones above it.
        let count = explorer.shown.count
        let top   = cast(u64, explorer.list.firstVisibleLineIndex())
        for offset in count
        {
            let row   = (top + offset) % count
            let index = explorer.shown[row]
            if index >= explorer.entries.count
            {
                continue
            }

            let entry = ref explorer.entries[index]
            if entry.directory or entry.archiveLink or entry.timed or entry.duration
            {
                continue
            }

            let video = explorer.isVideoFile(entry.path)
            if not video and not albumAudio(entry.path)
            {
                continue
            }

            .source.add({index: index, path: entry.path, video: video})
            if .source.count == BatchSize
            {
                break
            }
        }

        if .source.isEmpty()
        {
            return
        }

        let durations = me
        .submit(func|durations|() { durations.read() }, explorer, priority: .Background)
    }

    private mtd read()
    {
        for ref source in .source
        {
            if Swag.isCancelled()
            {
                break
            }

            if not source.video
            {
                source.seconds = localSoundDuration(source.path)
                continue
            }

            catch
            {
                var reader = try Video.Reader.open(source.path, pictureOnly: true)
                source.seconds = cast(u64, Math.ceil(reader.durationInSeconds()))
            }
        }
    }

    // Returns whether a line gained its duration.
    mtd finish(explorer: *Explorer)->bool
    {
        .wait()
        var changed = false
        if not .task.isCancelled() and .revision == explorer.listingRevision
        {
            for ref source in .source
            {
                let entry = ref explorer.entries[source.index]
                entry.timed = true
                if source.seconds and not entry.duration
                {
                    entry.duration = source.seconds
                    changed        = true
                }
            }
        }

        .source.clear()
        return changed
    }
}
