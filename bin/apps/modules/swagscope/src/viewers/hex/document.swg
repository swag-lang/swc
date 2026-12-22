#global internal
#global namespace Viewers.Hex

using Core

// Bytes the viewer keeps resident at once. One window covers many screens, so a reader moving
// through a file crosses a read every few hundred rows rather than on every scroll notch.
const WindowSize = 256 * 1024_u64

// Reads start on this boundary, so scrolling back by one row lands on the block that was already
// read instead of on a window shifted by sixteen bytes.
const WindowAlign = 64 * 1024_u64

// Bytes kept resident on each side of a displayed range of `length` bytes.
//
// An ordinary screen keeps half an alignment step: a margin of a whole step would round the start
// of the next window one step further back, and read four times what it advances.
private func windowMargin(length: u64)->u64 => Math.min(Math.max(length * 6, WindowAlign / 2), WindowSize / 4)

// File the viewer reads through, one bounded window at a time.
//
// Nothing here ever holds the whole file. [[Document.ensure]] moves a window of at most
// `WindowSize` bytes over the region being displayed, and [[Document.read]] serves a bounded
// copy without disturbing that window, so a ten-gigabyte file costs exactly what a small one does.
//
// The interactive view never calls [[Document.ensure]]: it reads the next window on a worker with
// [[Document.readWindow]], through a stream of its own, and takes it with [[Document.adoptWindow]].
struct Document
{
    stream:        File.FileStream
    windowStream:  File.FileStream     // Read by the worker that loads the next window, and by nothing else.
    fileSize:      u64
    windowStart:   u64
    window:        Array!{u8}
    memory:        bool
    readFailed:    bool
    failureReason: String
    reportFailure: maybe func||(string)
}

// Consecutive bytes of the file read by a worker, waiting to become the resident window.
struct WindowContent
{
    start: u64
    bytes: Array!{u8}
}

impl Document
{
    // Records `reason` as the failure that stops every later read, and reports it to `reportFailure` once.
    mtd failRead(reason: string)
    {
        if .readFailed
        {
            return
        }

        .failureReason = reason
        if .failureReason.isEmpty()
        {
            .failureReason = texts().err_Read
        }

        .readFailed = true
        if .reportFailure
        {
            .reportFailure(.failureReason)
        }
    }

    // Opens `fileName` for reading and reports whether its size could be established.
    mtd open(fileName: string)->bool
    {
        .close()

        .stream = catch File.openReadLive(fileName) as e
        {
            .failRead(Viewer.failureText(e))
            return false
        }

        let size = catch .stream.size() as e
        {
            .failRead(Viewer.failureText(e))
            .stream.close()
            return false
        }

        .fileSize = size
        return true
    }

    // Opens the stream [[Document.readWindow]] reads through, so that a worker and the GUI thread
    // never move the same file position. Reports whether it could be opened.
    mtd openWindowStream(fileName: string)->bool
    {
        .windowStream = catch File.openReadLive(fileName) as e
        {
            .failRead(Viewer.failureText(e))
            return false
        }

        return true
    }

    mtd close()
    {
        .stream.close()
        .windowStream.close()
        .window.clear()
        .windowStart = 0
        .memory      = false
        .readFailed  = false
        .failureReason.clear()
    }

