#global #[Swag.StrictSafety]
#global public
#global namespace Driver

using Core

// Receives the text of the driver, one or several whole lines at a time.
alias Output = func||(text: string)

// Tells how a stage or a command ended.
enum Outcome: u8
{
    Ok
    Warning
    Error
}

// Writes what a command reports, one plain ASCII record per line.
//
// It writes the records of `swc`. A record that starts in the first column can be followed
// by indented lines, which belong to it:
//
// ```text
// <path>:<line>:<column>-<end>: error[<id>]: <message>
//     <source line of the range>
//     <line>:<column>-<end>: <other place>
// help: <message>
// <stage> <outcome>: <part>, <part>
// ```
//
// Only one thread at a time can use a writer. The functions that make the text of a record are apart, so
// that several threads can prepare their records and one of them write them in order.
struct RecordWriter
{
    public
    {
        output:       Output          // Receives the records
        root:         String          // Absolute directory that the shown paths are relative to, or nothing to show them whole
        isSilent:     bool            // Leave out the lines of the stages
        hasDurations: bool = true     // End the lines of the stages with the time they took
        errorCount:   u32             // Number of errors written
        warningCount: u32             // Number of warnings written
        textCount:    u32             // Number of texts written that do not end a stage
    }
}

impl RecordWriter
{
    // Writes every diagnostic of a source.
    mtd diagnostics(file: *SourceFile, list: *const DiagnosticList)
        where ends file
    {
        var text: String
        var first = 0_u64
        while first < list.items.count
        {
            let next = nextDiagnostic(list, first)
            appendDiagnostic(ref text, .root, file, list.items[first until next])
            .errorCount   += list.items[first].severity == .Error ? 1 : 0
            .warningCount += list.items[first].severity == .Warning ? 1 : 0
            first         = next
        }

        .write(text)
    }

    // Writes an error that concerns no source.
    //
    // `note` gives more facts and `help` what the reader can do; both can be left out.
    mtd error(id, message: string, note = "", help = "")
    {
        var text: String
        text.appendFormat("error[%]: ", id)
        appendAscii(ref text, message)
        text.append("\n")
        for line, i in [note, help] where line.count
        {
            text.append(i ? "help: " : "note: ")
            appendAscii(ref text, line)
            text.append("\n")
        }

        .errorCount += 1
        .write(text)
    }

    // Writes the line that ends a stage. An empty part is left out.
    mtd stage(name: string, outcome: Outcome, parts: [..] const string, elapsed: u64)
    {
        if .isSilent
        {
            return
        }

        var text: String
        text.appendFormat("% %", name, outcomeName(outcome))
        var separator = ": "
        for part in parts where part.count
        {
            text.append(separator)
            appendAscii(ref text, part)
            separator = ", "
        }

        if .hasDurations
        {
            text.append(separator)
            text.append(durationText(elapsed))
        }

        text.append("\n")
        .output(text)
    }

    // Writes text that is already a sequence of whole lines.
    mtd write(text: string)
    {
        if text.count
        {
            .textCount += 1
            .output(text)
        }
    }
}

// Returns the index that follows the diagnostic at `first`, its notes and its helps.
func nextDiagnostic(list: *const DiagnosticList, first: u64)->u64
{
    var next = first + 1
    while next < list.items.count and list.items[next].severity > .Warning
    {
        next += 1
    }

    return next
}

// Returns whether a note only tells what an operand of its error is, which a line under the error says as well.
private func marksOperand(item: *const Diagnostic)->bool
{
    switch item.id
    {
    case .SemaNoteOperandHasType, .SemaNotePointerOperandHasType, .SemaNoteZeroDivisorHere,
         .SemaNoteNegativeShiftAmountHere, .SemaNoteLargeShiftAmountHere:
        return item.origin.path.isEmpty()

    default: return false
    }
}

private func appendLabel(text: *String, file: *SourceFile, start, length: u32, value: string)
    where ends text.buffer
    where ends file
{
    text.append("    ")
    appendRange(text, file, start, length)
    text.append(value.count ? ": " : "")
    appendAscii(text, value)
    text.append("\n")
}

