#global internal

using Core, Gui

// One place of a document, and where its words begin in the text read with it.
struct SearchPlace
{
    id:    u64     // What the reader addresses: a slide, or the offset of a block of text.
    start: u64
}

// A stretch of a document as it is read. A line feed ends every place but the last one.
struct SearchText
{
    text:       String
    places:     Array!{SearchPlace}
    unreadable: bool     // Its content could not be read, so its words are missing.
}

// Reads the stretch at a cursor, which starts at zero, and moves the cursor past it. Returns false at
// the end of the document. It runs on a worker and must not touch what the interface changes.
alias ReadSearchText = func||(*u64, *SearchText)->bool

private struct DocumentSearchRequest
{
    query:   String
    options: Viewer.SearchOptions
}

// Finds words in a document of any length without holding the interface.
//
// A worker reads the document as it searches it, and the matches reach the interface as they are
// found. The text it read stays for the next query, up to [[DocumentSearch.keptTextLimit]]; the
// rest of a longer document is read again. The major index of a match is the place that holds it.
struct DocumentSearch
{
    owner:      maybe *Wnd     // Receives the end of the work; null until the document is open.
    nextReader: maybe ReadSearchText     // Reads the content now shown, from the next search on.
    queued:     DocumentSearchRequest
    waiting:    bool     // `queued` starts once the running search has let go.
    report:     Viewer.RegexSearchReport
    incomplete: bool     // Part of the document could not be read by the finished search.

    // What only the worker reads and writes while it runs.
    readText:   maybe ReadSearchText
    active:     DocumentSearchRequest
    kept:       Array!{SearchText}
    keptBytes:  u64
    part:       SearchText     // The stretch being searched; a regular expression borrows it.
    keptEnd:    u64            // The cursor after the last kept stretch.
    outcome:    Viewer.RegexSearchReport
    unreadable: bool

    lock:       Swag.Mutex
    found:      Array!{Viewer.SearchMatch}     // Matches on their way to the interface; `lock` guards them.
    foundCount: u64     // Every match of the running search.
    task:       Swag.Task
}

impl DocumentSearch
{
    const MinKeptTextBytes = 32 * 1024 * 1024_u64

    mtd keptTextLimit()->u64 => Hardware.memoryShare(MinKeptTextBytes)

    // A pattern may spend this much work on one stretch. The interface does not wait for it, so the
    // allowance is far above the one of a search on the window thread.
    private const StretchWorkLimit = 64 * 1024 * 1024_u64

    // Names the content to search from now on, and forgets the text of the previous one. A search that
    // still runs may call the previous reader once more: [[DocumentSearch.stop]] waits for it.
    mtd open(owner: *Wnd, readText: ReadSearchText)
        where .nextReader keeps readText
        where .owner keeps owner
    {
        .clear()
        .owner      = owner
        .nextReader = readText
    }

    // Answers [[Viewer.CollectSearchMatches]] with what the worker has found since the last call.
    mtd collect(query: string, options: Viewer.SearchOptions, progress: *u64, matches: *Array!{Viewer.SearchMatch})->bool
        where ends matches
    {
        if not .owner
        {
            return false
        }

        if not deref progress
        {
            deref progress = 1
            .clear()
            .queued  = {String.from(query), options}
            .waiting = true
        }

        if .waiting
        {
            if .task.isPending()
            {
                return false
            }

            .start()
        }

        // A search that ends after this answers once more, with its last matches.
        let done = not .task.isPending()
        scope
        {
            .lock.lock()
            defer .lock.unlock()
            matches.add(.found.toSlice())
            .found.clear()
        }

        if done
        {
            .report     = .outcome
            .incomplete = .unreadable
        }

        return done
    }

    // Forgets the current query. The worker stops after the stretch it is reading.
    mtd clear()
    {
        .waiting    = false
        .report     = {}
        .incomplete = false
        .task.cancel()
    }

    // Stops the search and waits for the worker, which is at most one stretch away.
    mtd stop()
    {
        .clear()
        .task.wait()
    }

    // Reports whether the worker has let go of the document, asking it to when it has not.
    mtd retire()->bool
    {
        .clear()
        .owner = null
        return not .task.isPending()
    }

    // Returns whether `evt` reports the end of a search, which then reads as finished.
    mtd claim(evt: *TaskEvent)->bool
    {
        if evt.task != ref .task
        {
            return false
        }

        .task.waitSubmission(evt.submission)
        return true
    }

    // Returns the part of the search a viewer registers that does not depend on how it shows a match.
    // This value must live as long as the viewer.
    mtd api()->Viewer.SearchApi
    {
        with var result: #returntype
        {
            .collectMatches    = func|search = me|(query, options, progress, matches)->bool => search.collect(query, options, progress, matches)
            .reportRegexSearch = func|search = me|()->Viewer.RegexSearchReport => search.report
        }

        return result
    }
}

