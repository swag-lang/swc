#global #[Swag.StrictSafety]
#global public

using Core

// States how much a diagnostic matters.
enum DiagnosticSeverity: u8
{
    Error       // The source is wrong and the compilation fails
    Warning     // The source is accepted, and is likely not what was meant
    Note        // Points at another place that explains the error
    Help        // Suggests a change
}

// Reports one fact about a source, at a byte range of its text.
//
// Notes and helps directly follow the error or the warning they belong to.
struct Diagnostic
{
    public id:       DiagnosticId                // Which message this is
    public severity: DiagnosticSeverity          // How much it matters
    public start:    u32                         // Byte offset of the range
    public length:   u32                         // Byte length of the range
    public message:  String                      // Complete English text, with its suggestion after `; [help] `
    public labels:   Array!{DiagnosticLabel}     // Other places that explain the message, in the order to show them
    public edits:    Array!{DiagnosticEdit}      // Changes of the source that correct the message
    public isBare:   bool                        // Explains the error before it as a whole, so that its range says nothing
    public origin:   DiagnosticOrigin            // For a note, where its range is when its error is in another source
    private breaks:  Array!{u32}                 // Offset in `message` of each `;` that ends a part of it
}

// Explains another place of the source of a [[Compiler.Diagnostic]].
struct DiagnosticLabel
{
    public start:  u32        // Byte offset of the range
    public length: u32        // Byte length of the range
    public text:   String     // What the range is
}

// Holds the place of a note whose error is in another source, which it does not need to be read.
struct DiagnosticOrigin
{
    public path:  String     // Name of the source, or nothing when it is the one of the error
    public line:  u32        // Line of the range, from one
    public first: u32        // Byte offset of the range in this line
    public text:  String     // This line
}

// Holds a change of the source that corrects a [[Compiler.Diagnostic]].
struct DiagnosticEdit
{
    public start:  u32        // Byte offset of the text to replace
    public length: u32        // Byte length of the text to replace
    public text:   String     // Text that replaces the source range
}

// Holds one sentence of a [[Compiler.Diagnostic]], as a tool shows it on its own line.
struct DiagnosticPart
{
    public severity: DiagnosticSeverity     // What the sentence is
    public text:     string     // The sentence, without the mark of its severity
}

// Fills one placeholder of a message template.
struct DiagnosticArgument
{
    public name:  string     // Placeholder name, braces excluded
    public value: string     // Text to insert
}

// Collects the diagnostics of a compilation, in the order they were found.
struct DiagnosticList
{
    public items:      Array!{Diagnostic}     // Every diagnostic
    public errorCount: u32     // Number of errors in `items`
}

impl Diagnostic
{
    // Returns the number of sentences of the message, at least one.
    mtd const partCount()->u64 => .breaks.count + 1

    // Returns one sentence of the message.
    //
    // The first one has the severity of the diagnostic. The next ones are helps, or notes.
    mtd const part(index: u64)->DiagnosticPart
    {
        let first = index ? cast(u64, .breaks[index - 1]) + 1 : 0
        let last  = index < .breaks.count ? cast(u64, .breaks[index]) : .message.count
        let text  = Latin1.trim(.message[first until last])
        let bytes = cast([..] const u8, text)
        const Help = "[help]"
        const Note = "[note]"
        if Utf8.startsWith(bytes, Help)
        {
            return {.Help, Latin1.trim(text[Help.count until text.count])}
        }

        if Utf8.startsWith(bytes, Note)
        {
            return {.Note, Latin1.trim(text[Note.count until text.count])}
        }

        return {index ? DiagnosticSeverity.Note : .severity, text}
    }

    // Writes the message from its template.
    private mtd format(template: string, args: [..] const DiagnosticArgument)
    {
        var from = 0_u64
        var isQuoted:    bool
        var first, last: u64
        while findPlaceholder(template, from, ref first, ref last)
        {
            .appendTemplate(template, from, first, ref isQuoted)
            let value = findArgument(template[first + 1 until last], args)
            .message.append(value orelse template[first to last])
            from = last + 1
        }

        .appendTemplate(template, from, template.count, ref isQuoted)
    }

    // Appends a piece of a template, and records the sentences that end in it.
    //
    // Only the text of the template can end one: a quoted `;`, or one of an argument, is plain text.
    private mtd appendTemplate(template: string, from, last: u64, isQuoted: *bool)
    {
        let base = .message.count
        var i    = from
        while i < last
        {
            let c = template[i]
            if c == '\\' and deref isQuoted
            {
                i += 1
            }
            else if c == '\''
            {
                deref isQuoted = not deref isQuoted and not isSuffixQuote(template, i)
            }
            else if c == ';' and not deref isQuoted
            {
                .breaks.add(cast(u32, base + i - from))
            }

            i += 1
        }

        .message.append(template[from until last])
    }
}

impl DiagnosticList
{
    // Returns whether an error was reported.
    mtd const hasErrors()->bool => .errorCount != 0

    // Forgets every diagnostic and keeps the storage.
    mtd clear()
        where ends .items
    {
        .items.clear()
        .errorCount = 0
    }

