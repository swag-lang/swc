#global internal
#global namespace Viewers.Code

using Core, Gui

// Bytes the background scan reads at once, and between two cancellation checks.
private const ScanChunkSize = 64 * 1024_u64

// Smallest distance between two recorded states. The number of checkpoints follows the file size.
private const MinCheckpointSpacing = 256 * 1024_u64

// The lexical state at the start of a line. `line` is the line that carries the state to the next
// one; it is meaningless at `offset` of the content start, where the state is the initial one.
struct LexicalCheckpoint
{
    offset: u64
    line:   RichEditLine
}

// What one scan found: the state at `target`, and the checkpoints met on the way. A scan asked to
// stop keeps its checkpoints, so the next one resumes from there.
struct LexicalScan
{
    target:      u64
    complete:    bool
    seed:        RichEditLine
    checkpoints: Array!{LexicalCheckpoint}
}

// Colors the resident window as if the lines before it had been lexed: its first line follows
// `seed`, and every other one the line before it.
struct SeededLexer
{
    late inner: IRichEditLexer
    seed:       RichEditLine
    seeded:     bool
}

impl IRichEditLexer for SeededLexer
{
    mtd impl setup(ed: *RichEditCtrl) => .inner.setup(ed)
    mtd impl setupTheme(ed: *RichEditCtrl) => .inner.setupTheme(ed)
    mtd impl insertRune(ed: *RichEditCtrl, ch: rune)->bool => .inner.insertRune(ed, ch)

    mtd impl compute(linePrev: maybe *RichEditLine, line: *RichEditLine, lineNext: maybe *RichEditLine)
    {
        var previous = linePrev
        if not previous and .seeded
        {
            previous = ref .seed
        }

        .inner.compute(previous, line, lineNext)
    }
}

// Reduces a lexed line to the state it hands to the next one. A patch counts the lines left in
// its hunk from the text of the line, so a patch keeps it whole.
private func carryState(lexer: IRichEditLexer, line: *RichEditLine, patch: bool)->RichEditLine
{
    if patch
    {
        return deref line
    }

    var carrier = RichEditLine.fromText("")
    lexer.compute(line, ref carrier, null)
    return carrier
}

// Keeps the part of `text` that `bytes` bytes of the source spell.
private func sourcePrefix(text: string, bytes: u64, encoding: Text.Encoding)->string
{
    var at   = 0_u64
    var used = 0_u64
    while at < text.count
    {
        let next  = at + Utf8.countBytesAt(text[at to])
        let width = Viewer.sourceByteCount(text[at until next], encoding)
        if used + width > bytes
        {
            break
        }

        used += width
        at    = next
    }

    return text[until at]
}

// Lexes `fileName` from the checkpoint `from` up to the byte `target`, which the resident window
// starts at. Runs on a worker: it owns its lexers and touches no window.
func scanLexicalState(fileName: string,
                      language: SourceLanguage,
                      swag: bool,
                      encoding: Text.Encoding,
                      contentStart: u64,
                      from: LexicalCheckpoint,
                      target: u64)->LexicalScan fail
{
    var swagLexer: RichEditLexerSwag
    var codeLexer: GenericLexer
    var lexer:     IRichEditLexer = ref codeLexer
    if swag
    {
        swagLexer.initialize()
        lexer = ref swagLexer
    }
    else
    {
        codeLexer.configure(language)
    }

    let patch = not swag and language == .Diff
    var result: LexicalScan
    result.target = target

    // The line whose state the next one follows; there is none at the start of the content.
    var previous = from.line
    var known    = from.offset > contentStart

    let lex = func|lexer, ref previous, ref known|(text: string)
    {
        var line = RichEditLine.fromText(text.count and text[text.count - 1] == '\r' ? text[until text.count - 1] : text)
        var before: maybe *RichEditLine
        if known
        {
            before = ref previous
        }

        lexer.compute(before, ref line, null)
        previous = #move line
        known    = true
    }

    var stream = try File.openReadLive(fileName)
    try stream.seek(.Begin, from.offset)

    var position = from.offset
    var recorded = from.offset
    var pending: String
    while position < target and not Swag.isCancelled()
    {
        let chunk = try stream.readTextChunk(Math.clamp(target - position, 4, ScanChunkSize), encoding)
        if chunk.isEmpty()
        {
            break
        }

        let end = try stream.position()
        pending += end > target ? sourcePrefix(chunk, target - position, encoding) : chunk.toString()
        position = Math.min(end, target)

        let text = pending.toString()
        var start = 0_u64
        for
        {
            let feed = Utf8.indexOf(text, '\n'_rune, start)
            if feed == Swag.U64.Max
            {
                break
            }

            lex(text[start until feed])
            start = feed + 1
        }

        // A line longer than the resident window is lexed in pieces: holding a whole minified file
        // would cost its size in memory.
        if text.count - start >= Viewer.ResidentWindowSize
        {
            lex(text[start to])
            start = text.count
        }

        var rest = String.from(text[start to])
        pending = #move rest

        let lineStart = position - Viewer.sourceByteCount(pending, encoding)
        if known and lineStart >= recorded + MinCheckpointSpacing
        {
            result.checkpoints.add({lineStart, carryState(lexer, ref previous, patch)})
            recorded = lineStart
        }
    }

    // Where the scan stops is worth keeping: a stopped one resumes there, and the same window
    // opens at once the next time.
    let lineStart = position - Viewer.sourceByteCount(pending, encoding)
    if known and lineStart > recorded
    {
        result.checkpoints.add({lineStart, carryState(lexer, ref previous, patch)})
    }

    if position >= target
    {
        // A window can start inside a line: its start then follows the part of the line before it.
        if not pending.isEmpty()
        {
            lex(pending)
        }

        result.complete = known
        if known
        {
            result.seed = carryState(lexer, ref previous, patch)
        }
    }

    return result
}
