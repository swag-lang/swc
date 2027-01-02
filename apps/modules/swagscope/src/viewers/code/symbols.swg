#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Code

using Core, Gui

// Decoded bytes the symbol scan reads. A longer source keeps the symbols of its beginning.
const SymbolByteLimit = 8 * 1024 * 1024_u64

// Symbols kept for one source. The scan stops there and reports a partial outline.
const SymbolLimit = 8192_u64

// One declaration of a source file. Every position is a byte offset in the whole file.
struct SourceSymbol
{
    title:  String
    parent: u64 = Swag.U64.Max     // Index of the enclosing symbol, or `U64.Max` at file level.
    level:  u32     // One at file level, one more for each enclosing symbol.
    start:  u64     // First byte of the declaration.
    offset: u64     // First byte of its name.
    length: u64     // Bytes of its name.
    end:    u64     // Exclusive end of the declaration and its body.
}

// The declarations of one source file, in the order they start.
struct SourceSymbols
{
    items:   Array!{SourceSymbol}
    partial: bool     // Whether a limit or a read error left out the rest of the file.
}

impl SourceSymbols
{
    // Returns the innermost symbol whose declaration holds `offset`, or `U64.Max`.
    mtd const enclosing(offset: u64)->u64
    {
        var result = Swag.U64.Max
        for symbol, index in .items
        {
            if symbol.start > offset
            {
                break
            }

            if offset <= symbol.end
            {
                result = index
            }
        }

        return result
    }

    // Returns the first symbol named after `offset`, or `U64.Max`.
    mtd const next(offset: u64)->u64
    {
        for symbol, index in .items where symbol.offset > offset
        {
            return index
        }

        return Swag.U64.Max
    }

    // Returns the last symbol whose name ends before `offset`, or `U64.Max`. The symbol a jump
    // just selected ends at the caret, so stepping back leaves it.
    mtd const previous(offset: u64)->u64
    {
        for index in reversed(.items.count) where .items[index].offset + .items[index].length < offset
        {
            return index
        }

        return Swag.U64.Max
    }

    // Returns the titles from the file level down to the symbol at `index`.
    mtd const path(index: u64)->String
    {
        var result: #returntype
        var at = index
        while at < .items.count
        {
            let symbol = ref .items[at]
            result = result.isEmpty() ? symbol.title : Format.toString("% › %", symbol.title, result)
            at     = symbol.parent
        }

        return result
    }

    // Returns the rows of the shared outline. The heading model stops at six levels.
    mtd const headings()->Array!{DocumentHeading}
    {
        var result: #returntype
        result.reserve(.items.count)
        for symbol in .items
        {
            result.add({title: symbol.title, level: Math.min(symbol.level, 6), sourceOffset: symbol.offset})
        }

        return result
    }
}

// Reports whether the symbol scan reads `language`.
func hasSymbols(language: SourceLanguage, swag: bool)->bool
{
    if swag
    {
        return true
    }

    switch language
    {
    case .C, .Cpp, .CSharp, .Java, .JavaScript, .TypeScript, .Go, .Rust, .Python, .Kotlin, .Swift, .Php: return true
    default: return false
    }
}

// Reads the declarations of a file with the decoder and content start of its editor.
//
// A read error after the first chunk keeps the symbols already within reach.
func loadSourceSymbols(fileName: string, language: SourceLanguage, swag: bool, encoding: Text.Encoding, contentStart: u64)->SourceSymbols fail
{
    var stream = try File.openReadLive(fileName)
    try stream.seek(.Begin, contentStart)

    var source:  String
    var partial: bool
    while source.count < SymbolByteLimit
    {
        if Swag.isCancelled()
        {
            return {}
        }

        var chunkError: Swag.Error
        var chunk:      String
        catch { chunk = try stream.readTextChunk(256 * 1024, encoding) } into chunkError
        if not chunkError.isEmpty()
        {
            partial = true
            break
        }

        if chunk.isEmpty()
        {
            break
        }

        source += chunk
    }

    var result = scanSourceSymbols(source, language, swag, encoding, contentStart)
    result.partial = result.partial or partial or source.count >= SymbolByteLimit
    return result
}

// Finds the declarations of a decoded source whose first byte stands at `contentStart` in its file.
//
// A well-formed source is read once. When its braces do not balance, the indentation decides
// where the unclosed declarations end, so one mistake does not hide what follows it.
func scanSourceSymbols(source: string, language: SourceLanguage, swag = false, encoding = Text.Encoding.Utf8, contentStart = 0_u64)->SourceSymbols
{
    var scan = SymbolScan.create(source, language, swag, encoding, contentStart, recover: false)
    scan.run()
    if scan.malformed and not Swag.isCancelled()
    {
        scan = SymbolScan.create(source, language, swag, encoding, contentStart, recover: true)
        scan.run()
    }

    return scan.finish()
}
