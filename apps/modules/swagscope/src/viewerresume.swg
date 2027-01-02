#global internal

using Core, Gui

// Where the reader left a file of the history, so the home can offer to take it up again.
//
// It keeps the reading state a reload keeps, with what the home writes about it: how much of the
// file was read or played, and its length in the units of the file. A file read to its end, or
// left at its very start, has nothing to resume and keeps no point.
struct ViewerResumePoint
{
    file:     String
    reading:  ViewerReadingState
    progress: f32     // Share of the file already read or played, from 0 to 1.
    seconds:  f64     // Position of a recording; zero for anything else.
    length:   f64     // Seconds of a recording; zero for anything else.
    page:     u64     // Zero-based page of a paged document.
    pages:    u64     // Pages of a paged document; zero for anything else.
}

impl ViewerResumePoint
{
    // Below this share the reader barely started; above it the file was read through.
    const StartedShare  = 0.01_f32
    const FinishedShare = 0.97_f32

    // Measures how far into its file `session` stands, and reports whether there is something to
    // take up again.
    mtd measure(session: *ViewerSession)->bool
    {
        .progress, .seconds, .length = 0
        .page, .pages = 0
        switch session.view
        {
        case Viewers.Film.Panel as view:
            if not view.hasFrame or not view.fileVersion.size()
            {
                return false
            }

            .length  = view.video.durationInSeconds()
            .seconds = Math.clamp(view.currentSeconds(), 0, .length)
            if .length > 0
            {
                .progress = cast(f32, .seconds / .length)
            }

        case Viewers.Sound.Panel as view:
            .length  = cast(f64, view.duration)
            .seconds = view.voice ? view.voice.playbackPositionSeconds() : cast(f64, view.elapsed)
            .seconds = Math.clamp(.seconds, 0, .length)
            if .length > 0
            {
                .progress = cast(f32, .seconds / .length)
            }

        case Viewers.Midi.Panel as view:
            if view.playback.position() > 0
            {
                .length   = view.playback.duration
                .seconds  = view.playback.position()
                .progress = cast(f32, .seconds / .length)
            }
            else
            {
                .progress = ViewerResumePoint.scrolledShare(view)
            }

        case Viewers.PdfDocument.Panel as view:
            .pages = view.pdfView.pageCount()
            .page  = view.pdfView.pageIndex
            if .pages > 1
            {
                .progress = cast(f32, .page) / cast(f32, .pages - 1)
            }

        case Viewers.Pptx.Panel as view:
            if not view.presentation.fileVersion.size() or
               not view.view or
               view.slide >= view.presentation.slides.count
            {
                return false
            }

            .pages = view.presentation.slides.count
            .page  = view.slide
            if .pages > 1
            {
                .progress = cast(f32, .page) / cast(f32, .pages - 1)
            }

        case Viewers.Comic.Panel as view:
            if view.book.fileIdentity.isEmpty() or
               view.activePage >= view.book.pages.count or
               view.status.isLocallyVisible() or
               view.embedded.isLoading()
            {
                return false
            }

            .pages = view.book.pages.count
            .page  = view.activePage
            if .pages > 1
            {
                .progress = cast(f32, .page) / cast(f32, .pages - 1)
            }

        case Viewers.Epub.Panel as view:
            if view.view
            {
                if view.resource.isEmpty()
                {
                    .progress = view.view.readingProgress()
                }
                else
                {
                    // A note is a separate document. Measure the referring spine location so
                    // closing at the top of a short note still keeps a useful resume point.
                    for index in 0 until view.history.backVisits.count
                    {
                        let visit = view.history.backVisits[view.history.backVisits.count - index - 1]
                        if not visit.resource.isEmpty() or
                           visit.chapter >= view.book.chapters.count or
                           not visit.position.isValid()
                        {
                            continue
                        }

                        let path = Path.combine(view.book.root, view.book.chapters[visit.chapter].path)
                        let info = catch File.info(path) { break }
                        if info.size
                        {
                            .progress = cast(f32, visit.position.sourceByteOffset()) / cast(f32, info.size)
                        }

                        break
                    }
                }

                if view.chapter < view.book.chapters.count and
                   view.book.chapters[view.chapter].renditionLayout == .PrePaginated and
                   view.book.chapters.count > 1
                {
                    let completed = cast(f32, view.chapter) + .progress
                    .progress = completed / cast(f32, view.book.chapters.count)
                }

                if view.isPaged()
                {
                    .pages = view.view.pageCount()
                    .page  = view.view.currentPage()
                }
            }

        case Viewers.Html.Panel as view:
            if not view.displaysSourceFile() or not view.fileVersion.size()
            {
                return false
            }

            .progress = view.view.readingProgress()

        case Viewers.Hex.Panel as view:
            let grid = view.grid
            let last = grid.maxTopRow()
            if last and view.fileVersion.size() == grid.doc.fileSize
            {
                .progress = cast(f32, grid.topRow) / cast(f32, last)
            }

        case Viewers.Xlsx.Panel as view where view.sheet < view.workbook.sheets.count and view.sheet != view.workbook.activeSheet:

            // Another sheet than the one the workbook opens on is a place to come back to,
            // wherever it is scrolled.
            let share = cast(f32, view.sheet + 1) / cast(f32, view.workbook.sheets.count + 1)
            .progress = Math.clamp(share, StartedShare, 0.5)

        default:
            .progress = ViewerResumePoint.scrolledShare(unwrap session.view)
        }

        .progress = Math.clamp(.progress, 0, 1)
        return .progress >= StartedShare and .progress < FinishedShare
    }

