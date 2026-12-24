#global internal

using Core, Gui

struct FileLensSearch
{
    load:            Viewer.BackgroundLoad!{IndexedFiles}
    timer:           maybe *Timer
    query:           String
    location:        String
    revision:        u64
    results:         IndexedFiles
    resultsQuery:    String
    pageQuery:       String
    pageOffset:      u64
    restoreQuery:    String
    restoreArgument: String
    restoreCommand:  String
    restorePage:     u64
    page:            Array!{IndexedFile}
    warming:         bool
}

impl FileLensSearch
{
    mtd request(window: *ViewerWindow, query: string)
        where .load keeps window
        where ends any Application
    {
        if .restoreQuery != query
        {
            .restoreQuery.clear()
            .restoreArgument.clear()
        }

        if .pageQuery != query
        {
            .pageQuery  = query
            .pageOffset = 0
            if .resultsQuery == query
            {
                .showPage(0)
            }
        }

        let path = window.isExploring() ? (window.explorer?.listing.path orelse String{}) : window.currentFile
        if not .timer
        {
            .timer = window.addTimer(100_ms)
            warmFileIndex(Env.getSpecialDirectory(.UserAppData), searchFallback: true)
            if not path.isEmpty()
            {
                warmFileIndex(path, searchFallback: true)
            }
        }

        .warming = fileIndexStatus("").running
        let revision = fileIndexRevision()
        if .query == query and .revision == revision
        {
            return
        }

        if .load.started
        {
            .load.task.cancel()
            return
        }

        .query    = query
        .revision = revision
        .location = path
        let search = me
        .load.start(func|search|()->IndexedFiles fail
        {
            if fileIndexPaused()
            {
                loadSearchCache(Env.getSpecialDirectory(.UserAppData))
                loadSearchCache(search.location)
            }

            return findPublishedFiles(search.query)
        },
                    window)
    }

    mtd showPage(offset: u64)
    {
        let last = .results.count ? .results.count - 1 : 0_u64
        .pageOffset = Math.min(offset, last / LensFilesAlone * LensFilesAlone)
        .results.readPage(.pageOffset, LensFilesAlone, ref .page)
    }

    mtd tick(window: *ViewerWindow)
        where ends any Application
        where ends any Timer
    {
        if not .isSearching(window)
        {
            window.stopTimer(ref .timer)
            .results = {}
            .resultsQuery.clear()
            .pageQuery.clear()
            .restoreQuery.clear()
            .restoreArgument.clear()
            if .load.started
            {
                .load.task.cancel()
            }
            else
            {
                .query.clear()
            }
        }
        else if not .load.started and (.revision != fileIndexRevision() or .warming != fileIndexStatus("").running)
        {
            window.lens.refresh()
        }
    }

    mtd finish(window: *ViewerWindow, event: *TaskEvent)->bool
    {
        if not .load.claim(event)
        {
            return false
        }

        let cancelled = .load.task.isCancelled()
        var found: IndexedFiles
        discard .load.finishDiagnostic(ref found)
        let searching = .isSearching(window)
        if cancelled or not searching
        {
            .query.clear()
        }
        else
        {
            .results      = #move found
            .resultsQuery = .query
            let offset = not .restoreQuery.isEmpty() ? .restorePage : .pageOffset
            .showPage(offset)
        }

        if searching
        {
            window.lens.refresh()
            if not .restoreArgument.isEmpty() and window.lens.chooseCommand(.restoreCommand, .restoreArgument)
            {
                .restoreArgument.clear()
            }

            if .resultsQuery == .restoreQuery and
               .pageOffset == .restorePage and
               .restoreArgument.isEmpty()
            {
                .restoreQuery.clear()
            }
        }

        return true
    }

    mtd close(window: *ViewerWindow)
        where ends any Application
        where ends any Timer
    {
        window.stopTimer(ref .timer)
        .load.task.cancel()
        .load.task.wait()
    }

    private mtd const isSearching(window: *ViewerWindow)->bool
    {
        if not window.lens.isOpen()
        {
            return false
        }

        let input = Lens.splitPrefix(window.lens.query())
        return input.prefix == .File and input.rest.count != 0
    }
}
