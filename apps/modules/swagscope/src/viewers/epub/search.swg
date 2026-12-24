#global internal
#global namespace Viewers.Epub

using Core, Gui

private enum RegexSourceStatus
{
    Complete
    Unavailable
    Limit
}

struct RegexSearchResult
{
    matches:       Array!{Viewer.SearchMatch}
    matcherStatus: ViewerRegexSearchStatus
    sourceStatus:  RegexSourceStatus
    capped:        bool
}

impl RegexSearchResult
{
    mtd const report()->Viewer.RegexSearchReport
    {
        var result: #returntype
        result.invalidPattern = .matcherStatus == .InvalidPattern
        result.cancelled      = .matcherStatus == .Cancelled
        result.capped         = .capped
        if result.cancelled
        {
            return result
        }

        switch .sourceStatus
        {
        case .Limit:       result.error = Format.toString(texts().ui_SearchSourceLimit, displaySize(RegexSearch.SourceByteLimit))
        case .Unavailable: result.error = texts().ui_SearchIncomplete
        default:           result.error = viewerRegexSearchError(.matcherStatus) orelse ""
        }

        return result
    }
}

// The HTML reader starts after a UTF-8 byte-order mark, and so does the text searched here.
func chapterSearchText(bytes: [..] const u8)->string fail
{
    let start = Text.hasBom(bytes, .Utf8) ? Text.bomLength(.Utf8) : 0
    let text  = bytes[start to]
    if not Utf8.isValid(text)
    {
        fail Errors.InvalidFormatError{}
    }

    return cast(string, text)
}

// The extraction folder contains regular files. One handle and bounded chunks keep a retired
// search from spending another chapter's worth of I/O on a superseded query.
private func readSearchChapter(path: string, limit: u64)->Array!{u8} fail
{
    if Swag.isCancelled()
    {
        return {}
    }

    var file = try File.openReadRegular(path)
    let size = try file.size()
    if size > limit
    {
        fail Errors.OverflowError{}
    }

    var result: #returntype
    result.resize(size)
    var offset = 0_u64
    while offset < size and not Swag.isCancelled()
    {
        let end = Math.min(size, offset + 64 * 1024)
        if not (try file.readExact(result.toSlice()[offset until end]))
        {
            fail Errors.InvalidFormatError{}
        }

        offset = end
    }

    if Swag.isCancelled()
    {
        return {}
    }

    if (try file.size()) != size
    {
        fail Errors.InvalidFormatError{}
    }

    return result
}

// Owns one pattern and its budgets from the first chapter to the published result.
struct RegexSearch
{
    subject:        HtmlDocumentText     // The matcher borrows its last subject for captures.
    matcher:        ViewerRegexSearch
    pending:        Array!{Viewer.SearchMatch}
    remainingBytes: u64
    sourceStatus:   RegexSourceStatus
    capped:         bool
}

impl RegexSearch
{
    const SourceByteLimit = FileRegexSearch.SourceByteLimit

    mtd start(query: string, options: Viewer.SearchOptions)->bool
    {
        .remainingBytes = SourceByteLimit
        .matcher.prepare(query, options)
        return .matcher.status == .Complete
    }

    // A false result ends the search, either with a capped result or with a failure.
    mtd collectChapter(path: string, index: u64)->bool
        where ends .matcher.expression
        where ends .pending
    {
        var failure: Swag.Error
        var bytes = catch readSearchChapter(path, .remainingBytes) into failure orelse {}
        if Swag.isCancelled()
        {
            .matcher.status = .Cancelled
            return false
        }

        if let error = failure.value()
        {
            .sourceStatus = error is Errors.OverflowError ? .Limit : .Unavailable
            return false
        }

        .remainingBytes -= bytes.count
        let source = catch chapterSearchText(bytes.toSlice())
        {
            .sourceStatus = .Unavailable
            return false
        }

        let previous = #move .subject
        .subject = HtmlDocumentText.parse(source)
        let text   = .subject.text.toString()
        var offset = 0_u64
        while offset < text.count
        {
            let found = .matcher.nextMatch(text, offset)
            if not found.found
            {
                break
            }

            if .pending.count == ViewerWindow.SearchMatchLimit
            {
                .capped = true
                return false
            }

            let span = found.span
            .pending.add({major: index, offset: span.start, length: span.end - span.start})
            offset = span.end
        }

        return .matcher.status == .Complete
    }

    mtd finish()->RegexSearchResult
    {
        var result: #returntype
        result.matcherStatus = Swag.isCancelled() ? .Cancelled : .matcher.status
        result.sourceStatus  = .sourceStatus
        result.capped        = .capped
        if result.matcherStatus == .Complete and .sourceStatus == .Complete
        {
            result.matches = #move .pending
        }

        .matcher.expression.clear()
        .subject = {}
        .pending = {}
        return result
    }
}

private struct RegexRequest
{
    query:      String
    first, end: u64
    matchCase, wholeWord: bool
}

// Owns at most one running search and one replacement. The running body borrows the unpacked
// book until it retires. All publications and language lookups happen on the window thread.
struct RegexWorker
{
    task:    Swag.Task!{RegexSearchResult}
    active:  RegexRequest
    queued:  RegexRequest
    waiting: bool
    report:  Viewer.RegexSearchReport
}

impl RegexWorker
{
    mtd queue(query: string, options: Viewer.SearchOptions, first, end: u64)
    {
        .queued  = {String.from(query), first, end, options.matchCase, options.wholeWord}
        .waiting = true
    }

    mtd poll(book: *const Book, matches: *Array!{Viewer.SearchMatch}, owner: *Wnd)->bool
    {
        if .task.isPending()
        {
            return false
        }

        .discardCancelled()
        if .task.isDone()
        {
            var completed = catch .task.take() { return true; }
            .report       = completed.report()
            deref matches = #move completed.matches
            .active       = {}
            return true
        }

        if not .waiting
        {
            return true
        }

        .active  = #move .queued
        .waiting = false
        let request: *const RegexRequest = ref .active
        .task.submit(func|book, request|()->RegexSearchResult
        {
            var search: RegexSearch
            if search.start(request.query, {regularExpression: true, matchCase: request.matchCase, wholeWord: request.wholeWord})
            {
                for index in request.first until request.end
                {
                    let path = Path.combine(book.root, book.chapters[index].path)
                    if not search.collectChapter(path, index)
                    {
                        break
                    }
                }
            }

            return search.finish()
        },
                     owner.taskNotifier(ref .task),
                     priority: .Background)
        return false
    }

    // Stops publication immediately. The existing book stays alive until retire returns true.
    mtd clear()
    {
        if .task.isPending() or .task.isDone()
        {
            .task.cancel()
            .discardCancelled()
        }

        .queued  = {}
        .waiting = false
        .report  = {}
    }

    mtd discardCancelled()
    {
        if .task.isDone() and .task.isCancelled()
        {
            discard catch .task.take()
            .active = {}
        }
    }

    mtd retire()->bool
    {
        .clear()
        if .task.isPending()
        {
            return false
        }

        return true
    }
}
