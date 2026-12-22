#global private

using Core, Gui, Viewers

// Spans several resident windows, and holds at each offset that offset truncated to eight bits.
const PrefetchFileSize = Hex.WindowSize * 6 + 1234_u64

// A far jump reads its bytes on a worker. Until they arrive, painting and assistive technology leave
// the resident window alone, and no value is claimed for the new address.
#test
{
    // A JIT executor runs inline, so this blocking gate requires the native test pass.
    if Swag.jit()
    {
        return
    }

    let fileName = writeStreamedFile(PrefetchFileSize)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(1200, 600)
    let view = hexTestViewer(ref host, fileName, 1200, 560)
    let grid = view.grid

    // The worker stays busy until the test releases it: `host.paint` delivers the bytes of a read
    // that has already ended. Its window misses the target, so the grid then reads the right one.
    var release: Sync.Event
    release.init(manual: true)
    defer release.signal()
    grid.windowLoad.start(func|document = ref grid.doc, gate = ref release|()->Hex.WindowContent fail
    {
        gate.wait()
        return try document.readWindow(0)
    },
                          grid)

    let target = Hex.WindowSize * 3 + 0x2A_u64
    grid.moveCaret(target, false, center: true)
    Swag.require(grid.windowLoad.isPending() and grid.awaitsCaret())
    Swag.require(view.inspectorView.headline == "0" and Utf8.contains(view.details, "—"))
    let source: Accessibility.ISource = grid
    var nodes = source.snapshot()
    Swag.require(nodes.count == 1 and nodes[0].state.has(.Unavailable))
    host.paint(view)
    Swag.require(grid.doc.windowStart == 0 and not grid.doc.isResident(target))

    release.signal()
    settleHexWindow(ref host, grid)
    Swag.require(not grid.awaitsCaret() and grid.doc.byteAt(target) == 0x2A)
    Swag.require(view.inspectorView.headline == "42" and not Utf8.contains(view.details, "—"))
    nodes = source.snapshot()
    Swag.require(nodes.count > 1 and not nodes[0].state.has(.Unavailable))
}

// Reading through the file asks for the next window before the viewport reaches the end of the
// resident one, in both directions, so every page is there when it is shown. Each read advances by
// at least half a window.
#test
{
    let fileName = writeStreamedFile(PrefetchFileSize)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(900, 600)
    let view = hexTestViewer(ref host, fileName, 900, 560)
    let grid = view.grid
    let page = cast(s64, grid.visibleRows())

    for direction in [page, -page]
    {
        var windows = 0_u32
        var start   = grid.doc.windowStart
        while true
        {
            let previous = grid.topRow
            grid.scrollByRows(direction)
            if grid.topRow == previous
            {
                break
            }

            let {first, count} = grid.visibleRange()
            Swag.require(grid.doc.covers(first, count))
            settleHexWindow(ref host, grid)
            if grid.doc.windowStart != start
            {
                start   = grid.doc.windowStart
                windows += 1
            }
        }

        Swag.require(windows >= 5 and windows <= 12)
    }
}

// A read the reader has already jumped away from is dropped, and the place shown last is read.
#test
{
    let fileName = writeStreamedFile(PrefetchFileSize)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(900, 600)
    let view = hexTestViewer(ref host, fileName, 900, 560)
    let grid = view.grid

    grid.moveCaret(Hex.WindowSize * 2, false, center: true)
    grid.moveCaret(grid.lastOffset(), false)
    grid.windowLoad.task.wait()
    host.pump()
    Swag.require(grid.doc.windowStart == 0 or grid.doc.isResident(grid.lastOffset()))

    settleHexWindow(ref host, grid)
    Swag.require(grid.doc.isResident(grid.lastOffset()))
    Swag.require(grid.doc.byteAt(grid.lastOffset()) == cast(u8, grid.lastOffset() & 0xFF))
    Swag.require(grid.doc.window.count <= Hex.WindowSize)

    // Scrolling back to resident bytes leaves nothing to wait for: the caret left behind is described.
    grid.moveCaret(0, false)
    settleHexWindow(ref host, grid)
    grid.moveCaret(Hex.WindowSize * 3 + 7, false, center: true)
    grid.setTopRow(0)
    settleHexWindow(ref host, grid)
    Swag.require(grid.doc.windowStart == 0)
    Swag.require(view.inspectorView.headline == "7" and not Utf8.contains(view.details, "—"))

    // The view closes with a read in flight: it waits for the worker that borrows its document.
    grid.moveCaret(Hex.WindowSize * 3, false, center: true)
    Swag.require(grid.windowLoad.started)
}

// A read that fails on the worker stops the document with the reason, as a direct read does.
#test
{
    let fileName = writeStreamedFile(PrefetchFileSize)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(900, 600)
    let view = hexTestViewer(ref host, fileName, 900, 560)
    let grid = view.grid

    // The file is shorter than the size recorded when it was opened.
    grid.doc.fileSize += Hex.WindowSize
    grid.moveCaret(grid.lastOffset(), false)
    settleHexWindow(ref host, grid)
    Swag.require(grid.doc.readFailed)
    Swag.require(Utf8.contains(grid.doc.failureReason, Hex.texts().err_Truncated))
    grid.moveCaret(Hex.WindowSize * 3, false, center: true)
    Swag.require(not grid.windowLoad.started)
}
