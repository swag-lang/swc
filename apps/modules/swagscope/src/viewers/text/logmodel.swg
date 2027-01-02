#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.PlainText

using Core

// Time of an event whose record states no complete date and time of day.
const NoLogTime = Swag.U64.Max

// The severity a log prefix spells without guessing from its message.
enum LogSeverity: u8
{
    Unknown
    Trace
    Debug
    Info
    Warning
    Error
    Fatal
}

// The severities listed, counted and navigated together.
enum LogGroup
{
    All
    Errors     // Error and fatal records.
    Warnings
    Information
    Details        // Debug and trace records.
    Unlabelled     // Records recognized by their time alone.
}

// Every group in the order the event list offers them.
const LogGroups: [6] LogGroup = [.All, .Errors, .Warnings, .Information, .Details, .Unlabelled]

// How a record states its date. Dates without a year cannot be ordered among complete dates.
enum LogCalendar: u8
{
    None
    Dated
    Yearless
}

// What the start of one line says of the record it opens. Offsets count bytes in that line.
struct LogPrefix
{
    severity:      LogSeverity
    calendar:      LogCalendar
    severityStart: u64
    severityEnd:   u64
    messageStart:  u64
    messageEnd:    u64     // End of the message in its line.
    date:          Time.DateTime     // Meaningful when `calendar` names a kind of date. A yearless date has no year.
    timestamped:   bool     // Whether the line opens with a date, even one without a time of day.
}

impl LogPrefix
{
    mtd const isRecognized()->bool => .timestamped or .severity != .Unknown

    // Reads a date, a severity, or both, from the start of a line or from the top-level fields of
    // a JSON record that holds the line. A record keeps `calendar` at `None` when its date has no
    // time of day or does not exist, so nothing downstream has to invent a position in time.
    func parse(line: string)->LogPrefix
    {
        var result: #returntype
        result.messageEnd = line.count
        if line.count and line[0] == '{'
        {
            result.parseRecord(line)
            return result
        }

        var at = result.parseAlert(line)
        if not at
        {
            at = result.parseTimestamp(line)
            result.timestamped = at != 0
            result.parseSeverity(line, at)
        }

        result.messageStart = Math.max(at, result.severityEnd)
        while result.messageStart < line.count and isSeparator(line, result.messageStart)
        {
            result.messageStart += 1
        }

        return result
    }
}

private
{
    func isLetter(value: u8)->bool => (value >= 'A' and value <= 'Z') or (value >= 'a' and value <= 'z')

    // A hyphen separates fields only before a space: the sign of a number belongs to the message.
    func isSeparator(line: string, at: u64)->bool
    {
        switch line[at]
        {
        case ' ', '\t', ']', ':', '|': return true
        case '-': return at + 1 < line.count and line[at + 1] == ' '
        default:  return false
        }
    }

    // Whether `line` has the digits and marks of `shape` at `at`, where `0` stands for any digit.
    func hasShape(line: string, at: u64, shape: string)->bool
    {
        if at + shape.count > line.count
        {
            return false
        }

        for mark, index in shape
        {
            let value = line[at + index]
            if mark == '0' ? not Latin1.isDigit(value) : value != mark
            {
                return false
            }
        }

        return true
    }

    func readNumber(line: string, at, count: u64)->u16
    {
        var value: u16
        for index in count
        {
            value = value * 10 + cast(u16, line[at + index] - '0'_u8)
        }

        return value
    }

    // The levels Bunyan and Pino write as numbers.
    func numericSeverityOf(token: string)->LogSeverity
    {
        switch token
        {
        case "10":  return .Trace
        case "20":  return .Debug
        case "30":  return .Info
        case "40":  return .Warning
        case "50":  return .Error
        case "60":  return .Fatal
        default:    return .Unknown
        }
    }

    func severityOf(token: string)->LogSeverity
    {
        const LongestName = 8_u64
        if token.count > LongestName
        {
            return .Unknown
        }

        let name = String.toLower(token)
        switch name.toString()
        {
        case "trace", "verbose": return .Trace
        case "debug":            return .Debug
        case "info", "notice":   return .Info
        case "warn", "warning":  return .Warning
        case "error", "err":     return .Error
        case "fatal", "critical", "crit", "panic": return .Fatal
        default:                 return .Unknown
        }
    }
}

// Where the value of a JSON member stands in its line, quotes excluded.
private struct LogField
{
    start, end: u64
    text:       bool     // Whether the value is a string.
    found:      bool
}

