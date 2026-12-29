#global if #os == Swag.TargetOs.Windows
#global private

using Core, Pixel, Win32

// Showing the window after opening a source gives the duplication a desktop present to acquire.
func captureFrameWindow(identifier: string, x, y: s32)->Env.Window
{
    var window = expect Env.createWindow({identifier: identifier, title: "Readback frame",
                                          width: 64, height: 48, stopLoopOnClose: false})
    expect window.setPosition(x, y)
    return window
}

// Takes the first picture of a source.
//
// A new duplication delivers one only once the desktop presents, which an idle or loaded desktop can
// delay past the source's own wait. The window is shown again until it does; any other failure stops
// the test.
func grabFirst(source: *Source, window: *Env.Window, image: *Image, copyUnchanged = true, updateChangedOnly = false)->bool
{
    struct Probe
    {
        source:            *Source
        window:            *Env.Window
        image:             *Image
        copyUnchanged:     bool
        updateChangedOnly: bool
        isFresh:           bool
    }

    var probe = Probe{source, window, image, copyUnchanged, updateChangedOnly, false}
    Threading.waitUntil("the desktop presents a first frame", func|ref probe|()->bool
    {
        catch
        {
            probe.isFresh = try probe.source.grabInto(probe.image, probe.copyUnchanged, probe.updateChangedOnly)
        } as error
        {
            Swag.require(Utf8.contains(cast([..] const u8, Errors.message(error)), "initial frame"), Errors.message(error))
            expect probe.window.hide()
            expect probe.window.show()
            return false
        }

        return true
    })

    return probe.isFresh
}

// Cursor-only motion produces a new image without leaving the previous cursor behind.
#[Swag.TestTag("integration.host.windows")]
#test
{
    let monitors = Env.getMonitors()
    if not monitors.count
    {
        return
    }

    let bounds = monitors[0].physicalBounds
    if bounds.width < 64 or bounds.height < 64
    {
        return
    }

    let monitorX      = cast(s32, bounds.x)
    let monitorY      = cast(s32, bounds.y)
    let monitorWidth  = cast(s32, bounds.width)
    let monitorHeight = cast(s32, bounds.height)
    let captureWidth  = Math.min(256_s32, monitorWidth)
    let captureHeight = Math.min(256_s32, monitorHeight)
    let captureX      = monitorX + (monitorWidth - captureWidth) / 2
    let captureY      = monitorY + (monitorHeight - captureHeight) / 2

    var cursor: CURSORINFO
    cursor.cbSize = #sizeof(CURSORINFO)
    if not GetCursorInfo(ref cursor) or not (cursor.flags & CURSOR_SHOWING)
    {
        return
    }

    let originalX = cursor.ptScreenPos.x
    let originalY = cursor.ptScreenPos.y
    defer SetCursorPos(originalX, originalY)

    var frame  = captureFrameWindow("screen-cursor-frame", captureX, captureY)
    var source = expect Source.open({captureX, captureY, captureWidth, captureHeight, true})
    expect frame.show()
    SetCursorPos(captureX + captureWidth / 4, captureY + captureHeight / 4)
    var image: Image
    Swag.require(grabFirst(ref source, ref frame, ref image))
    var previous = Image.create(image.width, image.height, image.pixelFormat)
    Memory.copy(previous.pixels.storage(), image.pixels.storage(), image.byteCount)

    SetCursorPos(captureX + captureWidth * 3 / 4, captureY + captureHeight * 3 / 4)
    let fresh = expect source.grabInto(ref image, copyUnchanged: false)
    Swag.require(fresh, "cursor movement should make the captured image fresh")
    Swag.require(Memory.compare(previous.pixels.storage(), image.pixels.storage(), image.byteCount) != 0,
                 "moving the cursor should change the captured image")
    Swag.require(Memory.compare(image.pixels.storage(), cast([*] u8, unwrap source.cursorPixels), image.byteCount) == 0,
                 "moving the cursor should redraw from cursorless desktop pixels")

    image = Image.create(1, 1, .BGRA8)
    discard expect source.grabInto(ref image, copyUnchanged: false)
    Swag.require(image.width == captureWidth and image.height == captureHeight)
    Swag.require(Memory.compare(image.pixels.storage(), cast([*] u8, source.cursorPixels), image.byteCount) == 0,
                 "a replacement target should receive the current cursor-composited frame")
}

