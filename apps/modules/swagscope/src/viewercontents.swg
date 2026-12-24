#global internal

using Core, Gui

// Learns in the background whether the open file holds contents to explore, so the caption offers
// the action only where it leads somewhere.
struct ViewerContentsProbe
{
    load:     Viewer.BackgroundLoad!{bool}
    fileName: String     // The file the answer is about.
    found:    bool
}

impl ViewerContentsProbe
{
    mtd request(path: string, owner: *Wnd)
        where .load keeps owner
    {
        .fileName = path
        .found    = Viewers.Archive.contentsKind(path).isPackage()
        if .found or Viewers.Archive.contentsKind(path) == .None
        {
            .load.task.cancel()
            return
        }

        if .load.started
        {
            .load.task.cancel()
            return
        }

        .load.start(path, func(path)->bool fail => Viewers.Archive.hasContents(path), owner)
    }

    // Takes the answer, or asks again when another file was opened in the meantime.
    mtd finish(owner: *Wnd)
        where .load keeps owner
    {
        var found: bool
        let current = .load.fileName == .fileName
        let failure = .load.finish(ref found)
        if current
        {
            .found = .found or (failure.isEmpty() and found)
        }
        else
        {
            .request(String.from(.fileName), owner)
        }
    }
}

impl ViewerWindow
{
    // The document whose contents the Explorer shows and that a viewer can read, or empty.
    mtd exploredDocument()->string
    {
        if not .isExploring() or .explorer!.showingPlaces() or not .explorer!.listing.isArchive
        {
            return ""
        }

        let path = .explorer!.listing.path.toString()
        if Viewers.Archive.contentsKind(path) == .None
        {
            return ""
        }

        let choices = .index.choices(path)
        return choices.isEmpty() or choices[0].key == "archive" ? "" : path
    }

    // Whether the open file is known to hold contents.
    mtd holdsContents()->bool => not .isExploring() and
                                 not .currentFile.isEmpty() and
                                 .contentsProbe.found and
                                 Path.equals(.contentsProbe.fileName, .currentFile)

    // Explores the contents of the open file, or of the file chosen in the Explorer. From the
    // contents of a document, goes back to reading it.
    mtd toggleContents()
    {
        let document = String.from(.exploredDocument())
        if not document.isEmpty()
        {
            let choices = .index.choices(document)
            if .preferredFileViewer(document) == "archive"
            {
                .setFileViewer(document, choices[0].key, choices[0].key)
            }

            .queueFile(document)
            return
        }

        if let explorer = .explorer where .isExploring() and explorer.hasArchiveEntry(explorer.selected)
        {
            explorer.runArchiveEntryAction(ViewerCommands.ExploreContents, explorer.selected)
            return
        }

        .runFileAction(ViewerCommands.ExploreContents, .fileActionPath())
    }

    // Returns the name of the file the contents command would explore, or empty.
    mtd contentsTarget()->string
    {
        if let explorer = .explorer where .isExploring() and explorer.hasArchiveEntry(explorer.selected)
        {
            let entry = ref explorer.entries[explorer.selected]
            return entry.directory ? "" : entry.path.toString()
        }

        return .fileActionPath()
    }
}
