#global #[Swag.StrictSafety]
#global internal

using Core

enum ExplorerFilterComparison { Equal, Less, LessEqual, Greater, GreaterEqual }

// The name fragment and file facts parsed from one Explorer filter field.
struct ExplorerFilterCriteria
{
    name:                   String
    facts:                  Array!{String}     // The criteria other than the name, each as it was written.
    extensions:             Array!{String}
    valid:                  bool = true
    hasSizeLower:           bool
    sizeLower:              u64
    sizeLowerInclusive:     bool
    hasSizeUpper:           bool
    sizeUpper:              u64
    sizeUpperInclusive:     bool
    hasModifiedLower:       bool
    modifiedLower:          Time.DateTime
    modifiedLowerInclusive: bool
    hasModifiedUpper:       bool
    modifiedUpper:          Time.DateTime
    modifiedUpperInclusive: bool
    hasModifiedDay:         bool
    modifiedDay:            Time.DateTime
}

impl ExplorerFilterCriteria
{
    // Reports whether the query asks for something only a file has.
    mtd const hasFileFacts()->bool => .extensions.count != 0 or
                                      .hasSizeLower or
                                      .hasSizeUpper or
                                      .hasModifiedLower or
                                      .hasModifiedUpper or
                                      .hasModifiedDay

    mtd matches(entry: *const ExplorerEntry)->bool
    {
        // Keep folders visible so file-fact filters do not block navigation.
        if entry.directory
        {
            return true
        }

        if .extensions.count
        {
            let extension        = entryExtension(entry.name) orelse ""
            var matchesExtension = false
            for candidate in .extensions where Utf8.compare(extension, deref candidate, .Latin1NoCase) == 0
            {
                matchesExtension = true
                break
            }

            if not matchesExtension
            {
                return false
            }
        }

        if .hasSizeLower and
           (entry.size < .sizeLower or entry.size == .sizeLower and not .sizeLowerInclusive)
        {
            return false
        }

        if .hasSizeUpper and
           (entry.size > .sizeUpper or entry.size == .sizeUpper and not .sizeUpperInclusive)
        {
            return false
        }

        if (.hasModifiedLower or .hasModifiedUpper or .hasModifiedDay) and not entry.when.isValid()
        {
            return false
        }

        if .hasModifiedDay and
           (entry.when.year != .modifiedDay.year or
            entry.when.month != .modifiedDay.month or
            entry.when.day != .modifiedDay.day)
        {
            return false
        }

        if .hasModifiedLower and
           (entry.when < .modifiedLower or entry.when == .modifiedLower and not .modifiedLowerInclusive)
        {
            return false
        }

        if .hasModifiedUpper and
           (entry.when > .modifiedUpper or entry.when == .modifiedUpper and not .modifiedUpperInclusive)
        {
            return false
        }

        return true
    }

    private mtd addSize(comparison: ExplorerFilterComparison, value: u64)
    {
        switch comparison
        {
        case .Equal:
            .setSizeLower(value, inclusive: true)
            .setSizeUpper(value, inclusive: true)

        case .Greater:
            .setSizeLower(value, inclusive: false)

        case .GreaterEqual:
            .setSizeLower(value, inclusive: true)

        case .Less:
            .setSizeUpper(value, inclusive: false)

        case .LessEqual:
            .setSizeUpper(value, inclusive: true)
        }
    }

    private mtd setSizeLower(value: u64, inclusive: bool)
    {
        if not .hasSizeLower or value > .sizeLower or value == .sizeLower and not inclusive
        {
            .hasSizeLower       = true
            .sizeLower          = value
            .sizeLowerInclusive = inclusive
        }
    }

    private mtd setSizeUpper(value: u64, inclusive: bool)
    {
        if not .hasSizeUpper or value < .sizeUpper or value == .sizeUpper and not inclusive
        {
            .hasSizeUpper       = true
            .sizeUpper          = value
            .sizeUpperInclusive = inclusive
        }
    }

    private mtd addModified(comparison: ExplorerFilterComparison, value: Time.DateTime)
    {
        switch comparison
        {
        case .Equal:
            .hasModifiedDay = true
            .modifiedDay    = value

        case .Greater:
            .setModifiedLower(value, inclusive: false)

        case .GreaterEqual:
            .setModifiedLower(value, inclusive: true)

        case .Less:
            .setModifiedUpper(value, inclusive: false)

        case .LessEqual:
            .setModifiedUpper(value, inclusive: true)
        }
    }

    private mtd setModifiedLower(value: Time.DateTime, inclusive: bool)
    {
        if not .hasModifiedLower or value > .modifiedLower or value == .modifiedLower and not inclusive
        {
            .hasModifiedLower       = true
            .modifiedLower          = value
            .modifiedLowerInclusive = inclusive
        }
    }

    private mtd setModifiedUpper(value: Time.DateTime, inclusive: bool)
    {
        if not .hasModifiedUpper or value < .modifiedUpper or value == .modifiedUpper and not inclusive
        {
            .hasModifiedUpper       = true
            .modifiedUpper          = value
            .modifiedUpperInclusive = inclusive
        }
    }
}

