#global internal
#global namespace Viewers.Html

using Core, Gui

// Appends the matches of a literal query in a page's text, ignoring case in every alphabet.
func collectPageMatches(content: *const HtmlDocumentText, query: string, options: Viewer.SearchOptions, major: u64, matches: *Array!{Viewer.SearchMatch})
    where ends matches
{
    var matcher = catch Text.NameMatcher.create(query, {matchCase: options.matchCase, wholeWord: options.wholeWord, comparisonType: .UnicodeNoCase})
    {
        return
    }
    Viewer.collectTextMatches(content.text.toString(), ref matcher, major, 0, 0, matches)
}

// Search of the page an [[Gui.HtmlView]] holds whole, for every reader that presents one.
struct PageSearch
{
    view:   maybe *HtmlView     // Absent until the reader has a document to show.
    report: Viewer.RegexSearchReport
}

impl PageSearch
{
    // Collects the matches of the page on screen, which a followed link may have changed.
    //
    // The page is searched as it reads, so markup is never matched and a phrase may cross it. A page
    // still arriving answers once it is complete, because a match can span two of its pieces.
    mtd collect(query: string, options: Viewer.SearchOptions, matches: *Array!{Viewer.SearchMatch})->bool
        where ends matches
    {
        .report = {}
        if not .view or .view.isLoading()
        {
            return false
        }

        let content = .view.documentText()
        if not options.regularExpression
        {
            collectPageMatches(ref content, query, options, 0, matches)
            return true
        }

        var search: ViewerRegexSearch
        search.prepare(query, options)
        let text = content.text.toString()
        var found:  Array!{Viewer.SearchMatch}
        var offset: u64
        while search.status == .Complete and offset < text.count
        {
            let match = search.nextMatch(text, offset)
            if not match.found
            {
                break
            }

            if found.count == ViewerWindow.SearchMatchLimit
            {
                .report.capped = true
                break
            }

            found.add({offset: match.span.start, length: match.span.end - match.span.start})
            offset = match.span.end
        }

        .report.invalidPattern = search.status == .InvalidPattern
        .report.cancelled      = search.status == .Cancelled
        .report.error          = viewerRegexSearchError(search.status) orelse ""
        if search.status == .Complete
        {
            matches.add(found.toSlice())
        }

        return true
    }

    // Returns the search the reader registers. This value must live as long as the reader.
    mtd api()->Viewer.SearchApi
    {
        with var result: #returntype
        {
            .collectMatches    = func|search = me|(query, options, _, matches)->bool => search.collect(query, options, matches)
            .reportRegexSearch = func|search = me|()->Viewer.RegexSearchReport => search.report
            .revealMatch       = func|search = me|(match, _)->bool => search.view != null and search.view.revealText(match.offset, match.length)
            .matchBounds       = func|search = me|(_, bounds)->bool => search.view != null and search.view.searchMatchRect(bounds)
            .clear             = func|search = me|() => search.view?.clearSearch()
        }

        return result
    }
}

impl Panel
{
    // Returns the search of a page. A generated source too large to hold at once keeps the search of
    // its file by the host.
    internal mtd searchApi()->Viewer.SearchApi
    {
        .search.view = .view
        var result = .search.api()
        if .view.isWindowed()
        {
            result.collectMatches    = null
            result.reportRegexSearch = null
            result.revealMatch       = func|panel = me|(match, _)->bool
            {
                let text = catch Viewer.readMatchText(panel.fileName, match) { return false }
                return text.count == match.length and panel.view.revealFileOffset(match.offset, text)
            }
        }

        return result
    }
}
