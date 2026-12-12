using Core, Core.Errors, Pixel, Video

private const CaptureCommandHelp = """
Swag Capture
  swagcapture capture FILE.png --window ID
  swagcapture capture FILE.mp4 --window ID [--seconds 8] [--fps 30]
  swagcapture capture FILE --x X --y Y --width W --height H

  FILE            PNG image or silent MP4 video.
  --window ID     Capture a Windows window by its native handle, in decimal or 0x hex.
  --x/y           Origin of a screen rectangle in physical pixels, default 0,0.
  --width/height  Size of a screen rectangle in physical pixels.
  --seconds N     Recording duration in seconds.
  --fps N         Recording frame rate, from 1 to 120.
  --qp N          Video quantization, 0 for lossless, 1 to 51 for smaller files.
  --cursor        Include the mouse pointer.
  --help          Show this help.
"""

private struct CaptureCommand
{
    window:  u64
    x, y:    s32
    width:   s32
    height:  s32
    seconds: u32 = 8
    fps:     u32 = 30
    qp:      u32 = 20
    cursor:  bool
    help:    bool
}

func runCaptureCommand(args: [..] const string)->s32
{
    if args.count == 0 or args[0] == "--help"
    {
        Console.println(CaptureCommandHelp)
        return 0
    }

    catch
    {
        try captureFromCommand(args)
    } as error
    {
        Console.println(Errors.message(error))
        return 1
    }

    return 0
}

private func captureFromCommand(args: [..] const string) fail
{
    var command = CaptureCommand{}
    let output  = args[0]
    let options = try CommandLine.parse(ref command, args[1 to])
    if command.help
    {
        Console.println(CaptureCommandHelp)
        return
    }

    let extension = String.toLower(Path.extension(output))
    if extension != ".png" and extension != ".mp4"
    {
        fail BadParameterError{"capture output accepts .png or .mp4"}
    }

    if command.window and (options.isSet.x or options.isSet.y or options.isSet.width or options.isSet.height)
    {
        fail BadParameterError{"capture accepts a window or a screen rectangle"}
    }

    let path = try Path.absolute(output)
    if File.exists(path)
    {
        fail BadParameterError{"capture output already exists"}
    }

    var platform = beginCapturePlatformScope()
    defer platform.close()
    let area = try captureCommandArea(command)
    let temporary = Path.combine(Path.directoryName(path), Format.toString(".swag-capture-%.%", Guid128.random(), extension[1 to]))
    defer #fail discard catch File.delete(temporary)
    if extension == ".png"
    {
        var source = try ScreenFrameSource.create(command.cursor, cast(s32, area.x), cast(s32, area.y),
                                                  cast(s32, area.width), cast(s32, area.height), command.window)
        var image: Image
        try source.grabInto(ref image)
        try image.save(temporary)
    }
    else
    {
        try captureCommandVideo(command, area, temporary)
    }

    if File.exists(path)
    {
        fail BadParameterError{"capture output already exists"}
    }

    try File.move(path, temporary)
    Console.println(path)
}

private func captureCommandArea(command: CaptureCommand)->Math.Rectangle fail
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

private func captureCommandVideo(command: CaptureCommand, area: Math.Rectangle, file: string) fail
{
    if command.seconds == 0 or command.fps == 0 or command.fps > 120
    {
        fail BadParameterError{"video capture needs a positive duration and a frame rate from 1 to 120"}
    }

    if command.qp > 51
    {
        fail BadParameterError{"video quantization accepts values from 0 to 51"}
    }

    let rate = try FrameRate.create(command.fps, 1)
    let width  = cast(s32, area.width) & ~1
    let height = cast(s32, area.height) & ~1
    var recording = try VideoCaptureSession.create(file, {area.x, area.y, width, height}, rate,
                                                   command.cursor, quantizationQp: command.qp, sliceCount: 4, window: command.window)
    try recording.startEncoder()
    recording.primeSource()
    var waiter: CaptureFrameWaiter
    waiter.open()
    let start = Time.monotonicMicroseconds()
    let end   = start + cast(u64, command.seconds) * 1_000_000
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
            let current = try captureCommandArea(command)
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

    Console.printf("% fresh frames, % missed slots\n", recording.freshFrames, recording.missedFrameSlotCount())
}
