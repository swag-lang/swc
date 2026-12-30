#global internal
#global namespace Text
#global #[Swag.StrictSafety]

using Swag

// Matches an entire name against a pattern. After a mismatch, the last star can cover one more rune.
func matchesNamePattern(pattern, candidate: string, matchCase: bool)->bool
{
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
               (not matchCase and Unicode.toLower(wanted.c) == Unicode.toLower(current.c))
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
