#global internal
#global namespace Viewers.Hex

using Core

// Bytes the viewer keeps resident at once. One window covers many screens, so a reader moving
// through a file crosses a read every few hundred rows rather than on every scroll notch.
const WindowSize = 256 * 1024_u64

// Reads start on this boundary, so scrolling back by one row lands on the block that was already
// read instead of on a window shifted by sixteen bytes.
const WindowAlign = 64 * 1024_u64

// File the viewer reads through, one bounded window at a time.
//
// Nothing here ever holds the whole file. [[Document.ensure]] moves a window of at most
// `WindowSize` bytes over the region being displayed, and [[Document.read]] serves a bounded
// copy without disturbing that window, so a ten-gigabyte file costs exactly what a small one does.
struct Document
{
    stream:        File.FileStream
    fileSize:      u64
    windowStart:   u64
    window:        Array!{u8}
    memory:        bool
    readFailed:    bool
    failureReason: String
    reportFailure: maybe func||(string)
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

    mtd close()
    {
        .stream.close()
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

        let end         = Math.min(offset + length, .fileSize)
        let margin      = Math.min(Math.max(length * 6, WindowAlign), WindowSize / 4)
        let windowEnd   = .windowStart + .window.count
        let readyBefore = not .windowStart or offset >= .windowStart + margin
        let readyAfter  = windowEnd >= .fileSize or end + margin <= windowEnd
        if offset >= .windowStart and end <= windowEnd and readyBefore and readyAfter
        {
            return true
        }

        // Keep overlap on both sides, so reversing near a read boundary does not reread a new
        // window on every row. Paint always receives the complete requested range synchronously.
        let wantedStart = offset > margin ? offset - margin : 0
        let start       = wantedStart / WindowAlign * WindowAlign
        let wanted      = Math.min(WindowSize, .fileSize - start)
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
    // establishes residency once for the whole row range through [[Document.ensure]].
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
    // window does not necessarily hold, and neither may disturb what is on screen.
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
