#global #[Swag.StrictSafety]
#global private

using Core

private alias Argument = DiagnosticArgument

// Requires the text of the message `id` once `args` fill it.
private func requireMessage(id: DiagnosticId, args: [..] const DiagnosticArgument, message: string, loc = #callerlocation)
{
    var list: DiagnosticList
    list.report(id, 0, 1, args)
    Swag.require(list.items[0].message == message, list.items[0].message.toString(), loc)
}

// The list keeps the reports in order and counts the errors only.
#test
{
    var list: DiagnosticList
    Swag.require(not list.hasErrors())

    list.report(.ParserNoteOtherDef, 3, 4)
    Swag.require(not list.hasErrors())
    Swag.require(list.items[0].severity == .Note)

    list.report(.LexErrNotUtf8, 5, 6)
    list.report(.ParserHelpEmptyArrayDim, 7, 8)
    Swag.require(list.hasErrors() and list.errorCount == 1)
    Swag.require(list.items.count == 3)
    Swag.require(list.items[1].id == .LexErrNotUtf8)
    Swag.require(list.items[1].severity == .Error)
    Swag.require(list.items[1].start == 5 and list.items[1].length == 6)
    Swag.require(list.items[2].severity == .Help)

    list.clear()
    Swag.require(list.items.isEmpty() and not list.hasErrors())
}

#test
{
    var list: DiagnosticList
    list.report(.LexErrNotUtf8, 3, 1)
    var replacement = String.from("first replacement")
    list.edit(1, replacement)
    replacement[0] = 'F'
    Swag.require(list.items[0].edits[0].text == "first replacement")
}

// Every message has a template, a unique stable name and a severity that agrees with the name.
#test
{
    for id in DiagnosticId
    {
        let name = id.name()
        Swag.require(name.count != 0)
        for other in DiagnosticId where other != id
        {
            Swag.require(other.name() != name, name)
        }
    }

    for ref template in DiagnosticTemplates
    {
        Swag.require(template.name == template.id.name(), template.name)
        Swag.require(template.text.count != 0, template.name)
        let part = template.severity == .Error ? "_err_" : template.severity == .Note ? "_note_" : template.severity == .Warning ? "_warn_" : "_help_"
        Swag.require(Utf8.contains(template.name, part), template.name)
    }

    Swag.require(DiagnosticId.LexErrNotUtf8.name() == "lex_err_not_utf8")
    Swag.require(DiagnosticId.ParserNoteMaybeParens.name() == "parser_note_maybe_parens")
}

// The template is the first one the arguments can fill.
#test
{
    const Next: [3] Argument = [{"tok", "name"}, {"next-tok-fam", "symbol"}, {"next-tok", ";"}]
    requireMessage(.LexErrTooManyCharChar, [Argument{"value", "3"}], "character literal contains 3 characters; [help] use a string literal \"...\" for multiple characters")
    requireMessage(.LexErrTooManyCharChar, [Argument{"tok", "'ab'"}], "character literal contains more than one character; [help] use a string literal \"...\" for multiple characters")
    requireMessage(.ParserErrEmptyVarDecl, Next, "expected a type annotation or initializer after declaration name 'name'; found symbol ';'; [help] add ': <type>' or '= <value>' after the declaration name")
    requireMessage(.ParserErrEmptyVarDecl, Next[0 to 0], "expected a type annotation or initializer after declaration name 'name'; [help] add ': <type>' or '= <value>' after the declaration name")
    requireMessage(.ParserErrVarStruct, [Argument{"next-tok", "x"}], "field declarations in structs and unions do not use 'var' before 'x'; [help] remove 'var' and keep the field name and type")
}

// An argument is inserted as it is, and a brace that quotes source text is not a placeholder.
#test
{
    requireMessage(.LexErrReservedIdentifier, [Argument{"tok", "{tok}"}], "identifier '{tok}' is reserved; [help] rename it without the '__' prefix, which belongs to compiler and runtime internals")
    requireMessage(.ParserErrBareScope, [Argument{"tok", "{"}], "a '{' cannot open a scope by itself; [help] write 'scope { ... }' to open a scope")
    requireMessage(.ParserErrMixedDestructuring, [Argument{"binding", "x"}], "positional tuple pattern does not accept a field name; [help] use '{field: binding}' for named destructuring")
}

// A placeholder nothing fills stays visible.
#test
{
    var list: DiagnosticList
    list.report(.ParserNoteOpening, 0, 1)
    Swag.require(list.items[0].message == "this opening delimiter needs a closing '{expect-tok}'")
}

// A note of an overload repeats the error of a candidate without the call: no text of an error keeps a placeholder.
#test
{
    for ref template in DiagnosticTemplates
    {
        var error = Semantic.KeptMessage{id: template.id}
        var from  = 0_u64
        while from < template.text.count
        {
            let start = Utf8.indexOf(cast([..] const u8, template.text), '{', from)
            let end   = start == Swag.U64.Max ? start : Utf8.indexOf(cast([..] const u8, template.text), '}', start)
            if end == Swag.U64.Max
            {
                break
            }

            error.values.add(Semantic.KeptValue{template.text[start + 1 until end], "x"})
            from = end + 1
        }

        let reason = Semantic.reasonOf(ref error, "")
        Swag.require(openPlaceholder(reason) == "", Format.toString("%: %", template.name, reason))
    }
}

// A brace of a source is not a placeholder.
#test
{
    Swag.require(openPlaceholder("unknown name '{sym}'") == "{sym}")
    Swag.require(openPlaceholder("write 'use {x} {' and { sym }") == "")
}

// The messages are plain ASCII lines.
#test
{
    for ref template in DiagnosticTemplates
    {
        for c in template.text
        {
            Swag.require(c >= ' ' and c < 0x7F, template.name)
        }
    }
}
