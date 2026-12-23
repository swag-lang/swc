using Core, Gui

// The positions of the displayed file and of the last requested file in the same order.
struct FileSequence
{
    files:     [..] const String = []
    displayed: u64 = Swag.U64.Max
    cursor:    u64 = Swag.U64.Max
    container: maybe *Explorer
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

impl Explorer
{
    mtd const memberPosition(path: string, record: u64)->u64
    {
        var ordinal: u64
        for index in .shown where .isReaderEntry(index)
        {
            if .entries[index].archiveIndex == record and .readerEntryPath(index) == path
            {
                return ordinal
            }

            ordinal += 1
        }

        return Swag.U64.Max
    }

    mtd const memberAt(ordinal: u64)->u64
    {
        var position: u64
        for index in .shown where .isReaderEntry(index)
        {
            if position == ordinal
            {
                return index
            }

            position += 1
        }

        return Swag.U64.Max
    }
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

        if not .committedMember.isEmpty()
        {
            return .memberSequence()
        }

        let linked = .workspace?.fileSequenceExplorer(me)
        if let source = linked
        {
            if source.listingMatchesRequest and not source.load.started
            {
                result.files = source.visibleFiles().toSlice()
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
        result.displayed = FileSequence.position(result.files, displayed)
        result.cursor    = desired.count ? FileSequence.position(result.files, desired) : result.displayed
        return result
    }

    // Returns the files listed beside the displayed one in the container it was read from. Reading
    // on uses it in a workspace that is not on screen, where [[fileSequence]] offers no step.
    mtd memberSequence()->FileSequence
    {
        var result: FileSequence
        let source = .workspace?.fileSequenceExplorer(me) orelse .explorer
        if source and source.listingMatchesRequest and not source.load.started
        {
            result.files     = source.visibleFiles().toSlice()
            result.container = source
            result.displayed = source.memberPosition(.committedMember, .committedMemberRecord)
            result.cursor    = .pendingMember.isEmpty() ? result.displayed :
                               source.memberPosition(.pendingMember, .pendingMemberRecord)
        }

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
        if index != Swag.U64.Max
        {
            .openStep(sequence, index)
        }
    }

    // Opens the file at `index` of `sequence`, from its folder or from the container that lists it.
    // `playback` tells a play mode reading on from a step the reader asked for.
    mtd openStep(sequence: FileSequence, index: u64, playback = false, autoplayScene = false)
    {
        if let source = sequence.container
        {
            let entry = source.memberAt(index)
            if entry == Swag.U64.Max
            {
                return
            }

            if source.window == me
            {
                source.openArchiveReader(entry, fileStep: not playback, playback: playback, autoplayScene: autoplayScene)
            }
            else
            {
                discard (.workspace?.openLinkedContainerEntry(source, entry, playback, autoplayScene) orelse false)
            }
        }
        else
        {
            let path = String.from(sequence.files[index])
            .queueFile(path, keepSequence: true, fileStep: true, restoreResume: true)
        }
    }

    mtd revealCommittedFile()
    {
        let path = .logicalFile()
        if let linked = .workspace?.fileSequenceExplorer(me)
        {
            linked.revealReader(path, .committedMemberRecord)
            .workspace?.refreshLinkedMarks()
        }
        else if not .explorerFiles.isEmpty()
        {
            .explorer?.revealReader(path, .committedMemberRecord)
        }
    }
}
