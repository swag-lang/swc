#global #[Swag.StrictSafety]
#global public
#global namespace Markdown

using Core, Pixel

// One colored range in the displayed source of a code fence.
struct FenceHighlight
{
    public
    {
        start: u64       // Inclusive UTF-8 byte offset on a character boundary.
        end:   u64       // Exclusive UTF-8 byte offset on a character boundary.
        color: Color     // Base foreground hue, adjusted by the view for its code background.
    }
}

// Assigns syntax colors to the displayed code in a supported fence.
//
// `language` is the first word of the info string and `source` excludes the fence and label.
// Both inputs are borrowed for this call. Return sorted, disjoint ranges into `source`, or an
// empty array to use the normal foreground. The view owns the returned array. Long fences can
// remain plain to limit synchronous work during document loading.
alias FenceHighlighter = func||(language: string, source: string)->Array!{FenceHighlight}

// Adapts the line styles of a configured [[Gui.IRichEditLexer]] to code-fence colors.
//
// Use a lexer ready to compute its styles from the current and previous lines. No editor setup
// is called and there is no next line passed to `compute`. `palette` maps style references to
// base colors. Style zero and missing palette entries use the normal foreground. The returned
// array owns its ranges and borrows neither input nor lexer state.
func highlightWithLexer(source: string, lexer: IRichEditLexer, palette: [..] const Color)->Array!{FenceHighlight}
{
    var result:   #returntype
    var lines:    [2] RichEditLine
    var starts:   Array!{u64}
    var previous: maybe *RichEditLine
    var index:    u64
    var offset:   u64
    while offset < source.count
    {
        let stop = Math.min(Utf8.indexOf(source, "\n", offset), source.count)
        let end  = stop > offset and source[stop - 1] == '\r' ? stop - 1 : stop
        let line = ref lines[index & 1]
        line.resetInternal()
        starts.clear()
        while offset < end
        {
            let {c, eat} = Utf8.decodeRune(source[offset until end])
            starts.add(offset)
            line.chars.add(c)
            line.styles.add(0)
            offset += eat
        }

        starts.add(end)
        lexer.compute(previous, line, null)
        let styleCount = Math.min(line.styles.count, starts.count - 1)
        for style, runeIndex in line.styles.toSlice()[until styleCount] where style != 0 and style < palette.count
        {
            let first = starts[runeIndex]
            let last  = starts[runeIndex + 1]
            let color = palette[style]
            if not result.isEmpty() and result.back().end == first and result.back().color == color
            {
                result.backPtr().end = last
            }
            else
            {
                result.add({first, last, color})
            }
        }

        previous = line
        index    += 1
        offset   = stop + 1
    }

    return result
}
