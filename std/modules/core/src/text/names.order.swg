#global #[Swag.StrictSafety]
#global public
#global namespace Text

using Swag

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
