#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// Completes the reads a streamed text or code viewer has asked for, painting between them.
func settleStreamedViewer(host: *HeadlessHost, window: *ViewerWindow)
{
    Threading.waitUntil("reads", func|host, window|()->bool
    {
        var busy = false
        if window.currentView is PlainText.Panel as text
        {
            if text.loadTimer
            {
                host.fireTimer(text.loadTimer)
            }

            busy = text.isStreaming()
        }
        else if window.currentView is Code.Panel as code
        {
            if code.loadTimer
            {
                host.fireTimer(code.loadTimer)
            }

            busy = code.loadTimer != null
        }

        host.pump()
        discard host.render(window)
        return not busy
    })

    discard host.render(window)
    host.pump()
    host.finishAnimations()
}

// The number written in the source line under the top of the viewport, or -1 when the viewport
// shows no resident text there.
func topSourceLine(window: *ViewerWindow, ed: *RichEditCtrl)->s64
{
    var text:   string
    var offset: f32
    if window.currentView is PlainText.Panel as v
    {
        text   = v.residentText
        offset = v.residentOffsetY
    }
    else
    {
        let v = assume cast(*Code.Panel, window.currentView)
        text   = v.residentText
        offset = v.residentOffsetY
    }

    let scroll = ed.scrollPosition()
    if scroll.y + 100 < offset or scroll.y > offset + ed.loadedDocumentHeight()
    {
        return -1
    }

    ed.setCursorPos(ed.cursorAt({scroll.x + 200, scroll.y + 30}))
    var skip = ed.cursorLogicalLineIndex()
    var at   = 0_u64
    for index in text.count
    {
        if not skip
        {
            at = index
            break
        }

        if text[index] == '\n'
        {
            skip -= 1
        }
    }

    // The first resident line may be cut.
    let found = Utf8.indexOf(text, "value", at)
    if found == Swag.U64.Max
    {
        return -1
    }

    var result: s64 = 0
    var index       = found + 5
    while index < text.count and text[index] >= '0' and text[index] <= '9'
    {
        result = result * 10 + cast(s64, text[index] - '0')
        index  += 1
    }

    return result
}

// Wheels a file to its end and back. No step may move the reading the other way, or leave the
// top of the view without text, and both ends of the file must be reached.
func wheelThroughFile(extension: string, lines: u32, wheel: s32)
{
    let fileName = tempFilePath("scope-wheel-", extension)
    defer discard catch File.delete(fileName)
    var source: String
    for index in lines
    {
        source += Format.toString("int value% = compute(argument, 42); // a line of source code", index)

        // Lines of uneven length, longer further down, so the size of the file alone misplaces them.
        for index * 37 % 90 + (index / 2000) * 40
        {
            source += " x"
        }

        source += "\n"
    }

    discard expect File.writeAllText(fileName, source)

    var host: HeadlessHost
    let window = createFramedViewerWindow(ref host, light: false, width: 900, height: 600)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    settleStreamedViewer(ref host, window)

    var found: maybe *RichEditCtrl
    if window.currentView is PlainText.Panel as text
    {
        if text.wrapping
        {
            text.toggleWrap()
        }

        found = text.editor
    }
    else if window.currentView is Code.Panel as code
    {
        if code.wrapping
        {
            code.toggleWrap()
        }

        found = code.editor
    }

    let editor = unwrap found
    settleStreamedViewer(ref host, window)

    for pass in 2
    {
        let down     = pass == 0
        let delta    = down ? wheel : -wheel
        var steady   = 0
        var count    = 0
        var lastY    = editor.scrollPosition().y
        var lastLine = topSourceLine(window, editor)
        while steady < 8 and count < 4000
        {
            host.mouseWheel({450, 300}, delta)
            settleStreamedViewer(ref host, window)
            let y    = editor.scrollPosition().y
            let line = topSourceLine(window, editor)
            Swag.require(line >= 0, Format.toString("% wheel %: no text at %, after line %", extension, count, y, lastLine).toString())
            Swag.require(down ? line >= lastLine : line <= lastLine, Format.toString("% wheel %: line % after line %", extension, count, line, lastLine).toString())
            steady   = Math.abs(y - lastY) <= 1 ? steady + 1 : 0
            lastY    = y
            lastLine = line
            count    += 1
        }

        let expected: s64 = down ? cast(s64, lines) - 50 : 1
        Swag.require(down ? lastLine >= expected : lastLine <= expected, Format.toString("% settled on line % of %", extension, lastLine, lines).toString())
    }
}

// Files the resident window holds whole, read in several chunks.
#test
{
    wheelThroughFile(".txt", 800, -5)
    wheelThroughFile(".cpp", 800, -5)
}

// Files larger than the resident window, whose windows replace one another while scrolling.
#[Swag.TestTag("stress")]
#test
{
    wheelThroughFile(".txt", 9000, -20)
    wheelThroughFile(".cpp", 9000, -20)
}