    mtd openContent(bytes: #move Array!{u8})
    {
        .close()
        .fileSize = bytes.count
        .window   = #move bytes
        .memory   = true
    }

    // Returns whether `offset` currently sits inside the resident window.
    mtd isResident(offset: u64)->bool => offset >= .windowStart and offset - .windowStart < .window.count

    // Returns whether every byte of `[offset, offset + length)` the file has is resident.
    mtd covers(offset, length: u64)->bool
    {
        let end = Math.min(offset + length, .fileSize)
        return offset >= .windowStart and end <= .windowStart + .window.count
    }

    // Returns whether `[offset, offset + length)` is resident with enough bytes on both sides, so
    // that reversing near a read boundary does not reread a window on every row.
    mtd coversWithMargin(offset, length: u64)->bool
    {
        let end       = Math.min(offset + length, .fileSize)
        let margin    = windowMargin(length)
        let windowEnd = .windowStart + .window.count
        return .covers(offset, length) and
               (not .windowStart or offset >= .windowStart + margin) and
               (windowEnd >= .fileSize or end + margin <= windowEnd)
    }

    // Returns the first byte of the window to read for `[offset, offset + length)`.
    //
    // The window extends the way the reader is going: past the range when it nears the end of the
    // resident window, and before it when it nears the start.
    mtd windowStartFor(offset, length: u64)->u64
    {
        let margin = windowMargin(length)
        let last   = offset + length + margin
        if .windowStart and offset < .windowStart + margin and last > WindowSize
        {
            return (last - WindowSize + WindowAlign - 1) / WindowAlign * WindowAlign
        }

        return offset > margin ? (offset - margin) / WindowAlign * WindowAlign : 0
    }

    // Reads the window that starts at `start`, without touching the resident one.
    //
    // A worker calls this while the GUI thread keeps reading the resident window; the two share
    // nothing but the file size, which never changes once the document is open.
    mtd readWindow(start: u64)->WindowContent fail
    {
        var result: #returntype
        result.start = start
        result.bytes.resize(Math.min(WindowSize, .fileSize - start))
        try .windowStream.seek(.Begin, start)
        let read = try .windowStream.read(result.bytes.toSlice())
        if read < result.bytes.count
        {
            fail InvalidFormatError{Errors.mkString(texts().err_Truncated)}
        }

        return result
    }

    // Replaces the resident window with the one a worker read.
    mtd adoptWindow(content: *WindowContent)
    {
        .windowStart = content.start
        .window      = #move content.bytes
    }

    // Makes `[offset, offset + length)` resident, and reports whether it now is.
    //
    // A request wider than `WindowSize` is served only up to the window; the viewer never asks
    // for more than one screen of bytes, which is what keeps that bound invisible.
    mtd ensure(offset, length: u64)->bool
    {
        if .memory
        {
            return offset < .fileSize or length == 0
        }

        if .readFailed or not .stream.isOpen()
        {
            return false
        }

        if offset >= .fileSize
        {
            return length == 0
        }

        if .coversWithMargin(offset, length)
        {
            return true
        }

        let start  = .windowStartFor(offset, length)
        let wanted = Math.min(WindowSize, .fileSize - start)
        .window.resize(wanted)
        catch .stream.seek(.Begin, start) as e
        {
            .failRead(Viewer.failureText(e))
            .window.clear()
            return false
        }

        let read = catch .stream.read(.window.toSlice()) as e
        {
            .failRead(Viewer.failureText(e))
            .window.clear()
            return false
        }

        if read < wanted
        {
            .failRead(texts().err_Truncated)
            .window.clear()
            return false
        }

        .window.resize(read)
        .windowStart = start
        return true
    }

    // Returns the byte at `offset`, or zero when it is outside the resident window.
    //
    // Painting calls this once per drawn byte, so it stays a bounds test and an index; the caller
    // establishes residency once for a whole row through [[Document.covers]].
    mtd byteAt(offset: u64)->u8
    {
        if offset < .windowStart
        {
            return 0
        }

        let index = offset - .windowStart
        if index >= .window.count
        {
            return 0
        }

        return .window[index]
    }

    // Returns a copy of `[offset, offset + count)`, leaving the resident window in place.
    //
    // This is how the clipboard and the value inspector reach bytes: both need a range the display
    // window does not necessarily hold, and neither may disturb what is on screen. A resident range
    // is copied without reading the file.
    mtd read(offset, count: u64)->Array!{u8}
    {
        var result: #returntype
        if .memory
        {
            if offset < .fileSize
            {
                result.add(.window.toSlice()[offset until offset + Math.min(count, .fileSize - offset)])
            }

            return result
        }

        if .readFailed or not .stream.isOpen() or not count or offset >= .fileSize
        {
            return result
        }

        let wanted = Math.min(count, .fileSize - offset)
        if .covers(offset, wanted)
        {
            let first = offset - .windowStart
            result.add(.window.toSlice()[first until first + wanted])
            return result
        }

        result.resize(wanted)
        catch .stream.seek(.Begin, offset) as e
        {
            .failRead(Viewer.failureText(e))
            result.clear()
            return result
        }

        let read = catch .stream.read(result.toSlice()) as e
        {
            .failRead(Viewer.failureText(e))
            result.clear()
            return result
        }

        if read < wanted
        {
            .failRead(texts().err_Truncated)
            result.clear()
            return result
        }

        result.resize(read)
        return result
    }
}
