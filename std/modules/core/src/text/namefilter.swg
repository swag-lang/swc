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

    // Returns whether the wildcard pattern describes the whole candidate.
    mtd const matchesPattern(candidate: string)->bool => matchesNamePattern(.text.toString(), candidate, .matchCase)
}

impl NameFilter
{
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
