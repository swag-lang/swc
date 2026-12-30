#global #[Swag.StrictSafety]
#global public

using Core

// Identifies a position the way an editor shows it, both counted from one.
struct SourceLocation
{
    public line:   u32     // Line number, from one
    public column: u32     // Byte column in the line, from one
}

// Owns the text of one source file.
//
// The text is followed by a zero padding that is not part of it, so that a scanner can load a
// whole vector at any offset without testing for the end.
struct SourceFile
{
    public path:        String          // Name shown in diagnostics
    internal bytes:     Array!{u8}      // Text, then `Padding` zero bytes
    internal byteCount: u64             // Text length, padding excluded
    private lineStarts: Array!{u32}     // Offset of each line, built on the first location query
}

impl SourceFile
{
    // Number of zero bytes kept after the text.
    const Padding = 64_u64

    // Largest text a source can hold, in bytes.
    const MaxBytes = 0xFFFF_FF00_u64

    // Copies `text` into a source named `path`.
    //
    // A text longer than [[Compiler.SourceFile.MaxBytes]] is rejected by an assertion.
    func fromText(path, text: string)->SourceFile
    {
        Swag.assert(text.count <= MaxBytes)

        var result: SourceFile
        result.path      = path
        result.byteCount = text.count
        result.bytes.reserve(text.count + Padding)
        result.bytes.add(cast([..] const u8, text))
        result.pad()
        return result
    }

    // Reads the file at `path`.
    func fromFile(path: string)->SourceFile fail
    {
        var result: SourceFile
        result.path      = path
        result.bytes     = try File.readAllBytes(path, MaxBytes)
        result.byteCount = result.bytes.count
        result.pad()
        return result
    }

    private mtd pad()
    {
        .bytes.reserve(.byteCount + Padding)
        .bytes.resize(.byteCount + Padding)
        Slice.clear(.bytes.toSlice()[.byteCount until])

        // Reading a file takes more room than its text.
        fit(ref .bytes)
    }

    #[Swag.Inline]
    {
        // Returns the number of bytes in the text.
        mtd const count()->u64
            where never writes => .byteCount

        // Returns the first byte of the text. [[Compiler.SourceFile.Padding]] zero bytes follow the last one.
        mtd const start()->[*] const u8
            where result from .bytes => .bytes.toSlice().buffer
    }

    // Returns the whole text, padding excluded.
    mtd const text()->string
        where result from .bytes => cast(string, .bytes.toSlice()[until .byteCount])

    // Returns `length` bytes of the text from `offset`, cut at the end of the text.
    mtd const slice(offset, length: u64)->string
        where result from .bytes
        where never writes
    {
        let first = Math.min(offset, .byteCount)
        let end   = first + Math.min(length, .byteCount - first)
        return cast(string, .bytes.toSlice()[first until end])
    }

    // Returns the line and column of a byte offset.
    //
    // The first call indexes the lines of the text; a compilation that reports nothing never pays
    // for it.
    mtd locationOf(offset: u32)->SourceLocation
        where ends .lineStarts
    {
        if .lineStarts.isEmpty()
        {
            .indexLines()
        }

        // Last line that starts at or before the offset.
        var low  = 0_u64
        var high = .lineStarts.count
        while high - low > 1
        {
            let mid = (low + high) / 2
            if .lineStarts[mid] <= offset
            {
                low = mid
            }
            else
            {
                high = mid
            }
        }

        return {cast(u32, low + 1), offset - .lineStarts[low] + 1}
    }

    // Returns the byte offset of a line and a column, or the size of the text when there is no such line.
    mtd offsetOf(line, column: u32)->u32
        where ends .lineStarts
    {
        discard .locationOf(0)
        return line - #wrap 1 < .lineStarts.count ? .lineStarts[line - 1] + column - #wrap 1 : cast(u32, .count())
    }

    // Records the start of every line; `\r\n`, `\r` and `\n` each end one.
    private mtd indexLines()
    {
        .lineStarts.add(0)
        let bytes = .bytes.toSlice()
        for i in .byteCount
        {
            if bytes[i] == '\n' or (bytes[i] == '\r' and bytes[i + 1] != '\n')
            {
                .lineStarts.add(cast(u32, i + 1))
            }
        }
    }
}

// Returns a path as the messages show it: relative to `root` when it is inside, else unchanged.
internal func displayPath(root, path: string)->string
    where result from path
{
    let prefix = root.count and root[root.count - 1] == '/' ? root.count - 1 : root.count
    let inside = prefix != 0 and path.count > prefix + 1 and Path.equals(path[until prefix], root[until prefix])
    return inside and Path.isDirectorySeparator(path[prefix]) ? path[prefix + 1 to] : path
}
