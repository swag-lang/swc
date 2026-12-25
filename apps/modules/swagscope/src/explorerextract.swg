#global internal

using Core, Gui

// Extracts members of an archive into a folder the reader chose, away from the GUI thread.
//
// A member lands at its path in the archive, less the folder it was extracted from. A path that
// would leave the chosen folder, or name what the system cannot, is left out; a file already
// there is kept rather than overwritten.
struct ArchiveExtraction
{
    using operation: Viewer.BackgroundOperation
    archiveFile:     String
    members:         Array!{Viewers.Archive.ZipEntry}
    strip:           String     // The folder of the archive the members are extracted from, left out of their paths.
    target:          String
    written:         u64
    kept:            u64     // Files already in the target folder, left as they were.
    linksSkipped:    u64
    error:           String
}

impl ArchiveExtraction
{
    // Returns where `member` lands under `target` once `strip` is left out of it, or an empty
    // path when it could leave `target` or names what the system cannot.
    func destination(target, strip, member: string)->String
    {
        if not Utf8.startsWith(member, strip)
        {
            return {}
        }

        var name = member[strip.count to]
        while Utf8.startsWith(name, "./")
        {
            name = name[2 to]
        }

        while name.count and name[name.count - 1] == '/'
        {
            name = name[until name.count - 1]
        }

        if not Path.isContainedPath(name)
        {
            return {}
        }

        var result = String.from(target)
        for part in Tokenize.split(name, '/'_rune)
        {
            result = Path.combine(result, part)
        }

        return result
    }

    // Extracts `members` of `archiveFile` under `target`; `owner` receives a [[Gui.TaskEvent]] when it ends.
    mtd start(archiveFile: string, members: #move Array!{Viewers.Archive.ZipEntry}, strip, target: string, owner: *Wnd)
        where .owner keeps owner
        where .task keeps owner
    {
        Swag.assert(not .started)

        // The arguments may be views of what the previous extraction left here: own them first.
        var file   = String.from(archiveFile)
        var folder = String.from(strip)
        var into   = String.from(target)
        .archiveFile  = #move file
        .members      = #move members
        .strip        = #move folder
        .target       = #move into
        .written      = 0
        .kept         = 0
        .linksSkipped = 0
        .error.clear()

        let operation = me
        .submit(func|operation|()
        {
            catch
            {
                // Refuse an archive beyond the limits of an extraction before writing anything.
                let limits: Compress.ExtractOptions
                if operation.members.count > limits.maxEntries
                {
                    fail Compress.extractFault(.TooManyEntries)
                }

                var totalSize = 0_u64
                for ref member in operation.members
                {
                    if member.uncompressedSize > limits.maxTotalSize - totalSize
                    {
                        fail Compress.extractFault(.TooLarge, member.path.toString())
                    }

                    totalSize += member.uncompressedSize
                }

                try Directory.create(operation.target, recurse: true)
                for ref member in operation.members
                {
                    if member.isLink()
                    {
                        operation.linksSkipped += 1
                        continue
                    }

                    let path = destination(operation.target, operation.strip, member.path)
                    if path.isEmpty()
                    {
                        continue
                    }

                    if member.isDirectory
                    {
                        try Directory.create(path, recurse: true)
                        continue
                    }

                    if File.exists(path)
                    {
                        operation.kept += 1
                        continue
                    }

                    let parent = Path.directoryName(path)
                    if parent != null and parent.count
                    {
                        try Directory.create(parent, recurse: true)
                    }

                    try Viewers.Archive.Zip.extractEntry(operation.archiveFile, member, path)
                    operation.written += 1

                    // A file system without permissions keeps the file as it was written.
                    if member.unixModeKnown and (member.unixMode & 0x49) != 0
                    {
                        discard catch File.makeExecutable(path)
                    }
                }
            } as e
            {
                operation.error = Viewer.failureText(e)
            }
        },
                owner)
    }

    mtd opDrop() { .wait() }
}