// An unchanged DXGI frame still initializes a replacement target when unchanged copies are disabled.
#[Swag.TestTag("integration.host.windows")]
#test
{
    let monitors = Env.getMonitors()
    if not monitors.count
    {
        return
    }

    let bounds = monitors[0].physicalBounds
    if bounds.width < 64 or bounds.height < 64
    {
        return
    }

    let width  = Math.min(256_s32, cast(s32, bounds.width))
    let height = Math.min(256_s32, cast(s32, bounds.height))
    let x      = cast(s32, bounds.x)
    let y      = cast(s32, bounds.y)
    var frame  = captureFrameWindow("screen-unchanged-frame", x, y)
    var source = expect Source.open({x, y, width, height, false})
    expect frame.show()
    var image: Image
    Swag.require(grabFirst(ref source, ref frame, ref image, copyUnchanged: false))

    // A busy desktop can deliver fresh frames for a while, and grabs between two presents find none.
    Threading.waitUntil("the capture sees an unchanged frame", func|ref source, ref image|()->bool
    {
        image = Image.create(1, 1, .BGRA8)
        return not expect source.grabInto(ref image, copyUnchanged: false)
    })

    Swag.require(image.width == width and image.height == height)
    Swag.require(Memory.compare(image.pixels.storage(), source.composed.pixels.storage(), image.byteCount) == 0,
                 "an unchanged frame should initialize a replacement target")
}

// Split readbacks copy only the selected top-down regions into bottom-up image storage.
#[Swag.TestTag("integration.host.windows")]
#test
{
    var native: NativeSource
    native.options = {0, 0, 8, 8, false}
    var pixels: Array!{u8}
    pixels.resize(8 * 40)
    for y in 8_u64
    {
        for x in 8_u64
        {
            let at = y * 40 + x * 4
            pixels[at]     = cast(u8, y * 8 + x)
            pixels[at + 1] = 0x31
            pixels[at + 2] = 0x52
            pixels[at + 3] = 0xFF
        }
    }

    let mapped = D3D11_MAPPED_SUBRESOURCE{cast(*void, pixels.storage()), 40, 0}
    var image  = Image.create(8, 8, .BGRA8)
    Memory.set(image.pixels.storage(), 0xAA, image.byteCount)
    native.copyMappedRect(ref image, ref mapped, 0, 0, RECT{0, 0, 2, 2})
    native.copyMappedRect(ref image, ref mapped, 0, 0, RECT{6, 6, 8, 8})
    Swag.require(native.metrics.copiedPixels == 8)
    for y in 8_u64
    {
        for x in 8_u64
        {
            let at       = (7 - y) * 32 + x * 4
            let selected = (x < 2 and y < 2) or (x >= 6 and y >= 6)
            Swag.require(image.pixels[at] == (selected ? cast(u8, y * 8 + x) : 0xAA_u8) and
                         image.pixels[at + 1] == (selected ? 0x31_u8 : 0xAA_u8))
        }
    }
}

// Aborting an in-flight readback releases its DXGI frame and texture.
#[Swag.TestTag("integration.host.windows")]
#test
{
    let monitors = Env.getMonitors()
    if not monitors.count
    {
        return
    }

    let monitorBounds = monitors[0].physicalBounds
    let center        = Math.Point{monitorBounds.x + monitorBounds.width / 2, monitorBounds.y + monitorBounds.height / 2}
    var pointOptions: SourceOptions

    // DXGI permits one live duplication per output in this process.
    scope
    {
        let pointSource = expect Source.openMonitorAt(center)
        pointOptions = pointSource.captureOptions()
    }

    var window = captureFrameWindow("screen-abort-frame", cast(s32, center.x), cast(s32, center.y))
    var source = expect Source.openMonitor(0)
    expect window.show()
    let selection = source.captureOptions()
    Swag.require(selection.x == cast(s32, monitorBounds.x) and
                 selection.y == cast(s32, monitorBounds.y) and
                 selection.width == cast(s32, monitorBounds.width) and
                 selection.height == cast(s32, monitorBounds.height))
    Swag.require(pointOptions.x == selection.x and
                 pointOptions.y == selection.y and
                 pointOptions.width == selection.width and
                 pointOptions.height == selection.height)

    var image: Image
    Swag.require(grabFirst(ref source, ref window, ref image))
    let lastCaptureTime = source.lastFrameCaptureMicroseconds()
    Swag.require(lastCaptureTime > 0)
    let lastPresentationTime = source.lastFramePresentationMicroseconds()
    Swag.require(lastPresentationTime > 0)

    let native    = ref source.sources[0]
    let originalX = native.options.x
    native.options.x = Env.getSystemMetric(.DesktopX) + Env.getSystemMetric(.DesktopWidth) + 32
    var rejected = false
    catch source.reopen() { rejected = true }
    Swag.require(rejected, "reopening an unavailable output should fail")
    Swag.require(source.lastFrameCaptureMicroseconds() == lastCaptureTime and
                 source.lastFramePresentationMicroseconds() == lastPresentationTime)
    rejected = false
    discard catch native.beginGrab() { rejected = true }
    Swag.require(rejected, "a failed reopen should leave a recoverable source")

    native.options.x = originalX
    expect window.hide()
    Swag.require(DwmFlush() >= 0)
    expect source.reopen()
    Swag.require(source.lastFrameCaptureMicroseconds() == 0)
    Swag.require(source.lastFramePresentationMicroseconds() == 0)

    // Present on this output after reopening so an idle desktop can supply a fresh frame.
    expect window.show()
    Threading.waitUntil("the reopened duplication acquires a frame", func|native, ref window|()->bool
    {
        var isBegun = false
        catch
        {
            isBegun = try native.beginGrab()
        } as error
        {
            Swag.require(Utf8.contains(cast([..] const u8, Errors.message(error)), "initial frame"), Errors.message(error))
            expect window.hide()
            expect window.show()
        }

        return isBegun
    })

    Swag.require(native.pending)
    native.abortGrab()
    Swag.require(not native.pending and native.pendingResource == null and native.pendingTexture == null)
}

