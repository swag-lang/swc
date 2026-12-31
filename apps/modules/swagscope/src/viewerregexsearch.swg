#global #[Swag.StrictSafety]
#global internal

using Core

enum ViewerRegexSearchStatus
{
    Complete
    InvalidPattern
    PatternLimit
    WorkLimit
    Cancelled
}

func viewerRegexSearchError(status: ViewerRegexSearchStatus)->maybe string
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

// Shares one work budget across names or rows searched on the window thread. Each answer
// excludes empty spans and holds only the coordinates of the next accepted occurrence.
struct ViewerRegexSearch
{
    status:     ViewerRegexSearchStatus
    expression: Parser.RegExp
    budget:     Parser.RegExpSearchBudget
    wholeWord:  bool
}

impl ViewerRegexSearch
{
    private const PatternByteLimit = 512_u64
    private const ExpansionLimit   = 16 * 1024_u64
    private const MatchWorkLimit   = 256 * 1024_u64
    private const MatchStackLimit  = 8 * 1024_u64

    mtd prepare(query: string, options: Viewer.SearchOptions)
        where ends .expression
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

    mtd nextMatch(source: string, start = 0_u64)->struct {found: bool, span: Parser.Span}
        where .expression keeps source
        where ends .expression
    {
        var result: #returntype
        var offset = start
        while offset < source.count
        {
            let found = .expression.find(source, offset, ref .budget)
            switch found.status
            {
            case .NoMatch:
                return result

            case .Cancelled:
                .status = .Cancelled
                return result

            case .Exhausted:
                .status = .WorkLimit
                return result

            case .Match:
                break
            }

            let span = found.span
            offset = span.end
            if span.start == span.end
            {
                offset += Math.max(Utf8.decodeRune(source[offset to]).eat, 1)
            }
            else if not .wholeWord or Viewer.isWholeWordMatch(source, span.start, span.end - span.start)
            {
                return {found: true, span: span}
            }
        }

        return result
    }
}
