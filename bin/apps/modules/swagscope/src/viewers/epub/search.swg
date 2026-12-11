#global internal
#global namespace Viewers.Epub

using Core

// The HTML reader and search offsets both start after a UTF-8 byte-order mark.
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

// Owns one pattern and its budgets from the first chapter to the published result.
struct RegexSearch
{
    subject:        Array!{u8}     // The matcher borrows its last subject for captures.
    matcher:        ViewerRegexSearch
    pending:        Array!{Viewer.SearchMatch}
    remainingBytes: u64
    report:         Viewer.RegexSearchReport
}

impl RegexSearch
{
    const SourceByteLimit = FileRegexSearch.SourceByteLimit

    mtd start(query: string, options: Viewer.SearchOptions)->bool
    {
        .remainingBytes = SourceByteLimit
        .matcher.prepare(query, options)
        return .checkMatcher()
    }

    // A false result ends the search, either with a capped result or with a failure.
    mtd collectChapter(path: string, index: u64)->bool
    {
        var failure: Swag.Error
        var bytes = catch File.readAllBytes(path, .remainingBytes) into failure orelse {}
        if let error = failure.value()
        {
            .report.error = error is Errors.OverflowError ?
                            Format.toString(texts().ui_SearchSourceLimit, StrConv.toDisplaySize(SourceByteLimit)) :
                            String.from(texts().ui_SearchIncomplete)
            return false
        }

        .remainingBytes -= bytes.count
        let text = catch chapterSearchText(bytes.toSlice())
        {
            .report.error = texts().ui_SearchIncomplete
            return false
        }

        if not text.count
        {
            return true
        }

        defer .subject = #move bytes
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
                .report.capped = true
                return false
            }

            let span = found.span
            .pending.add({major: index, offset: span.start, length: span.end - span.start})
            offset = span.end
        }

        return .checkMatcher()
    }

    private mtd checkMatcher()->bool
    {
        let status = .matcher.status
        if status == .Complete
        {
            return true
        }

        .report.invalidPattern = status == .InvalidPattern
        .report.cancelled      = status == .Cancelled
        if not .report.cancelled
        {
            .report.error = viewerRegexSearchError(status) orelse ""
        }

        return false
    }

    mtd finish(matches: *Array!{Viewer.SearchMatch})
    {
        if .report.error.isEmpty() and not .report.cancelled
        {
            deref matches = #move .pending
        }

        .release()
    }

    mtd clear()
    {
        .release()
        .report = {}
    }

    private mtd release()
    {
        .matcher.expression.clear()
        .subject = {}
        .pending = {}
    }
}