// A single output reuses its composed frame and updates a stable caller image.
#[Swag.TestTag("integration.host.windows")]
#test
{
    let monitors = Env.getMonitors()
    if not monitors.count
    {
        return
    }

    let bounds = monitors[0].physicalBounds
    var frame  = captureFrameWindow("screen-single-output-frame", cast(s32, bounds.x), cast(s32, bounds.y))
    var source = expect Source.open({cast(s32, bounds.x), cast(s32, bounds.y),
                                     cast(s32, bounds.width), cast(s32, bounds.height), false})
    expect frame.show()
    var image: Image
    let firstFresh = grabFirst(ref source, ref frame, ref image, copyUnchanged: false, updateChangedOnly: true)
    Swag.require(firstFresh and source.lastFrameCaptureMicroseconds() > 0)
    Swag.require(source.lastFramePresentationMicroseconds() > 0 and
                 source.lastFramePresentationMicroseconds() <= source.lastFrameCaptureMicroseconds())
    var lastCaptureTime = source.lastFrameCaptureMicroseconds()
    let firstMetrics    = source.metrics()
    Swag.require(firstMetrics.maxReadbackMicroseconds > 0 and
                 firstMetrics.maxReadbackMicroseconds <= firstMetrics.readbackMicroseconds and
                 firstMetrics.maxAcquireMicroseconds <= firstMetrics.acquireMicroseconds)
    let firstCaptureTime = source.lastFrameCaptureMicroseconds()
    source.resetMetrics()
    let resetMetrics = source.metrics()
    Swag.require(resetMetrics.acquiredFrames == 0 and
                 resetMetrics.unchangedFrames == 0 and
                 resetMetrics.acquireMicroseconds == 0 and
                 resetMetrics.readbackMicroseconds == 0 and
                 resetMetrics.copyMicroseconds == 0 and
                 resetMetrics.composeMicroseconds == 0 and
                 resetMetrics.changeDetectionMicroseconds == 0 and
                 resetMetrics.copiedPixels == 0 and
                 resetMetrics.mirroredPixels == 0)
    Swag.require(source.lastFrameCaptureMicroseconds() == firstCaptureTime)
    for _ in 12
    {
        let fresh       = expect source.grabInto(ref image, copyUnchanged: false, updateChangedOnly: true)
        let captureTime = source.lastFrameCaptureMicroseconds()
        Swag.require(captureTime >= lastCaptureTime and (not fresh or captureTime > 0))
        lastCaptureTime = captureTime
        Swag.require(Memory.compare(image.pixels.storage(), source.composed.pixels.storage(), image.byteCount) == 0,
                     "incremental output differs from the composed monitor")
    }
}

