#global #[Swag.StrictSafety]
using Core

// Stores one logical rich-text line and its per-rune style references.
#[Swag.Opaque]
public struct RichEditLine
{
    // One line of the document: its runes, the style of each rune, and the state the layout
    // and the lexer left on it. The control that owns the line maintains all of it.

    internal
    {
        chars:            Array!{rune}       // Runes of the line, without its terminator.
        styles:           Array!{RichEditStyleRef}     // Style reference of each rune, same count as 'chars'.
        dirtyStyle:       bool               // Whether the line must be lexed again.
        hidden:           u64                // Fold depth hiding the line, zero when visible.
        drawingRect:      Math.Rectangle     // Last painted rectangle, in client space.
        lexerEndingState: s32                // Lexer state at the end of the line, seeding the next one.
        lexerCptCmt:      s32                // Depth of nested block comments at the end of the line.
        wordWrap:         bool               // Whether the line was wrapped by the layout.
        provisionalWrap:  bool               // Whether wrapping used an unresolved fallback glyph.
    }
}

impl RichEditLine
{
    // Creates a logical line from UTF-8 text without a line terminator. All runes start in
    // style zero. The result owns its storage and can be passed to a lexer without an editor.
    public func fromText(text: string)->RichEditLine
    {
        var line: #returntype
        Utf8.visitRunes(text)
        {
            line.chars.add(c)
            line.styles.add(0)
        }

        return line
    }

    // Returns the number of runes and style references in this line.
    public mtd length()->u64 => .styles.count

    #[Swag.Inline]
    mtd isVisible() => .hidden == 0

    // Returns the rune at `index`.
    public mtd runeAt(index: u64)->rune => .chars[index]

    // Returns the syntax style assigned at `index`.
    public mtd styleAt(index: u64)->RichEditStyleRef => .styles[index]

    // Assigns `style` to the rune at `index`.
    public mtd setStyleAt(index: u64, style: RichEditStyleRef)
    {
        .styles[index] = style
    }

    // Returns the lexer-defined state carried from this line to the next one.
    public mtd lexerState()->s32 => .lexerEndingState

    // Replaces the lexer-defined state and returns whether it changed.
    public mtd setLexerState(state: s32)->bool
    {
        if .lexerEndingState == state
        {
            return false
        }

        .lexerEndingState = state
        return true
    }

    // Requests syntax recomputation for this line.
    public mtd markStyleDirty()
    {
        .dirtyStyle = true
    }

    mtd resetInternal()
        where ends .styles
        where ends .chars
    {
        .dirtyStyle      = true
        .wordWrap        = false
        .provisionalWrap = false
        .hidden          = 0
        .chars.clear()
        .styles.clear()
    }

    mtd insertRune(insIndex: u64, c: rune, txtStyle: u8)
        where ends .chars
        where ends .styles
    {
        .dirtyStyle = true
        .chars.insertAt(insIndex, c)
        .styles.insertAt(insIndex, txtStyle)
    }

    mtd insertRunes(insIndex: u64, src: RichEditLine, srcIndex, srcCount: u64)
        where ends .chars
        where ends .styles
    {
        .dirtyStyle = true
        .chars.insertAt(insIndex, src.chars.toSlice()[srcIndex until srcIndex + srcCount])
        .styles.insertAt(insIndex, src.styles.toSlice()[srcIndex until srcIndex + srcCount])
    }

    mtd insertRunes(insIndex: u64, runes: [..] const rune, styles: [..] const u8)
        where ends .chars
        where ends .styles
    {
        .dirtyStyle = true
        .chars.insertAt(insIndex, runes)
        .styles.insertAt(insIndex, styles[until runes.count])
    }

    mtd removeRunes(srcIndex, count: u64)
        where ends .styles
        where ends .chars
    {
        if not count
        {
            return
        }

        .dirtyStyle = true
        .chars.remove(srcIndex, count)
        .styles.remove(srcIndex, count)
    }

    mtd setLength(l: u64)
        where ends .chars
        where ends .styles
    {
        .chars.resize(l)
        .styles.resize(l)
    }
}