private impl LogPrefix
{
    // Reads the level, time and message members of a one-line JSON record, such as those of
    // Bunyan, Pino and structured loggers. The members are read up to where the line stops being
    // well formed, so the truncated heading of a long record still gives the fields it holds.
    // Values keep their source spelling, escape sequences included.
    mtd parseRecord(line: string)
    {
        func skipSpaces(line: string, start: u64)->u64
        {
            var at = start
            while at < line.count and (line[at] == ' ' or line[at] == '\t')
            {
                at += 1
            }

            return at
        }

        // Returns the closing quote of the string opened at `quote`, or the end of the line.
        func closingQuote(line: string, quote: u64)->u64
        {
            var at = quote + 1
            while at < line.count and line[at] != '"'
            {
                at += line[at] == '\\' ? 2_u64 : 1_u64
            }

            return Math.min(at, line.count)
        }

        var level, time, message: LogField
        var at = skipSpaces(line, 1)
        while at < line.count and line[at] == '"'
        {
            let keyEnd = closingQuote(line, at)
            if keyEnd == line.count
            {
                break
            }

            let key = line[at + 1 until keyEnd]
            at = skipSpaces(line, keyEnd + 1)
            if at >= line.count or line[at] != ':'
            {
                break
            }

            at = skipSpaces(line, at + 1)
            if at >= line.count
            {
                break
            }

            var value = LogField{start: at, found: true}
            if line[at] == '"'
            {
                let end = closingQuote(line, at)
                value = {start: at + 1, end: end, text: true, found: true}
                at    = Math.min(end + 1, line.count)
            }
            else
            {
                var depth = 0_u64
                while at < line.count and (depth or (line[at] != ',' and line[at] != '}'))
                {
                    if line[at] == '"'
                    {
                        at = closingQuote(line, at)
                    }
                    else if line[at] == '{' or line[at] == '['
                    {
                        depth += 1
                    }
                    else if (line[at] == '}' or line[at] == ']') and depth
                    {
                        depth -= 1
                    }

                    at = Math.min(at + 1, line.count)
                }

                value.end = at
            }

            switch key
            {
            case "level", "severity", "lvl", "log.level": if not level.found { level = value }
            case "time", "timestamp", "ts", "@timestamp": if not time.found { time = value }
            case "msg", "message":                        if not message.found { message = value }
            }

            at = skipSpaces(line, at)
            if at >= line.count or line[at] != ','
            {
                break
            }

            at = skipSpaces(line, at + 1)
        }

        if level.found
        {
            let word = line[level.start until level.end]
            .severity = level.text ? severityOf(word) : numericSeverityOf(word)
            if .severity != .Unknown
            {
                .severityStart = level.start
                .severityEnd   = level.end
            }
        }

        if time.found
        {
            let word = line[time.start until time.end]
            .timestamped = time.text ? .parseTimestamp(word) != 0 : .readEpoch(word)
        }

        if message.found and message.text
        {
            .messageStart = message.start
            .messageEnd   = message.end
        }
    }

    // Reads a numeric time since 1970, in seconds or, from thirteen digits, in milliseconds.
    mtd readEpoch(word: string)->bool
    {
        const MillisecondDigits = 13_u64     // Seconds reach this width in the year 33658.
        var whole = 0_u64
        while whole < word.count and Latin1.isDigit(word[whole])
        {
            whole += 1
        }

        if not whole or whole > MillisecondDigits + 1 or (whole != word.count and word[whole] != '.')
        {
            return false
        }

        var milliseconds = catch StrConv.toU64(word[until whole]) orelse 0
        if whole < MillisecondDigits
        {
            milliseconds *= 1000
        }

        let origin = Time.Timestamp.fromDateTime({year: 1970, month: 1, day: 1}).ticks
        .date = Time.Timestamp.fromTicks(origin + milliseconds * Time.TicksPerMillisecond).toDateTime()
        .calendar = .Dated
        return true
    }

    // Reads `HH:MM:SS` with `separator` between its numbers and returns its end, or zero.
    mtd parseClock(line: string, start: u64, separator: u8)->u64
    {
        if not hasShape(line, start, separator == ':' ? "00:00:00" : "00.00.00")
        {
            return 0
        }

        .date.hour   = readNumber(line, start, 2)
        .date.minute = readNumber(line, start + 3, 2)
        .date.second = readNumber(line, start + 6, 2)

        var at = start + 8
        if at + 1 < line.count and
           (line[at] == '.' or line[at] == ',') and
           Latin1.isDigit(line[at + 1])
        {
            at += 1
            var unit = 100_u16
            while at < line.count and Latin1.isDigit(line[at])
            {
                .date.millisecond += cast(u16, line[at] - '0'_u8) * unit
                unit /= 10
                at   += 1
            }
        }

        return at
    }

