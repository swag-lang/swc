using Core, Gui

// The positions of the displayed file and of the last requested file in the same order.
struct FileSequence
{
    files:     [..] const String = []
    displayed: u64 = Swag.U64.Max
    cursor:    u64 = Swag.U64.Max
}

impl FileSequence
{
    func position(files: [..] const String, path: string, archive = false)->u64
    {
        for file, index in files
        {
            if archive ? deref file == path : Path.equals(deref file, path)
            {
                return index
            }
        }

        return Swag.U64.Max
    }

    mtd const neighbor(delta: s32)->u64
    {
        if .cursor == Swag.U64.Max
        {
            return Swag.U64.Max
        }

        let index = cast(s64, .cursor) + delta
        return index >= 0 and index < cast(s64, .files.count) ? cast(u64, index) : Swag.U64.Max
    }

    mtd const canStep(delta: s32)->bool => .neighbor(delta) != Swag.U64.Max
}

impl ViewerWindow
{
    mtd logicalFile()->string => .committedMember.isEmpty() ? .currentFile : .committedMember

    mtd desiredFile()->string
    {
        if not .pendingMember.isEmpty()
        {
            return .pendingMember
        }

        return .pendingFile.isEmpty() ? .openingFile.absoluteFileName : .pendingFile
    }

    mtd hasFileRequest()->bool => .desiredFile().count != 0

    mtd fileSequence()->FileSequence
    {
        var result: FileSequence
        if not .isWorkspaceActive() or
           not .acceptsViewCommands() or
           .thumbnailMode or
           .currentFile.isEmpty() or
           not .pendingEmpty.isEmpty() or
           (.isExploring() and not .explorerTransition) or
           (.workspace?.scene()?.compared orelse false)
        {
            return result
        }

        if let source = .workspace?.fileSequenceExplorer(me)
        {
            if source.listingMatchesRequest and not source.load.started
            {
                result.files = source.visibleFiles.toSlice()
            }
        }
        else if not .explorerFiles.isEmpty()
        {
            result.files = .explorerFiles.toSlice()
        }
        else
        {
            if .siblingsDirty
            {
                .rebuildSiblings()
            }

            result.files = .siblings.toSlice()
        }

        let displayed = .logicalFile()
        let desired   = .desiredFile()
        let archive   = not .committedMember.isEmpty()
        result.displayed = FileSequence.position(result.files, displayed, archive)
        result.cursor    = desired.count ? FileSequence.position(result.files, desired, archive) : result.displayed
        return result
    }

    mtd refreshFileSteps()
    {
        let steps    = .readingLine.fileSteps
        let sequence = .fileSequence()
        let show     = sequence.files.count > 1 and
                       not .fullScreen and
                       not .currentFile.isEmpty() and
                       not .isExploring() and
                       .isWorkspaceActive() and
                       .acceptsViewCommands() and
                       not .thumbnailMode and
                       not (.workspace?.scene()?.compared orelse false) and
                       .canShowFileStepsDuringPlayback()
        steps.show(show)
        steps.update(sequence, .keyShortcutName(ViewerCommands.PreviousFile), .keyShortcutName(ViewerCommands.NextFile))
        .readingLine.computeLayout()
    }

    // Video uses its timed transport and cell footer. The file controls follow the transport veil.
    private mtd canShowFileStepsDuringPlayback()->bool
    {
        if .currentView is Viewers.Film.Panel as film
        {
            return film.veilsShown
        }

        return true
    }

    mtd navigate(delta: s32)
    {
        let sequence = .fileSequence()
        let index    = sequence.neighbor(delta)
        if index == Swag.U64.Max
        {
            return
        }

        let path = String.from(sequence.files[index])
        if not .committedMember.isEmpty()
        {
            if let source = .workspace?.fileSequenceExplorer(me)
            {
                for entry in source.shown where source.isReaderEntry(entry) and source.readerEntryPath(entry) == path
                {
                    if .workspace!.openLinkedContainerEntry(source, entry)
                    {
                        return
                    }
                    break
                }
            }

            let explorer = unwrap .explorer
            for entry in explorer.shown where explorer.isReaderEntry(entry) and explorer.readerEntryPath(entry) == path
            {
                explorer.openArchiveReader(entry, fileStep: true)
                return
            }
        }
        else
        {
            .queueFile(path, keepSequence: true, fileStep: true, restoreResume: true)
        }
    }

    mtd revealCommittedFile()
    {
        let path = .logicalFile()
        if let linked = .workspace?.fileSequenceExplorer(me)
        {
            linked.revealReader(path)
            .workspace?.refreshLinkedMarks()
        }
        else if not .explorerFiles.isEmpty()
        {
            .explorer?.revealReader(path)
        }
    }
}
