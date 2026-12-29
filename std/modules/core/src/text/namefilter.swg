#global public
#global namespace Text

using Swag

// One word, quoted phrase or wildcard pattern of a [[Core.Text.NameFilter]].
struct NameTerm
{
    public readonly
    {
        text:     String     // Term without its exclusion mark and surrounding quotes.
        group:    u32        // Zero-based group; terms in the same group are alternatives.
        excluded: bool       // Whether a match rejects the candidate.
        quoted:   bool       // Whether quotes made every character literal.
        wildcard: bool       // Whether `*` and `?` describe the whole candidate.
    }

    private
    {
        matcher:   NameMatcher
        matchCase: bool
    }
}

// A prepared list filter whose words can match in any order.
//
// Every group of terms has to accept a candidate. A query uses this syntax:
//
// | Syntax | Meaning |
// |---|---|
// | `bistro .glb` | Contains both terms, in any order |
// | `bistro .glb\|.gltf` | Contains `bistro` and either extension |
// | `bistro !night` | Contains `bistro` but not `night` |
// | `"red chair"` | Contains the exact phrase, spaces included |
// | `*.glb`, `chair?.png` | Matches the whole name, when wildcards are enabled |
//
// An unfinished quote extends to the end of the query. An empty filter accepts every candidate.
// Use [[Core.Text.NameMatcher]] when spaces and punctuation have to stay literal, as in a document search.
//
// ```swag
// using Core
//
// let filter = try Text.NameFilter.create("bistro .glb|.gltf !night")
// Swag.assert(filter.isMatch("Bistro_Exterior.glb"))
// Swag.assert(not filter.isMatch("Bistro_Night.glb"))
// ```
struct NameFilter
{
    public readonly terms: Array!{NameTerm}     // Prepared terms, ordered by group.
}

impl NameTerm
{
    // Prepares one term from its literal text or wildcard pattern.
    //
    // With `wildcards`, `*` stands for any text and `?` for one character. A term containing either
    // has to describe the whole candidate and ignores the matching mode and word boundaries.
    func create(text: string, options: NameMatchOptions = {}, wildcards = false)->NameTerm fail
    {
        var result: #returntype
        result.text      = text
        result.matcher   = try NameMatcher.create(text, options)
        result.matchCase = options.matchCase
        result.wildcard  = wildcards and
                           not options.regularExpression and
                           (Utf8.contains(text, '*'_rune) or Utf8.contains(text, '?'_rune))
        return result
    }

    // Returns whether the term occurs in `candidate`, regardless of [[Core.Text.NameTerm.excluded]].
    mtd isMatch(candidate: string)->bool
        where .matcher keeps candidate
        where .matcher.borrowedExpression keeps candidate
        where ends .matcher
        where ends .matcher.borrowedExpression
    {
        return .wildcard ? .matchesPattern(candidate) : .matcher.isMatch(candidate)
    }

    // Appends the ranges matched in `candidate`. A matching wildcard pattern covers the whole candidate.
    mtd appendMatches(candidate: string, spans: *Array!{NameSpan})
        where .matcher keeps candidate
        where .matcher.borrowedExpression keeps candidate
        where ends .matcher
        where ends .matcher.borrowedExpression
        where ends spans
    {
        if not .wildcard
        {
            spans.add(.matcher.findAll(candidate).toSlice())
        }
        else if candidate.count and .matchesPattern(candidate)
        {
            spans.add(NameSpan{0, candidate.count})
        }
    }
}

private impl NameTerm
{
    mtd accepts(candidates: [..] const string)->bool
    {
        for candidate in candidates where .isMatch(candidate)
        {
            return not .excluded
        }

        return .excluded
    }

    // Follows the pattern, returning to the last `*` after a mismatch to let it cover one more rune.
    mtd const matchesPattern(candidate: string)->bool
    {
        let pattern        = .text.toString()
        var at:        u64
        var from:      u64
        var starAt:    u64
        var afterStar: u64 = Swag.U64.Max
        while at < candidate.count
        {
            if from < pattern.count
            {
                let wanted = Utf8.decodeRune(pattern[from to])
                if wanted.c == '*'
                {
                    from      += wanted.eat
                    afterStar = from
                    starAt    = at
                    continue
                }

                let current = Utf8.decodeRune(candidate[at to])
                if wanted.c == '?' or
                   wanted.c == current.c or
                   (not .matchCase and Unicode.toLower(wanted.c) == Unicode.toLower(current.c))
                {
                    from += wanted.eat
                    at   += current.eat
                    continue
                }
            }

            if afterStar == Swag.U64.Max
            {
                return false
            }

            starAt += Utf8.decodeRune(candidate[starAt to]).eat
            at     = starAt
            from   = afterStar
        }

        while from < pattern.count and pattern[from] == '*'
        {
            from += 1
        }

        return from == pattern.count
    }
}

