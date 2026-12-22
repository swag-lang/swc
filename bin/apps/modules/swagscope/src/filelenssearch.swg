#global internal

using Core, Gui

struct FileLensSearch
{
    load: Viewer.BackgroundLoad!{SearchResults}
    timer: maybe *Timer
    query: String
    revision: u64
    results: SearchResults
    warming: bool
}

impl FileLensSearch
{
    mtd request(window: *ViewerWindow, query: string)
    {
        if not .timer
        {
            .timer = window.addTimer(250_ms)
            warmFileIndex(Env.getSpecialDirectory(.UserAppData))
            if not window.currentFile.isEmpty()
            {
                warmFileIndex(window.currentFile)
            }
        }

        .warming = fileIndexStatus("").running
        let revision = fileIndexRevision()
        if .query == query and .revision == revision
        {
            return
        }

        if .query != query
        {
            .results = {}
        }
        if .load.started
        {
            .load.task.cancel()
            return
        }

        .query = query
        .revision = revision
        .load.start(query, func(text)->SearchResults fail => findPublishedFiles(text, LensFilesAlone), window)
    }

    mtd tick(window: *ViewerWindow)
    {
        if not .isSearching(window)
        {
            window.stopTimer(ref .timer)
            if .load.started
            {
                .load.task.cancel()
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
        var found: SearchResults
        discard .load.finishDiagnostic(ref found)
        if cancelled
        {
            .query.clear()
        }
        else
        {
            .results = #move found
        }
        if .isSearching(window)
        {
            window.lens.refresh()
        }
        return true
    }

    mtd close(window: *ViewerWindow)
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
