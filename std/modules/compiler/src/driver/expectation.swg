#global #[Swag.StrictSafety]
#global public
#global namespace Driver

using Core

// Holds one message that a comment of a source under test states.
//
// The comment is the word `swc-expected`, a dash, `error`, then `{{text}}`. Its own line must raise the
// message, whose identifier or text holds `text`. The place can be changed after the word: `@+2` is two lines below, `@+1..+3` a
// range of lines, `@(+1,12)` one line below or line twelve, and `@*` anywhere. `note`, `help` and
// `warning` can replace `error`.
struct Expectation
{
    public
    {
        severity: DiagnosticSeverity     // Severity of the message
        start:    u32        // Byte offset of the comment word
        length:   u32        // Byte length of the comment word
        text:     String     // Part of the identifier or of the text of the message
        isMet:    bool       // A message has matched
        isLate:   bool       // It can only come from the program that runs
    }

    private lines: Array!{LineRange}     // Lines that the message can be on, or nothing for any of them
}

private struct LineRange
{
    first: u32
    last:  u32
}

// Holds what a source under test expects, and what it did instead.
struct ExpectationList
{
    public items: Array!{Expectation}     // Every expected message, in the order of the source
}

private const Marker = "swc-expected-"

impl ExpectationList
{
    // Reads the line comments of a source that was lexed, replacing the previous content.
    mtd read(file: *SourceFile, tokens: *const TokenList)
        where ends .items
        where ends file
    {
        .items.clear()
        let text = file.text()
        if tokens.skipped or not Utf8.contains(cast([..] const u8, text), Marker)
        {
            return
        }

        // Comments leave no token: they are between two of them.
        var from = 0_u64
        for i in tokens.items.count
        {
            let token = tokens.items[i]
            .readGap(file, from, token.start)
            from = token.start + tokens.lengthOf(cast(u32, i))
        }

        .readGap(file, from, text.count)
    }

    // Marks the expectations that a message and its notes meet, and returns whether the message itself does.
    mtd meet(file: *SourceFile, items: [..] const Diagnostic)->bool
        where ends file
    {
        var isExpected: bool
        for ref item, i in items where item.origin.path.isEmpty()
        {
            let line = file.locationOf(item.start).line
            for ref expected in .items where not expected.isMet and expected.accepts(item, line)
            {
                expected.isMet = true
                isExpected     = isExpected or i == 0
                break
            }
        }

        return isExpected
    }

    // Marks the expectations that the notes of messages of other sources meet in this one.
    mtd meetNotes(file: *SourceFile, items: [..] const Diagnostic)
    {
        for ref item in items where item.origin.path == file.path
        {
            for ref expected in .items where not expected.isMet and expected.accepts(item, item.origin.line)
            {
                expected.isMet = true
                break
            }
        }
    }

    // Returns whether a line expects a message, even one that came already.
    mtd const awaits(file: *SourceFile, item: *const Diagnostic)->bool
        where ends file
    {
        let line = file.locationOf(item.start).line
        for ref expected in .items where expected.accepts(item, line)
        {
            return true
        }

        return false
    }

    // Tells that what did not come yet and stops a program is expected from the one that runs, which this returns.
    mtd expectStops()->bool
    {
        var result: bool
        for ref item in .items where not item.isMet and item.severity == .Error
        {
            for id in [DiagnosticId.SafetyErrRuntime, .SemaErrAssertFailed, .SemaErrCompilerPanic] where Utf8.contains(cast([..] const u8, id.name()), item.text.toString())
            {
                item.isLate = true
                result      = true
            }
        }

        return result
    }

    // Returns whether a line expects a message of the analysis of the values, which comes before the program runs.
    mtd const awaitsSanity(line: u32)->bool
    {
        for ref item in .items where not item.isMet and
                                     item.isAt(line) and
                                     Utf8.contains(cast([..] const u8, item.text), "sanity_")
        {
            return true
        }

        return false
    }

    // Returns whether something is only expected from the program that runs.
    mtd const awaitsStop()->bool
    {
        for ref item in .items where item.isLate
        {
            return true
        }

        return false
    }

    // Returns whether what a program writes when it stops names a line where it is expected to.
    mtd const awaitsStopIn(text: string)->bool
    {
        for ref item in .items where item.isLate
        {
            for range in item.lines
            {
                for line in range.first to range.last
                {
                    if Utf8.contains(cast([..] const u8, text), Format.toString(":%:", line).toString())
                    {
                        return true
                    }
                }
            }
        }

        return false
    }

    // Expects again what each run of the program does.
    mtd restartStops()
    {
        for ref item in .items where item.isLate
        {
            item.isMet = false
        }
    }

    // Marks the expectation that the stop of a program meets, and returns whether there is one.
    mtd meetStop(line: u32, id: DiagnosticId, message: string)->bool
    {
        for ref item in .items where item.isLate and not item.isMet and item.isAt(line)
        {
            if Utf8.contains(cast([..] const u8, id.name()), item.text.toString()) or Utf8.contains(cast([..] const u8, message), item.text.toString())
            {
                item.isMet = true
                return true
            }
        }

        return false
    }