    mtd readDate(line: string, at: u64)
    {
        .date.year  = readNumber(line, at, 4)
        .date.month = readNumber(line, at + 5, 2)
        .date.day   = readNumber(line, at + 8, 2)
    }

    // Dates are recognized only at the start of a line, or inside one opening bracket, and only
    // when their complete shape is present. Returns the end of the date, or zero.
    //
    // A zone offset stays outside the timestamp: times are placed as they are written.
    mtd parseTimestamp(line: string)->u64
    {
        let start = line.count and line[0] == '[' ? 1_u64 : 0_u64
        if hasShape(line, start, "0000-00-00")
        {
            .readDate(line, start)
            var at = start + 10
            if at < line.count and (line[at] == 'T' or line[at] == ' ')
            {
                at = .parseClock(line, at + 1, ':')
                if not at
                {
                    return 0
                }

                if at < line.count and (line[at] == 'Z' or line[at] == 'z')
                {
                    at += 1
                }

                if .date.isValid()
                {
                    .calendar = .Dated
                }
            }

            return at
        }

        return .parseSyslogTimestamp(line, start)
    }

    // The month, day and time that open a syslog line, for example `Nov 23 08:15:30`.
    mtd parseSyslogTimestamp(line: string, start: u64)->u64
    {
        const Months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        if start + 4 > line.count or line[start + 3] != ' ' or not isLetter(line[start])
        {
            return 0
        }

        for month, index in Months where Utf8.startsWith(line[start to], month, .Latin1NoCase)
        {
            .date.month = cast(u16, index + 1)
        }

        if not .date.month
        {
            return 0
        }

        var at = start + 4
        while at < line.count and line[at] == ' '
        {
            at += 1
        }

        let digits = hasShape(line, at, "00 ") ? 2_u64 : hasShape(line, at, "0 ") ? 1_u64 : 0_u64
        if not digits
        {
            return 0
        }

        .date.day = readNumber(line, at, digits)
        at        = .parseClock(line, at + digits + 1, ':')
        if at
        {
            .calendar = .Yearless
        }

        return at
    }

    // Reads the severity that follows a timestamp or opens the line.
    //
    // A numeric prefix that is not a known timestamp is skipped, as is a bracketed thread name
    // after a timestamp. The word found there names a severity only when it is one exactly.
    mtd parseSeverity(line: string, timestampEnd: u64)
    {
        // The letters of a time are part of it only after a digit, so that `TRACE` stays whole.
        func isNumericPrefix(line: string, at: u64)->bool
        {
            switch line[at]
            {
            case '-', ':', '.', ',', '+', ' ', '/': return true
            case 'T', 'Z': return at != 0 and Latin1.isDigit(line[at - 1])
            default:       return Latin1.isDigit(line[at])
            }
        }

        func skipMarks(line: string, start: u64)->u64
        {
            var at = start
            while at < line.count and (line[at] == '[' or line[at] == '-' or isSeparator(line, at))
            {
                at += 1
            }

            return at
        }

        var at = timestampEnd
        while at < line.count and (line[at] == '[' or line[at] == ' ' or line[at] == '\t')
        {
            at += 1
        }

        if at < line.count and Latin1.isDigit(line[at])
        {
            while at < line.count and isNumericPrefix(line, at)
            {
                at += 1
            }
        }

        const ThreadNames = 2
        for _ in ThreadNames
        {
            at = skipMarks(line, at)
            var end = at
            while end < line.count and isLetter(line[end])
            {
                end += 1
            }

            let delimited = end == line.count or
                            line[end] == ':' or
                            line[end] == ']' or
                            line[end] == ' ' or
                            line[end] == '\t' or
                            line[end] == '|'
            if end > at and delimited
            {
                .severity = severityOf(line[at until end])
                if .severity != .Unknown
                {
                    .severityStart = at
                    .severityEnd   = end
                    return
                }
            }

            if not timestampEnd or not at or line[at - 1] != '['
            {
                return
            }

            // A thread name may hold spaces and digits, so its closing bracket ends it.
            while at < line.count and line[at] != ']'
            {
                at += 1
            }
        }
    }