// One source composes the overlapping strip from adjacent physical monitors.
#[Swag.TestTag("integration.host.windows")]
#test
{
    let monitors = Env.getMonitors()
    if monitors.count < 2
    {
        return
    }

    let first  = monitors[0].physicalBounds
    let second = monitors[1].physicalBounds
    let left   = cast(s32, Math.min(first.x, second.x))
    let right  = cast(s32, Math.max(first.right(), second.right()))
    let top    = cast(s32, Math.max(first.y, second.y))
    let bottom = cast(s32, Math.min(first.bottom(), second.bottom()))
    if bottom <= top
    {
        return
    }

    var frame  = captureFrameWindow("screen-two-outputs-frame", left, top)
    var source = expect Source.open({left, top, right - left, Math.min(bottom - top, 128), false})
    expect frame.show()
    Swag.require(source.sources.count >= 2 and
                 source.sources[0].device == source.sources[1].device and
                 source.sources[0].context == source.sources[1].context)
    var image: Image
    discard grabFirst(ref source, ref frame, ref image)
    expect source.reopen()
    Swag.require(source.sources[0].device == source.sources[1].device and
                 source.sources[0].context == source.sources[1].context)
    discard grabFirst(ref source, ref frame, ref image)
    for ref native in source.sources
    {
        Swag.require(not native.pending)
    }

    Swag.require(image.width == right - left and image.height == Math.min(bottom - top, 128))
    Swag.require(image.pixelFormat == .BGRA8 and image.byteCount > 0)
    var replacement = Image.create(image.width, image.height, .BGRA8)
    Memory.set(replacement.pixels.storage(), 0x5A, replacement.byteCount)
    discard expect source.grabInto(ref replacement, copyUnchanged: false)
    Swag.require(Memory.compare(replacement.pixels.storage(), source.composed.pixels.storage(), replacement.byteCount) == 0)
}

// The virtual desktop may contain empty strips between vertically offset monitors.
#[Swag.TestTag("integration.host.windows")]
#test
{
    let monitors = Env.getMonitors()
    if not monitors.count
    {
        return
    }

    let first  = monitors[0].physicalBounds
    var left   = first.x
    var top    = first.y
    var right  = first.right()
    var bottom = first.bottom()
    for monitor in monitors
    {
        let bounds = monitor.physicalBounds
        left   = Math.min(left, bounds.x)
        top    = Math.min(top, bounds.y)
        right  = Math.max(right, bounds.right())
        bottom = Math.max(bottom, bounds.bottom())
    }

    let width     = cast(s32, right - left)
    let height    = cast(s32, bottom - top)
    var frame     = captureFrameWindow("screen-desktop-frame", cast(s32, first.x), cast(s32, first.y))
    var source    = expect Source.openDesktop()
    let selection = source.captureOptions()
    Swag.require(selection.x == cast(s32, left) and
                 selection.y == cast(s32, top) and
                 selection.width == width and
                 selection.height == height)
    expect frame.show()
    var image: Image
    Swag.require(grabFirst(ref source, ref frame, ref image, copyUnchanged: false, updateChangedOnly: true))
    for ref native in source.sources
    {
        Swag.require(not native.pending)
    }

    Swag.require(image.width == width and image.height == height)
    Swag.require(image.pixelFormat == .BGRA8)
    if source.sources.count > 1
    {
        for _ in 12
        {
            discard expect source.grabInto(ref image, copyUnchanged: false, updateChangedOnly: true)
            Swag.require(Memory.compare(image.pixels.storage(), source.composed.pixels.storage(), image.byteCount) == 0,
                         "incremental output differs from the composed desktop")
        }

        // A nonblocking grab may defer GPU readbacks. A blocking grab drains them.
        discard expect source.grabInto(ref image)
        for ref native in source.sources
        {
            Swag.require(not native.pending)
        }
    }
}

// The first picture of a new source is the desktop. A duplication can hand over a surface that
// was never presented to before its first real frame; taken as a picture, it opened most
// recordings on black.
#[Swag.TestTag("integration.host.windows")]
#test
{
    let monitors = Env.getMonitors()
    if not monitors.count
    {
        return
    }

    let bounds = monitors[0].physicalBounds
    let width  = Math.min(cast(s32, bounds.width), 320)
    let height = Math.min(cast(s32, bounds.height), 181)
    let x      = cast(s32, bounds.x)
    let y      = cast(s32, bounds.y)
    var frame  = captureFrameWindow("screen-first-frame", x, y)
    for _ in 12
    {
        var source = expect Source.open({x, y, width, height, false})
        expect frame.show()
        var image: Image
        Swag.require(grabFirst(ref source, ref frame, ref image, copyUnchanged: false, updateChangedOnly: true))
        Swag.require(image.width == width and image.height == height)

        // A presented desktop pixel is opaque; the empty surface is zero throughout.
        var opaque = 0_u64
        for pixel in cast(u64, width) * cast(u64, height) where image.pixels[pixel * 4 + 3] != 0
        {
            opaque += 1
        }

        Swag.require(opaque != 0, "the first frame of a screen source is empty")
        expect frame.hide()
        Swag.require(DwmFlush() >= 0)
    }
}