    private mtd readGap(file: *SourceFile, from, last: u64)
    {
        let text = file.text()
        var i    = from
        while i + 1 < last
        {
            if text[i] != '/' or text[i + 1] != '/' and text[i + 1] != '*'
            {
                i += 1
                continue
            }

            let start = i
            if text[i + 1] == '/'
            {
                while i < last and text[i] != '\n' and text[i] != '\r'
                {
                    i += 1
                }

                .readComment(file, start, text[start until i])
                continue
            }

            var depth = 0_u32
            for
            {
                if i + 1 >= last
                {
                    return
                }

                let isOpening = text[i] == '/' and text[i + 1] == '*'
                let isClosing = text[i] == '*' and text[i + 1] == '/'
                i += isOpening or isClosing ? 2 : 1
                if isOpening
                {
                    depth += 1
                }
                else if isClosing
                {
                    depth -= 1
                    if depth == 0
                    {
                        break
                    }
                }
            }
        }
    }

    // Reads the words of one comment, each followed by a place then by its texts between double braces.
    private mtd readComment(file: *SourceFile, start: u64, comment: string)
    {
        let line = file.locationOf(cast(u32, start)).line
        var at   = 0_u64
        for
        {
            let marker = Utf8.indexOf(cast([..] const u8, comment), Marker, at)
            if marker == Swag.U64.Max
            {
                break
            }

            at = marker + Marker.count
            while at < comment.count and Latin1.isLetter(comment[at])
            {
                at += 1
            }

            var expected = Expectation{start: cast(u32, start + marker), length: cast(u32, at - marker)}
            switch comment[marker + Marker.count until at]
            {
            case "error":   expected.severity = .Error
            case "note":    expected.severity = .Note
            case "help":    expected.severity = .Help
            case "warning": expected.severity = .Warning
            default:        continue
            }

            at = readLines(comment, at, line, ref expected.lines)
            for
            {
                let open  = Utf8.indexOf(cast([..] const u8, comment), "{{", at)
                let close = open == Swag.U64.Max ? open : Utf8.indexOf(cast([..] const u8, comment), "}}", open + 2)
                if close == Swag.U64.Max
                {
                    break
                }

                expected.text = Latin1.trim(comment[open + 2 until close])
                .items.add(expected)
                at = close + 2
            }
        }
    }
}

private impl Expectation
{
    mtd const accepts(item: *const Diagnostic, line: u32)->bool
    {
        let text = .text.toString()
        return .severity == item.severity and
               .isAt(line) and
               (Utf8.contains(cast([..] const u8, item.id.name()), text) or
                Utf8.contains(cast([..] const u8, item.message.toString()), text))
    }

    mtd const isAt(line: u32)->bool
    {
        for range in .lines where line >= range.first and line <= range.last
        {
            return true
        }

        return .lines.isEmpty()
    }
}

// Reads the place at `at`, gives the lines it accepts, and returns what follows it.
//
// A place that is malformed is the line of the comment.
private func readLines(comment: string, at: u64, line: u32, lines: *Array!{LineRange})->u64
{
    lines.add(LineRange{line, line})
    var next = at + 1
    if at + 1 >= comment.count or comment[at] != '@'
    {
        return at
    }

    if comment[next] == '*'
    {
        lines.clear()
        return next + 1
    }

    var first, second: u32
    if comment[next] == '('
    {
        next += 1
        var found: Array!{LineRange}
        while readLine(comment, ref next, line, ref first)
        {
            found.add(LineRange{first: first, last: first})
            while next < comment.count and (comment[next] == ' ' or comment[next] == ',')
            {
                next += 1
            }
        }

        if not found.isEmpty()
        {
            deref lines = found
        }

        while next < comment.count and comment[next] != '{'
        {
            next += 1
        }

        return next
    }

    if comment[next] != '+' and comment[next] != '-' or not readLine(comment, ref next, line, ref first)
    {
        return next
    }

    lines[0] = LineRange{first: first, last: first}
    if next + 2 < comment.count and comment[next] == '.' and comment[next + 1] == '.'
    {
        next += 2
        if readLine(comment, ref next, line, ref second)
        {
            lines[0] = LineRange{Math.min(first, second), Math.max(first, second)}
        }
    }

    return next
}

// Reads a line number, or a distance to `line` when it has a sign, which can be alone for one line.
private func readLine(comment: string, at: *u64, line: u32, result: *u32)->bool
{
    while deref at < comment.count and comment[deref at] == ' '
    {
        deref at += 1
    }

    let start = deref at
    let sign  = start < comment.count ? comment[start] : 0_u8
    if sign == '+' or sign == '-'
    {
        deref at += 1
    }

    var value = 0_s64
    let first = deref at
    while deref at < comment.count and Latin1.isDigit(comment[deref at]) and value < 1_000_000
    {
        value    = value * 10 + (comment[deref at] - '0')
        deref at += 1
    }

    let hasDigits = deref at > first
    switch sign
    {
    case '+':
        value = line + (hasDigits ? value : 1)

    case '-':
        value = line - (hasDigits ? value : 1)

    default:
        if not hasDigits
        {
            return false
        }
    }

    deref result = cast(u32, Math.max(value, 1))
    return true
}