// Parses size and modification comparisons such as `>=4MB` or `<2025-01-01`.
private func explorerFilterComparison(value: string)->struct {comparison: ExplorerFilterComparison, operand: string}
{
    if Utf8.startsWith(value, ">=")
    {
        return {.GreaterEqual, value[2 to]}
    }

    if Utf8.startsWith(value, "<=")
    {
        return {.LessEqual, value[2 to]}
    }

    if Utf8.startsWith(value, ">")
    {
        return {.Greater, value[1 to]}
    }

    if Utf8.startsWith(value, "<")
    {
        return {.Less, value[1 to]}
    }

    if Utf8.startsWith(value, "=")
    {
        return {.Equal, value[1 to]}
    }

    return {.Equal, value}
}

private func explorerFilterSize(value: string)->struct {valid: bool, value: u64}
{
    var digits = 0_u64
    while digits < value.count and Latin1.isDigit(value[digits])
    {
        digits += 1
    }

    if not digits
    {
        return {false, 0}
    }

    let parsed = catch StrConv.parseU64(value[until digits]) { return {false, 0} }
    if parsed.eat != digits or parsed.ovf
    {
        return {false, 0}
    }

    let suffix = String.toUpper(value[digits to])
    var factor = 1_u64
    switch suffix.toString()
    {
    case "", "B":          break
    case "K", "KB", "KIB": factor = 1024_u64
    case "M", "MB", "MIB": factor = 1024_u64 * 1024
    case "G", "GB", "GIB": factor = 1024_u64 * 1024 * 1024
    case "T", "TB", "TIB": factor = 1024_u64 * 1024 * 1024 * 1024
    default:               return {false, 0}
    }

    if parsed.value > Swag.U64.Max / factor
    {
        return {false, 0}
    }

    return {true, parsed.value * factor}
}

// Reads criteria from space-separated tokens and leaves the rest as a name query.
func parseExplorerFilterCriteria(query: string)->ExplorerFilterCriteria
{
    var result: ExplorerFilterCriteria
    let tokens       = Tokenize.split(query, ' '_u8)
    var hasDirective = false
    for token in tokens where
        Utf8.startsWith(token, "ext:", .Latin1NoCase) or
        Utf8.startsWith(token, "size:", .Latin1NoCase) or
        Utf8.startsWith(token, "modified:", .Latin1NoCase)
    {
        hasDirective = true
        break
    }

    if not hasDirective
    {
        result.name = String.from(query)
        return result
    }

    for token in tokens
    {
        var colon = token.count
        for character, index in token where character == ':'
        {
            colon = index
            break
        }

        if colon == token.count
        {
            appendExplorerName(ref result.name, token)
            continue
        }

        let key   = token[until colon]
        let value = token[colon + 1 to]
        if Utf8.compare(key, "ext", .Latin1NoCase) == 0
        {
            result.facts.add(String.from(token))
            if not value.count
            {
                result.valid = false
                continue
            }

            for extension in Tokenize.split(value, ','_u8)
            {
                let normalized = extension[0] == '.' ? extension[1 to] : extension
                if not normalized.count
                {
                    result.valid = false
                    continue
                }

                result.extensions.add(String.from(Format.toString(".%", normalized)))
            }

            continue
        }

        if Utf8.compare(key, "size", .Latin1NoCase) == 0
        {
            result.facts.add(String.from(token))
            let comparison = explorerFilterComparison(value)
            if not comparison.operand.count
            {
                result.valid = false
                continue
            }

            let size = explorerFilterSize(comparison.operand)
            if not size.valid
            {
                result.valid = false
                continue
            }

            result.addSize(comparison.comparison, size.value)
            continue
        }

        if Utf8.compare(key, "modified", .Latin1NoCase) == 0
        {
            result.facts.add(String.from(token))
            let comparison = explorerFilterComparison(value)
            if not comparison.operand.count
            {
                result.valid = false
                continue
            }

            let parsed = catch Time.DateTime.parse(comparison.operand) { result.valid = false
                continue }
            if parsed.eat != comparison.operand.count or not parsed.value.isValid()
            {
                result.valid = false
                continue
            }

            result.addModified(comparison.comparison, parsed.value)
            continue
        }

        appendExplorerName(ref result.name, token)
    }

    return result
}

// Returns `query` without one of its criteria, which is its name or one of its facts as written.
// The query comes back whole when it does not hold `criterion`.
func explorerQueryWithout(query, criterion: string)->String
{
    let criteria = parseExplorerFilterCriteria(query)
    var result: String
    var removed  = criteria.name.toString() == criterion
    if not removed
    {
        result = criteria.name
    }

    for ref fact in criteria.facts
    {
        if not removed and fact.toString() == criterion
        {
            removed = true
            continue
        }

        appendExplorerName(ref result, fact.toString())
    }

    if not removed
    {
        return String.from(query)
    }

    return result
}

private func appendExplorerName(name: *String, token: string)
{
    if (deref name).count
    {
        deref name += " "
    }

    deref name += token
}
