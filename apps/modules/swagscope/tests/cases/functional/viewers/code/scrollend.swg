#global private

using Core, Pixel, Gui, Viewers

func settleCodeLoad(host: *Testing.HeadlessHost, view: *Code.Panel)
{
    // The application paints between two chunks, which is when the view learns how tall the
    // text it holds is.
    Threading.waitUntil("the source to load", func|host, view|()->bool
    {
        if not view.loadTimer
        {
            return true
        }

        host.fireTimer(view.loadTimer)
        discard host.render(view)
        return not view.loadTimer
    })

    discard host.render(view)
    host.pump()
    host.finishAnimations()
}

// Wheel input never moves a source view backwards while it scrolls down, including once it has
// reached the end of a file that streams through its resident window.
func scrollToEndWithWheel(lines: u32, wheel: s32, wrap = false, zoom: u32 = 100)
{
    let previousWrapping = Code.g_Wrapping
    defer Code.g_Wrapping = previousWrapping
    Code.g_Wrapping = false

    let fileName = Testing.tempFilePath("code-scroll-end-", ".cpp")
    defer discard catch File.delete(fileName)
    var source: String
    for _ in lines
    {
        source += "int value = compute(argument, 42); // a line of source code\n"
    }

    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    let view = Code.Panel.create(ref host.root, fileName)
    view.resize(900, 600)
    view.applyLayout()
    if wrap
    {
        view.toggleWrap()
    }

    view.setZoom(zoom, remember: false)
    settleCodeLoad(ref host, view)

    var last   = -1.0_f32
    var steady = 0
    var count  = 0
    while steady < 12 and count < 6000
    {
        host.mouseWheel({450, 300}, wheel)
        settleCodeLoad(ref host, view)
        let now = view.editor.scrollPosition().y
        Swag.require(now >= last - 1, Format.toString("wheel % went from % to % (read %/%)", count, last, now, view.bytesRead, view.fileSize).toString())
        steady = now <= last + 1 ? steady + 1 : 0
        last   = now
        count  += 1
    }

    Swag.require(steady >= 12, Format.toString("never settled: % wheels, last %, read %/%", count, last, view.bytesRead, view.fileSize).toString())
    Swag.require(view.bytesRead >= view.fileSize, Format.toString("the end was not reached: read %/% at % virtual % offset % seek % paused % repos % resident % loaded % scrollable %", view.bytesRead, view.fileSize, last, view.virtualHeight, view.residentOffsetY, view.pendingSeek, view.pauseStreaming, view.repositioning, view.residentStart, view.editor.loadedDocumentHeight(), view.editor.scrollableClientRect().height).toString())
    Swag.require(last > 1000)
}

#test
{
    scrollToEndWithWheel(12000, -3)
}

// A multi-megabyte file streams through several resident windows.
#[Swag.TestTag("stress")]
#test
{
    scrollToEndWithWheel(100000, -40)
}

// A multi-megabyte file streams through several resident windows.
#[Swag.TestTag("stress")]
#test
{
    scrollToEndWithWheel(40000, -20, wrap: true, zoom: 150)
}

#test
{
    scrollToEndWithWheel(300, -3)
}

// Files the resident window holds whole, but which take several chunks to read.
#test
{
    scrollToEndWithWheel(800, -3)
}

#test
{
    scrollToEndWithWheel(2800, -3)
}

#test
{
    scrollToEndWithWheel(2800, -20)
}

// A jump to the end of the file, then more wheel input, leaves the view at the end.
func jumpToEndThenWheel(lines: u32)
{
    let fileName = Testing.tempFilePath("code-jump-end-", ".cpp")
    defer discard catch File.delete(fileName)
    var source: String
    for _ in lines
    {
        source += "int value = compute(argument, 42); // a line of source code\n"
    }

    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    let view = Code.Panel.create(ref host.root, fileName)
    view.resize(900, 600)
    view.applyLayout()
    settleCodeLoad(ref host, view)

    view.editor.setFocus()
    host.keyPress(.End, .Control)
    for _ in 8
    {
        settleCodeLoad(ref host, view)
    }

    let atEnd = view.editor.scrollPosition().y
    Swag.require(atEnd > 1000, Format.toString("jump: at % read %/% resident %", atEnd, view.bytesRead, view.fileSize, view.residentStart).toString())
    for _ in 12
    {
        host.mouseWheel({450, 300}, -3)
        settleCodeLoad(ref host, view)
        let now = view.editor.scrollPosition().y
        Swag.require(now >= atEnd - 1, Format.toString("after jump a wheel went from % to % (read %/% resident %)", atEnd, now, view.bytesRead, view.fileSize, view.residentStart).toString())
    }
}

#test
{
    jumpToEndThenWheel(300)
}

#test
{
    jumpToEndThenWheel(12000)
}

// A multi-megabyte file streams through several resident windows.
#[Swag.TestTag("stress")]
#test
{
    jumpToEndThenWheel(100000)
}