    // Returns how far the first scrolled viewport of `wnd` is down its content, from 0 to 1.
    func scrolledShare(wnd: *Wnd)->f32
    {
        if wnd is ScrollWnd as scroll
        {
            let room = scroll.scrollSize.y - scroll.view.clientRect().height
            if room <= 1
            {
                return 0
            }

            return Math.clamp(scroll.scrollPosition().y / room, 0, 1)
        }

        for child in wnd.children
        {
            let share = ViewerResumePoint.scrolledShare(deref child)
            if share > 0
            {
                return share
            }
        }

        return 0
    }

    // Writes where the file was left, as the home names it: the time in a recording, the page of
    // a document, or the share of anything else read.
    mtd const positionText()->String
    {
        let texts = appStrings()
        if .length > 0
        {
            return Format.toString(texts.home_ResumeAt, Viewer.timeText(.seconds))
        }

        if .pages > 0
        {
            return Format.toString(texts.home_ResumePage, .page + 1, .pages)
        }

        return Format.toString(texts.home_ResumeShare, cast(u32, Math.round(.progress * 100)))
    }

    // Writes the position the way a tile's facts line carries it, in mono and short.
    mtd const shortText()->String
    {
        if .length > 0
        {
            return Format.toString("% / %", Viewer.timeText(.seconds), Viewer.durationText(.length))
        }

        if .pages > 0
        {
            return Format.toString(appStrings().home_PageShort, .page + 1, .pages)
        }

        return Format.toString("% %%", cast(u32, Math.round(.progress * 100)))
    }
}

impl ViewerWindow
{
    // How many resume points are kept: one for each file of the history at most.
    const ResumeCount = RecentCount

    // Records where the reader stands in the open file, or forgets the point when the file was read
    // through. Only a file of the history keeps one: the home is the only place that offers it.
    mtd captureResume()
    {
        if .thumbnailMode or
           .currentFile.isEmpty() or
           .activeChoiceIndex >= .instances.count or
           .activeChoiceIndex >= .choices.count
        {
            return
        }

        let member  = not .committedMember.isEmpty()
        let history = .historyWindow()
        if not member and (not .privacy.mayRemember(.currentFile) or not history.recent.contains(.currentFile))
        {
            return
        }

        let session = ref .instances[.activeChoiceIndex]
        if not session.view or session.view != .currentView or session.waitingForReading
        {
            return
        }

        var point: ViewerResumePoint
        let keep   = point.measure(session)
        let file   = .logicalFile()
        let points = member ? ref .memberResumePoints : ref history.resumePoints
        for saved, index in points where member ? saved.file == file : Path.equals(saved.file, file)
        {
            points.removeAtOrdered(index)
            break
        }

        if not keep
        {
            return
        }

        point.file = file
        point.reading.capture(session, .choices[.activeChoiceIndex].key, "")
        point.reading.restoring = false
        points.insertAt(0, #move point)
        if points.count > ResumeCount
        {
            points.removeBack()
        }
    }

    // Archive positions stay within the cell and use the case-sensitive member path.
    mtd memberResumePoint(path: string)->maybe *const ViewerResumePoint
    {
        for ref point in .memberResumePoints where point.file == path
        {
            return point
        }

        return null
    }

    // Returns where `fileName` was left, or null when there is nothing to take up again.
    mtd resumePoint(fileName: string)->maybe *const ViewerResumePoint
    {
        for ref point in .historyWindow().resumePoints where Path.equals(point.file, fileName)
        {
            return point
        }

        return null
    }

    // Drops the point of `fileName`, if it has one.
    mtd forgetResume(fileName: string)
        where ends .resumePoints
        where ends any ViewerWindow.resumePoints
    {
        let points = ref .historyWindow().resumePoints
        for point, index in points where Path.equals(point.file, fileName)
        {
            points.removeAtOrdered(index)
            return
        }
    }

    // Keeps the points of the files still in the history, and only those.
    mtd pruneResume()
        where ends .resumePoints
    {
        for i in reversed(.resumePoints.count) where not .recent.contains(.resumePoints[i].file)
        {
            .resumePoints.removeAtOrdered(i)
        }

        while .resumePoints.count > ResumeCount
        {
            .resumePoints.removeBack()
        }
    }

    // Opens `fileName` where the reader left it, or from its start when it has no point.
    //
    // A file of the history that went missing takes the ordinary path, which offers to forget it.
    mtd resumeFile(fileName: string, fromHistory = true)
    {
        if .workspace and not fromHistory
        {
            .workspace.openDocument(fileName)
            return
        }

        let point = .resumePoint(fileName)
        if not point
        {
            .queueFile(fileName, offerForgetMissing: fromHistory)
            return
        }

        .readingState = point.reading
        if fromHistory and .readingState.viewer == "video"
        {
            // The home offers to continue watching even if the reader closed a paused film.
            .readingState.playing = true
        }

        .linkHistory.clear()
        .queueFile(fileName, preserveReading: true, offerForgetMissing: fromHistory)
    }

    // Opens `fileName` from its start, forgetting where it was left.
    mtd restartFile(fileName: string)
    {
        .forgetResume(fileName)
        .queueFile(fileName, offerForgetMissing: true)
    }
}
