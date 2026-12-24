#global if #os == Swag.TargetOs.Linux

using Core, Core.Errors, Pixel

// Reads successive frames through the shared native screen source.
#[Swag.NoCopy]
struct ScreenFrameSource
{
    #[Swag.Owns]
    source:     maybe *Screen.Source
    x:          s32
    y:          s32
    width:      s32
    height:     s32
    drawCursor: bool
    sourceX:    s32
    sourceY:    s32
    fresh:      bool
}

impl ScreenFrameSource
{
    func create(drawCursor: bool, x, y, width, height: s32, window: u64 = 0)->ScreenFrameSource fail
    {
        if window
        {
            fail UnsupportedFormatError{"isolated window capture requires Windows Graphics Capture"}
        }

        if width <= 0 or height <= 0 or width > 0x7FFFFFFF_s32 / 4
        {
            fail BadParameterError{"screen frame source needs positive image dimensions"}
        }

        var result: #returntype
        result.source       = Memory.new!{Screen.Source}()
        deref result.source = try Screen.Source.open({x, y, width, height, drawCursor})
        result.x            = x
        result.y            = y
        result.width        = width
        result.height       = height
        result.drawCursor   = drawCursor
        result.sourceX      = x
        result.sourceY      = y
        return result
    }

    private mtd replaceSource() fail
    {
        let replacement = Memory.new!{Screen.Source}()
        catch
        {
            deref replacement = try Screen.Source.open({.x, .y, .width, .height, .drawCursor})
        } as e
        {
            Memory.delete(replacement)
            fail e
        }

        Memory.delete(.source)
        .source  = replacement
        .sourceX = .x
        .sourceY = .y
    }

    // Writes bottom-up BGRA8 into `target`, retaining its allocation at a fixed size.
    mtd grabInto(target: *Image, copyUnchanged: bool = true) fail
        where ends .source
    {
        .fresh = false
        if .x != .sourceX or .y != .sourceY
        {
            try .replaceSource()
        }

        .fresh = try .source!.grabInto(target, copyUnchanged: copyUnchanged)
    }

    // Reconnects after the display server or its capture connection is lost.
    mtd reopen() fail
        where ends .source
    {
        if .x != .sourceX or .y != .sourceY
        {
            try .replaceSource()
        }
        else
        {
            try .source!.reopen()
        }
    }

    mtd opDrop() => Memory.delete(.source)
}
