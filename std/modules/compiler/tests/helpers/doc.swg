#global internal

using Core

// Holds the sources of a module and what the documentation is made from.
#[Swag.NoCopy]
struct DocSample
{
    texts:   Array!{*SourceFile}           // Sources, owned
    units:   Array!{*SyntaxUnit}           // Their trees, owned
    own:     Array!{Doc.Source}            // Those of the module
    runtime: Array!{Doc.Source}            // Those of the runtime it imports
    imports: Array!{Doc.Import}            // The runtime, when it has sources
    input:   Doc.Input = {sources: []}     // What the pages are made from
    options: Doc.Options                   // How the pages look
}

impl DocSample
{
    mtd opDrop()
    {
        for text in .texts
        {
            Memory.delete(text)
        }

        for unit in .units
        {
            Memory.delete(unit)
        }
    }

    // Adds a source of the module.
    mtd add(path, text: string)
    {
        let source = .read(path, text)
        .own.add(source)
        .input.sources = .own.toSlice()
    }

    // Adds a source of the runtime that the module imports.
    mtd addRuntime(text: string)
    {
        let source = .read("runtime.swg", text)
        .runtime.add(source)
        .imports.clear()
        .imports.add({name: "Swag", sources: .runtime.toSlice()})
        .input.imports = .imports.toSlice()
    }

    // Returns the page of the API of the module.
    mtd makePage()->String
    {
        let model = Doc.makeModel(ref .input)
        var page  = Doc.makeApiPage(ref model, ref .input, ref .options)
        return #move page.html
    }

    private mtd read(path, text: string)->Doc.Source
    {
        let source = Memory.new!{SourceFile}()
        let unit   = Memory.new!{SyntaxUnit}()
        deref source = SourceFile.fromText(path, text)
        unit.parse(source, {allowReserved: true})
        .texts.add(source)
        .units.add(unit)
        return {source, unit}
    }
}

// Requires `text` to hold `part`.
func requirePart(text, part: string, loc = #callerlocation)
{
    if not Utf8.contains(text, part)
    {
        Swag.require(false, Format.toString("missing:\n%\nin:\n%", part, text), loc)
    }
}

// Requires `text` not to hold `part`.
func requireNoPart(text, part: string, loc = #callerlocation)
{
    if Utf8.contains(text, part)
    {
        Swag.require(false, Format.toString("unexpected:\n%\nin:\n%", part, text), loc)
    }
}

// Requires `text` to hold each part after the one before it.
func requireOrder(text: string, parts: [..] const string, loc = #callerlocation)
{
    var at = 0_u64
    for part in parts
    {
        let found = Slice.findSubslice(cast([..] const u8, text)[at to], cast([..] const u8, part))
        Swag.require(found != Swag.U64.Max, Format.toString("missing or misplaced: %", part), loc)
        at += found + part.count
    }
}

// Returns how many times `text` holds `part`.
func countParts(text, part: string)->u32
{
    var rest  = cast([..] const u8, text)
    var count = 0_u32
    while true
    {
        let at = Slice.findSubslice(rest, cast([..] const u8, part))
        if at == Swag.U64.Max
        {
            return count
        }

        count += 1
        rest  = rest[at + part.count to]
    }
}

// Returns the text of `text` between two parts.
func partBetween(text, first, last: string, loc = #callerlocation)->String
{
    let bytes = cast([..] const u8, text)
    let start = Slice.findSubslice(bytes, cast([..] const u8, first))
    Swag.require(start != Swag.U64.Max, first, loc)
    let length = Slice.findSubslice(bytes[start to], cast([..] const u8, last))
    Swag.require(length != Swag.U64.Max, last, loc)
    return String.from(cast(string, bytes[start until start + length]))
}