    // Adds the message `id` over `length` bytes from `start`.
    //
    // An identifier can have several templates. The first one whose placeholders all have an
    // argument is used.
    mtd report(id: DiagnosticId, start, length: u32, args: [..] const DiagnosticArgument)
        where ends .items
    {
        let template = findTemplate(id, args)
        var item     = Diagnostic{id: id, severity: template.severity, start: start, length: length}
        item.format(template.text, args)
        if item.severity == .Error
        {
            .errorCount += 1
        }

        .items.add(#move item)
    }

    // Tells that the last message, a note, is in `file` rather than in the source of its error.
    mtd placeLast(file: *const SourceFile)
        where ends .items
    {
        let item       = .items.backPtr()
        let text       = file.text()
        let last       = Math.min(cast(u64, item.start), text.count)
        var line, from = 0_u64
        for i in last where text[i] == '\n'
        {
            line += 1
            from = i + 1
        }

        var end = from
        while end < text.count and text[end] != '\r' and text[end] != '\n'
        {
            end += 1
        }

        item.origin.path  = file.path
        item.origin.line  = cast(u32, line + 1)
        item.origin.first = cast(u32, last - from)
        item.origin.text  = text[from until end]
    }

    // Adds a message that has no placeholder.
    mtd report(id: DiagnosticId, start, length: u32)
        where ends .items
    {
        let none: [1] DiagnosticArgument = [{"", ""}]
        .report(id, start, length, none)
    }

    // Adds a place to the last message.
    mtd label(start, length: u32, text: string)
        where ends .items
    {
        .items.backPtr().labels.add(DiagnosticLabel{start, length, text})
    }

    // Adds a place to the last message that is not a note.
    mtd labelError(start, length: u32, text: string)
        where ends .items
    {
        for ref item in .items.toSlice().reversed() where item.severity != .Note
        {
            item.labels.add(DiagnosticLabel{start, length, text})
            break
        }
    }

    // Adds a change that corrects the last message: `text` replaces `length` bytes from its start.
    mtd edit(length: u32, text: string)
        where ends .items
    {
        let item = .items.backPtr()
        item.edits.add(DiagnosticEdit{item.start, length, text})
    }

    // Makes an error of the last message, a warning.
    mtd promoteLast()
    {
        .items.backPtr().severity = .Error
        .errorCount += 1
    }

    // Turns the last message, a note, into a place of the message before it.
    mtd foldLast()
        where ends .items
    {
        let note = .items.popBack()
        .label(note.start, note.length, note.message)
    }
}

impl DiagnosticId
{
    // Returns the stable textual name of the message, such as `parser_err_expected_token`.
    mtd name()->string
    {
        for ref template in DiagnosticTemplates where template.id == me
        {
            return template.name
        }

        return ""
    }
}

private func findArgument(name: string, args: [..] const DiagnosticArgument)->maybe string
{
    for ref arg in args where arg.name == name
    {
        return arg.value
    }

    return null
}

// Finds the next `{name}` from `from`, as the offsets of its two braces.
private func findPlaceholder(text: string, from: u64, first, last: *u64)->bool
{
    for i in from until text.count where text[i] == '{'
    {
        for j in i + 1 until text.count
        {
            let c = text[j]
            if c == '}' and j > i + 1
            {
                deref first = i
                deref last  = j
                return true
            }

            // A brace that quotes source text is not a placeholder.
            if c != '-' and (c < 'a' or c > 'z')
            {
                break
            }
        }
    }

    return false
}

private func acceptsArguments(text: string, args: [..] const DiagnosticArgument)->bool
{
    var from = 0_u64
    var first, last: u64
    while findPlaceholder(text, from, ref first, ref last)
    {
        if findArgument(text[first + 1 until last], args) == null
        {
            return false
        }

        from = last + 1
    }

    return true
}

private func findTemplate(id: DiagnosticId, args: [..] const DiagnosticArgument)->*const DiagnosticTemplate
{
    var fallback: maybe *const DiagnosticTemplate
    for ref template in DiagnosticTemplates where template.id == id
    {
        if acceptsArguments(template.text, args)
        {
            return template
        }

        fallback = template
    }

    return unwrap fallback
}

// Returns whether `args` fill every placeholder of a template of the message.
internal func fillsMessage(id: DiagnosticId, args: [..] const DiagnosticArgument)->bool => acceptsArguments(findTemplate(id, args).text, args)

// Returns the first placeholder of a template that stays in the text of a message, or nothing.
//
// Braces that quote a source hold something else, unless it uses the same name.
internal func openPlaceholder(text: string)->string
{
    var from = 0_u64
    var first, last: u64
    while findPlaceholder(text, from, ref first, ref last)
    {
        let name = text[first to last]
        for ref template in DiagnosticTemplates where Utf8.contains(cast([..] const u8, template.text), name)
        {
            return name
        }

        from = last + 1
    }

    return ""
}

// Returns whether the quote at `index` starts the suffix of a literal, as in `10'u32`.
private func isSuffixQuote(text: string, index: u64)->bool
{
    if index == 0 or index + 1 >= text.count
    {
        return false
    }

    let before = text[index - 1]
    let after  = text[index + 1]
    if not Latin1.isLetter(after) and after != '_'
    {
        return false
    }

    return Latin1.isLetterOrDigit(before) or Slice.contains(cast([..] const u8, "_'\")]}"), before)
}
