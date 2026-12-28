#global public
#global namespace Text

using Swag

// Selects how a literal query relates to the candidate text.
public enum NameMatchMode
{
    Contains       // Matches anywhere in the candidate.
    StartsWith     // Matches only at the start of the candidate.
    Exact          // Requires the candidate and query to be equal.
}

// Options shared by queries that match text in names or other short labels.
public struct NameMatchOptions
{
    public
    {
        mode:              NameMatchMode       = .Contains         // Relationship between query and candidate.
        matchCase:         bool                                    // Whether letter case must match.
        wholeWord:         bool                                    // Whether both ends of a match must be word boundaries.
        regularExpression: bool                                    // Whether the query is a regular expression.
        comparisonType:    Utf8.ComparisonType = .Latin1NoCase     // Case folding used for literal matches.
    }
}

// One non-empty occurrence in UTF-8 text, measured in bytes.
public struct NameSpan
{
    public
    {
        start:  u64     // Byte offset of the first matched byte.
        length: u64     // Number of matched bytes.
    }
}

// Compares names for a consumer-defined ordering, returning negative, zero or positive.
public alias NameCompare = func||([..] const u8, [..] const u8)->s32

// Selects the shared textual ordering for names.
public struct NameOrderOptions
{
    public
    {
        matchCase: bool = false          // Whether letter case affects the order.
        natural:   bool = true           // Whether ASCII digit runs compare by numeric value.
        compare:   maybe NameCompare     // Overrides the built-in order for consumer-specific or typed text.
    }
}

// A prepared text query that can be reused across many candidate names.
//
// Literal matching is a UTF-8 substring search using `comparisonType` when `matchCase` is false;
// setting `matchCase` selects exact case. Regular expressions use [[Core.Parser.RegExp]] and report
// malformed patterns from [[Core.Text.NameMatcher.create]]. Whole-word boundaries use Unicode
// word-character rules.
// Results are byte ranges in the original candidate; empty regular-expression matches are skipped.
//
// ```swag
// using Core
//
// let query = try Text.NameMatcher.create("file", {matchCase: false})
// if query.isMatch("Readme_File.txt")
// {
//     Swag.assert(query.findAll("Readme_File.txt").count == 1)
// }
// ```
#[Swag.Opaque]
public struct NameMatcher
{
    private
    {
        query:              String
        options:            NameMatchOptions
        expression:         Parser.RegExp
        borrowedExpression: maybe *Parser.RegExp
    }
}

public impl NameMatcher
{
    // Prepares a query for repeated matching; fails when a regular expression is invalid.
    //
    // `expression` can reuse a compiled regular expression owned by the caller. The caller keeps it
    // alive and unchanged until the matcher is no longer used, and compiles it with the same case
    // behavior selected by `options`.
    func create(query: string, options: NameMatchOptions = {}, expression: maybe *Parser.RegExp = null)->NameMatcher fail
        where result from expression
    {
        var result: #returntype
        result.query   = query
        result.options = options
        if options.regularExpression
        {
            if expression
            {
                result.borrowedExpression = expression
            }
            else
            {
                try result.expression.compile(query, ignoreCase: not options.matchCase)
            }
        }

        return result
    }

    // Returns whether the query has at least one non-empty match in `candidate`.
    mtd isMatch(candidate: string)->bool
        where .borrowedExpression keeps candidate
        where .expression keeps candidate
        where ends .expression
        where ends .borrowedExpression
    {
        if .query.isEmpty()
        {
            return false
        }

        if .options.regularExpression
        {
            let expression = .expressionForUse()
            for span in expression.findAll(candidate) where .acceptsRegexSpan(candidate, span.start, span.end)
            {
                return true
            }

            return false
        }

        return .nextLiteralMatch(candidate, 0).found
    }

    // Appends each non-overlapping, non-empty match as a byte range in `candidate`.
    mtd findAll(candidate: string)->Array!{NameSpan}
        where .borrowedExpression keeps candidate
        where .expression keeps candidate
        where ends .expression
        where ends .borrowedExpression
    {
        var result: #returntype
        if .query.isEmpty()
        {
            return result
        }

        if .options.regularExpression
        {
            let expression = .expressionForUse()
            for span in expression.findAll(candidate) where .acceptsRegexSpan(candidate, span.start, span.end)
            {
                result.add(NameSpan{span.start, span.end - span.start})
            }

            return result
        }

        var start = 0_u64
        for
        {
            let match = .nextLiteralMatch(candidate, start)
            if not match.found
            {
                return result
            }

            result.add(NameSpan{match.index, match.length})
            start = match.index + match.length
        }
    }
}

private impl NameMatcher
{
    // Returns the first literal match at or after `start` that every option accepts.
    mtd const nextLiteralMatch(candidate: string, start: u64)->struct { found: bool, index: u64, length: u64 }
    {
        let comparison = .options.matchCase ? Utf8.ComparisonType.Latin1 : .options.comparisonType
        if .options.mode == .Exact
        {
            let isEqual = start == 0 and Utf8.compare(candidate, .query.toString(), comparison) == 0
            return {isEqual, 0, candidate.count}
        }

        var from = start
        while from < candidate.count
        {
            let match = Utf8.indexOfMatch(candidate, .query.toString(), from, comparison)
            if not match.found or (.options.mode == .StartsWith and match.index)
            {
                break
            }

            if not .options.wholeWord or isNameWordBoundary(candidate, match.index, match.index + match.length)
            {
                return {true, match.index, match.length}
            }

            // The rejected match may overlap an accepted one, so only its first rune is skipped.
            let {eat} = Utf8.decodeRune(candidate[match.index to])
            from = match.index + eat
        }

        return {false, 0, 0}
    }

    mtd const acceptsRegexSpan(candidate: string, start, end: u64)->bool
    {
        if end <= start or (.options.mode == .StartsWith and start != 0)
        {
            return false
        }

        if .options.mode == .Exact and (start != 0 or end != candidate.count)
        {
            return false
        }

        return not .options.wholeWord or isNameWordBoundary(candidate, start, end)
    }

    mtd expressionForUse()->*Parser.RegExp
    {
        if .borrowedExpression
        {
            return .borrowedExpression
        }

        return ref .expression
    }
}

// Orders names ordinally or naturally, with case-insensitive natural ordering by default.
//
// For a domain-specific order, compare the consumer's typed keys first and use this operation as
// a textual tie-breaker. This keeps dates, sizes and other typed values out of name heuristics.
func compareNames(left, right: [..] const u8, options: NameOrderOptions = {})->s32
{
    if options.compare
    {
        return options.compare(left, right)
    }

    if options.natural
    {
        return Latin1.compareNatural(left, right, ignoreCase: not options.matchCase)
    }

    return Utf8.compare(left, right, options.matchCase ? .Latin1 : .Latin1NoCase)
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

private func isNameWordBoundary(text: string, start, end: u64)->bool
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
