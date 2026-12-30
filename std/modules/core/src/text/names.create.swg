#global #[Swag.StrictSafety]
#global public
#global namespace Text

using Swag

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
}
