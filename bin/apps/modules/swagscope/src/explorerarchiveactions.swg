#global internal

using Core, Gui

struct ArchiveEntryOptions
{
    member:  String
    record:  u64 = Swag.U64.Max
    listing: u64
}

func isArchiveEntryAction(id: WndId)->bool
{
    return Slice.contains([TabCommands.OpenItem, ViewerCommands.OpenChosen, ViewerCommands.ExploreContents, ViewerCommands.OpenDefault, ViewerCommands.OpenWith,
                           ViewerCommands.Locate, ViewerCommands.CopyPath, ViewerCommands.CopyName, ViewerCommands.ExtractChosen],
                          id)
}

impl Explorer
{
    mtd createArchiveEntryMenu(index: u64)->*MenuCtrl
    {
        let entry   = ref .entries[index]
        let extract = .listing.isArchive and not entry.archiveLink and not .listing.archive.isDebian()
        let canOpen = not entry.archiveLink and not .listing.archive.isDebian()
        let menu    = .window.createArchiveEntryActionsMenu(.archiveEntryCanOpenExternally(index), extract, canOpen, .openActionName(), entry.path)
        setPathMenuArguments(menu, "", archive: .nativeArchivePath())

        let member  = Format.toString("--member=%", entry.path)
        let record  = Format.toString("--record=%", entry.archiveIndex)
        let listing = Format.toString("--listing=%", .listingRevision)
        for item in menu.items where item and item.id and isArchiveEntryAction(item.id)
        {
            item.setArguments([member.toString(), record.toString(), listing.toString()])
        }

        return menu
    }

    mtd const hasArchiveEntry(index: u64)->bool
    {
        return .listing.isArchive and
               .listingMatchesRequest and
               not .load.started and
               index < .entries.count
    }

    mtd const archiveEntryCanOpenExternally(index: u64)->bool
    {
        return .hasArchiveEntry(index) and
               .isReaderEntry(index) and
               .entries[index].archiveIndex < .listing.archive.entries.count
    }

    mtd runArchiveEntryAction(id: WndId, options: *const ArchiveEntryOptions)
    {
        if .listingRevision != options.listing
        {
            return
        }

        for ref entry, index in .entries where entry.archiveIndex == options.record and entry.path == options.member
        {
            .runArchiveEntryAction(id, index)
            return
        }
    }

    mtd runArchiveEntryAction(id: WndId, index: u64)
    {
        if not .hasArchiveEntry(index)
        {
            return
        }

        switch id
        {
        case TabCommands.OpenItem:
            .openInNewTab(index)

        case ViewerCommands.OpenChosen:
            .activate(index)

        case ViewerCommands.ExtractChosen:
            .selected = index
            .chooseExtraction(all: false)

        case ViewerCommands.CopyPath:
            Clipboard.setString(.readerEntryPath(index))

        case ViewerCommands.CopyName:
            Clipboard.setString(.entries[index].name)

        case ViewerCommands.Locate:
            .window.runFileAction(ViewerCommands.RevealArchive, .nativeArchivePath())

        // The prepared member becomes the next place of this Explorer.
        case ViewerCommands.ExploreContents:
            if .pendingOpen == Swag.U64.Max and .isReaderEntry(index)
            {
                .pendingOpen       = index
                .pendingOpenAction = TabCommands.OpenItem
                .requestPreview()
            }

        case ViewerCommands.OpenDefault, ViewerCommands.OpenWith:
            if .pendingOpen == Swag.U64.Max and .archiveEntryCanOpenExternally(index)
            {
                .pendingOpen       = index
                .pendingOpenAction = id == ViewerCommands.OpenDefault ? ViewerCommands.OpenDefault : ViewerCommands.OpenWith
                .requestPreview()
            }
        }
    }
}
