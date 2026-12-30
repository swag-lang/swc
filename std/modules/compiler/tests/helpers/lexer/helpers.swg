#global #[Swag.StrictSafety]
#global internal

using Core

// Holds the tokens and the diagnostics of a text, with the source they point into.
struct LexedText
{
    source: SourceFile
    unit:   SyntaxUnit
}

impl LexedText
{
    // Returns the spelling of token `index`.
    mtd const textOf(index: u64)->string
    {
        return .source.slice(.unit.tokens.items[index].start, .unit.tokens.lengthOf(cast(u32, index)))
    }

    // Returns the flags of token `index`.
    mtd const flagsOf(index: u64)->TokenFlags => .unit.tokens.items[index].flags
}

func lexText(text: string, options: LexOptions = {})->LexedText
{
    var result: LexedText
    result.source = SourceFile.fromText("test.swg", text)
    result.unit.lex(ref result.source, options)
    return result
}

// Requires `text` to split into `kinds`, end marker excluded, without any diagnostic.
func requireKinds(text: string, kinds: [..] const TokenKind, loc = #callerlocation)
{
    let lexed = lexText(text)
    let items = ref lexed.unit.tokens.items
    if lexed.unit.diagnostics.items.count
    {
        Swag.require(false, Format.toString("[[%]]: %", text, lexed.unit.diagnostics.items[0].message.toString()), loc)
    }

    Swag.require(items.count == kinds.count + 1, Format.toString("[[%]]: % tokens", text, items.count - 1), loc)
    for kind, i in kinds where items[i].kind != kind
    {
        Swag.require(false, Format.toString("[[%]]: token % is %, not %", text, i, items[i].kind, kind), loc)
    }

    Swag.require(items.back().kind == .EndOfFile, null, loc)
}

// Requires `text` to be one token of kind `kind`, without any diagnostic.
func requireToken(text: string, kind: TokenKind, loc = #callerlocation)
{
    requireKinds(text, [kind], loc)
    Swag.require(lexText(text).textOf(0) == text, text, loc)
}

// Requires `text` to report exactly one message, over `length` bytes from `start`.
func requireDiagnostic(text: string, id: DiagnosticId, start, length: u32, message: string, loc = #callerlocation)
{
    let lexed = lexText(text)
    let items = ref lexed.unit.diagnostics.items
    Swag.require(items.count == 1, Format.toString("[[%]]: % diagnostics", text, items.count), loc)

    let item = ref items[0]
    Swag.require(item.id == id, Format.toString("[[%]]: reports %", text, item.id), loc)
    Swag.require(item.severity == .Error and lexed.unit.diagnostics.errorCount == 1, text, loc)
    if item.start != start or item.length != length
    {
        Swag.require(false, Format.toString("[[%]]: range % + %", text, item.start, item.length), loc)
    }

    Swag.require(item.message == message, item.message.toString(), loc)
}

// Appends the shared end of a message to what is specific to one case.
func joined(head, shared: string)->String
{
    var result: String
    result.append(head)
    result.append(shared)
    return result
}

// Returns the source of a string literal on one line.
func quoted(body: string)->String => Format.toString("\"%\"", body)

// Returns the source of a string literal on several lines.
func tripled(body: string)->String => Format.toString("\"\"\"%\"\"\"", body)
