#global public

using Core

// States how much a diagnostic matters.
enum DiagnosticSeverity: u8
{
    Error     // The source is wrong and the compilation fails
    Note      // Points at another place that explains the error
    Help      // Suggests a change
}

// Reports one fact about a source, at a byte range of its text.
//
// Notes and helps directly follow the error they belong to.
struct Diagnostic
{
    public id:       DiagnosticId           // Which message this is
    public severity: DiagnosticSeverity     // How much it matters
    public start:    u32                    // Byte offset of the range
    public length:   u32                    // Byte length of the range
    public message:  String                 // Complete English text, with its suggestion after `; [help] `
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

impl DiagnosticList
{
    // Returns whether an error was reported.
    mtd const hasErrors()->bool => .errorCount != 0

    // Forgets every diagnostic and keeps the storage.
    mtd clear()
    {
        .items.clear()
        .errorCount = 0
    }

    // Adds the message `id` over `length` bytes from `start`.
    //
    // An identifier can have several templates. The first one whose placeholders all have an
    // argument is used.
    mtd report(id: DiagnosticId, start, length: u32, args: [..] const DiagnosticArgument)
    {
        let template = findTemplate(id, args)
        var item     = Diagnostic{id, template.severity, start, length, formatTemplate(template.text, args)}
        if item.severity == .Error
        {
            .errorCount += 1
        }

        .items.add(#move item)
    }

    // Adds a message that has no placeholder.
    mtd report(id: DiagnosticId, start, length: u32)
    {
        let none: [1] DiagnosticArgument = [{"", ""}]
        .report(id, start, length, none)
    }
}

impl DiagnosticId
{
    // Returns the stable textual name of the message, such as `parser_err_expected_token`.
    func name(me)->string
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

private func formatTemplate(text: string, args: [..] const DiagnosticArgument)->String
{
    var result:      String
    var from = 0_u64
    var first, last: u64
    while findPlaceholder(text, from, ref first, ref last)
    {
        result.append(text[from until first])
        let value = findArgument(text[first + 1 until last], args)
        result.append(value orelse text[first to last])
        from = last + 1
    }

    result.append(text[from until text.count])
    return result
}
