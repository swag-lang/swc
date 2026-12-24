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