// Appends one diagnostic, with the notes that follow it, as the records that show it.
//
// Appending may reallocate `text`'s buffer and invalidates views into it.
// The notes come before the helps, so that what explains an error stays next to it.
func appendDiagnostic(text: *String, root: string, file: *SourceFile, items: [..] const Diagnostic)
    where ends text.buffer
    where ends file
{
    let path = String.from(displayPath(root, file.path))
    var helps: String
    for ref item, k in items
    {
        if k != 0 and marksOperand(item)
        {
            continue
        }

        let isAway = not item.origin.path.isEmpty()
        for i in item.partCount()
        {
            let part = item.part(i)
            if not part.text.count
            {
                continue
            }

            let target = part.severity == .Help ? ref helps : text

            // A note or a help applies to the place of its error, unless it has another one.
            let isSame = item.start == items[0].start and
                         (part.severity == .Help or item.length == items[0].length) and
                         not isAway
            if i != 0 or item.isBare or k != 0 and isSame
            {
                target.append(part.severity == .Help ? "help: " : "note: ")
                appendAscii(target, part.text)
                target.append("\n")
                continue
            }

            var line: SourceFile
            if isAway
            {
                line = SourceFile.fromText(item.origin.path, item.origin.text)
                let first = columnOf(ref line, 0, item.origin.first)
                let last  = columnOf(ref line, 0, Math.min(item.origin.first + item.length, cast(u32, line.count())))
                appendAscii(target, displayPath(root, item.origin.path))
                target.appendFormat(":%:%-%", item.origin.line, first, last)
            }
            else
            {
                appendRange(target, file, item.start, item.length, path.toString())
            }

            switch part.severity
            {
            case .Error:   target.appendFormat(": error[%]: ", item.id.name())
            case .Warning: target.appendFormat(": warning[%]: ", item.id.name())
            case .Note:    target.append(": note: ")
            case .Help:    target.append(": help: ")
            }

            appendAscii(target, part.text)
            target.append("\n")
            if isAway
            {
                appendExcerpt(target, ref line, item.origin.first)
                continue
            }

            appendExcerpt(target, file, item.start)
            for label in item.labels
            {
                appendLabel(target, file, label.start, label.length, label.text)
            }

            for ref other in items[1 until (k == 0 ? items.count : 1)] where marksOperand(other)
            {
                appendLabel(target, file, other.start, other.length, other.message)
            }
        }
    }

    text.append(String.from(helps.toString()))
    for ref item in items
    {
        for ref edit in item.edits
        {
            appendEdit(text, path, file, edit)
        }
    }
}

// Appends a change that a tool can apply, while the file still has the digest it names.
private func appendEdit(text: *String, path: string, file: *SourceFile, edit: *const DiagnosticEdit)
    where ends text.buffer
    where ends file
{
    let digest = digestOf(cast([..] const u8, file.text()))
    appendRange(text, file, edit.start, edit.length, path)
    text.appendFormat(": edit: replace bytes %-% of source % with '", edit.start, edit.start + edit.length, digest)
    appendAscii(text, edit.text)
    text.append("'\n")
}

// Appends an error of the driver about a place of a source.
//
// Appending may reallocate `text`'s buffer and invalidates views into it.
func appendError(text: *String, root: string, file: *SourceFile, start, length: u32, id, message: string)
    where ends text.buffer
    where ends file
{
    let path = String.from(displayPath(root, file.path))
    appendRange(text, file, start, length, path.toString())
    text.appendFormat(": error[%]: ", id)
    appendAscii(text, message)
    text.append("\n")
    appendExcerpt(text, file, start)
}

// Appends the place of a range of a source, as `path:line:column-end`.
//
// Appending may reallocate `text`'s buffer and invalidates views into it.
// A column counts characters from one, and a tab reaches the next multiple of four. `end` is the column that
// follows the range, or its first line when it holds several.
func appendRange(text: *String, file: *SourceFile, start, length: u32, path: string = "")
    where ends text.buffer
    where ends file
{
    let place = file.locationOf(start)
    let line  = start - (place.column - 1)
    let first = columnOf(file, line, start)
    let end   = columnOf(file, line, start + length)

    appendAscii(text, path)
    text.appendFormat(path.count ? ":%:%-%" : "%:%-%", place.line, first, end)
}

