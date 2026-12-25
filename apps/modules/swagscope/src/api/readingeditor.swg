#global public
#global namespace Viewer

using Core, Gui

// The editor holds a bounded window of text and looks ahead by six viewport heights.
const ResidentWindowSize = 256 * 1024_u64
const StreamLookAhead    = 6.0

// Reports when a streamed editor is near the end of its resident text.
func needsMoreText(editor: *RichEditCtrl, loaded: u64, offsetY: f32)->bool
{
    if loaded >= ResidentWindowSize
    {
        return false
    }

    let height = editor.loadedDocumentHeight()
    return height <= 0 or editor.scrollPosition().y + editor.paddedClientRect().height * StreamLookAhead >= offsetY + height
}

// Tells where a replacement window belongs so that the text both windows hold stays in place,
// from the lines that separate their starts. Returns false when they share nothing.
//
// A line of a `wrapping` editor takes the rows that the lines of the old window took on average.
func anchoredWindowOffset(editor: *RichEditCtrl, wrapping: bool, oldText: string, oldStart, oldEnd: u64, oldOffset: f32, newText: string, newStart, newEnd: u64, encoding: Text.Encoding, offset: *f32)->bool
{
    var lines: s64
    switch
    {
    case newStart >= oldStart and newStart < oldEnd:
        lines = countLineBreaks(oldText, decodedTextOffset(oldText, newStart - oldStart, encoding))
    case newStart < oldStart and oldStart < newEnd:
        lines = -countLineBreaks(newText, decodedTextOffset(newText, oldStart - newStart, encoding))
    default:
        return false
    }

    var lineHeight = editor.xGlyphSize().y
    if wrapping
    {
        let oldLines = countLineBreaks(oldText, oldText.count) + 1
        lineHeight = Math.max(editor.loadedDocumentHeight() / cast(f32, oldLines), lineHeight)
    }

    deref offset = oldOffset + cast(f32, lines) * lineHeight
    return true
}

// Places a window at `anchored`, then moves it and the reading position together where the
// estimate leaves it no place: the first window sits at the origin, and a later one keeps room
// above it to scroll into. `estimated` is where the size of the file alone would put it.
func placedWindowOffset(editor: *RichEditCtrl, anchored, estimated: f32, first: bool)->f32
{
    if first
    {
        return 0
    }

    let headroom = editor.paddedClientRect().height * StreamLookAhead
    return Math.max(anchored, Math.min(estimated, headroom), 0)
}

// Names the byte to read around when the reading moves to `y`. A step within the look-ahead is
// measured from the resident window, whose bytes and height are known: the size of the file alone
// can put a window far from the text on screen when its lines are uneven. A longer jump only has
// the size of the file to go by.
func seekOffset(y, step, viewportHeight, windowOffset, windowHeight, documentHeight: f32, start, end, fileSize: u64)->u64
{
    if step <= viewportHeight * StreamLookAhead and windowHeight > 0 and end > start
    {
        let bytesPerUnit = cast(f32, end - start) / windowHeight
        let position     = cast(f32, start) + (y - windowOffset) * bytesPerUnit
        return cast(u64, Math.clamp(position, 0, cast(f32, fileSize)))
    }

    let ratio = Math.clamp(y / documentHeight, 0, 1)
    return cast(u64, ratio * cast(f32, fileSize))
}

private func countLineBreaks(text: string, end: u64)->s64
{
    var result: s64 = 0
    for index in Math.min(end, text.count) where text[index] == '\n'
    {
        result += 1
    }

    return result
}

// Prevents caret and wrapping corrections during paint from reloading the lines being drawn.
func paintResidentText(evt: *PaintEvent, repositioning: *bool)
{
    let previous = deref repositioning
    deref repositioning = true
    defer deref repositioning = previous
    evt.target!.processEvent(evt)
}

// Describes the source interval represented by the editor without opening the file again.
internal func loadedTextSelection(start, end, contentStart, fileSize: u64, readFailed = false)->RichEditSelectionScope
{
    if start == contentStart and end == fileSize and not readFailed
    {
        return {}
    }

    var result: #returntype
    result.limited = true
    if end > start and not readFailed
    {
        let first = Format.toString("0x%{X}", start)
        let last  = Format.toString("0x%{X}", end - 1)
        result.detail = Format.toString(Gui.strings().edit_LoadedByteRange, first, last)
    }

    return result
}

private struct WindowLineRequest
{
    offset, contentStart, scanLimit: u64
    encoding: Text.Encoding
}

private struct WindowLineResult
{
    counter: LineCounter
    line:    u64
}

// Gives the editor a known first line immediately and counts an unnumbered window on a worker.
// One scan runs at a time. Scrolling can replace its destination while it stops.
internal struct WindowLineCount
{
    private
    {
        request: WindowLineRequest
        queued:  bool
        task:    Swag.Task!{WindowLineResult}
    }
}

internal impl WindowLineCount
{
    mtd count(owner: *Wnd, fileName: string, counter: *LineCounter, offset: u64, encoding: Text.Encoding, contentStart, scanLimit: u64)->u64
        where .task keeps counter
        where .task keeps fileName
        where .task keeps owner
    {
        discard .retire()
        let {start, line} = counter.anchorAt(offset, contentStart)
        if offset == start or offset == 0
        {
            return offset == start ? line : 1
        }

        if offset < start or offset - start > scanLimit
        {
            return 0
        }

        .request = {offset, contentStart, scanLimit, encoding}
        .queued  = true
        .submit(owner, fileName, counter)
        return 0
    }

    mtd const handles(evt: *TaskEvent)->bool => evt.task == ref .task

    mtd collect(owner: *Wnd, fileName: string, counter: *LineCounter, line: *u64)->bool
        where .task keeps counter
        where .task keeps fileName
        where .task keeps owner
    {
        if not .task.isDone()
        {
            return false
        }

        let cancelled = .task.isCancelled()
        let result    = expect .task.take()
        if cancelled
        {
            .submit(owner, fileName, counter)
            return false
        }

        if result.line
        {
            deref counter = result.counter
        }

        deref line = result.line
        return true
    }

    mtd retire()->bool
    {
        .queued = false
        if .task.isPending() or .task.isDone()
        {
            .task.cancel()
        }

        return not .task.isPending()
    }

    mtd wait() => .task.wait()

    private mtd submit(owner: *Wnd, fileName: string, counter: *const LineCounter)
    {
        if not .queued or .task.isPending()
        {
            return
        }

        .queued = false
        let request = .request
        .task.submit(func|fileName, request, snapshot = deref counter|()->WindowLineResult
        {
            var result: WindowLineResult
            result.counter = snapshot
            result.line    = result.counter.lineAt(fileName, request.offset, request.encoding, request.contentStart, request.scanLimit)
            return result
        },
                     owner.taskNotifier(ref .task))
    }
}