private impl DocumentSearch
{
    mtd start()
    {
        .waiting = false
        .active  = #move .queued
        .found.clear()
        .foundCount = 0
        .outcome    = {}
        .unreadable = false
        if .nextReader
        {
            .readText   = .nextReader
            .nextReader = null
            .kept       = {}
            .keptBytes  = 0
            .keptEnd    = 0
        }

        .task.submit(func|search = me|() => search.run(), .owner!.taskNotifier(ref .task))
    }

    mtd run()
    {
        var words:   Text.NameMatcher
        var pattern: ViewerRegexSearch
        let request = ref .active
        if request.options.regularExpression
        {
            pattern.prepare(request.query, request.options)
        }
        else
        {
            words = catch Text.NameMatcher.create(request.query, {matchCase: request.options.matchCase, wholeWord: request.options.wholeWord, comparisonType: .UnicodeNoCase})
            {
                return
            }
        }

        var pending: Array!{Viewer.SearchMatch}
        .searchDocument(ref words, ref pattern, ref pending)
        if not request.options.regularExpression
        {
            return
        }

        .outcome.invalidPattern = pattern.status == .InvalidPattern
        .outcome.cancelled      = pattern.status == .Cancelled or Swag.isCancelled()
        .outcome.error          = viewerRegexSearchError(pattern.status) orelse ""
        pattern.expression.clear()
        if pattern.status == .Complete
        {
            .publish(pending.toSlice())
        }
    }

    // Searches the kept text, then reads the rest of the document.
    mtd searchDocument(words: *Text.NameMatcher, pattern: *ViewerRegexSearch, pending: *Array!{Viewer.SearchMatch})
    {
        for ref text in .kept
        {
            if not .searchText(text, words, pattern, pending)
            {
                return
            }
        }

        var cursor = .keptEnd
        let keptTextLimit = .keptTextLimit()
        var keeps  = .keptBytes < keptTextLimit
        while not Swag.isCancelled()
        {
            .part = {}
            if not .readText!(ref cursor, ref .part)
            {
                return
            }

            let more = .searchText(ref .part, words, pattern, pending)
            if keeps
            {
                .keptBytes += #sizeof(SearchText) + .part.text.count + .part.places.count * #sizeof(SearchPlace)
                .keptEnd   = cursor
                .kept.add(#move .part)
                keeps = .keptBytes < keptTextLimit
            }

            if not more
            {
                return
            }
        }
    }

    // Searches one stretch. Returns false once the search has to end.
    mtd searchText(text: *const SearchText, words: *Text.NameMatcher, pattern: *ViewerRegexSearch, pending: *Array!{Viewer.SearchMatch})->bool
    {
        if Swag.isCancelled()
        {
            return false
        }

        .unreadable = .unreadable or text.unreadable
        let source = text.text.toString()
        var place: u64
        if not .active.options.regularExpression
        {
            var found: Array!{Viewer.SearchMatch}
            for span in words.findAll(source)
            {
                found.add(text.matchAt(span.start, span.start + span.length, ref place))
            }

            .foundCount += found.count
            .publish(found.toSlice())

            // One match beyond the limit tells the host that the document holds more.
            return .foundCount <= ViewerWindow.SearchMatchLimit
        }

        pattern.budget.stepsRemaining = StretchWorkLimit
        var offset: u64
        while pattern.status == .Complete and offset < source.count
        {
            let match = pattern.nextMatch(source, offset)
            if not match.found
            {
                break
            }

            if pending.count == ViewerWindow.SearchMatchLimit
            {
                .outcome.capped = true
                return false
            }

            pending.add(text.matchAt(match.span.start, match.span.end, ref place))
            offset = match.span.end
        }

        return pattern.status == .Complete
    }

    mtd publish(matches: [..] const Viewer.SearchMatch)
    {
        if not matches.count
        {
            return
        }

        .lock.lock()
        defer .lock.unlock()
        .found.add(matches)
    }
}

private impl SearchText
{
    // Names a passage from the place it starts in, where it ends at the latest. `place` is the index of
    // that place; passages come in order, so it only moves forward.
    mtd const matchAt(start, end: u64, place: *u64)->Viewer.SearchMatch
    {
        while deref place + 1 < .places.count and .places[deref place + 1].start <= start
        {
            deref place += 1
        }

        let origin = ref .places[deref place]
        let last   = deref place + 1 < .places.count ? .places[deref place + 1].start - 1 : .text.count
        return {major: origin.id, offset: start - origin.start, length: Math.min(end, last) - start}
    }
}
