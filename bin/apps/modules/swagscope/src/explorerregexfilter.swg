#global internal

using Core

enum ExplorerRegexStatus
{
    Complete
    InvalidPattern
    PatternLimit
    WorkLimit
    Cancelled
}

func explorerRegexError(status: ExplorerRegexStatus)->maybe string
{
    let texts = appStrings()
    switch status
    {
    case .InvalidPattern: return texts.ui_SearchInvalidRegularExpression
    case .PatternLimit:   return texts.ui_SearchRegexPatternLimit
    case .WorkLimit:      return texts.ui_SearchRegexWorkLimit
    case .Cancelled:      return texts.ui_SearchStopped
    default:              return null
    }
}

// Shares the work budget across filenames and stops at the first qualifying match in each name.
// No match list or subject copy is needed to decide whether to show the row.
struct ExplorerRegexFilter
{
    status:     ExplorerRegexStatus
    expression: Parser.RegExp
    budget:     Parser.RegExpSearchBudget
    wholeWord:  bool
}

impl ExplorerRegexFilter
{
    private const PatternByteLimit = 512_u64
    private const ExpansionLimit   = 16 * 1024_u64
    private const MatchWorkLimit   = 256 * 1024_u64
    private const MatchStackLimit  = 8 * 1024_u64

    mtd prepare(query: string, options: Viewer.SearchOptions)
    {
        .wholeWord = options.wholeWord
        .budget    = Parser.RegExpSearchBudget{MatchWorkLimit, MatchStackLimit}
        let limits = Parser.RegExpCompileLimits{PatternByteLimit, ExpansionLimit}
        .status = .Complete
        catch .expression.compile(query, limits, ignoreCase: not options.matchCase) as e
        {
            .status = e is Errors.OverflowError ? .PatternLimit : .InvalidPattern
        }
    }

    mtd matches(name: string)->bool
    {
        var start: u64
        while start < name.count
        {
            let found = .expression.find(name, start, ref .budget)
            switch found.status
            {
            case .NoMatch:
                return false

            case .Cancelled:
                .status = .Cancelled
                return false

            case .Exhausted:
                .status = .WorkLimit
                return false

            case .Match:
                break
            }

            let span = found.span
            start = span.end
            if span.start == span.end
            {
                start += Math.max(Utf8.decodeRune(name[start to]).eat, 1)
            }
            else if not .wholeWord or Viewer.isWholeWordMatch(name, span.start, span.end - span.start)
            {
                return true
            }
        }

        return false
    }
}