    // Reads a Blue Gene record: an alert tag, seconds since 1970, a date, a location, the full
    // timestamp, the location again, then the kind, the component and the severity of the record.
    mtd parseAlert(line: string)->u64
    {
        // These records also name their severity with two words that prose uses freely.
        func alertSeverityOf(token: string)->LogSeverity
        {
            return token == "SEVERE" or token == "FAILURE" ? LogSeverity.Error : severityOf(token)
        }

        const DateField      = 2
        const TimestampField = 4
        const SeverityField  = 8

        var at = 0_u64
        while at < line.count and line[at] != ' '
        {
            at += 1
        }

        if not hasShape(line, at, " 0000000000 0000.00.00 ")
        {
            return 0
        }

        at += 12
        for field in DateField to SeverityField
        {
            var end = at
            while end < line.count and line[end] != ' '
            {
                end += 1
            }

            if field == TimestampField
            {
                if not hasShape(line, at, "0000-00-00-00.00.00.")
                {
                    return 0
                }

                .readDate(line, at)
                discard .parseClock(line, at + 11, '.')
                .calendar = .date.isValid() ? .Dated : .None
            }
            else if field == SeverityField
            {
                .timestamped   = true
                .severity      = alertSeverityOf(line[at until end])
                .severityStart = at
                .severityEnd   = end
                return end
            }

            if end == line.count
            {
                break
            }

            at = end + 1
        }

        deref me = {}
        return 0
    }
}

// One recognized record and its exact byte range in the file.
struct LogEvent
{
    startOffset: u64
    line:        u64     // One-based line of its first byte.
    time:        u64     // Milliseconds since year 1 as written, or [[NoLogTime]].
    length:      u32     // Bytes up to the end of its last continuation line.
    heading:     u16     // Bytes of its first line worth showing or highlighting.
    severity:    LogSeverity
}

impl LogEvent
{
    mtd const endOffset()->u64 => .startOffset + .length

    mtd const isIn(group: LogGroup)->bool
    {
        switch group
        {
        case .All:         return true
        case .Errors:      return .severity == .Error or .severity == .Fatal
        case .Warnings:    return .severity == .Warning
        case .Information: return .severity == .Info
        case .Details:     return .severity == .Debug or .severity == .Trace
        case .Unlabelled:  return .severity == .Unknown
        }
    }

    mtd extendTo(endOffset: u64)
    {
        .length = cast(u32, Math.min(endOffset - .startOffset, Swag.U32.Max))
    }
}

// Where a scan of a log stands between two slices of its bytes.
struct LogCursor
{
    offset:   u64             // First byte the next slice starts at.
    line:     u64 = 1         // One-based number of the line at `offset`.
    open:     bool            // Whether a continuation line would still belong to the last event.
    midLine:  bool            // Whether `offset` stands inside a line longer than a slice.
    calendar: LogCalendar     // Calendar of the first placed event; events of the other one stay unplaced.
    month:    u16             // Latest month of a yearless log, which shows when its year changes.
    year:     u16 = 2000      // Nominal year of a yearless log. A leap year keeps 29 February valid.
}

// What one slice of a log adds to its index.
struct LogSlice
{
    events:       Array!{LogEvent}
    cursor:       LogCursor
    continuedEnd: u64      // New end of the event before this slice, or zero.
    limited:      bool     // Whether the slice stopped at the event limit.
}

impl LogSlice
{
    // Bytes of the first line of an event kept for its row and its highlight.
    const HeadingLimit = 256_u64

    // Groups the complete lines of `text`, which starts at `cursor`, into events.
    //
    // Only a strong date or severity prefix opens an event; indented and stack-trace lines stay
    // attached to it, and any other line ends it. Unless `last`, a trailing partial line is left
    // to the next slice, except one that fills the whole slice: its head is enough to classify it.
    func scan(cursor: LogCursor, text: string, last: bool, eventLimit = Swag.U64.Max)->LogSlice
    {
        var result: #returntype
        result.cursor = cursor

        var at = 0_u64
        while at < text.count
        {
            let lineEnd  = Math.min(Utf8.indexOf(text, "\n", at), text.count)
            let complete = lineEnd < text.count
            if at and not complete and not last
            {
                break
            }

            let contentEnd = lineEnd > at and text[lineEnd - 1] == '\r' ? lineEnd - 1 : lineEnd
            if result.cursor.midLine
            {
                if result.cursor.open
                {
                    result.extendLast(cursor.offset + contentEnd)
                }
            }
            else if not result.addLine(cursor.offset + at, text[at until contentEnd], eventLimit)
            {
                result.limited = true
                break
            }

            at = complete ? lineEnd + 1 : lineEnd
            result.cursor.midLine = not complete and not last
            if complete
            {
                result.cursor.line += 1
            }
        }

        result.cursor.offset = cursor.offset + at
        return result
    }