// Appends text with each byte that is not printable ASCII as `\xNN`.
//
// Appending may reallocate `text`'s buffer and invalidates views into it.
func appendAscii(text: *String, value: string)
    where ends text.buffer
{
    const Digits = "0123456789ABCDEF"
    var from = 0_u64
    for c, i in value where c < ' ' or c > '~'
    {
        text.append(value[from until i])
        text.append("\\x")
        text.append(Digits[c >> 4])
        text.append(Digits[c & 15])
        from = i + 1
    }

    text.append(value[from until value.count])
}

// Returns a path as the records show it: relative to a root when it is inside, else unchanged.
alias displayPath = Compiler.displayPath

// Returns a number with its unit, as in `1 file` and `3 files`.
func countText(value: u64, unit: string)->String
{
    return Format.toString(value == 1 ? "% %" : "% %s", value, unit)
}

// Returns a duration in microseconds as the lines of the stages show it.
func durationText(microseconds: u64)->String
{
    if microseconds < 1000
    {
        return Format.toString("% us", microseconds)
    }

    if microseconds < 1_000_000
    {
        return Format.toString("% ms", microseconds / 1000)
    }

    let seconds = microseconds / 1_000_000
    if seconds < 60
    {
        return Format.toString("% s % ms", seconds, microseconds / 1000 % 1000)
    }

    return Format.toString("% min % s", seconds / 60, seconds % 60)
}

// Appends one field of a titled group, as `  label: value`.
//
// Appending may reallocate `text`'s buffer and invalidates views into it.
func appendField(text: *String, label, value: string)
    where ends text.buffer
{
    text.append("  ")
    appendAscii(text, label)
    text.append(": ")
    appendAscii(text, value)
    text.append("\n")
}

private func outcomeName(outcome: Outcome)->string
{
    switch outcome
    {
    case .Ok:      return "ok"
    case .Warning: return "warning"
    case .Error:   return "error"
    }
}

private func columnOf(file: *const SourceFile, lineStart, offset: u32)->u32
{
    const TabSize = 4_u32
    var column = 1_u32
    let line   = file.slice(lineStart, offset - lineStart)
    var i      = 0_u64
    while i < line.count
    {
        if line[i] < 0x80
        {
            // The end of a line takes no column.
            if line[i] == '\r' or line[i] == '\n'
            {
                break
            }

            column = line[i] == '\t' ? (column - 1) / TabSize * TabSize + TabSize + 1 : column + 1
            i      += 1
        }
        else
        {
            column += 1
            i      += Utf8.decodeRune(cast([..] const u8, line[i to])).eat
        }
    }

    return column
}

// Appends the line that holds an offset, without its indentation and with blanks for its tabs, or the part of a long line around it.
private func appendExcerpt(text: *String, file: *SourceFile, offset: u32)
    where ends text.buffer
    where ends file.lineStarts
{
    const MaxBytes = 200_u64

    let place = file.locationOf(offset)
    let start = cast(u64, offset - (place.column - 1))
    let whole = file.text()
    var stop  = start
    while stop < whole.count and whole[stop] != '\n' and whole[stop] != '\r'
    {
        stop += 1
    }

    var first = start
    while first < stop and isBlankByte(whole[first])
    {
        first += 1
    }

    if first == stop
    {
        return
    }

    var end = stop
    while isBlankByte(whole[end - 1])
    {
        end -= 1
    }

    // The window holds the range even when it starts far on the line, and cuts no character.
    var from = first
    if end - first > MaxBytes
    {
        if offset > first + MaxBytes / 3
        {
            from = Math.min(offset - MaxBytes / 3, end - MaxBytes)
        }

        while from < end and (whole[from] & 0xC0) == 0x80
        {
            from += 1
        }
    }

    var last = Math.min(from + MaxBytes, end)
    while last < end and (whole[last] & 0xC0) == 0x80
    {
        last -= 1
    }

    text.append("    ")
    text.append(from > first ? "... " : "")
    var at = from
    for i in last - from where whole[from + i] == '\t'
    {
        let column = columnOf(file, cast(u32, start), cast(u32, from + i))
        appendAscii(text, whole[at until from + i])
        for _ in columnOf(file, cast(u32, start), cast(u32, from + i + 1)) - column
        {
            text.append(" ")
        }

        at = from + i + 1
    }

    appendAscii(text, whole[at until last])
    text.append(last < end ? " ..." : "")
    text.append("\n")
}