impl NameFilter
{
    // Prepares `query`; fails when a regular expression is invalid.
    //
    // `options` apply to each term. A regular expression is one term, without filter syntax.
    // Enable `wildcards` for file names, where `*` and `?` cannot be meant literally.
    func create(query: string, options: NameMatchOptions = {}, wildcards = false)->NameFilter fail
    {
        var result: #returntype
        if options.regularExpression
        {
            if query.count
            {
                result.terms.add(try NameTerm.create(query, options))
            }

            return result
        }

        var at:          u64
        var group:       u32
        var alternative: bool
        while at < query.count
        {
            let first = Utf8.decodeRune(query[at to])
            if first.c == '|' or Unicode.isSpace(first.c)
            {
                alternative = alternative or first.c == '|'
                at += first.eat
                continue
            }

            // A mark standing alone is ordinary text.
            var excluded = false
            if first.c == '!' and at + 1 < query.count
            {
                let next = Utf8.decodeRune(query[at + 1 to]).c
                excluded = next != '|' and not Unicode.isSpace(next)
                if excluded
                {
                    at += 1
                }
            }

            let quoted = query[at] == '"'
            if quoted
            {
                at += 1
            }

            let start = at
            while at < query.count
            {
                let current = Utf8.decodeRune(query[at to])
                if quoted ? current.c == '"' : current.c == '|' or Unicode.isSpace(current.c)
                {
                    break
                }

                at += current.eat
            }

            let text = query[start until at]
            if quoted and at < query.count
            {
                at += 1
            }

            if not text.count
            {
                continue
            }

            if not result.terms.isEmpty() and not alternative
            {
                group += 1
            }

            var term = try NameTerm.create(text, options, wildcards and not quoted)
            term.group    = group
            term.excluded = excluded
            term.quoted   = quoted
            result.terms.add(#move term)
            alternative = false
        }

        return result
    }

    // Returns whether the filter has no term and therefore accepts every candidate.
    mtd const isEmpty()->bool => .terms.isEmpty()

    // Returns whether `candidate` satisfies every group.
    mtd isMatch(candidate: string)->bool
        where .terms keeps candidate
        where ends .terms
        where ends any Parser.RegExp => .isMatch([candidate])

    // Returns whether several texts describing one item satisfy every group together.
    //
    // Different texts can answer different terms. An excluded term rejects the item when any text contains it.
    mtd isMatch(candidates: [..] const string)->bool
        where .terms keeps candidates
        where ends .terms
        where ends any Parser.RegExp
        where .terms apart from candidates
    {
        var at: u64
        while at < .terms.count
        {
            let group    = .terms[at].group
            var accepted = false
            while at < .terms.count and .terms[at].group == group
            {
                accepted = accepted or .terms[at].accepts(candidates)
                at       += 1
            }

            if not accepted
            {
                return false
            }
        }

        return true
    }

    // Returns the ordered, non-overlapping ranges of `candidate` matched by terms that are not excluded.
    //
    // The ranges describe each term independently of whether the whole filter accepts `candidate`.
    mtd findAll(candidate: string)->Array!{NameSpan}
        where .terms keeps candidate
        where ends .terms
        where ends any Parser.RegExp
    {
        var found: Array!{NameSpan}
        for ref term in .terms where not term.excluded
        {
            term.appendMatches(candidate, ref found)
        }

        return mergeSpans(ref found)
    }
}

// Returns `spans` in order, joining those that overlap or touch. The input is sorted in place.
func mergeSpans(spans: *Array!{NameSpan})->Array!{NameSpan}
{
    spans.sort(func(a, b) => a.start <=> b.start)
    var result: #returntype
    for span in deref spans
    {
        if not result.isEmpty()
        {
            let last = result.backPtr()
            let end  = last.start + last.length
            if span.start <= end
            {
                last.length = Math.max(end, span.start + span.length) - last.start
                continue
            }
        }

        result.add(span)
    }

    return result
}
