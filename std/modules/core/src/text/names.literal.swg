#global #[Swag.StrictSafety]
#global public
#global namespace Text

using Swag

// Returns the first literal match at or after `start` that every option accepts.
internal func nextLiteralNameMatch(query, candidate: string, options: NameMatchOptions, start: u64)->struct { found: bool, index: u64, length: u64 }
{
    let comparison = options.matchCase ? Utf8.ComparisonType.Latin1 : options.comparisonType
    if options.mode == .Exact
    {
        let isEqual = start == 0 and Utf8.compare(candidate, query, comparison) == 0
        return {isEqual, 0, candidate.count}
    }

    var from = start
    while from < candidate.count
    {
        let match = Utf8.indexOfMatch(candidate, query, from, comparison)
        if not match.found or (options.mode == .StartsWith and match.index)
        {
            break
        }

        if not options.wholeWord or isNameWordBoundary(candidate, match.index, match.index + match.length)
        {
            return {true, match.index, match.length}
        }

        // The rejected match may overlap an accepted one, so only its first rune is skipped.
        let {eat} = Utf8.decodeRune(candidate[match.index to])
        from = match.index + eat
    }

    return {false, 0, 0}
}

// Returns whether a byte range in `text` is separated from word characters on both sides.
func isWholeWordMatch(text: string, start, length: u64)->bool
{
    if start > text.count or length > text.count - start
    {
        return false
    }

    return isNameWordBoundary(text, start, start + length)
}

internal func isNameWordBoundary(text: string, start, end: u64)->bool
{
    if start
    {
        let {c, eat: _} = Utf8.decodeLastRune(text[until start])
        if Unicode.isWord(c)
        {
            return false
        }
    }

    if end < text.count
    {
        let {c, eat: _} = Utf8.decodeRune(text[end to])
        if Unicode.isWord(c)
        {
            return false
        }
    }

    return true
}
