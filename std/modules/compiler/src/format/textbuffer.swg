#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// The first line ending in a source, or LF for a source without one.
enum SourceLineEnding: u8
{
    Lf
    Crlf
    Cr
}

impl SourceLineEnding
{
    mtd const toText()->string
        where result from nothing
    {
        switch me
        {
        case .Lf:   return "\n"
        case .Crlf: return "\r\n"
        case .Cr:   return "\r"
        }
    }
}

// Owns the text used by a formatting pass. Offsets into it survive buffer growth.
struct TextBuffer
{
    private bytes:  Array!{u8}
    private blanks: TextSpan
}

impl TextBuffer
{
    // Replaces the text and keeps reusable space for the formatter's additions.
    mtd reset(source: string)
        where ends .bytes
        where .bytes apart from source
    {
        .bytes.clear()
        .bytes.reserve(source.count + source.count / 4 + 1024)
        .bytes.add(cast([..] const u8, source))
        .growBlanks(256)
    }

    #[Swag.Inline]
    mtd const opIndex(index: u64)->u8 => .bytes[index]

    // Detects the first line ending within the original source bytes.
    mtd const lineEnding(sourceLength: u32)->SourceLineEnding
    {
        let source = .bytes.toSlice()[until sourceLength]
        for c, i in source
        {
            if c == '\n'
            {
                return .Lf
            }

            if c == '\r'
            {
                return i + 1 < source.count and source[i + 1] == '\n' ? .Crlf : .Cr
            }
        }

        return .Lf
    }

    // Returns a view that ends when the buffer grows or is reset.
    #[Swag.Inline]
    mtd const view(span: TextSpan)->string
        where result from .bytes
    {
        let first = cast(u64, span.start)
        return cast(string, .bytes.toSlice()[first until first + span.length])
    }

    // Adds text from outside this buffer.
    mtd append(text: string)->TextSpan
        where ends .bytes
        where .bytes apart from text
    {
        let start = .end()
        .bytes.add(cast([..] const u8, text))
        return {start, cast(u32, text.count)}
    }

    // Appends a bounded copy of an earlier span in this buffer.
    mtd appendSpan(span: TextSpan)
        where ends .bytes
    {
        if not span.length
        {
            return
        }

        let first = cast(u64, span.start)
        var copy: Array!{u8}
        copy.add(.bytes.toSlice()[first until first + span.length])
        .bytes.add(copy.toSlice())
    }

    #[Swag.Inline]
    mtd const end()->u32 => cast(u32, .bytes.count)

    #[Swag.Inline]
    mtd appendByte(byte: u8)
        where ends .bytes
    {
        .bytes.add(byte)
    }

    mtd spaces(count: u32)->TextSpan
        where ends .bytes
    {
        if count > .blanks.length
        {
            .growBlanks(count * 2)
        }

        return {.blanks.start, count}
    }

    mtd tabs(count, spaces: u32)->TextSpan
        where ends .bytes
    {
        let start = .end()
        for _ in count
        {
            .bytes.add('\t')
        }

        for _ in spaces
        {
            .bytes.add(' ')
        }

        return {start, .end() - start}
    }

    // Appends the existing indent and one tab or one level of spaces.
    mtd appendIndent(indent: TextSpan, width: u32, useTab: bool)->TextSpan
        where ends .bytes
    {
        let start = .end()
        .bytes.reserve(.bytes.count + indent.length + width)
        let count = cast(u64, indent.length) + (useTab ? 1 : width)
        let after = .bytes.emplaceInitSlice(count)
        Slice.copy(after[until indent.length], cast([..] const u8, .view(indent)))
        Slice.fill(after[indent.length until], useTab ? '\t'_u8 : ' '_u8)
        return {start, cast(u32, count)}
    }

    mtd const isBlankRun(span: TextSpan)->bool
    {
        if span.start >= .blanks.start and span.start + span.length <= .blanks.start + .blanks.length
        {
            return true
        }

        for i in span.length
        {
            if .bytes[span.start + i] != ' '
            {
                return false
            }
        }

        return true
    }

    private mtd growBlanks(count: u32)
        where ends .bytes
    {
        .blanks = {.end(), count}
        Slice.fill(.bytes.emplaceInitSlice(count), ' '_u8)
    }
}
