#global internal
#global namespace Viewers.Html

using Core, Gui

// Appends the matches of a literal query in a page's text, ignoring case in every alphabet.
func collectPageMatches(content: *const HtmlDocumentText, query: string, options: Viewer.SearchOptions, major: u64, matches: *Array!{Viewer.SearchMatch})
{
    var matcher = catch Text.NameMatcher.create(query, {matchCase: options.matchCase, wholeWord: options.wholeWord, comparisonType: .UnicodeNoCase}) { return; }
    Viewer.collectTextMatches(content.text.toString(), ref matcher, major, 0, 0, matches)
}

impl Panel
{
    // Collects the matches of the page on screen, which a followed link may have changed.
    //
    // The page is searched as it reads, so markup is never matched and a phrase may cross it. A page
    // still arriving answers once it is complete, because a match can span two of its pieces.
    internal mtd collectMatches(query: string, options: Viewer.SearchOptions, matches: *Array!{Viewer.SearchMatch})->bool
    {
        .regexReport = {}
        if .view.isLoading()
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
                .regexReport.capped = true
                break
            }

            found.add({offset: match.span.start, length: match.span.end - match.span.start})
            offset = match.span.end
        }

        .regexReport.invalidPattern = search.status == .InvalidPattern
        .regexReport.cancelled      = search.status == .Cancelled
        .regexReport.error          = viewerRegexSearchError(search.status) orelse ""
        if search.status == .Complete
        {
            matches.add(found.toSlice())
        }

        return true
    }

    // Returns the search of a page. A generated source too large to hold at once keeps the search of
    // its file by the host.
    internal mtd searchApi()->Viewer.SearchApi
    {
        with var result: #returntype
        {
            .matchBounds = func|panel = me|(_, bounds)->bool => panel.view.searchMatchRect(bounds)
            .clear       = func|panel = me|() => panel.view.clearSearch()
        }

        if .view.isWindowed()
        {
            result.revealMatch = func|panel = me|(match, _)->bool
            {
                let text = catch Viewer.readMatchText(panel.fileName, match) { return false }
                return text.count == match.length and panel.view.revealFileOffset(match.offset, text)
            }

            return result
        }

        result.collectMatches    = func|panel = me|(query, options, _, matches)->bool => panel.collectMatches(query, options, matches)
        result.revealMatch       = func|panel = me|(match, _)->bool => panel.view.revealText(match.offset, match.length)
        result.reportRegexSearch = func|panel = me|()->Viewer.RegexSearchReport => panel.regexReport
        return result
    }
}