    // Classifies one line, and returns false when it opens an event past the limit.
    private mtd addLine(offset: u64, line: string, eventLimit: u64)->bool
    {
        func isContinuation(line: string)->bool
        {
            const Openings = ["at ", "caused by:", "suppressed:", "traceback ", "... "]
            if not line.count
            {
                return false
            }

            if line[0] == ' ' or line[0] == '\t'
            {
                return true
            }

            for opening in Openings
            {
                if Utf8.startsWith(line, opening, .Latin1NoCase)
                {
                    return true
                }
            }

            return false
        }

        let prefix = LogPrefix.parse(line)
        if not prefix.isRecognized()
        {
            if .cursor.open and isContinuation(line)
            {
                .extendLast(offset + line.count)
            }
            else
            {
                .cursor.open = false
            }

            return true
        }

        if .events.count >= eventLimit
        {
            return false
        }

        var heading = Math.min(line.count, HeadingLimit)
        while heading and heading < line.count and line[heading] & 0xC0 == 0x80
        {
            heading -= 1
        }

        .cursor.open = true
        .events.add({startOffset: offset, line: .cursor.line, time: .cursor.place(prefix),
                     length: cast(u32, Math.min(line.count, Swag.U32.Max)), heading: cast(u16, heading),
                     severity: prefix.severity})
        return true
    }

    private mtd extendLast(endOffset: u64)
    {
        if .events.isEmpty()
        {
            .continuedEnd = endOffset
        }
        else
        {
            .events.backPtr().extendTo(endOffset)
        }
    }
}

impl LogCursor
{
    // Returns the time of a record on the calendar of this log, or [[NoLogTime]].
    //
    // A log that never states a year runs on nominal years: a month that falls back by more than
    // half a year starts the next one, and a late record of the previous one goes back to it.
    mtd place(prefix: LogPrefix)->u64
    {
        const HalfYear = 6
        if prefix.calendar == .None
        {
            return NoLogTime
        }

        if .calendar == .None
        {
            .calendar = prefix.calendar
        }

        if prefix.calendar != .calendar
        {
            return NoLogTime
        }

        var date = prefix.date
        if .calendar == .Yearless
        {
            date.year = .year
            if .month and date.month + HalfYear < .month
            {
                date.year += 1
            }
            else if .month and date.month > .month + HalfYear
            {
                date.year -= 1
            }

            if date.isValid() and date.year >= .year
            {
                .year  = date.year
                .month = date.month
            }
        }

        return logTime(date)
    }
}

// Returns the milliseconds from year 1 to `date`, or [[NoLogTime]] when it does not exist.
func logTime(date: Time.DateTime)->u64
{
    return date.isValid() ? Time.Timestamp.fromDateTime(date).ticks / Time.TicksPerMillisecond : NoLogTime
}

// The recognized events of a log, in source order, as far as its scan has gone.
struct LogIndex
{
    events:  Array!{LogEvent}
    cursor:  LogCursor
    limited: bool     // Whether the scan ended at the event limit.
}

impl LogIndex
{
    mtd append(slice: *const LogSlice)
        where ends .events
    {
        if slice.continuedEnd and not .events.isEmpty()
        {
            .events.backPtr().extendTo(slice.continuedEnd)
        }

        .events.add(slice.events.toSlice())
        .cursor  = slice.cursor
        .limited = slice.limited
    }

    // Returns the index of the last event that starts at or before `offset`, or `U64.Max`.
    mtd const lastStartingAt(offset: u64)->u64
    {
        var low  = 0_u64
        var high = .events.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .events[middle].startOffset <= offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low ? low - 1 : Swag.U64.Max
    }

    // Steps past the event at `offset` to the nearest one of `group`, in source order.
    mtd const eventInDirection(offset: u64, forward: bool, group: LogGroup)->maybe *const LogEvent
    {
        let current = .lastStartingAt(offset)
        if forward
        {
            let first = current == Swag.U64.Max ? 0_u64 : current + 1
            for index in first until .events.count where .events[index].isIn(group)
            {
                return ref .events[index]
            }

            return null
        }

        if current == Swag.U64.Max
        {
            return null
        }

        for index in 0 to current
        {
            let event = ref .events[current - index]
            if event.endOffset() < offset and event.isIn(group)
            {
                return event
            }
        }

        return null
    }
}
