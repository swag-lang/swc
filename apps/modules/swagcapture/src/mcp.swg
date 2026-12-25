using Core, Core.Errors, Pixel, Video

private struct CaptureRequest
{
    output:  String
    window:  u64
    x, y:    s32
    width:   s32
    height:  s32
    seconds: u32 = 8
    fps:     u32 = 30
    qp:      u32 = 20
    cursor:  bool
}

private struct ForegroundWindow
{
    window:      u64
    title:       String
    application: String
    x, y:        s32
    width:       s32
    height:      s32
}

private struct CaptureResult
{
    path:        String
    width:       u32
    height:      u32
    frames:      u64
    missedSlots: u64
}

private const CaptureInput = #raw """

    {"type":"object","properties":{"output":{"type":"string","description":"Destination ending in .png or .mp4"},"window":{"type":"integer","minimum":1},"x":{"type":"integer"},"y":{"type":"integer"},"width":{"type":"integer","minimum":1},"height":{"type":"integer","minimum":1},"seconds":{"type":"integer","minimum":1,"maximum":120,"default":8},"fps":{"type":"integer","minimum":1,"maximum":120,"default":30},"qp":{"type":"integer","minimum":0,"maximum":51,"default":20},"cursor":{"type":"boolean"}},"required":["output"],"additionalProperties":false}

    """

func runCaptureMcp() fail
{
    let tools: [4] Mcp.Tool = [
        {"capture",               "Save a PNG screenshot or silent MP4 from a physical screen rectangle or a Windows window.", CaptureInput,                                              ref captureMcp},
        {"get_foreground_window", "Get the foreground window identity and its physical screen rectangle.",                     #raw """{"type":"object","additionalProperties":false}""", ref foregroundMcp},
        {"list_commands",         "Discover Swag Capture GUI commands by their stable names, with help and arguments.",        Lens.ListCommandSchema,                                    ref listCaptureCommands},
        {"run_command",           "Queue a GUI command by its stable name in Swag Capture.",                                   Lens.RunCommandSchema,                                     ref runCaptureCommand}]
    try Mcp.serve("swagcapture", tools, ref pumpCaptureMcp)
}

private var g_CaptureMcpWindow: maybe *MainWnd

private func pumpCaptureMcp()->bool
{
    if g_CaptureMcpWindow and g_App.runHostedFrame()
    {
        return true
    }

    g_CaptureMcpWindow = null
    return false
}

private func captureMcpLens()->*Lens.View fail
{
    if let window = g_CaptureMcpWindow
    {
        return window.lens
    }

    let window = try createCaptureWorkspace(automation: true)
    g_CaptureMcpWindow = window
    window.showWindow()
    window.postCommandEvent(ActionGlobal.ShowLibrary)
    g_App.beginHostedRun()
    if not pumpCaptureMcp()
    {
        fail SystemError{"The Swag Capture window closed"}
    }

    return window.lens
}

private func listCaptureCommands(args: string)->String fail
{
    let lens = try captureMcpLens()
    return try lens.listMcpCommands(args)
}

private func runCaptureCommand(args: string)->String fail
{
    let lens = try captureMcpLens()
    return try lens.runMcpCommand(args)
}

private func foregroundMcp(_: string)->String fail
{
    var platform = beginCapturePlatformScope()
    defer platform.close()
    let foreground = getBackgroundWindow()
    if not foreground.info.nativeWindow
    {
        fail SystemError{"No foreground window is available"}
    }

    return try Mcp.encode(ForegroundWindow{window: foreground.info.nativeWindow, title: foreground.info.title, application: foreground.info.application,
                                           x: cast(s32, foreground.rect.x), y: cast(s32, foreground.rect.y), width: cast(s32, foreground.rect.width), height: cast(s32, foreground.rect.height)})
}

private func captureMcp(arguments: string)->String fail
{
    let command = try Mcp.decode!{CaptureRequest}(arguments)
    defer Memory.delete(command)
    if not Path.isValidPathName(command.output)
    {
        fail BadParameterError{"Capture needs a local output file path"}
    }

    let extension = String.toLower(Path.extension(command.output))
    if extension != ".png" and extension != ".mp4"
    {
        fail BadParameterError{"capture output accepts .png or .mp4"}
    }

    if command.window and (command.x or command.y or command.width or command.height)
    {
        fail BadParameterError{"capture accepts a window or a screen rectangle"}
    }

    let path = try Path.absolute(command.output)
    if File.exists(path)
    {
        fail BadParameterError{"capture output already exists"}
    }

    var platform = beginCapturePlatformScope()
    defer platform.close()
    let area      = try captureMcpArea(command)
    let temporary = Path.combine(Path.directoryName(path), Format.toString(".swag-capture-%.%", Guid128.random(), extension[1 to]))
    defer #fail discard catch File.delete(temporary)
    var result = CaptureResult{path: path, width: cast(u32, area.width), height: cast(u32, area.height)}
    if extension == ".png"
    {
        var source = try ScreenFrameSource.create(command.cursor,
                                                  cast(s32, area.x),
                                                  cast(s32, area.y),
                                                  cast(s32, area.width),
                                                  cast(s32, area.height),
                                                  command.window)
        var image: Image
        try source.grabInto(ref image)
        try image.save(temporary)
    }
    else
    {
        let stats = try captureMcpVideo(command, area, temporary)
        result.width       &= ~1_u32
        result.height      &= ~1_u32
        result.frames      = stats.frames
        result.missedSlots = stats.missedSlots
    }

    let response = try Mcp.encode(result)
    try File.move(path, temporary, replace: false)
    return response
}

private func captureMcpArea(command: *const CaptureRequest)->Math.Rectangle fail
{
    if command.window
    {
        let window = getCaptureWindowBounds(command.window)
        if not window.exists or not window.visible
        {
            fail BadParameterError{"capture window needs to be visible"}
        }

        return window.rect
    }

    if command.width <= 0 or command.height <= 0
    {
        fail BadParameterError{"capture rectangle needs a positive width and height"}
    }

    return {command.x, command.y, command.width, command.height}
}

private func captureMcpVideo(command: *const CaptureRequest, area: Math.Rectangle, file: string)->{frames: u64, missedSlots: u64} fail
{
    if command.seconds == 0 or command.seconds > 120 or command.fps == 0 or command.fps > 120
    {
        fail BadParameterError{"video capture accepts 1 to 120 seconds and 1 to 120 frames per second"}
    }

    if command.qp > 51
    {
        fail BadParameterError{"video quantization accepts values from 0 to 51"}
    }

    let rate      = try FrameRate.create(command.fps, 1)
    let width     = cast(s32, area.width) & ~1
    let height    = cast(s32, area.height) & ~1
    var recording = try VideoCaptureSession.create(file, {area.x, area.y, width, height}, rate, command.cursor, quantizationQp: command.qp, sliceCount: 4, window: command.window)
    try recording.startEncoder()
    recording.primeSource()
    var waiter: CaptureFrameWaiter
    waiter.open()
    let start    = Time.monotonicMicroseconds()
    let end      = start + cast(u64, command.seconds) * 1_000_000
    var deadline = start
    while deadline < end
    {
        var tick = Time.monotonicMicroseconds()
        while tick < deadline
        {
            waiter.waitUntil(deadline)
            tick = Time.monotonicMicroseconds()
        }

        if tick >= end
        {
            break
        }

        if command.window
        {
            let current = try captureMcpArea(command)
            if current.width != area.width or current.height != area.height
            {
                fail BadParameterError{"capture window changed size while recording"}
            }
        }

        let timestamp = deadline == start ? start : tick
        discard try recording.captureAt(timestamp)

        // A long gap may be encoded as one held frame. Schedule by elapsed time, not
        // by the count of encoded samples.
        let nextSlot = (timestamp - start) * command.fps / 1_000_000 + 1
        deadline = start + (nextSlot * 1_000_000 + command.fps - 1) / command.fps
    }

    try recording.end()
    if not recording.freshFrames
    {
        fail SystemError{"the capture contained no fresh video frames"}
    }

    return {recording.freshFrames, recording.missedFrameSlotCount()}
}
