#global internal

using Core, Gui, Viewers

// An Explorer address has a native root and zero or more indexed children. A folder is
// relative to the last container. Cache filenames never identify a child in this address.
struct ExplorerSource
{
    root:     String
    revision: File.Version
    members:  Array!{ExplorerSourceMember}
    folder:   String
}

struct ExplorerSourceMember
{
    path:    String
    record:  u64
    chunkId: Guid128
}

impl ExplorerSourceMember
{
    mtd const folder()->String
    {
        let parent = Path.directoryName(.path) orelse ""
        return parent.count ? Format.toString("%/", parent) : String{}
    }
}

impl Explorer
{
    mtd const containerParent(path: string)->maybe *const ExplorerTemporary
    {
        for ref cached in .temporaryFiles where cached.file == path
        {
            return cached
        }

        return null
    }

    mtd const sourceFor(path: string)->ExplorerSource
    {
        if let cached = .containerParent(path)
        {
            var source = .sourceFor(cached.parentFile)
            source.members.add({path: cached.child.member.path, record: cached.record})
            return source
        }

        var source = ExplorerSource{root: String.from(path)}
        if .listing.path == path
        {
            source.revision = .listing.sourceRevision()
        }
        else
        {
            for ref cached in .temporaryFiles where cached.parentFile == path
            {
                source.revision = cached.child.parentVersion
                break
            }
        }

        return source
    }

    mtd appendContainerBreadcrumbs(path: string)
    {
        if let parent = .containerParent(path)
        {
            .appendContainerBreadcrumbs(parent.parentFile)
            let member = ExplorerSourceMember{path: parent.child.member.path}
            .appendArchiveFolders(parent.parentFile, member.folder(), followedByMember: true)
            let name = Path.fileName(member.path) orelse member.path.toString()
            .address.breadcrumb.addItem(name,
                                        hasArrow: path != .listing.path.toString() or not .folder.isEmpty(),
                                        tag: Format.toString("%\n", path))
        }
    }

    mtd appendArchiveFolders(path, folder: string, followedByMember: bool)
    {
        var start: u64
        for offset in folder.count where folder[offset] == '/'_u8
        {
            .address.breadcrumb.addItem(folder[start until offset],
                                        hasArrow: followedByMember or offset + 1 < folder.count,
                                        tag: Format.toString("%\n%", path, folder[0 until offset + 1]))
            start = offset + 1
        }
    }

    mtd openArchiveEntryTab(index: u64)
    {
        let workspace = .window.workspace
        if not workspace or
           workspace.scenes.count >= ViewerWorkspace.MaxScenes or
           not .hasArchiveEntry(index) or
           .entries[index].archiveLink or
           .listing.archive.isDebian()
        {
            return
        }

        var source = .entrySource(index)
        workspace.newTab()
        workspace.activeDocument().openExplorerSource(#move source)
    }

    mtd const entrySource(index: u64)->ExplorerSource
    {
        let entry  = ref .entries[index]
        var source = .sourceFor(.listing.path)
        if entry.directory
        {
            source.folder = entry.path
        }
        else
        {
            source.members.add({path: entry.path, record: entry.archiveIndex, chunkId: entry.chunkId})
        }

        return source
    }

    // Called after the requested listing has been installed. Check the original revision
    // and record before any bytes are opened, including duplicate member names.
    mtd continueSource()
    {
        if .sourceStep >= .openingSource.members.count
        {
            .openingSource = {}
            return
        }

        if not .listing.isContainer() or
           (.sourceStep == 0 and
            .openingSource.revision.sameFile(.openingSource.revision) and
            not .openingSource.revision.sameVersion(.listing.sourceRevision()))
        {
            .finishSource("", appStrings().ui_OpenStopped)
            return
        }

        let target = ref .openingSource.members[.sourceStep]
        for ref entry, index in .entries where entry.archiveIndex == target.record and
                                               entry.path == target.path and
                                               entry.chunkId == target.chunkId and
                                               .isReaderEntry(index)
        {
            if .sourceStep + 1 == .openingSource.members.count and .openingSource.folder.isEmpty()
            {
                .openingSource = {}
                .openArchiveReader(index)
            }
            else
            {
                .pendingOpen       = index
                .pendingOpenAction = TabCommands.OpenItem
                .requestPreview()
            }

            return
        }

        .finishSource("", appStrings().ui_OpenStopped)
    }

    mtd finishSource(fileName, error: string)
    {
        if not fileName.count
        {
            .openingSource = {}
            .setStatus(error)
            return
        }

        var source = #move .openingSource
        let step   = .sourceStep + 1
        let folder = step < source.members.count ? source.members[step].folder() : source.folder
        .navigate(fileName, folder)
        .openingSource = #move source
        .sourceStep    = step
    }
}

impl ViewerWindow
{
    mtd openExplorerSource(source: #move ExplorerSource)
    {
        let folder = source.members.count ? source.members[0].folder() : source.folder
        let state  = ExplorerFolderState{path: source.root, folder: folder}
        .openExplorer(state.path, restore: ref state)
        let explorer = unwrap .explorer
        explorer.openingSource = #move source
        explorer.sourceStep    = 0
    }
}
